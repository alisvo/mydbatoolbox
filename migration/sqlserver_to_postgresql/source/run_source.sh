#!/bin/bash
set -euo pipefail
: "${SA_PWD:?set SA_PWD}"
: "${APP_PWD:?set APP_PWD}"
DIR=$(cd "$(dirname "$0")" && pwd)
HOST=${MSSQL_HOST:-localhost}
run() {
    local f=$1
    shift
    local s
    s=$(date +%s)
    sqlcmd -C -S "$HOST" -U sa -P "$SA_PWD" -b -I "$@" -i "$DIR/$f"
    echo "$f $(( $(date +%s) - s ))s"
}
run 00_drop.sql
run 01_databases.sql -v AppPassword="$APP_PWD"
for f in 02_tables.sql 03_data.sql 04_code.sql 05_views_jobs.sql 06_collation.sql 07_workload.sql; do
    [ -f "$DIR/$f" ] && run "$f"
done
