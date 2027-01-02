#!/usr/bin/env bash
# Valida a homologação local em execução: saúde, isolamento, contas, e-mail local, partida, backup e restauração.
# Cria contas sintéticas, removidas no final, e uma cópia temporária do ambiente. Não reinicia nem altera o original.
# Leva de 4 a 5 minutos. Guia: docs/DEVOPS.md, "Homologação local persistente"
set -euo pipefail
umask 077

PROJECT=discstrike-staging-local
DOMAIN=loop-arena.localhost
RUN_ID="$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')"
COPY="$PROJECT-restored-$RUN_ID"
# Away from the network of the original, which keeps running.
COPY_NETWORK=10.213.88
# Git Bash would rewrite the paths meant for the containers.
export MSYS_NO_PATHCONV=1

fail() {
    echo "FALHA: $*" >&2
    exit 1
}

step() {
    echo
    echo "== $*"
}

native_path() {
    if command -v cygpath >/dev/null; then cygpath --mixed "$1"; else echo "$1"; fi
}

setting() {
    sed -n "s/^$1=//p" "$SETTINGS/staging.env"
}

original() {
    scripts/staging-local.sh compose "$@"
}

# The same services and secrets, on the restored volumes. Exported values win over the env file.
restored() {
    POSTGRES_VOLUME="$COPY-db" IDENTITY_VOLUME="$COPY-identity" LOCAL_PUBLISHED_PORT=0 \
        LOCAL_IDENTITY_NETWORK="$COPY_NETWORK" scripts/staging-local.sh compose --project-name "$COPY" "$@"
}

remove_accounts() {
    # The password is already in the environment of the container.
    docker exec --env "RUN_ID=$RUN_ID" "$(original ps --quiet keycloak)" bash -c '
        set -euo pipefail
        export KC_CLI_PASSWORD="$KC_BOOTSTRAP_ADMIN_PASSWORD" config=/tmp/kcadm-$RUN_ID
        trap "rm -f $config" EXIT
        kcadm=/opt/keycloak/bin/kcadm.sh
        $kcadm config credentials --config $config --server http://localhost:8080 --realm master --user admin
        $kcadm get users --config $config -r discstrike -q search=staging-$RUN_ID- --fields id --format csv --noquotes |
            while read -r id; do $kcadm delete users/$id --config $config -r discstrike; done
    ' >/dev/null 2>&1
}

finish() {
    local status=$?
    trap - EXIT
    trap '' INT TERM
    step "Limpeza"
    if [[ -n "$(docker ps --all --quiet --filter "label=com.docker.compose.project=$COPY")" ]]; then
        restored down --remove-orphans --timeout 10 >/dev/null 2>&1 || status=1
    fi
    for volume in "$COPY-db" "$COPY-identity"; do
        if docker volume inspect "$volume" >/dev/null 2>&1; then
            docker volume rm "$volume" >/dev/null || status=1
        fi
    done
    if ((ACCOUNTS_CREATED)); then
        remove_accounts || {
            echo "FALHA: as contas staging-$RUN_ID-* não foram removidas." >&2
            status=1
        }
    fi
    rm -rf "$WORK"
    ((status != 0)) || echo "Validação concluída com sucesso em $SECONDS s. O ambiente continua no ar."
    exit "$status"
}

# run_tests <compose project> <file>: a client that only trusts this CA, next to the gateway.
run_tests() {
    docker run --rm --log-driver none --network "$1_front" --user node \
        --volume "$ROOT/infrastructure/docker/keycloak/prepublication/tests:/tests:ro" --volume "$WORK:/work" \
        --volume "$CA_FILE:/ca.crt:ro" --workdir /tests --env NODE_EXTRA_CA_CERTS=/ca.crt --env PUBLIC_HTTPS=true \
        --env KEYCLOAK_URL --env APP_BASE_URL --env MAILBOX_URL --env MAILBOX_LOGIN --env RUN_ID --env PLAYER_PASSWORD \
        --env LOGIN_FAILURE_LIMIT --env LOGIN_LOCKOUT_SECONDS --env RECORD_FILE=/work/match.json \
        node:24.19.0-trixie-slim node --test --test-reporter=spec "$2"
}

# The curl of Windows needs the converted /dev/null.
http_status() {
    env -u MSYS_NO_PATHCONV curl --silent --max-time 15 --path-as-is --output /dev/null --write-out '%{http_code}' \
        "$@" || true
}

check_certificate() {
    local status
    # 000 means that the connection ended before any HTTP answer.
    status="$(http_status "$APP_BASE_URL/")"
    [[ "$status" == 000 ]] || fail "o computador confia nesta CA fora do ambiente: $status"
    status="$(http_status --cacert "$CA_FILE" --ssl-revoke-best-effort "$APP_BASE_URL/")"
    [[ "$status" == 200 ]] || fail "o jogo não abre com a CA local: $status"
    status="$(http_status --cacert "$CA_FILE" --ssl-revoke-best-effort "https://other.$DOMAIN:$PORT/")"
    [[ "$status" == 000 ]] || fail "o gateway aceita outro nome: $status"
    echo "ok  HTTPS aceito só por quem recebe a CA local, e só nos três endereços"
}

check_identity_routes() {
    local path status
    for path in / /admin/ /admin/master/console/ /admin/realms/discstrike /realms/master \
        /realms/master/protocol/openid-connect/auth /realms/discstrike /realms/discstrike/account/ \
        /realms/discstrike/clients-registrations/openid-connect /metrics /health /health/ready \
        /resources/../admin/ /resources/%2e%2e/admin/ '/resources/..;/admin/' \
        /realms/discstrike/login-actions/../../master/account /realms/discstrike/login-actions/..%2f..%2fmaster; do
        status="$(http_status --cacert "$CA_FILE" --ssl-revoke-best-effort "$KEYCLOAK_URL$path")"
        [[ "$status" == 404 || "$status" == 400 ]] || fail "o gateway respondeu $status em $path."
    done
    status="$(http_status --cacert "$CA_FILE" --ssl-revoke-best-effort "$MAILBOX_URL/api/v1/messages")"
    [[ "$status" == 401 ]] || fail "a caixa de e-mail respondeu $status sem senha."
    echo "ok  administração, realm master, conta, métricas e saúde do Keycloak fechados; caixa de e-mail com senha"
}

# A refused login is logged with the address of the client, which shows whether a forged header was believed.
check_trusted_proxy() {
    local forged=203.0.113.9 since events
    local login=(--silent --max-time 15 --header "X-Forwarded-For: $forged" --data grant_type=client_credentials
        --data client_id=discstrike-server --data client_secret=wrong)
    local path=/realms/discstrike/protocol/openid-connect/token
    since="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    # Through the gateway, and straight to Keycloak from a network that the gateway does not use for it.
    curl "${login[@]}" --cacert "$CA_FILE" --ssl-revoke-best-effort "$KEYCLOAK_URL$path" >/dev/null
    docker run --rm --network "${PROJECT}_mail" curlimages/curl:8.24.0 "${login[@]}" "http://keycloak:8080$path" >/dev/null
    sleep 1
    events="$(docker logs --since "$since" "$(original ps --quiet keycloak)" 2>&1 | grep 'type="CLIENT_LOGIN_ERROR"')" \
        || fail "o Keycloak não registrou as tentativas."
    (($(wc -l <<<"$events") >= 2)) || fail "o Keycloak registrou só uma das tentativas."
    [[ "$events" != *"$forged"* ]] || fail "o Keycloak acreditou em um endereço forjado."
    echo "ok  endereço forjado ignorado, pelo gateway e por outro contêiner"
}

backup_all() {
    local backups="$SETTINGS/backups"
    scripts/staging-db.sh backup "$PROJECT" "$backups" | tee "$WORK/game.txt"
    DATABASE=keycloak DATABASE_SERVICE=identity-postgres scripts/staging-db.sh backup "$PROJECT" "$backups" \
        | tee "$WORK/identity.txt"
}

backup_path() {
    sed -n 's/^Backup concluído: //p' "$WORK/$1.txt"
}

restore_all() {
    DB_PASSWORD="$(setting DB_PASSWORD)" scripts/staging-db.sh restore "$(backup_path game)" "$COPY-db"
    # The identity database has about a hundred tables; the script already compared all of them.
    DATABASE=keycloak DB_PASSWORD="$(setting PREPUB_KEYCLOAK_DB_PASSWORD)" \
        scripts/staging-db.sh restore "$(backup_path identity)" "$COPY-identity" | grep -v '|[0-9]*|'
}

check_logs_without_secrets() {
    local name
    original logs --no-color >"$WORK/services.log" 2>&1
    {
        for name in DB_PASSWORD OIDC_CLIENT_SECRET PREPUB_KEYCLOAK_DB_PASSWORD PREPUB_KEYCLOAK_ADMIN_PASSWORD \
            PREPUB_SMTP_PASSWORD LOCAL_MAILBOX_PASSWORD; do
            setting "$name"
        done
        cat "$BACKUP_PASSPHRASE_FILE"
        echo
        echo "$PLAYER_PASSWORD"
    } >"$WORK/secrets"
    ! grep -qFf "$WORK/secrets" "$WORK/services.log" || fail "há uma senha nos logs."
    ! grep -qE 'action-token\?|[?&](code|key|session_code)=' "$WORK/services.log" \
        || fail "há um link ou um código de login nos logs."
    echo "ok  nenhuma senha, link ou código nos logs dos serviços"
}

ROOT="$(native_path "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)")"
cd "$ROOT"
SETTINGS="$(scripts/staging-local.sh home)"
[[ -f "$SETTINGS/staging.env" ]] || fail "o ambiente não existe. Execute scripts/staging-local.sh init e up."
WORK="$(native_path "$(mktemp -d)")"
ACCOUNTS_CREATED=0
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

export CA_FILE="$SETTINGS/tls/ca.crt" BACKUP_PASSPHRASE_FILE="$SETTINGS/backup.pass"
PORT="$(setting LOCAL_HTTPS_PORT)"
export RUN_ID APP_BASE_URL KEYCLOAK_URL MAILBOX_URL="https://mail.$DOMAIN:$PORT" MAILBOX_LOGIN PLAYER_PASSWORD
export LOGIN_FAILURE_LIMIT LOGIN_LOCKOUT_SECONDS
APP_BASE_URL="$(setting APP_BASE_URL)"
KEYCLOAK_URL="$(setting PREPUB_KEYCLOAK_URL)"
MAILBOX_LOGIN="$(setting LOCAL_MAILBOX_USER):$(setting LOCAL_MAILBOX_PASSWORD)"
PLAYER_PASSWORD="$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"
LOGIN_FAILURE_LIMIT="$(setting PREPUB_LOGIN_FAILURE_LIMIT)"
LOGIN_LOCKOUT_SECONDS="$(setting PREPUB_LOGIN_LOCKOUT_SECONDS)"

step "HTTPS, saúde, métricas e isolamento"
check_certificate
check_identity_routes
check_trusted_proxy
scripts/staging-smoke.sh "$PROJECT" "$APP_BASE_URL"

step "Contas, e-mail local e partida"
ACCOUNTS_CREATED=1
run_tests "$PROJECT" staging.test.mjs || fail "os testes de contas e partida não passaram."

step "Backup com o ambiente em uso"
backup_all

step "Restauração em volumes novos"
restore_all

step "Ambiente temporário com os dados restaurados"
restored up --detach --no-build --wait --wait-timeout 300 >/dev/null 2>&1 || fail "o ambiente restaurado não iniciou."
run_tests "$COPY" staging-recovery.test.mjs || fail "os dados restaurados não funcionam no jogo."

step "Logs"
check_logs_without_secrets
