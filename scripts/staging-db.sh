#!/usr/bin/env bash
# Backup cifrado do banco de homologação e restauração em um volume novo. Guia: docs/DEVOPS.md, "Backup e restauração"
set -euo pipefail
umask 077

POSTGRES_IMAGE="${POSTGRES_IMAGE:-postgres:18.7-trixie}"
DATABASE="${DATABASE:-discstrike}"
DATABASE_SERVICE="${DATABASE_SERVICE:-postgres}"
RUN_LABEL=discstrike.restore.run
# Identifies what this run creates. Names are not enough: another run may take the same one at any moment.
RUN_ID="$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"
# Git Bash would rewrite the paths meant for the containers.
export MSYS_NO_PATHCONV=1

usage() {
    cat <<'HELP'
Uso: scripts/staging-db.sh <comando>

  backup <projeto compose> <pasta>   copia o banco em execução para uma pasta nova dentro de <pasta>
  verify <backup>                    confere os arquivos e lê a cópia inteira, sem restaurar
  restore <backup> <volume novo>     restaura em um volume que ainda não existe e compara com a origem

Variáveis:
  BACKUP_PASSPHRASE_FILE   arquivo com a senha que cifra os backups (todos os comandos)
  DB_PASSWORD              senha do banco no volume novo (restore)
  DATABASE                 banco e usuário dono dele (padrão: discstrike; no provedor de identidade: keycloak)
  DATABASE_SERVICE         serviço do PostgreSQL no Compose (padrão: postgres; só no backup)
HELP
}

fail() {
    echo "FALHA: $*" >&2
    exit 1
}

run_gpg() {
    gpg --homedir "$WORK/gnupg" --batch --quiet --no-options --pinentry-mode loopback \
        --passphrase-file "$BACKUP_PASSPHRASE_FILE" "$@"
}

prepare() {
    local tool
    for tool in docker gpg sha256sum; do
        command -v "$tool" >/dev/null || fail "o comando $tool não foi encontrado."
    done
    [[ -r "${BACKUP_PASSPHRASE_FILE:-}" ]] || fail "defina BACKUP_PASSPHRASE_FILE com um arquivo legível."
    # gpg uses only the first line.
    (($(head -n 1 "$BACKUP_PASSPHRASE_FILE" | tr -d '\r\n' | wc -c) >= 20)) \
        || fail "a senha dos backups precisa ter pelo menos 20 caracteres."
    WORK="$(mktemp -d)"
    mkdir "$WORK/gnupg"
    trap finish EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
}

# "docker volume create" succeeds for a name that already exists and keeps the labels of whoever created it first.
owns_volume() {
    [[ "$(docker volume inspect --format "{{index .Labels \"$RUN_LABEL\"}}" "$1" 2>/dev/null)" == "$RUN_ID" ]]
}

# Removes only what this run created and did not finish.
finish() {
    local status=$?
    trap - EXIT
    gpgconf --homedir "$WORK/gnupg" --kill all >/dev/null 2>&1 || true
    [[ -z "${CONTAINER:-}" ]] || docker rm --force "$CONTAINER" >/dev/null 2>&1 || true
    if [[ -n "${UNFINISHED_VOLUME:-}" ]] && owns_volume "$UNFINISHED_VOLUME"; then
        docker volume rm "$UNFINISHED_VOLUME" >/dev/null 2>&1 || true
    fi
    [[ -z "${UNFINISHED_BACKUP:-}" ]] || rm -rf "$UNFINISHED_BACKUP"
    rm -rf "$WORK"
    exit "$status"
}

# One line per table: name, number of rows and a hash of all of them, in any order.
table_summary_sql() {
    cat <<'SQL'
set timezone = 'UTC';
select format(
    $query$select %L, count(*), md5(coalesce(string_agg(h, '' order by h collate "C"), ''))
           from (select md5(t::text) as h from %I.%I t) hashes$query$,
    tablename, schemaname, tablename)
from pg_tables where schemaname = 'public' order by tablename collate "C" \gexec
SQL
}

# The copy goes to the standard output and the table summary to the error output. Both read the same snapshot, so the
# summary describes exactly what was copied even while matches are being played.
backup_sql() {
    cat <<SQL
\\set ON_ERROR_STOP on
begin isolation level repeatable read read only;
select pg_export_snapshot() as snapshot \\gset
\\setenv SNAPSHOT :snapshot
\\! pg_dump --username=$DATABASE --dbname=$DATABASE --snapshot="\$SNAPSHOT" --format=custom --no-owner --no-privileges --lock-wait-timeout=30s
\\if :SHELL_ERROR
do \$\$ begin raise exception 'pg_dump failed'; end \$\$;
\\endif
\\o |cat >&2
SQL
    table_summary_sql
}

run_psql() {
    docker exec --interactive "$1" psql --no-psqlrc --quiet --no-align --tuples-only \
        --set ON_ERROR_STOP=on --username "$DATABASE" --dbname "$DATABASE"
}

check_summary() {
    [[ -s "$1" ]] && ! grep -qvE '^[a-z0-9_]+\|[0-9]+\|[0-9a-f]{32}$' "$1"
}

backup() {
    local project="$1" parent="$2" source target
    [[ -d "$parent" ]] || fail "a pasta $parent não existe."
    # From inside the folder: the git of Windows does not understand the paths of Git Bash.
    if (cd "$parent" && git rev-parse --is-inside-work-tree) >/dev/null 2>&1; then
        fail "a pasta $parent fica em um repositório Git. Guarde os backups fora dele."
    fi
    source="$(docker ps --quiet --filter "label=com.docker.compose.project=$project" \
        --filter "label=com.docker.compose.service=$DATABASE_SERVICE")"
    [[ -n "$source" ]] || fail "o projeto $project não tem um PostgreSQL em execução."
    target="$parent/$DATABASE-$(date -u +%Y%m%dT%H%M%SZ)"
    [[ ! -e "$target" ]] || fail "$target já existe."
    mkdir "$target.partial" || fail "não foi possível criar $target.partial."
    UNFINISHED_BACKUP="$target.partial"
    if ! backup_sql | run_psql "$source" 2>"$UNFINISHED_BACKUP/tables.txt" \
        | run_gpg --symmetric --cipher-algo AES256 --output "$UNFINISHED_BACKUP/database.dump.gpg"; then
        cat "$UNFINISHED_BACKUP/tables.txt" >&2
        fail "a cópia não foi concluída."
    fi
    if ! check_summary "$UNFINISHED_BACKUP/tables.txt"; then
        cat "$UNFINISHED_BACKUP/tables.txt" >&2
        fail "o resumo das tabelas não foi gerado."
    fi
    (cd "$UNFINISHED_BACKUP" && sha256sum database.dump.gpg tables.txt >SHA256SUMS)
    verify "$UNFINISHED_BACKUP"
    mv "$UNFINISHED_BACKUP" "$target"
    UNFINISHED_BACKUP=""
    echo "Backup concluído: $target"
}

verify() {
    [[ -f "$1/database.dump.gpg" && -f "$1/tables.txt" && -f "$1/SHA256SUMS" ]] || fail "$1 não é um backup completo."
    (cd "$1" && sha256sum --check --strict --quiet SHA256SUMS) || fail "os arquivos de $1 foram alterados."
    check_summary "$1/tables.txt" || fail "o resumo das tabelas de $1 é inválido."
    # Converting to SQL reads every row of the copy, and not only its index.
    run_gpg --decrypt "$1/database.dump.gpg" \
        | docker run --rm --interactive --network none --entrypoint pg_restore "$POSTGRES_IMAGE" --file=/dev/null \
        || fail "a cópia de $1 não pôde ser lida."
    echo "ok  cópia íntegra e legível"
}

wait_for_database() {
    local _
    for _ in $(seq 60); do
        # TCP on purpose: the temporary server used during initialization only listens on the socket.
        if docker exec "$CONTAINER" pg_isready --quiet --host 127.0.0.1 --username "$DATABASE"; then
            return
        fi
        sleep 1
    done
    docker logs --tail 30 "$CONTAINER" >&2
    fail "o banco novo não ficou pronto."
}

restore() {
    local source="$1" volume="$2"
    [[ -n "${DB_PASSWORD:-}" ]] || fail "defina DB_PASSWORD com a senha do banco restaurado."
    if docker volume inspect "$volume" >/dev/null 2>&1; then
        fail "o volume $volume já existe. A restauração só grava em um volume novo."
    fi
    verify "$source"
    # Set before the creation, so an interruption also cleans up; the label protects the volumes of other runs.
    UNFINISHED_VOLUME="$volume"
    docker volume create --label "$RUN_LABEL=$RUN_ID" "$volume" >/dev/null || fail "o volume $volume não foi criado."
    owns_volume "$volume" || fail "outra execução criou o volume $volume. Ele não foi alterado; escolha outro nome."
    # Without a network, nothing connects to the database before it is checked. Without a name, there is no conflict:
    # from here on the container is only known by its ID.
    CONTAINER="$(POSTGRES_PASSWORD="$DB_PASSWORD" docker create --label "$RUN_LABEL=$RUN_ID" --network none \
        --env POSTGRES_PASSWORD --env POSTGRES_USER="$DATABASE" --env POSTGRES_DB="$DATABASE" \
        --mount "type=volume,source=$volume,target=/var/lib/postgresql" "$POSTGRES_IMAGE")" \
        || fail "o contêiner do banco novo não foi criado."
    # Docker does not remove a volume used by a container, so after this check it cannot be replaced.
    owns_volume "$volume" || fail "o volume $volume foi trocado por outra execução. Ele não foi alterado."
    docker start "$CONTAINER" >/dev/null || fail "o banco novo não iniciou."
    wait_for_database
    run_gpg --decrypt "$source/database.dump.gpg" \
        | docker exec --interactive "$CONTAINER" pg_restore --username "$DATABASE" --dbname "$DATABASE" \
            --exit-on-error --single-transaction --no-owner --no-privileges \
        || fail "a cópia não foi restaurada."
    # The copy carries no planner statistics.
    docker exec "$CONTAINER" vacuumdb --quiet --analyze-only --username "$DATABASE" --dbname "$DATABASE"
    table_summary_sql | run_psql "$CONTAINER" >"$WORK/restored.txt" || fail "o banco restaurado não pôde ser lido."
    diff "$source/tables.txt" "$WORK/restored.txt" >&2 || fail "o banco restaurado é diferente da origem."
    docker stop --time 60 "$CONTAINER" >/dev/null || fail "o banco novo não encerrou."
    docker rm "$CONTAINER" >/dev/null
    CONTAINER=""
    UNFINISHED_VOLUME=""
    echo "ok  todas as tabelas iguais às da origem (tabela|linhas|hash):"
    cat "$source/tables.txt"
    echo "Banco restaurado no volume $volume"
}

case "${1:-}/$#" in
    backup/3 | restore/3) prepare && "$1" "$2" "$3" ;;
    verify/2) prepare && verify "$2" ;;
    help/1 | --help/1 | -h/1) usage ;;
    *)
        usage >&2
        exit 2
        ;;
esac
