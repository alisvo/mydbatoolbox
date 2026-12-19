#!/bin/bash
set -euo pipefail

: "${ORACLE_PWD:?set ORACLE_PWD}"
: "${EXCO_PWD:?set EXCO_PWD}"
: "${PG_SUPER_PWD:?set PG_SUPER_PWD}"

DIR=$(cd "$(dirname "$0")" && pwd)
CONF=${ORA2PG_CONF:-$DIR/ora2pg/ora2pg.conf}
WORK=${WORK_DIR:-/tmp/exco_migration}
PGHOST=${PGHOST:-pgtarget}
PGPORT=${PGPORT:-5432}
ORACLE_USER=${ORACLE_USER:-system}
ORACLE_CONNECT=${ORACLE_CONNECT:-//192.168.177.101:1521/pdb1}
PARALLEL_TABLES=${PARALLEL_TABLES:-4}
JOBS=${JOBS:-2}
export NLS_LANG=${NLS_LANG:-AMERICAN_AMERICA.AL32UTF8}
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

su_psql()  { PGPASSWORD="$PG_SUPER_PWD" psql -X -q -v ON_ERROR_STOP=1 -U postgres "$@"; }
app_psql() { PGPASSWORD="$EXCO_PWD" psql -X -q -v ON_ERROR_STOP=1 -U exco -d exco "$@"; }

drop_target() {
    su_psql -d postgres -c "DROP DATABASE IF EXISTS exco WITH (FORCE)"
}

load_data() {
    ora2pg -c "$CONF" -w "$ORACLE_PWD" --pg_pwd "$EXCO_PWD" -t COPY \
           -P "$PARALLEL_TABLES" -j "$JOBS" -e "CONTACTS,WAREHOUSES" > "$WORK/ora2pg_copy.log" 2>&1
}

load_object_tables() {
    sqlplus -s "$ORACLE_USER/$ORACLE_PWD@$ORACLE_CONNECT" @"$DIR/data/export_object_tables.sql" "$WORK" > /dev/null
    app_psql -c "\copy exco.contacts (contact_id, customer_id, full_name, address, phones, tags) from '$WORK/contacts.csv' with (format csv, header true)"
    app_psql -c "\copy exco.warehouses (warehouse_id, code, city, address) from '$WORK/warehouses.csv' with (format csv, header true)"
}

if [ "${DROP_TARGET:-no}" = "yes" ]; then
    step drop_target drop_target
fi

step environment     su_psql -d postgres -v exco_password="$EXCO_PWD" -f "$DIR/target/00_environment.sql"
step schema          app_psql -f "$DIR/target/01_schema.sql"
step data_ora2pg     load_data
step data_objects    load_object_tables
step constraints     app_psql -f "$DIR/target/03_constraints_indexes.sql"
step foreign_keys    app_psql -f "$DIR/target/04_foreign_keys.sql"
step code            app_psql -f "$DIR/target/05_code.sql"
step views           app_psql -f "$DIR/target/06_views.sql"
step security        app_psql -f "$DIR/target/07_security_jobs.sql"
step post_load       app_psql -f "$DIR/target/08_post_load.sql"
step jobs            su_psql -d exco -f "$DIR/target/09_jobs.sql"

echo "done, timings in $LOG"
