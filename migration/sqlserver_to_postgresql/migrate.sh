#!/bin/bash
set -euo pipefail

: "${PG_SUPER_PWD:?set PG_SUPER_PWD}"
: "${OWNER_PWD:?set OWNER_PWD}"
: "${MSSQL_PWD:?set MSSQL_PWD}"

DIR=$(cd "$(dirname "$0")" && pwd)
WORK=${WORK_DIR:-/tmp/excoshop_migration}
PGHOST=${PGHOST:-localhost}
PGPORT=${PGPORT:-5432}
MSSQL_HOST=${MSSQL_HOST:-mssrc}
MSSQL_USER=${MSSQL_USER:-sa}
PARALLEL_TABLES=${PARALLEL_TABLES:-4}
FIRST_TABLES=${FIRST_TABLES:-"sales.orderline sales.order sales.payment sales.invoice sales.address sales.customer dbo.document"}
export PGHOST PGPORT

mkdir -p "$WORK"
LOG="$WORK/timings.log"

step() {
    local name=$1
    shift
    local start
    start=$(date +%s)
    "$@"
    echo "$(date '+%F %T') $name $(( $(date +%s) - start ))s" | tee -a "$LOG"
}

su_psql()    { PGPASSWORD="$PG_SUPER_PWD" psql -X -q -v ON_ERROR_STOP=1 -U postgres "$@"; }
owner_psql() { PGPASSWORD="$OWNER_PWD" psql -X -q -v ON_ERROR_STOP=1 -U shop_owner -d excoshop "$@"; }
export -f owner_psql
export OWNER_PWD WORK

drop_target() {
    su_psql -d postgres -c "DROP DATABASE IF EXISTS excoshop WITH (FORCE)"
}

load_table() {
    local start
    start=$(date +%s)
    if ! owner_psql -f "$1" > "$WORK/$(basename "$1" .sql).log" 2>&1; then
        echo "  $(basename "$1" .sql) FAILED, see $WORK/$(basename "$1" .sql).log"
        return 1
    fi
    echo "  $(basename "$1" .sql) $(( $(date +%s) - start ))s"
}
export -f load_table

load_data() {
    local files=() t f
    for t in $FIRST_TABLES; do
        files+=("$DIR/data/tables/$t.sql")
    done
    for f in "$DIR"/data/tables/*.sql; do
        [[ " ${files[*]} " == *" $f "* ]] || files+=("$f")
    done
    printf '%s\n' "${files[@]}" | xargs -P "$PARALLEL_TABLES" -I{} bash -c 'load_table "$1"' _ {} | tee -a "$LOG"
}

if [ "${DROP_TARGET:-no}" = "yes" ]; then
    step drop_target drop_target
fi

step environment  su_psql -d postgres -v owner_password="$OWNER_PWD" -v mssql_host="$MSSQL_HOST" \
                          -v mssql_user="$MSSQL_USER" -v mssql_password="$MSSQL_PWD" -f "$DIR/target/00_environment.sql"
step schema       owner_psql -f "$DIR/target/01_schema.sql"
step data         load_data
step constraints  owner_psql -f "$DIR/target/03_constraints_indexes.sql"
step foreign_keys owner_psql -f "$DIR/target/04_foreign_keys.sql"
step code         owner_psql -f "$DIR/target/05_code.sql"
step views        owner_psql -f "$DIR/target/06_views.sql"
step security     owner_psql -f "$DIR/target/07_security.sql"
step post_load    owner_psql -f "$DIR/target/08_post_load.sql"
step jobs         su_psql -d "${CRON_DB:-exco}" -f "$DIR/target/09_jobs.sql"

echo "done, timings in $LOG"
