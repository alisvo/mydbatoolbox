#!/bin/bash

umask 077
set -o pipefail

CONFIG=${CONFIG:-/etc/mongodump.yaml}
BACKUP_ROOT=${BACKUP_ROOT:-/backup/mongodump}
RETENTION_DAYS=${RETENTION_DAYS:-7}
JOBS=${JOBS:-4}
OPLOG=${OPLOG:-1}

STAMP=$(date +%Y%m%d_%H%M%S)
RUN_DIR="$BACKUP_ROOT/$STAMP"
LOG="$RUN_DIR/backup.log"
ARCHIVE="$RUN_DIR/dump.archive.gz"

[ -r "$CONFIG" ] || { echo "cannot read $CONFIG" >&2; exit 2; }
for tool in mongodump gzip flock; do
    command -v "$tool" >/dev/null || { echo "$tool not found" >&2; exit 2; }
done

mkdir -p "$BACKUP_ROOT" || { echo "cannot create $BACKUP_ROOT" >&2; exit 2; }
exec 9>"$BACKUP_ROOT/.mongodump_backup.lock" || exit 2
flock -n 9 || { echo "another backup is running" >&2; exit 2; }
mkdir "$RUN_DIR" || { echo "cannot create $RUN_DIR" >&2; exit 2; }

log() { echo "$(date '+%F %T') $*" | tee -a "$LOG"; }

args=(--config="$CONFIG" --numParallelCollections="$JOBS" --gzip --archive="$ARCHIVE")
[ "$OPLOG" = 1 ] && args+=(--oplog)

log "start epoch=$(date +%s) jobs=$JOBS oplog=$OPLOG"
start=$(date +%s)

if ! mongodump "${args[@]}" 2>>"$LOG"; then
    log "ERROR mongodump failed: $(grep -i 'fail' "$LOG" | tail -1 | cut -f2-)"
    log "end FAILED, old backups kept"
    exit 1
fi

if ! gzip -t "$ARCHIVE" 2>>"$LOG"; then
    log "ERROR the archive is damaged"
    log "end FAILED, old backups kept"
    exit 1
fi

log "OK $(du -h "$ARCHIVE" | cut -f1) $(( $(date +%s) - start ))s"
touch "$RUN_DIR/BACKUP_OK"

find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d -mtime +"$RETENTION_DAYS" ! -path "$RUN_DIR" -print0 |
while IFS= read -r -d '' old; do
    [[ "${old##*/}" =~ ^[0-9]{8}_[0-9]{6}$ && -f "$old/backup.log" ]] || continue
    rm -rf -- "$old" && log "removed $old"
done

log "end OK"
