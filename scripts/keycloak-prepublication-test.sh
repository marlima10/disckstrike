#!/usr/bin/env bash
# Testa a configuração de pré-publicação do Keycloak em um ambiente descartável, sem internet. Guia: docs/SEGURANCA.md
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT="discstrike-prepub-test-$$"
export IMAGE_TAG="prepub-test-$$"
REQUIRED=(PREPUB_KEYCLOAK_URL PREPUB_APP_BASE_URL PREPUB_KEYCLOAK_DB_PASSWORD PREPUB_KEYCLOAK_ADMIN_PASSWORD
    PREPUB_OIDC_CLIENT_SECRET PREPUB_SMTP_HOST PREPUB_SMTP_FROM PREPUB_SMTP_USER PREPUB_SMTP_PASSWORD)

random_secret() {
    od -An -N16 -tx1 /dev/urandom | tr -d ' \n'
}

fail() {
    echo "FALHA: $*" >&2
    exit 1
}

# --env-file /dev/null: only the values exported here are used.
compose() {
    docker compose --project-name "$PROJECT" --env-file /dev/null \
        --file compose.yml --file test.compose.yml "$@"
}

finish() {
    local status=$?
    trap - EXIT
    trap '' INT TERM
    if ((status != 0)); then
        # No logs on purpose: they may hold codes, links and credentials.
        compose ps --all --format 'table {{.Service}}\t{{.Status}}' >&2 || true
    fi
    echo "Removendo o ambiente de teste..."
    if ! compose down --volumes --remove-orphans --timeout 5 >/dev/null 2>&1; then
        echo "FALHA: não foi possível remover o ambiente $PROJECT." >&2
        status=1
    fi
    docker image rm "discstrike-server:$IMAGE_TAG" >/dev/null 2>&1 || true
    exit "$status"
}

# The .test domain is reserved and never resolves on the internet.
configure() {
    export PREPUB_KEYCLOAK_URL=https://accounts.example.test
    export PREPUB_APP_BASE_URL=https://play.example.test
    export PREPUB_SMTP_HOST=mailpit PREPUB_SMTP_PORT=1025 PREPUB_SMTP_IMPLICIT_TLS=false
    export PREPUB_SMTP_FROM=contas@example.test PREPUB_SMTP_USER=loop-arena
    export PREPUB_LOGIN_FAILURE_LIMIT=3 PREPUB_LOGIN_LOCKOUT_SECONDS=10 PREPUB_LOGIN_LOCKOUT_MAX_SECONDS=60
    export PREPUB_KEYCLOAK_DB_PASSWORD PREPUB_KEYCLOAK_ADMIN_PASSWORD PREPUB_OIDC_CLIENT_SECRET
    export PREPUB_SMTP_PASSWORD TEST_PLAYER_PASSWORD TEST_GAME_DB_PASSWORD TEST_SMTP_KEY TEST_SMTP_CERTIFICATE
    PREPUB_KEYCLOAK_DB_PASSWORD="$(random_secret)"
    PREPUB_KEYCLOAK_ADMIN_PASSWORD="$(random_secret)"
    PREPUB_OIDC_CLIENT_SECRET="$(random_secret)"
    PREPUB_SMTP_PASSWORD="$(random_secret)"
    TEST_PLAYER_PASSWORD="$(random_secret)"
    TEST_GAME_DB_PASSWORD="$(random_secret)"

    # Through stdout, so the key never reaches the disk. The // keeps Git Bash from rewriting the subject.
    local pem
    pem="$(openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj //CN=mailpit \
        -addext subjectAltName=DNS:mailpit,DNS:mailpit-tls -keyout - 2>/dev/null)" || fail "o certificado de teste não foi criado."
    TEST_SMTP_KEY="$(sed -n '/BEGIN PRIVATE KEY/,/END PRIVATE KEY/p' <<<"$pem")"
    TEST_SMTP_CERTIFICATE="$(sed -n '/BEGIN CERTIFICATE/,/END CERTIFICATE/p' <<<"$pem")"
}

check_required_values() {
    local name
    compose config --quiet || fail "a configuração completa foi recusada."
    for name in "${REQUIRED[@]}"; do
        if env -u "$name" docker compose --env-file /dev/null --file compose.yml config --quiet 2>/dev/null; then
            fail "a configuração foi aceita sem $name."
        fi
    done
    echo "ok  valores obrigatórios"
}

check_accounts() {
    compose run --rm --quiet-pull account-check accounts.test.mjs password-policy.test.mjs \
        messages.test.mjs lockout.test.mjs game-login.test.mjs \
        || fail "as regras de conta não funcionaram."
}

# A realm imported before the policy existed has to end up like a new one.
other_settings() {
    compose run --rm --quiet-pull --entrypoint node account-check other-settings.mjs 2>/dev/null
}

check_existing_realm() {
    local before after
    compose run --rm --quiet-pull account-check realm-before-update.mjs || fail "o realm antigo não foi preparado."
    before="$(other_settings)" || fail "a configuração do realm não pôde ser lida."
    (cd "$ROOT" && scripts/keycloak-realm-update.sh "$PROJECT") || fail "o realm antigo não foi atualizado."
    after="$(other_settings)" || fail "a configuração do realm não pôde ser lida."
    [[ "$before" =~ ^[0-9a-f]{64}$ && "$after" == "$before" ]] || fail "a atualização mudou outras configurações."
    echo "ok  a atualização preservou o restante do realm e do cliente, inclusive o SMTP"
    compose run --rm --quiet-pull --env RUN=updated account-check password-policy.test.mjs messages.test.mjs \
        || fail "o realm atualizado não segue a política."
}

# Separate run: it changes the mail server of the realm.
check_mail_transport() {
    compose run --rm --quiet-pull account-check mail-transport.test.mjs || fail "o envio de e-mail não exigiu TLS."
}

for tool in docker openssl; do
    command -v "$tool" >/dev/null || fail "o comando $tool não foi encontrado."
done
docker info >/dev/null 2>&1 || fail "o Docker não está respondendo. Abra o Docker Desktop e tente de novo."

cd "$ROOT/infrastructure/docker/keycloak/prepublication"
configure
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

check_required_values
echo "Criando a imagem do servidor do jogo..."
compose build --quiet server >/dev/null 2>&1 || fail "a imagem do servidor não foi criada."
echo "Iniciando os serviços..."
compose up --detach --no-build --wait --wait-timeout 300 >/dev/null 2>&1 || fail "algum serviço não iniciou."
check_accounts
check_existing_realm
check_mail_transport
echo "Teste de pré-publicação concluído com sucesso."
