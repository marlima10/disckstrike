# shellcheck shell=bash
# Shared by the scripts that administer a running Keycloak of pre-publication.

fail() {
    echo "FALHA: $*" >&2
    exit 1
}

# run_in_keycloak <compose project> [VARIABLE...]: runs the commands of the standard input inside the container, with a
# kcadm function already signed in and the named variables. The password of the administrator, the one of the first
# start, is already in the environment of the container.
run_in_keycloak() {
    local project="$1" container name variables=()
    shift
    for name in "$@"; do variables+=(--env "$name"); done
    container="$(docker ps --quiet --filter "label=com.docker.compose.project=$project" \
        --filter label=com.docker.compose.service=keycloak)"
    [[ -n "$container" ]] || fail "o projeto $project não tem um Keycloak em execução."
    {
        cat <<'SIGN_IN'
set -euo pipefail
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export KC_CLI_PASSWORD="$KC_BOOTSTRAP_ADMIN_PASSWORD"
kcadm() { /opt/keycloak/bin/kcadm.sh "$@" --config "$work/login" </dev/null; }
kcadm config credentials --server http://localhost:8080 --realm master --user "$KC_BOOTSTRAP_ADMIN_USERNAME" 2>/dev/null
SIGN_IN
        cat
    } | docker exec --interactive "${variables[@]}" "$container" bash -s
}
