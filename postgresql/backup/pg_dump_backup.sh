#!/bin/bash

umask 077

BACKUP_ROOT=${BACKUP_ROOT:-/backup/pg_dump}
RETENTION_DAYS=${RETENTION_DAYS:-7}
JOBS=${JOBS:-4}
COMPRESS=${COMPRESS:-zstd}
export PGHOST=${PGHOST:-/var/run/postgresql}
export PGPORT=${PGPORT:-5432}
export PGUSER=${PGUSER:-postgres}
export PGDATABASE=${PGDATABASE:-postgres}

STAMP=$(date +%Y%m%d_%H%M%S)
RUN_DIR="$BACKUP_ROOT/$STAMP"
LOG="$RUN_DIR/backup.log"

PG_DUMP_MAJOR=$(pg_dump --version | awk '{print $3}' | cut -d. -f1)
if [ "${PG_DUMP_MAJOR:-0}" -lt 16 ] && ! [[ "$COMPRESS" =~ ^[0-9]$ ]]; then
    echo "pg_dump $PG_DUMP_MAJOR accepts only COMPRESS=0..9" >&2
    exit 2
fi

mkdir -p "$BACKUP_ROOT" && mkdir "$RUN_DIR" || { echo "cannot create $RUN_DIR" >&2; exit 2; }

log() { echo "$(date '+%F %T') $*" | tee -a "$LOG"; }

log "start host=$PGHOST port=$PGPORT user=$PGUSER jobs=$JOBS compress=$COMPRESS"

DBS=$(psql -X -At -c "SELECT datname FROM pg_database WHERE datallowconn AND NOT datistemplate ORDER BY 1" 2>>"$LOG") \
    || { log "ERROR cannot connect or list databases"; exit 2; }

failed=0

if pg_dumpall --globals-only -f "$RUN_DIR/globals.sql" 2>>"$LOG"; then
    log "OK globals"
elif pg_dumpall --globals-only --no-role-passwords -f "$RUN_DIR/globals.sql" 2>>"$LOG"; then
    log "WARN globals saved without role passwords"
else
    log "ERROR globals"
    failed=1
fi

while IFS= read -r db; do
    [ -z "$db" ] && continue
    start=$(date +%s)
    out="$RUN_DIR/$db"
    if pg_dump --dbname="$db" --format=directory --jobs="$JOBS" --compress="$COMPRESS" --file="$out" 2>>"$LOG" \
       && pg_restore --list "$out" >/dev/null 2>>"$LOG"; then
        log "OK $db $(du -sh "$out" | cut -f1) $(( $(date +%s) - start ))s"
    else
        log "ERROR $db"
        failed=1
    fi
done <<< "$DBS"

if [ "$failed" -eq 0 ]; then
    touch "$RUN_DIR/BACKUP_OK"
    find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d -mtime +"$RETENTION_DAYS" ! -path "$RUN_DIR" -print0 |
    while IFS= read -r -d '' old; do
        [[ "${old##*/}" =~ ^[0-9]{8}_[0-9]{6}$ && -f "$old/backup.log" ]] || continue
        rm -rf -- "$old" && log "removed $old"
    done
    log "end OK"
else
    log "end FAILED, old backups kept"
fi

exit "$failed"
