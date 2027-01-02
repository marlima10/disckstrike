#!/usr/bin/env bash
# Convida um jogador: cria a conta sem senha e pede ao Keycloak o e-mail com o link para confirmar o endereço e criar a
# senha. Para uma conta ainda sem senha, com o mesmo e-mail, envia outro convite.
# Uso: scripts/keycloak-invite.sh <projeto compose> <nome de usuário> <e-mail> <nome> <sobrenome>
# Guia: docs/SEGURANCA.md, "Convidar um jogador"
set -euo pipefail
# shellcheck source=scripts/keycloak-admin.sh
source "$(dirname "${BASH_SOURCE[0]}")/keycloak-admin.sh"

(($# == 5)) || {
    sed -n '4s/^# //p' "${BASH_SOURCE[0]}" >&2
    exit 2
}
export INVITED_USERNAME="${2,,}" INVITED_EMAIL="${3,,}" INVITED_FIRST_NAME="$4" INVITED_LAST_NAME="$5"
# The username is the public name in the game.
[[ "$INVITED_USERNAME" =~ ^[a-z][a-z0-9._-]{2,29}$ ]] \
    || fail "o nome de usuário precisa de 3 a 30 letras sem acento, números, ponto, traço ou sublinhado, e começar por letra."
[[ "$INVITED_EMAIL" =~ ^[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,}$ ]] || fail "o e-mail não é válido."
for name in "$INVITED_FIRST_NAME" "$INVITED_LAST_NAME"; do
    [[ -n "$name" && ! "$name" =~ [[:cntrl:]\"\\\<\>\&] ]] || fail "o nome ou o sobrenome não é válido."
done

run_in_keycloak "$1" INVITED_USERNAME INVITED_EMAIL INVITED_FIRST_NAME INVITED_LAST_NAME <<'REMOTE' \
    || fail "o convite não foi enviado."
refuse() { echo "$*" >&2; exit 1; }
find_account() {
    kcadm get users -r discstrike -q "username=$INVITED_USERNAME" -q exact=true --fields "$1" --format csv --noquotes
}

id="$(find_account id)"
if [[ -z "$id" ]]; then
    kcadm create users -r discstrike -s "username=$INVITED_USERNAME" -s "email=$INVITED_EMAIL" -s enabled=true \
        -s emailVerified=false -s "firstName=$INVITED_FIRST_NAME" -s "lastName=$INVITED_LAST_NAME" 2>"$work/error" \
        || { cat "$work/error" >&2; refuse "A conta não foi criada. O e-mail já pode ser de outra conta."; }
    id="$(find_account id)"
else
    [[ "$(find_account email)" == "$INVITED_EMAIL" ]] || refuse "O nome de usuário já é de uma conta com outro e-mail."
    [[ "$(kcadm get "users/$id/credentials" -r discstrike)" != *'"password"'* ]] \
        || refuse "A conta já tem senha. Para trocá-la, o jogador usa a recuperação."
fi
# The link works for one day and only once.
kcadm update "users/$id/execute-actions-email" -r discstrike --no-merge -q client_id=discstrike-server -q lifespan=86400 \
    -b '["VERIFY_EMAIL","UPDATE_PASSWORD"]' \
    || refuse "A conta existe, mas o e-mail não saiu. Confira o SMTP e repita o comando."
REMOTE
echo "Convite enviado para a conta $INVITED_USERNAME. O link vale por 24 horas."
