#!/bin/bash
set -u

SID=${1:-}
OUT_DIR=${2:-.}
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)

if [[ -z "$SID" ]]; then
    echo "Usage: $0 <ORACLE_SID> [output_dir]" >&2
    exit 2
fi

find_home() {
    local sid=$1 home="" pid
    if [[ -r /etc/oratab ]]; then
        home=$(awk -F: -v s="$sid" '$1 == s { print $2; exit }' /etc/oratab)
        [[ -z "$home" ]] && home=$(awk -F: -v s="$(sed -E 's/(_[0-9]+|[0-9]+)$//' <<< "$sid")" '$1 == s { print $2; exit }' /etc/oratab)
    fi
    if [[ -z "$home" ]]; then
        pid=$(pgrep -f "^ora_pmon_${sid}$" | head -1)
        [[ -n "$pid" ]] && home=$(dirname "$(dirname "$(readlink "/proc/$pid/exe" 2>/dev/null)")")
    fi
    [[ -n "$home" && -x "$home/bin/sqlplus" ]] && echo "$home"
}

ORACLE_HOME=$(find_home "$SID")
if [[ -z "$ORACLE_HOME" ]]; then
    echo "ORACLE_HOME for $SID not found in /etc/oratab or from a running pmon." >&2
    exit 1
fi
export ORACLE_SID=$SID ORACLE_HOME PATH="$ORACLE_HOME/bin:$PATH" NLS_LANG=AMERICAN_AMERICA.AL32UTF8
unset TWO_TASK

if ! pgrep -f "^ora_pmon_${SID}$" >/dev/null; then
    echo "Instance $SID is not running." >&2
    exit 1
fi

sql_value() {
    sqlplus -s -L / as sysdba <<EOF | sed '/^$/d' | head -1
set heading off feedback off pagesize 0 verify off
$1
EOF
}

OPEN_MODE=$(sql_value "select open_mode from v\$database;")
if [[ "$OPEN_MODE" != READ* ]]; then
    echo "Database is '$OPEN_MODE'. It must be open (READ WRITE or READ ONLY); for a mounted standby run this on the primary." >&2
    exit 1
fi

DBUN=$(sql_value "select db_unique_name from v\$database;")
HOST_S=$(hostname -s)
mkdir -p "$OUT_DIR"
OUT="$OUT_DIR/${HOST_S}_${DBUN}_$(date +%Y%m%d).md"

row() { printf '| %s | %s |\n' "$1" "${2//|/\\|}"; }

ORACLE_BASE_VAL=$("$ORACLE_HOME/bin/orabase" 2>/dev/null)
OS_NAME=$(. /etc/os-release 2>/dev/null && echo "$PRETTY_NAME")
MEM_GB=$(awk '/MemTotal/ { printf "%.1f", $2 / 1024 / 1024 }' /proc/meminfo)
OPATCH_VER=$("$ORACLE_HOME/OPatch/opatch" version 2>/dev/null | awk '/OPatch Version/ { print $3 }')

{
    echo "# $DBUN — veritabanı kimlik kartı"
    echo
    echo "$(date '+%Y-%m-%d %H:%M') tarihinde \`$(basename "$0")\` ile \`$HOST_S\` üzerinde üretildi. Elle doldurulacak alanlar en sonda."
    echo
    echo "## Sunucu"
    echo
    echo "| Alan | Değer |"
    echo "|---|---|"
    row "Host" "$(hostname -f 2>/dev/null || hostname)"
    row "IP" "$(hostname -I 2>/dev/null | xargs)"
    row "İşletim sistemi" "${OS_NAME:-$(uname -s)}"
    row "Kernel" "$(uname -r)"
    row "CPU" "$(nproc) çekirdek"
    row "RAM" "${MEM_GB} GB"
    row "ORACLE_SID" "$ORACLE_SID"
    row "ORACLE_HOME" "$ORACLE_HOME"
    row "ORACLE_BASE" "${ORACLE_BASE_VAL:--}"
    row "oratab" "$(grep -E "^${SID}:" /etc/oratab 2>/dev/null | head -1)"
    row "OPatch" "${OPATCH_VER:--}"
    echo
    echo "Kurulu patch'ler (\`opatch lspatches\`):"
    echo
    "$ORACLE_HOME/OPatch/opatch" lspatches 2>/dev/null | grep -E '^[0-9]+;' | sed 's/^/- /'
    echo
    echo "Listener'lar:"
    echo
    ps -eo args | awk '/[t]nslsnr/ { print $1, $2 }' | sort -u | while read -r bin name; do
        ports=$(LD_LIBRARY_PATH="$(dirname "$(dirname "$bin")")/lib" "$(dirname "$bin")/lsnrctl" status "$name" 2>/dev/null \
                | grep -o 'PORT=[0-9]*' | cut -d= -f2 | sort -un | paste -sd, -)
        echo "- \`$name\` ($(dirname "$(dirname "$bin")")), port: ${ports:--}"
    done
    echo
    echo "Dosya sistemleri:"
    echo
    echo '```'
    df -hP -x tmpfs -x devtmpfs 2>/dev/null
    echo '```'
    echo
    echo "Oracle kullanıcısının cron'undaki backup, export ve izleme işleri:"
    echo
    cron=$(crontab -l 2>/dev/null | grep -v '^\s*#' | grep -i -E 'rman|backup|expdp|monitor')
    if [[ -n "$cron" ]]; then
        echo '```'
        echo "$cron"
        echo '```'
    else
        echo "- Yok"
    fi

    sqlplus -s -L / as sysdba @"$SCRIPT_DIR/db_inventory.sql"

    cat <<'EOF'

## Elle doldurulacak

| Alan | Değer |
|---|---|
| Uygulama(lar) ve ne işe yaradığı | |
| İş sahibi / uygulama ekibi | |
| İletişim (ekip kanalı, nöbet) | |
| Kritiklik | |
| RPO / RTO hedefi | |
| Bakım penceresi | |
| Backup'ın ikinci kopyası (offsite, teyp, bulut) | |
| Son başarılı restore testi (tarih, nerede, süre) | |
| Bağımlılıklar (ETL, entegrasyonlar, bu DB'ye bağlanan sistemler) | |
| Bilinen sorunlar, özel durumlar | |

### Değişiklik geçmişi

| Tarih | Değişiklik | Yapan |
|---|---|---|
| | | |
EOF
} > "$OUT"

echo "$OUT"
