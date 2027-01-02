#!/usr/bin/env bash
# Leva a um realm já importado as regras de conta do realm.json: cadastro público fechado, política de senha e o
# endereço do jogo usado nas páginas finais. Não muda contas, SMTP nem segredos.
# Uso: scripts/keycloak-realm-update.sh <projeto compose>     Guia: docs/SEGURANCA.md, "Realm já importado"
set -euo pipefail
# shellcheck source=scripts/keycloak-admin.sh
source "$(dirname "${BASH_SOURCE[0]}")/keycloak-admin.sh"

(($# == 1)) || {
    sed -n '4s/^# //p' "${BASH_SOURCE[0]}" >&2
    exit 2
}

# It reads the realm file mounted in the container, so the values are the ones a new realm would receive.
run_in_keycloak "$1" <<'REMOTE' || fail "o realm não foi atualizado por completo."
source=/opt/keycloak/data/import/discstrike-realm.json
policy="$(sed -n 's/^  "passwordPolicy": "\(.*\)",\r\{0,1\}$/\1/p' "$source")"
registration="$(sed -n 's/^  "registrationAllowed": \(true\|false\),\r\{0,1\}$/\1/p' "$source")"
list="$(sed -n 's/.*passwordBlacklist(\([^)]*\)).*/\1/p' <<<"$policy")"
[[ -n "$policy" && -n "$list" && -n "$registration" ]] || { echo "O arquivo do realm não tem as regras." >&2; exit 1; }
[[ -s "/opt/keycloak/data/password-blacklists/$list" ]] || { echo "A lista $list não está no contêiner." >&2; exit 1; }

# Without merging, only these fields are sent. Merging would send back the whole realm, as it was when it was read.
kcadm update realms/discstrike --no-merge -s "passwordPolicy=$policy" -s "registrationAllowed=$registration"
client="$(kcadm get clients -r discstrike -q clientId=discstrike-server --fields id --format csv --noquotes)"
[[ -n "$client" ]] || { echo "O realm não tem o cliente do jogo." >&2; exit 1; }
kcadm update "clients/$client" -r discstrike --no-merge -s "baseUrl=$APP_BASE_URL/"

realm="$(kcadm get realms/discstrike --fields passwordPolicy,registrationAllowed)"
[[ "$realm" == *"\"passwordPolicy\" : \"$policy\""* && "$realm" == *"\"registrationAllowed\" : $registration"* ]] \
    || { echo "O realm não guardou as regras." >&2; exit 1; }
[[ "$(kcadm get "clients/$client" -r discstrike --fields baseUrl)" == *"\"baseUrl\" : \"$APP_BASE_URL/\""* ]] \
    || { echo "O cliente não guardou o endereço do jogo." >&2; exit 1; }
echo "Cadastro público aberto: $registration"
echo "Política de senha: $policy"
echo "Endereço do jogo: $APP_BASE_URL/"
REMOTE
