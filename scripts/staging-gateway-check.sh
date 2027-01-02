#!/usr/bin/env bash
# Confere de fora o gateway de uma homologação: certificado, rotas da identidade e cookie. Só faz leituras.
# Uso: scripts/staging-gateway-check.sh <endereço do jogo> <endereço do Keycloak>
# CA_FILE, opcional: a CA que assina o certificado, quando ela não é pública.
set -euo pipefail

fail() {
    echo "FALHA: $*" >&2
    exit 1
}

# Best effort only skips the revocation lists, which a private CA does not publish; the chain and the name are verified.
TLS_OPTIONS=()
[[ -z "${CA_FILE:-}" ]] || TLS_OPTIONS=(--cacert "$CA_FILE" --ssl-revoke-best-effort)

# The curl of Windows needs the converted /dev/null. The status is 000 when there is no HTTP answer.
http_status() {
    env -u MSYS_NO_PATHCONV curl --silent --max-time 15 --path-as-is --output /dev/null --write-out '%{http_code}' \
        "${TLS_OPTIONS[@]}" "$@" || true
}

check_public_pages() {
    local url status
    for url in "$GAME/" "$GAME/actuator/health" "$REALM/.well-known/openid-configuration" \
        "$REALM/protocol/openid-connect/certs"; do
        status="$(http_status "$url")"
        [[ "$status" == 200 ]] || fail "$url respondeu $status."
    done
    [[ "$(curl --silent --max-time 15 "${TLS_OPTIONS[@]}" "$REALM/.well-known/openid-configuration")" \
        == *"\"issuer\":\"$REALM\""* ]] || fail "o emissor do Keycloak não é o endereço público."
    echo "ok  jogo e login abrem com certificado válido, e o emissor é o endereço público"
}

check_closed_routes() {
    local path status
    for path in / /admin/ /admin/master/console/ /admin/realms/discstrike /realms/master \
        /realms/master/protocol/openid-connect/auth /realms/discstrike /realms/discstrike/account/ \
        /realms/discstrike/clients-registrations/openid-connect /metrics /health /health/ready \
        /resources/../admin/ /resources/%2e%2e/admin/ '/resources/..;/admin/' \
        /realms/discstrike/login-actions/../../master/account /realms/discstrike/login-actions/..%2f..%2fmaster; do
        status="$(http_status "$IDENTITY$path")"
        [[ "$status" == 404 || "$status" == 400 ]] || fail "o gateway respondeu $status em $path."
    done
    echo "ok  administração, realm master, conta, métricas e saúde do Keycloak fechados"
}

check_session_cookie() {
    local cookie attribute
    cookie="$(curl --silent --max-time 15 "${TLS_OPTIONS[@]}" --dump-header - "$GAME/oauth2/authorization/keycloak" \
        | grep -i '^set-cookie: DISCSTRIKE_SESSION=')" || fail "o login não criou o cookie de sessão."
    for attribute in Secure HttpOnly SameSite=Lax; do
        [[ "${cookie,,}" == *"; ${attribute,,}"* ]] || fail "falta $attribute no cookie de sessão."
    done
    echo "ok  cookie de sessão Secure, HttpOnly e SameSite=Lax"
}

(($# == 2)) && [[ "$1$2" =~ ^https://[^/]+https://[^/]+$ ]] || {
    sed -n '2,4s/^# //p' "${BASH_SOURCE[0]}" >&2
    exit 2
}
GAME="$1"
IDENTITY="$2"
REALM="$IDENTITY/realms/discstrike"

check_public_pages
check_closed_routes
check_session_cookie
