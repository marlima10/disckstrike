# shellcheck shell=bash
# Shared by staging-local-check.sh and staging-account-test.sh, which set PROJECT, SETTINGS, CA_FILE and WORK: the synthetic players
# of a local staging, in a container that only trusts its CA.

native_path() {
    if command -v cygpath >/dev/null; then cygpath --mixed "$1"; else echo "$1"; fi
}

ROOT="$(native_path "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)")"

setting() {
    sed -n "s/^$1=//p" "$SETTINGS/staging.env"
}

prepare_client() {
    export APP_BASE_URL KEYCLOAK_URL MAILBOX_URL MAILBOX_LOGIN PLAYER_PASSWORD RUN_ID
    export LOGIN_FAILURE_LIMIT LOGIN_LOCKOUT_SECONDS
    APP_BASE_URL="$(setting APP_BASE_URL)"
    KEYCLOAK_URL="$(setting PREPUB_KEYCLOAK_URL)"
    MAILBOX_URL="https://mail.loop-arena.localhost:$(setting LOCAL_HTTPS_PORT)"
    MAILBOX_LOGIN="$(setting LOCAL_MAILBOX_USER):$(setting LOCAL_MAILBOX_PASSWORD)"
    PLAYER_PASSWORD="$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"
    LOGIN_FAILURE_LIMIT="$(setting PREPUB_LOGIN_FAILURE_LIMIT)"
    LOGIN_LOCKOUT_SECONDS="$(setting PREPUB_LOGIN_LOCKOUT_SECONDS)"
}

# invite <names>: sends the invitations of STAGING_PLAYERS (players.mjs) as an operator would.
invite() {
    local name
    for name in "$@"; do
        scripts/keycloak-invite.sh "$PROJECT" "staging-$RUN_ID-$name" "staging-$RUN_ID-$name@players.example.test" \
            Pessoa Sintética >/dev/null || fail "o convite de teste não foi enviado."
    done
}

# run_client <compose project> <test files>: next to the gateway, by the public addresses.
run_client() {
    docker run --rm --log-driver none --network "$1_front" --user node \
        --volume "$ROOT/infrastructure/docker/keycloak/prepublication/tests:/tests:ro" --volume "$WORK:/work" \
        --volume "$CA_FILE:/ca.crt:ro" --workdir /tests --env NODE_EXTRA_CA_CERTS=/ca.crt --env PUBLIC_HTTPS=true \
        --env KEYCLOAK_URL --env APP_BASE_URL --env MAILBOX_URL --env MAILBOX_LOGIN --env RUN_ID --env PLAYER_PASSWORD \
        --env LOGIN_FAILURE_LIMIT --env LOGIN_LOCKOUT_SECONDS --env RECORD_FILE=/work/match.json \
        --env LIMIT_BURST node:24.19.0-trixie-slim node --test --test-reporter=spec "${@:2}"
}
