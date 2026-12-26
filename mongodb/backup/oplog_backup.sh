#!/bin/bash

umask 077
set -o pipefail

CONFIG=${CONFIG:-/etc/mongodump.yaml}
OPLOG_ROOT=${OPLOG_ROOT:-/backup/oplog}
RETENTION_DAYS=${RETENTION_DAYS:-8}

STATE="$OPLOG_ROOT/last_timestamp"
LOG="$OPLOG_ROOT/oplog_backup.log"
WORK="$OPLOG_ROOT/.work"

[ -r "$CONFIG" ] || { echo "cannot read $CONFIG" >&2; exit 2; }
for tool in mongodump bsondump gzip flock; do
    command -v "$tool" >/dev/null || { echo "$tool not found" >&2; exit 2; }
done

mkdir -p "$OPLOG_ROOT" || { echo "cannot create $OPLOG_ROOT" >&2; exit 2; }
exec 9>"$OPLOG_ROOT/.oplog_backup.lock" || exit 2
flock -n 9 || { echo "another oplog backup is running" >&2; exit 2; }

log() { echo "$(date '+%F %T') $*" | tee -a "$LOG"; }

summary() {
    grep -oE '"ts":\{"\$timestamp":\{"t":[0-9]+,"i":[0-9]+\}\},"t":\{"\$number(Long|Int)":"[0-9]+"\},"v":' |
        sed -E 's/^"ts":\{"\$timestamp":\{"t":([0-9]+),"i":([0-9]+).*/\1 \2/' |
        awk 'NR == 1 { first = $0 } { last = $0 } END { if (NR) print first, last, NR }'
}

if [ -s "$STATE" ]; then
    read -r t i < "$STATE"
else
    t=$(( $(date +%s) - 60 ))
    i=0
    first_run=1
fi

rm -rf -- "$WORK"
if ! mongodump --config="$CONFIG" --db=local --collection=oplog.rs --out="$WORK" \
    --query="{\"ts\":{\"\$gte\":{\"\$timestamp\":{\"t\":$t,\"i\":$i}}}}" 2>"$OPLOG_ROOT/.mongodump.err"; then
    log "ERROR mongodump failed: $(grep -i 'fail' "$OPLOG_ROOT/.mongodump.err" | tail -1 | cut -f2-)"
    exit 1
fi

SLICE="$WORK/local/oplog.rs.bson"
read -r t1 i1 t2 i2 entries < <(bsondump --quiet "$SLICE" | summary)

if [ -z "$entries" ]; then
    log "ERROR no oplog entries from $t:$i on; the member that was read is behind"
    exit 1
fi

if [ -z "$first_run" ] && [ "$t1 $i1" != "$t $i" ]; then
    log "ERROR gap: the oplog no longer contains $t:$i, it starts at $t1:$i1. Take a full backup now"
    gap=1
fi

if [ "$entries" = 1 ] && [ -z "$first_run" ]; then
    log "OK nothing new"
    rm -rf -- "$WORK"
    exit 0
fi

NAME=$(printf '%010d_%010d__%010d_%010d.bson.gz' "$t1" "$i1" "$t2" "$i2")
gzip -c "$SLICE" > "$WORK/$NAME" && mv "$WORK/$NAME" "$OPLOG_ROOT/$NAME" && echo "$t2 $i2" > "$STATE.new" && mv "$STATE.new" "$STATE" \
    || { log "ERROR cannot write $NAME"; exit 1; }
rm -rf -- "$WORK"
log "OK $NAME $entries entries $(du -h "$OPLOG_ROOT/$NAME" | cut -f1)"

[ -n "$gap" ] && exit 1

find "$OPLOG_ROOT" -maxdepth 1 -type f -name '??????????_??????????__??????????_??????????.bson.gz' -mtime +"$RETENTION_DAYS" -print -delete |
while IFS= read -r old; do log "removed $old"; done
exit 0
