#!/usr/bin/env bash
# Testa em um ambiente descartável a homologação local inteira e os limites de requisições do gateway. Usa a própria
# pasta, porta, rede, volumes e contas sintéticas; não toca na homologação persistente.
# Uso: scripts/staging-account-test.sh [staging | limits]     sem parte, as duas rodam ao mesmo tempo
# Guia: docs/DEVOPS.md, "Homologação local persistente"
set -euo pipefail
umask 077

RUN_ID="$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')"
# Random, because everything with this name is removed at the end.
export LOOP_ARENA_STAGING_PROJECT="discstrike-account-test-$RUN_ID"
PROJECT="$LOOP_ARENA_STAGING_PROJECT"
# Git Bash would rewrite the paths meant for the containers.
export MSYS_NO_PATHCONV=1
# shellcheck source=scripts/staging-client.sh
source "$(dirname "${BASH_SOURCE[0]}")/staging-client.sh"

fail() {
    echo "FALHA: $*" >&2
    exit 1
}

step() {
    echo
    echo "== $*"
}

# Docker chooses it, because Windows reserves ranges that look free.
free_port() {
    local container port
    container="$(docker run --detach --rm --publish 127.0.0.1::8080 --entrypoint sleep curlimages/curl:8.24.0 30)"
    port="$(docker port "$container" 8080)"
    docker rm --force "$container" >/dev/null
    echo "${port##*:}"
}

finish() {
    local status=$? volume image
    trap - EXIT
    trap '' INT TERM
    step "Limpeza"
    if [[ -f "$SETTINGS/release.env" ]]; then
        docker ps --quiet --filter "label=com.docker.compose.project=$PROJECT" \
            --filter label=com.docker.compose.service=intruder | xargs -r docker rm --force >/dev/null
        scripts/staging-local.sh compose down --remove-orphans --timeout 10 >/dev/null 2>&1 || status=1
    fi
    for volume in "$PROJECT-db" "$PROJECT-identity"; do
        if docker volume inspect "$volume" >/dev/null 2>&1; then
            docker volume rm "$volume" >/dev/null || status=1
        fi
    done
    for image in $(docker image ls --format '{{.Repository}}:{{.Tag}}' | grep ":${PROJECT#discstrike-}-" || true); do
        docker image rm "$image" >/dev/null || status=1
    done
    rm -rf "$WORK"
    ((status != 0)) || echo "Teste concluído com sucesso em $SECONDS s."
    exit "$status"
}

# The hosted files cannot run without a domain, but what they would open and require is known.
check_hosted_configuration() {
    local files=(--file infrastructure/docker/staging.compose.yml --file infrastructure/docker/staging-identity.compose.yml
        --file infrastructure/docker/staging-hosted.compose.yml) name ports services
    sed 's|^\([A-Z_]*_FILE\)=$|\1=/synthetic|; s/^\([A-Z_]*\)=$/\1=synthetic/' infrastructure/docker/staging-hosted.env.example >"$WORK/hosted.env"
    ports="$(docker compose --env-file "$WORK/hosted.env" "${files[@]}" config | grep -A3 'host_ip:\|published:')" \
        || fail "a configuração hospedada foi recusada."
    [[ "$(grep -c published: <<<"$ports")" == 1 && "$ports" == *'published: "443"'* ]] \
        || fail "a configuração hospedada abre outras portas."
    services="$(docker compose --env-file "$WORK/hosted.env" "${files[@]}" config --services | sort | tr '\n' ' ')"
    [[ "$services" == "gateway identity-postgres keycloak postgres server web " ]] \
        || fail "a configuração hospedada tem outros serviços: $services"
    while read -r name; do
        sed "/^$name=/d" "$WORK/hosted.env" >"$WORK/incomplete.env"
        if docker compose --env-file "$WORK/incomplete.env" "${files[@]}" config --quiet 2>/dev/null; then
            fail "a configuração hospedada foi aceita sem $name."
        fi
    done < <(sed -n 's/^\([A-Z_]*\)=$/\1/p' infrastructure/docker/staging-hosted.env.example)
    echo "ok  configuração hospedada: só a porta 443, sem receptor de e-mail local e com todos os valores obrigatórios"
}

# limited_gateway <variables>: only the gateway restarts, with low limits that do not recover during the test.
limited_gateway() {
    env GATEWAY_LOGIN_RATE=1 GATEWAY_LOGIN_BURST="$LIMIT_BURST" GATEWAY_EMAIL_RATE=1 GATEWAY_EMAIL_BURST="$LIMIT_BURST" \
        "$@" scripts/staging-local.sh compose up --detach --no-build --no-deps --wait gateway >/dev/null 2>&1 \
        || fail "o gateway não reiniciou."
}

# The two modes of the smoke test, with an extra port on another address of this same machine.
check_published_ports() {
    local container output
    PUBLIC_SERVICE=gateway scripts/staging-smoke.sh "$PROJECT" "$APP_BASE_URL" >"$WORK/smoke.log" 2>&1 \
        || fail "a conferência de depois da publicação recusou só o gateway."
    container="$(docker run --detach --rm --label "com.docker.compose.project=$PROJECT" \
        --label com.docker.compose.service=intruder --publish 127.0.0.2::8080 --entrypoint sleep \
        curlimages/curl:8.24.0 120)" || fail "a porta extra não abriu."
    if output="$(scripts/staging-smoke.sh "$PROJECT" "$APP_BASE_URL" 2>&1)" \
        || [[ "$output" != *"fora do loopback"* ]]; then
        fail "a conferência inicial aceitou uma porta fora do loopback."
    fi
    if output="$(PUBLIC_SERVICE=gateway scripts/staging-smoke.sh "$PROJECT" "$APP_BASE_URL" 2>&1)" \
        || [[ "$output" != *"outro serviço publicado"* ]]; then
        fail "a conferência de depois da publicação aceitou outro serviço."
    fi
    docker rm --force "$container" >/dev/null
    echo "ok  a conferência inicial só aceita o loopback; depois da publicação, só o gateway"
}

check_limits() {
    local network
    limited_gateway
    invite d
    run_client "$PROJECT" limits.test.mjs || fail "os limites não funcionaram."
    network="$(docker network inspect --format '{{(index .IPAM.Config 0).Subnet}}' "${PROJECT}_front")"
    limited_gateway GATEWAY_TRUSTED_PROXY="$network" GATEWAY_ACTIONS_RATE=1 GATEWAY_ACTIONS_BURST="$LIMIT_BURST"
    run_client "$PROJECT" limits-proxy.test.mjs || fail "os limites atrás de um proxy não funcionaram."
}

# Each part has its own environment, so neither waits for the other.
run_both_parts() {
    local logs part status=0
    logs="$(mktemp -d)"
    for part in staging limits; do
        "$0" "$part" >"$logs/$part.log" 2>&1 &
        echo "$!" >"$logs/$part.pid"
    done
    for part in limits staging; do
        wait "$(cat "$logs/$part.pid")" || status=1
        cat "$logs/$part.log"
    done
    rm -rf "$logs"
    exit "$status"
}

start_environment() {
    step "Ambiente descartável"
    LOCAL_HTTPS_PORT="$(free_port)" scripts/staging-local.sh init >/dev/null
    # Long enough to be noticed by the tests, without waiting for the real minute.
    sed -i 's/^PREPUB_LOGIN_LOCKOUT_SECONDS=.*/PREPUB_LOGIN_LOCKOUT_SECONDS=10/' "$SETTINGS/staging.env"
    scripts/staging-local.sh up >"$WORK/up.log" 2>&1 || {
        grep -i 'error\|falha' "$WORK/up.log" >&2 || true
        fail "o ambiente não iniciou."
    }
    echo "ok  $PROJECT no ar"
}

# Away from the networks of the persistent staging and of the other part.
case "${1:-}" in
    "") run_both_parts ;;
    staging) export IDENTITY_NETWORK=10.213.90 RESTORED_IDENTITY_NETWORK=10.213.91 ;;
    limits) export IDENTITY_NETWORK=10.213.92 ;;
    *)
        sed -n '4s/^# //p' "${BASH_SOURCE[0]}" >&2
        exit 2
        ;;
esac
cd "$ROOT"
WORK="$(native_path "$(mktemp -d)")"
SETTINGS="$WORK/home"
export LOOP_ARENA_STAGING_HOME="$SETTINGS" CA_FILE="$SETTINGS/tls/ca.crt" LIMIT_BURST=3
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if [[ "$1" == staging ]]; then
    start_environment
    scripts/staging-local-check.sh || fail "a homologação local não passou."
else
    step "Configuração hospedada"
    check_hosted_configuration
    start_environment
    prepare_client
    step "Portas publicadas"
    check_published_ports
    step "Limites de requisições"
    check_limits
fi
