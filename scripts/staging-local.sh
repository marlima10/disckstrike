#!/usr/bin/env bash
# Homologação local persistente, com HTTPS só no próprio computador. Guia: docs/DEVOPS.md, "Homologação local persistente"
set -euo pipefail
umask 077

DOMAIN=loop-arena.localhost
PROJECT="${LOOP_ARENA_STAGING_PROJECT:-discstrike-staging-local}"
# What the running services read. It is copied, so the environment survives the removal of this checkout.
COMPOSE_FILES=(staging.compose.yml staging-identity.compose.yml staging-local.compose.yml)
DEPLOY_FILES=("${COMPOSE_FILES[@]}" staging-gateway/nginx.conf staging-gateway/gateway.conf.template
    staging-gateway/mailbox.conf.template
    keycloak/prepublication/compose.yml keycloak/prepublication/realm.json
    keycloak/prepublication/password-blacklists/common-passwords.txt)
# Git Bash would rewrite the paths meant for the containers and the certificate names.
export MSYS_NO_PATHCONV=1

usage() {
    cat <<'HELP'
Uso: scripts/staging-local.sh <comando>

  init                 gera segredos, certificados e volumes, uma única vez
  up                   cria as imagens deste checkout, atualiza a cópia da configuração e inicia tudo
  status               mostra os endereços, os contêineres e a validade dos certificados
  compose <args>       executa o docker compose com a configuração deste ambiente (ex.: compose logs server)
  home                 mostra a pasta do ambiente
  renew-certificates   gera outra CA e outros certificados; depois, execute up e refaça a confiança no navegador

Variáveis:
  LOOP_ARENA_STAGING_HOME   pasta do ambiente, fora do Git (padrão no Windows: %LOCALAPPDATA%\loop-arena-staging)
  LOOP_ARENA_STAGING_PROJECT  projeto Compose e prefixo dos volumes (padrão: discstrike-staging-local)
  LOCAL_HTTPS_PORT          porta HTTPS, só no init (padrão: 8443)
HELP
}

fail() {
    echo "FALHA: $*" >&2
    exit 1
}

random_secret() {
    od -An -N24 -tx1 /dev/urandom | tr -d ' \n'
}

# Docker and openssl of Windows do not understand the paths of Git Bash.
native_path() {
    if command -v cygpath >/dev/null; then cygpath --mixed "$1"; else echo "$1"; fi
}

ROOT="$(native_path "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)")"

if [[ -n "${LOOP_ARENA_STAGING_HOME:-}" ]]; then
    HOME_DIR="$(native_path "$LOOP_ARENA_STAGING_HOME")"
elif [[ -n "${LOCALAPPDATA:-}" ]]; then
    HOME_DIR="$(native_path "$LOCALAPPDATA")/loop-arena-staging"
else
    HOME_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/loop-arena-staging"
fi
ENV_FILE="$HOME_DIR/staging.env"
RELEASE_FILE="$HOME_DIR/release.env"
TLS_DIR="$HOME_DIR/tls"

# Only the current user reads the folder; what is created inside inherits that.
create_private_folder() {
    mkdir -p "$HOME_DIR"
    if (cd "$HOME_DIR" && git rev-parse --is-inside-work-tree) >/dev/null 2>&1; then
        fail "a pasta $HOME_DIR fica em um repositório Git."
    fi
    if command -v icacls >/dev/null; then
        icacls "$HOME_DIR" /inheritance:r /grant:r "$USERNAME:(OI)(CI)F" >/dev/null \
            || fail "as permissões de $HOME_DIR não foram restringidas."
    fi
}

# issue <name> <subjectAltName>: a server certificate signed by the CA of this run.
issue() {
    openssl req -newkey rsa:2048 -nodes -subj "/CN=Loop Arena $1" -keyout "$NEW_TLS/$1.key" -out "$CA_WORK/$1.csr" \
        2>/dev/null
    printf 'basicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth\nsubjectAltName=%s\nauthorityKeyIdentifier=keyid\n' \
        "$2" >"$CA_WORK/$1.ext"
    openssl x509 -req -in "$CA_WORK/$1.csr" -CA "$NEW_TLS/ca.crt" -CAkey "$CA_WORK/ca.key" -set_serial "0x$(random_secret | cut -c1-30)" \
        -days 397 -sha256 -extfile "$CA_WORK/$1.ext" -out "$NEW_TLS/$1.crt" 2>/dev/null
    openssl verify -CAfile "$NEW_TLS/ca.crt" -purpose sslserver "$NEW_TLS/$1.crt" >/dev/null
}

# The CA only signs names of this environment, and its key is discarded after that.
create_certificates() {
    CA_WORK="$HOME_DIR/ca-work"
    NEW_TLS="$HOME_DIR/tls.new"
    rm -rf "$CA_WORK" "$NEW_TLS"
    mkdir "$CA_WORK" "$NEW_TLS"
    trap 'rm -rf "$CA_WORK" "$NEW_TLS"' EXIT
    cat >"$CA_WORK/ca.cnf" <<CNF
[req]
distinguished_name = name
x509_extensions = ca
prompt = no
[name]
CN = Loop Arena staging local
[ca]
basicConstraints = critical, CA:TRUE, pathlen:0
keyUsage = critical, keyCertSign
subjectKeyIdentifier = hash
nameConstraints = critical, permitted;DNS:$DOMAIN, permitted;DNS:mailpit, excluded;IP:0.0.0.0/0.0.0.0, excluded;IP:0:0:0:0:0:0:0:0/0:0:0:0:0:0:0:0
CNF
    openssl req -x509 -newkey rsa:3072 -nodes -days 397 -sha256 -config "$CA_WORK/ca.cnf" -keyout "$CA_WORK/ca.key" \
        -out "$NEW_TLS/ca.crt" 2>/dev/null || fail "a CA local não foi criada."
    issue gateway "DNS:play.$DOMAIN,DNS:accounts.$DOMAIN,DNS:mail.$DOMAIN" || fail "o certificado HTTPS não foi criado."
    issue smtp DNS:mailpit || fail "o certificado do e-mail não foi criado."
    # Holds only a public certificate, so it has no password.
    openssl pkcs12 -export -nokeys -in "$NEW_TLS/ca.crt" -jdktrust anyExtendedKeyUsage -name loop-arena-staging-local \
        -certpbe NONE -nomac -passout pass: -out "$NEW_TLS/truststore.p12" || fail "a confiança do servidor não foi criada."
    rm -rf "$TLS_DIR"
    mv "$NEW_TLS" "$TLS_DIR"
}

write_settings() {
    local port="$1" oidc_secret
    oidc_secret="$(random_secret)"
    cat >"$ENV_FILE" <<SETTINGS
# Gerado por scripts/staging-local.sh. Contém senhas: não copie para o repositório.
LOCAL_HTTPS_PORT=$port
LOCAL_TLS_DIR=$TLS_DIR
APP_BASE_URL=https://play.$DOMAIN:$port
POSTGRES_VOLUME=$PROJECT-db
DB_PASSWORD=$(random_secret)
OIDC_ISSUER_URI=https://accounts.$DOMAIN:$port/realms/discstrike
OIDC_CLIENT_SECRET=$oidc_secret

IDENTITY_VOLUME=$PROJECT-identity
PREPUB_KEYCLOAK_URL=https://accounts.$DOMAIN:$port
PREPUB_APP_BASE_URL=https://play.$DOMAIN:$port
PREPUB_KEYCLOAK_DB_PASSWORD=$(random_secret)
PREPUB_KEYCLOAK_ADMIN_PASSWORD=$(random_secret)
PREPUB_OIDC_CLIENT_SECRET=$oidc_secret
PREPUB_SMTP_HOST=mailpit
PREPUB_SMTP_PORT=1025
PREPUB_SMTP_FROM=contas@$DOMAIN
PREPUB_SMTP_USER=loop-arena
PREPUB_SMTP_PASSWORD=$(random_secret)
PREPUB_LOGIN_FAILURE_LIMIT=5
PREPUB_LOGIN_LOCKOUT_SECONDS=60
PREPUB_LOGIN_LOCKOUT_MAX_SECONDS=900

LOCAL_MAILBOX_USER=loop-arena
LOCAL_MAILBOX_PASSWORD=$(random_secret)
SETTINGS
}

init() {
    local port="${LOCAL_HTTPS_PORT:-8443}" volume
    if [[ ! "$port" =~ ^[0-9]{4,5}$ ]] || ((port < 1024 || port > 65535)); then
        fail "LOCAL_HTTPS_PORT precisa ser de 1024 a 65535."
    fi
    [[ ! -e "$ENV_FILE" ]] || fail "$ENV_FILE já existe. Os segredos em uso não são substituídos."
    for volume in "$PROJECT-db" "$PROJECT-identity"; do
        ! docker volume inspect "$volume" >/dev/null 2>&1 || fail "o volume $volume já existe e usa outras senhas."
    done
    create_private_folder
    create_certificates
    mkdir -p "$HOME_DIR/backups"
    random_secret >"$HOME_DIR/backup.pass"
    for volume in "$PROJECT-db" "$PROJECT-identity"; do
        docker volume create "$volume" >/dev/null
    done
    # Last, because its presence means that everything above is ready.
    write_settings "$port"
    echo "Ambiente preparado em $HOME_DIR"
}

compose() {
    [[ -f "$ENV_FILE" ]] || fail "execute primeiro: scripts/staging-local.sh init"
    [[ -f "$RELEASE_FILE" ]] || fail "execute primeiro: scripts/staging-local.sh up"
    local file files=()
    for file in "${COMPOSE_FILES[@]}"; do files+=(--file "$HOME_DIR/deploy/$file"); done
    docker compose --project-name "$PROJECT" --env-file "$ENV_FILE" --env-file "$RELEASE_FILE" "${files[@]}" "$@"
}

deploy() {
    local file version revision
    version="$(git -C "$ROOT" rev-parse --short=12 HEAD)"
    [[ -z "$(git -C "$ROOT" status --porcelain -- backend frontend)" ]] || version="$version-modificado"
    # Each environment has its own images, so removing one never affects another.
    version="${PROJECT#discstrike-}-$version"
    docker build --quiet --tag "discstrike-server:$version" "$ROOT/backend" >/dev/null \
        || fail "a imagem do servidor não foi criada."
    docker build --quiet --tag "discstrike-web:$version" "$ROOT/frontend" >/dev/null \
        || fail "a imagem da interface não foi criada."
    for file in "${DEPLOY_FILES[@]}"; do
        mkdir -p "$HOME_DIR/deploy/$(dirname "$file")"
        cp "$ROOT/infrastructure/docker/$file" "$HOME_DIR/deploy/$file"
    done
    revision="$(cat "$HOME_DIR"/deploy/staging-gateway/* "$TLS_DIR"/*.crt | sha256sum | cut -c1-16)"
    printf 'SERVER_IMAGE=discstrike-server:%s\nWEB_IMAGE=discstrike-web:%s\nLOCAL_REVISION=%s\n' \
        "$version" "$version" "$revision" >"$RELEASE_FILE"
}

up() {
    [[ -f "$ENV_FILE" ]] || fail "execute primeiro: scripts/staging-local.sh init"
    echo "Criando as imagens..."
    deploy
    echo "Iniciando os serviços..."
    compose up --detach --no-build --wait --wait-timeout 300 || fail "algum serviço não iniciou."
    status
}

status() {
    local port
    compose ps --all --format 'table {{.Service}}\t{{.Status}}\t{{.Ports}}'
    port="$(sed -n 's/^LOCAL_HTTPS_PORT=//p' "$ENV_FILE")"
    echo
    echo "Jogo:          https://play.$DOMAIN:$port"
    echo "Identidade:    https://accounts.$DOMAIN:$port/realms/discstrike"
    echo "E-mail local:  https://mail.$DOMAIN:$port"
    echo "CA local:      $TLS_DIR/ca.crt ($(openssl x509 -in "$TLS_DIR/gateway.crt" -noout -enddate))"
    echo "Configuração:  $HOME_DIR"
}

for tool in docker openssl git; do
    command -v "$tool" >/dev/null || fail "o comando $tool não foi encontrado."
done

case "${1:-}" in
    init | up | status) "$1" ;;
    home) echo "$HOME_DIR" ;;
    compose)
        shift
        compose "$@"
        ;;
    renew-certificates)
        [[ -f "$ENV_FILE" ]] || fail "execute primeiro: scripts/staging-local.sh init"
        create_certificates
        echo "Certificados novos em $TLS_DIR. Execute up para usá-los."
        ;;
    -h | --help | help) usage ;;
    *)
        usage >&2
        exit 2
        ;;
esac
