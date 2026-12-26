#!/bin/bash

umask 077
set -o pipefail

FULL_DIR=${1%/}
OUT_DIR=${2%/}
OPLOG_ROOT=${OPLOG_ROOT:-/backup/oplog}
MARGIN_SECONDS=${MARGIN_SECONDS:-600}

[ -n "$FULL_DIR" ] && [ -n "$OUT_DIR" ] || { echo "usage: $0 <full backup directory> <output directory>" >&2; exit 2; }
[ -f "$FULL_DIR/BACKUP_OK" ] || { echo "$FULL_DIR is not a successful backup" >&2; exit 2; }
epoch=$(sed -nE 's/.* start epoch=([0-9]+) .*/\1/p' "$FULL_DIR/backup.log" | head -1)
[ -n "$epoch" ] || { echo "no start time in $FULL_DIR/backup.log" >&2; exit 2; }

mkdir -p "$OUT_DIR/empty" || exit 2
OUT="$OUT_DIR/oplog.bson"
[ -e "$OUT" ] && { echo "$OUT already exists" >&2; exit 2; }

from=$(( epoch - MARGIN_SECONDS ))
previous=
used=0

for slice in "$OPLOG_ROOT"/??????????_??????????__??????????_??????????.bson.gz; do
    [ -e "$slice" ] || break
    name=${slice##*/}
    name=${name%.bson.gz}
    first=${name%__*}
    last=${name#*__}
    [ "$(( 10#${last%_*} ))" -ge "$from" ] || continue

    if [ -z "$previous" ]; then
        if [ "$(( 10#${first%_*} ))" -gt "$epoch" ]; then
            echo "ERROR the first oplog file starts after the full backup: $name" >&2
            exit 1
        fi
        skip=0
    elif [ "$first" = "$previous" ]; then
        skip=$(gzip -dc "$slice" 2>/dev/null | head -c 4 | od -An -tu4 | tr -d ' ')
    else
        echo "ERROR gap between $previous and $first; the output ends at the gap" >&2
        exit 1
    fi

    gzip -dc "$slice" | tail -c +"$(( skip + 1 ))" >> "$OUT" || { echo "ERROR cannot read $slice" >&2; exit 1; }
    previous=$last
    used=$(( used + 1 ))
    echo "added $name"
done

[ "$used" -gt 0 ] || { echo "ERROR no oplog file reaches the time of the full backup" >&2; exit 1; }
last_epoch=$(( 10#${previous%_*} ))
echo "OK $used file(s) in $OUT, usable up to $(date -d "@$last_epoch" '+%F %T %Z')"
