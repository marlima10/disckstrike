#!/usr/bin/env bash
# Confere a saúde, as métricas, os logs e o isolamento de uma homologação em execução. Só faz leituras.
# Uso: scripts/staging-smoke.sh <projeto compose> [endereço público]
# CA_FILE, opcional: a CA que assina o certificado desse endereço, quando ela não é pública.
# PUBLIC_SERVICE, opcional: o único serviço que pode estar publicado, em qualquer endereço. Use gateway só depois da
# publicação autorizada; sem ela, toda porta precisa estar no loopback.
set -euo pipefail

CURL_IMAGE="curlimages/curl:8.24.0"
# Git Bash would rewrite the paths meant for the containers.
export MSYS_NO_PATHCONV=1

fail() {
    echo "FALHA: $*" >&2
    exit 1
}

container_of() {
    docker ps --quiet --filter "label=com.docker.compose.project=$PROJECT" \
        --filter "label=com.docker.compose.service=$1" | grep . || fail "o serviço $1 não está em execução."
}

# Best effort only skips the revocation lists, which a private CA does not publish; the chain and the name are verified.
TLS_OPTIONS=()
[[ -z "${CA_FILE:-}" ]] || TLS_OPTIONS=(--cacert "$CA_FILE" --ssl-revoke-best-effort)

# The curl of Windows needs the converted /dev/null.
public_status() {
    env -u MSYS_NO_PATHCONV curl --silent --max-time 15 --path-as-is --output /dev/null --write-out '%{http_code}' \
        --header 'X-Forwarded-For: 127.0.0.1' "${TLS_OPTIONS[@]}" "$BASE_URL$1"
}

# curl_from <container> <arguments>: runs inside the network of that container.
curl_from() {
    docker run --rm --network "container:$1" "$CURL_IMAGE" --silent --max-time 15 "${@:2}"
}

check_public_health() {
    local health
    health="$(curl --silent --fail --max-time 15 "${TLS_OPTIONS[@]}" "$BASE_URL/actuator/health")" || fail "a saúde não respondeu pelo proxy."
    [[ "$health" == *'"status":"UP"'* ]] || fail "o servidor não está saudável: $health"
    [[ "$health" != *components* && "$health" != *details* ]] || fail "a saúde pública mostra detalhes."
    echo "ok  saúde pública, sem detalhes"
}

check_public_actuator() {
    local path status
    for path in /actuator /actuator/health/liveness /actuator/health/readiness /actuator/metrics \
        /actuator/metrics/jvm.memory.used /actuator/env /actuator/configprops /actuator/heapdump /actuator/threaddump \
        /actuator/loggers //actuator/metrics /api/../actuator/metrics /api/%2e%2e/actuator/metrics \
        '/api/..;/actuator/metrics'; do
        status="$(public_status "$path")" || fail "$path não respondeu."
        [[ "$status" == 4?? ]] || fail "o proxy respondeu $status em $path."
    done
    echo "ok  o restante do Actuator não passa pelo proxy"
}

# reaches_database <container> <address>
reaches_database() {
    docker run --rm --network "container:$1" --entrypoint nc "$CURL_IMAGE" -z -w 3 "$2" 5432 2>/dev/null
}

check_isolation() {
    local status service ports address
    status="$(curl_from "$WEB" --output /dev/null --write-out '%{http_code}' \
        --header 'X-Forwarded-For: 127.0.0.1' http://server:8080/actuator/metrics)" || fail "o proxy não alcança o servidor."
    [[ "$status" == 401 ]] || fail "as métricas responderam $status à rede do proxy."
    address="$(docker inspect --format '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$POSTGRES")"
    reaches_database "$SERVER" "$address" || fail "o teste de conexão com o banco não funciona."
    if reaches_database "$WEB" "$address"; then
        fail "o proxy alcança o banco."
    fi
    for service in "$SERVER" "$POSTGRES"; do
        ports="$(docker port "$service")"
        [[ -z "$ports" ]] || fail "o servidor ou o banco publica portas: $ports"
    done
    echo "ok  métricas e banco isolados do proxy"
}

# One line for each published port: <service> <port in the container> -> <address>
published_ports() {
    local service container port
    while read -r service container; do
        while read -r port; do
            [[ -z "$port" ]] || echo "$service $port"
        done <<<"$(docker port "$container")"
    done <<<"$(docker ps --filter "label=com.docker.compose.project=$PROJECT" \
        --format '{{.Label "com.docker.compose.service"}} {{.ID}}')"
}

check_published_ports() {
    local ports
    ports="$(published_ports)"
    [[ -n "$ports" ]] || fail "nenhum serviço está publicado."
    if [[ -n "${PUBLIC_SERVICE:-}" ]]; then
        ! grep -v "^$PUBLIC_SERVICE " <<<"$ports" || fail "há outro serviço publicado além de $PUBLIC_SERVICE."
        echo "ok  só $PUBLIC_SERVICE está publicado: ${ports//$'\n'/; }"
    else
        ! grep -v -- '-> 127\.0\.0\.1:' <<<"$ports" || fail "há uma porta publicada fora do loopback."
        echo "ok  portas só no loopback: ${ports//$'\n'/; }"
    fi
}

check_management() {
    local group name value metrics
    local names=(jvm.memory.used jvm.threads.live process.cpu.usage http.server.requests hikaricp.connections.active
        hikaricp.connections.pending)
    for group in liveness readiness; do
        value="$(curl_from "$SERVER" --fail "http://127.0.0.1:8080/actuator/health/$group")" || fail "$group não responde UP."
        [[ "$value" == '{"status":"UP"}' ]] || fail "$group respondeu $value."
    done
    echo "ok  liveness e readiness"
    metrics="$(curl_from "$SERVER" --write-out '\n' "${names[@]/#/http://127.0.0.1:8080/actuator/metrics/}")" \
        || fail "as métricas não responderam."
    for name in "${names[@]}"; do
        value="$(grep -F "\"name\":\"$name\"" <<<"$metrics" | grep -o '"measurements":\[[^]]*\]')" \
            || fail "a métrica $name não está disponível."
        echo "    $name ${value#\"measurements\":}"
    done
    echo "ok  métricas de JVM, HTTP e banco pelo loopback do servidor"
}

check_logs() {
    local service options total invalid
    for service in "$WEB" "$SERVER" "$POSTGRES"; do
        options="$(docker inspect --format '{{.HostConfig.LogConfig.Type}} {{index .HostConfig.LogConfig.Config "max-size"}} {{index .HostConfig.LogConfig.Config "max-file"}}' "$service")"
        [[ "$options" =~ ^json-file\ [0-9]+[kmg]\ [0-9]+$ ]] || fail "há um serviço sem rotação de logs: $options"
    done
    total="$(docker logs "$SERVER" 2>&1 | wc -l)"
    ((total > 0)) || fail "o servidor não gerou logs."
    invalid="$(docker logs "$SERVER" 2>&1 | grep -cvE '^\{"@timestamp":"[0-9T:.-]+Z",.*\}$' || true)"
    ((invalid == 0)) || fail "$invalid de $total linhas do servidor não são JSON com horário UTC."
    echo "ok  logs: $total linhas JSON em UTC; rotação $options"
}

(($# == 1 || $# == 2)) || {
    sed -n '2,6s/^# //p' "${BASH_SOURCE[0]}" >&2
    exit 2
}
PROJECT="$1"
WEB="$(container_of web)"
SERVER="$(container_of server)"
POSTGRES="$(container_of postgres)"
BASE_URL="${2:-http://$(docker port "$WEB" 8080 | head -n 1)}"

check_public_health
check_public_actuator
check_isolation
check_published_ports
check_management
check_logs
echo "Homologação conferida: $BASE_URL"
