#!/usr/bin/env bash
set -uo pipefail

ORACLE_BASE="/u01/app/oracle"
ORACLE_HOME="/u01/app/oracle/product/19.0.0/dbhome_1"
INVENTORY_DIR=""
SETUP_DIR="/u01/setup"
TMP_DIR="/tmp"
EDITION="EE"

DB_NAME=""
DB_DOMAIN=""
DB_UNIQUE_NAME=""
DB_SID=""
CDB="yes"
PDB_NAMES="PDB1"
DB_TEMPLATE="general"
CHARACTERSET="AL32UTF8"
NCHARACTERSET="AL16UTF16"

DATA_DIR=""
OMF="yes"
ARCHIVELOG="yes"
FRA_DIR=""
FRA_SIZE_GB=""
FORCE_LOGGING="yes"
REDO_SIZE_MB="1024"
REDO_GROUPS="4"
REDO_DIR_2="auto"

MEMORY_PERCENT="60"
SGA_MB=""
PGA_MB=""
HUGEPAGES="auto"
PROCESSES="500"
INIT_PARAMS=""

LISTENER_PORT="1521"
AUTOSTART="yes"

BACKUP="no"
BACKUP_DIR=""
BACKUP_KEEP_DAYS="14"
BACKUP_KEEP_WEEKLY_DAYS="91"
BACKUP_DAILY_TIME="19:30"
BACKUP_WEEKLY_TIME="23:00"

PASSWORD_LIFE_DAYS=""
AWR_KEEP_DAYS=""
CONTROL_FILE_KEEP_DAYS=""

SCRIPT_VERSION="1.2.0"
CONFIG_KEYS="ORACLE_BASE ORACLE_HOME INVENTORY_DIR SETUP_DIR TMP_DIR EDITION
DB_NAME DB_DOMAIN DB_UNIQUE_NAME DB_SID CDB PDB_NAMES DB_TEMPLATE CHARACTERSET NCHARACTERSET
DATA_DIR OMF ARCHIVELOG FRA_DIR FRA_SIZE_GB FORCE_LOGGING REDO_SIZE_MB REDO_GROUPS REDO_DIR_2
MEMORY_PERCENT SGA_MB PGA_MB HUGEPAGES PROCESSES INIT_PARAMS LISTENER_PORT AUTOSTART
BACKUP BACKUP_DIR BACKUP_KEEP_DAYS BACKUP_KEEP_WEEKLY_DAYS BACKUP_DAILY_TIME BACKUP_WEEKLY_TIME
PASSWORD_LIFE_DAYS AWR_KEEP_DAYS CONTROL_FILE_KEEP_DAYS"
ORACLE_USER="oracle"
INSTALL_GROUP="oinstall"
ORATAB="/etc/oratab"
ORAINST_LOC="/etc/oraInst.loc"
LOG_DIR="/var/log/oracle_install"
STATE_DIR="/var/lib/oracle_install"
LOCK_FILE="/run/oracle_install.lock"
HUGEPAGES_FILE="/etc/sysctl.d/98-oracle-hugepages.conf"
SERVICE_NAME="oracle-db.service"
STAGE_NAME=".oracle_install_stage"
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
HOME_NEEDED_MB=16000
DATABASE_NEEDED_MB=6000

ANALYZE_ONLY="no"
ONLY="all"
CONFIG_FILE=""
PASSWORD_FILE=""
LOG_FILE=""
TEE_PID=""
SUMMARY_DONE="no"
STEP=""
OS_ID=""
OS_NAME=""
OS_MAJOR=""
HOME_STATE=""
HOME_VERSION=""
DB_STATE=""
DB_FILES_NAME=""
HOME_ZIP=""
OPATCH_ZIP=""
OPATCH_ZIP_VERSION=""
RU_LINE=""
OJVM_LINE=""
REDO_COPY_DIR=""
SERVICE_SOURCE=""
BACKUP_SOURCE=""
BACKUP_TARGET=""
HOST_FQDN=""
OSDBA="dba"
OSOPER=""
OSBACKUPDBA=""
OSDGDBA=""
OSKMDBA=""
OSRACDBA=""
SYS_PASSWORD=""
SYSTEM_PASSWORD=""
PDB_PASSWORD=""
declare -a ERRORS=()
declare -a WARNINGS=()
declare -a PDB_LIST=()
declare -A MOUNT_NEEDS=()
declare -A MOUNT_USERS=()

usage() {
    cat <<'EOF'
Usage: oracle_install.sh --config FILE [options]

Installs Oracle Database 19c on one server and creates a database, without questions.

  --config FILE          settings of this server and database
  --analyze              check everything and show the plan, change nothing
  --only PART            software (only the Oracle home) or database (only a database in an existing home)
  --password-file FILE   read the passwords from FILE instead of asking
                         line 1 = SYS, line 2 = SYSTEM, line 3 = PDBADMIN; missing lines repeat line 1
  --help                 show this text

Exit codes: 0 = no errors, 1 = finished with errors, 2 = could not start, nothing was changed
EOF
}

log() {
    printf '[%s] %s\n' "$(date +'%Y-%m-%d %H:%M:%S')" "$1"
}

record_error() {
    log "ERROR: $1"
    ERRORS+=("$1")
}

record_warning() {
    log "WARNING: $1"
    WARNINGS+=("$1")
}

title() {
    log "========================================================"
    log "$1"
    log "========================================================"
}

fail_start() {
    STEP=""
    if [[ -n "$TEE_PID" ]]; then
        record_error "$1"
    else
        echo "ERROR: $1" >&2
    fi
    exit 2
}

stop_now() {
    record_error "$1"
    exit 1
}

in_list() {
    local item=$1
    local element
    shift
    for element in "$@"; do
        [[ "$element" == "$item" ]] && return 0
    done
    return 1
}

as_oracle() {
    runuser -u "$ORACLE_USER" -- env "PATH=$PATH" "$@" 9<&-
}

setup_env() {
    unset TNS_ADMIN TWO_TASK ORACLE_PATH SQLPATH NLS_LANG DISPLAY JAVA_TOOL_OPTIONS _JAVA_OPTIONS PERL5LIB
    export LC_ALL=C LANG=C
    export ORACLE_BASE ORACLE_HOME
    export ORACLE_SID=$DB_SID
    export PATH=$ORACLE_HOME/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin
    export LD_LIBRARY_PATH=$ORACLE_HOME/lib
    export TMP=$TMP_DIR TMPDIR=$TMP_DIR TEMP=$TMP_DIR
    if [[ "$OS_MAJOR" == "9" ]]; then
        export CV_ASSUME_DISTID=OL8
    else
        export CV_ASSUME_DISTID=OEL7.8
    fi
    umask 022
    cd /
}

sql_run() {
    as_oracle sqlplus -S -L / as sysdba 2>&1
}

sql_value() {
    local query=$1
    local container=${2:-}
    local out

    out=$(sql_run <<EOF
set heading off feedback off pagesize 0 linesize 1000 trimspool on tab off
$([[ -n "$container" ]] && echo "alter session set container=\"$container\";")
$query;
exit;
EOF
)
    out=$(sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e '/^$/d' <<<"$out")
    echo "$out"
    [[ "$out" != *ORA-* && "$out" != *SP2-* ]]
}

sql_exec() {
    local statement=$1
    local container=${2:-}
    local out

    out=$(sql_run <<EOF
set feedback off
$([[ -n "$container" ]] && echo "alter session set container=\"$container\";")
$statement;
exit;
EOF
)
    [[ -n "$out" ]] && echo "$out"
    [[ "$out" != *ORA-* && "$out" != *SP2-* ]]
}

run_with_heartbeat() {
    local label=$1
    local started=$SECONDS
    local pid rc next=60
    shift

    "$@" &
    pid=$!
    while kill -0 "$pid" 2>/dev/null; do
        sleep 1
        if (( SECONDS - started >= next )); then
            log "$label is still running ($(( (SECONDS - started) / 60 )) min)..."
            next=$((next + 60))
        fi
    done
    wait "$pid"
    rc=$?
    log "$label finished in $(( (SECONDS - started) / 60 )) min $(( (SECONDS - started) % 60 )) s, exit code $rc."
    return "$rc"
}

version_newer() {
    local a=$1
    local b=$2
    [[ "$a" != "$b" && "$(printf '%s\n%s\n' "$a" "$b" | sort -V | tail -1)" == "$a" ]]
}

minor_version() {
    awk -F. '{print $1 "." $2}' <<<"$1"
}

oratab_home_of() {
    [[ -r "$ORATAB" ]] || return 0
    awk -F: -v sid="$1" '$1 == sid {home = $2; sub(/\/+$/, "", home); print home; exit}' "$ORATAB"
}

instance_is_running() {
    pgrep -f "^ora_pmon_$1\$" >/dev/null 2>&1
}

listener_is_running() {
    pgrep -f "^$ORACLE_HOME/bin/tnslsnr LISTENER( |\$)" >/dev/null 2>&1
}

port_is_used() {
    ss -Hltn "sport = :$1" 2>/dev/null | grep . >/dev/null
}

dir_has_content() {
    [[ -d "$1" ]] && [[ -n "$(ls -A "$1" 2>/dev/null)" ]]
}

existing_parent() {
    local path=$1
    while [[ ! -d "$path" ]]; do
        path=$(dirname "$path")
    done
    echo "$path"
}

oracle_can_write() {
    as_oracle test -w "$1" && as_oracle test -x "$1"
}

is_unused_root_dir() {
    local content

    [[ "$(stat -Lc %U "$1" 2>/dev/null)" == "root" ]] || return 1
    content=$(find "$1/" -mindepth 1 -maxdepth 1 ! -name 'lost+found' 2>/dev/null) || return 1
    [[ -z "$content" ]]
}

blocked_parent_of() {
    local path=""
    local part
    local -a parts

    IFS=/ read -ra parts <<<"$(dirname "$1")"
    for part in ${parts[@]+"${parts[@]}"}; do
        [[ -n "$part" ]] || continue
        path+="/$part"
        [[ -d "$path" ]] || return 0
        if ! as_oracle test -x "$path"; then
            echo "$path"
            return 0
        fi
    done
}

check_directory() {
    local name=$1
    local path=$2
    local blocked parent

    [[ -n "$path" ]] || return 0
    if [[ -e "$path" && ! -d "$path" ]]; then
        record_error "$name $path is not a directory."
        return 1
    fi
    blocked=$(blocked_parent_of "$path")
    if [[ -n "$blocked" ]]; then
        if [[ -d "$blocked" ]] && is_unused_root_dir "$blocked"; then
            record_error "$name: $ORACLE_USER cannot enter $blocked. Run: chmod 755 $blocked"
        else
            record_error "$name: $ORACLE_USER cannot enter $blocked ($(stat -Lc '%U:%G, mode %a' "$blocked")). Give it the right to enter this directory."
        fi
        return 1
    fi
    parent=$(existing_parent "$path")
    if [[ ! -w "$parent" ]]; then
        record_error "$name: $parent is read-only."
        return 1
    fi
    [[ -d "$path" ]] || return 0
    oracle_can_write "$path" && return 0
    if is_unused_root_dir "$path"; then
        log "$name $path is empty and belongs to root. Its owner will become $ORACLE_USER:$INSTALL_GROUP."
        return 0
    fi
    record_error "$name: $ORACLE_USER cannot write to $path ($(stat -Lc '%U:%G, mode %a' "$path")). It has files in it or belongs to another user, so its owner is not changed. If it is meant for this database, run: chown $ORACLE_USER:$INSTALL_GROUP $path"
    return 1
}

existing_db_dirs() {
    local dir
    for dir in "$DATA_DIR" "$FRA_DIR" "$REDO_COPY_DIR"; do
        [[ -n "$dir" && -d "$dir/$DB_FILES_NAME" ]] && echo "$dir/$DB_FILES_NAME"
    done | sort -u
}

mount_of() {
    df -Pk "$(existing_parent "$1")" | awk 'NR == 2 {print $6}'
}

wants_software() {
    [[ "$ONLY" != "database" ]]
}

wants_database() {
    [[ "$ONLY" != "software" ]]
}

read_config() {
    local file=$1
    local line key value number=0

    [[ -r "$file" ]] || fail_start "Config file '$file' cannot be read."
    while IFS= read -r line || [[ -n "$line" ]]; do
        number=$((number + 1))
        line=${line%$'\r'}
        line=$(sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' <<<"$line")
        [[ -z "$line" || "$line" == \#* ]] && continue
        [[ "$line" =~ ^([A-Z][A-Z0-9_]*)[[:space:]]*=[[:space:]]*(.*)$ ]] || fail_start "$file line $number is not in the form NAME=value: $line"
        key=${BASH_REMATCH[1]}
        value=${BASH_REMATCH[2]}
        if [[ "$value" =~ ^\"(.*)\"$ || "$value" =~ ^\'(.*)\'$ ]]; then
            value=${BASH_REMATCH[1]}
        fi
        in_list "$key" $CONFIG_KEYS || fail_start "$file line $number: unknown setting '$key'."
        printf -v "$key" '%s' "$value"
    done <"$file"
}

parse_arguments() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --analyze) ANALYZE_ONLY="yes"; shift; continue ;;
            --help|-h) usage; exit 0 ;;
        esac
        [[ $# -ge 2 ]] || fail_start "Unknown option or missing value: $1 (see --help)"
        case "$1" in
            --config) CONFIG_FILE=$2 ;;
            --only) ONLY=$2 ;;
            --password-file) PASSWORD_FILE=$(realpath -m "$2") ;;
            *) fail_start "Unknown option: $1 (see --help)" ;;
        esac
        shift 2
    done
    [[ -n "$CONFIG_FILE" ]] || fail_start "--config is required (see --help)."
    [[ "$ONLY" =~ ^(all|software|database)$ ]] || fail_start "--only must be software or database."
    read_config "$CONFIG_FILE"
}

check_path() {
    local name=$1
    local value=$2

    if [[ ! "$value" =~ ^(/[A-Za-z0-9_.-]+)+$ || "$value" == *..* ]]; then
        record_error "$name must be an absolute path without spaces, not '$value'."
        return 1
    fi
}

check_choice() {
    local name=$1
    local value=$2
    shift 2
    in_list "$value" "$@" || record_error "$name must be one of: $*. It is '$value'."
}

check_number() {
    local name=$1
    local value=$2
    local minimum=$3
    local maximum=$4

    if [[ ! "$value" =~ ^[0-9]{1,9}$ ]] || (( 10#$value < minimum || 10#$value > maximum )); then
        record_error "$name must be a number between $minimum and $maximum. It is '$value'."
        return 1
    fi
}

check_software_settings() {
    local name

    for name in ORACLE_BASE ORACLE_HOME SETUP_DIR TMP_DIR; do
        printf -v "$name" '%s' "${!name%/}"
        check_path "$name" "${!name}"
    done
    if [[ -r "$ORAINST_LOC" ]]; then
        name=$(sed -n 's/^inventory_loc=//p' "$ORAINST_LOC")
        if [[ -n "$INVENTORY_DIR" && "${INVENTORY_DIR%/}" != "$name" ]]; then
            record_warning "INVENTORY_DIR is ignored: this server already uses $name ($ORAINST_LOC)."
        fi
        INVENTORY_DIR=$name
    elif [[ -z "$INVENTORY_DIR" ]]; then
        INVENTORY_DIR="$(dirname "$ORACLE_BASE")/oraInventory"
    fi
    INVENTORY_DIR=${INVENTORY_DIR%/}
    check_path INVENTORY_DIR "$INVENTORY_DIR"
    check_choice EDITION "$EDITION" EE SE2
}

check_name() {
    local name=$1
    local value=$2
    local length=$3

    if [[ ! "$value" =~ ^[A-Za-z][A-Za-z0-9_]*$ ]] || (( ${#value} > length )); then
        record_error "$name must start with a letter, contain only letters, digits and _, and be at most $length characters. It is '$value'."
        return 1
    fi
}

check_database_settings() {
    local name pdb item memory_mb share known

    if [[ -z "$DB_NAME" ]]; then
        record_error "DB_NAME is empty."
        return 1
    fi
    DB_UNIQUE_NAME=${DB_UNIQUE_NAME:-$DB_NAME}
    DB_SID=${DB_SID:-$DB_NAME}
    check_name DB_NAME "$DB_NAME" 8
    [[ "$DB_NAME" == *_* ]] && record_error "DB_NAME must not contain _."
    check_name DB_UNIQUE_NAME "$DB_UNIQUE_NAME" 30
    check_name DB_SID "$DB_SID" 12
    [[ "$DB_SID" == *_* ]] && record_error "DB_SID must not contain _."
    if [[ -n "$DB_DOMAIN" && ! "$DB_DOMAIN" =~ ^[A-Za-z0-9]+([.-][A-Za-z0-9]+)*$ ]]; then
        record_error "DB_DOMAIN is not a valid domain name: '$DB_DOMAIN'."
    fi

    for name in CDB OMF ARCHIVELOG FORCE_LOGGING AUTOSTART BACKUP; do
        check_choice "$name" "${!name}" yes no
    done
    check_choice DB_TEMPLATE "$DB_TEMPLATE" general dwh
    check_choice HUGEPAGES "$HUGEPAGES" auto yes no
    check_choice NCHARACTERSET "$NCHARACTERSET" AL16UTF16 UTF8

    PDB_LIST=()
    if [[ "$CDB" == "yes" ]]; then
        for pdb in ${PDB_NAMES//,/ }; do
            check_name PDB_NAMES "$pdb" 30
            in_list "${pdb^^}" ${PDB_LIST[@]+"${PDB_LIST[@]}"} && record_error "PDB_NAMES contains $pdb twice."
            [[ "${pdb^^}" == "${DB_NAME^^}" ]] && record_error "The PDB $pdb must not have the same name as the database."
            PDB_LIST+=("${pdb^^}")
        done
        if [[ "$EDITION" == "SE2" ]] && (( ${#PDB_LIST[@]} > 3 )); then
            record_error "SE2 allows at most 3 PDBs. PDB_NAMES has ${#PDB_LIST[@]}."
        elif (( ${#PDB_LIST[@]} > 3 )); then
            record_warning "More than 3 PDBs need the Multitenant option license."
        fi
    fi
    if [[ "$DB_TEMPLATE" == "dwh" && "$EDITION" == "SE2" ]]; then
        record_warning "Star transformation is an Enterprise Edition feature. DB_TEMPLATE=dwh brings little on SE2."
    fi

    CHARACTERSET=${CHARACTERSET^^}
    known="AL32UTF8 UTF8 US7ASCII WE8ISO8859P1 WE8ISO8859P9 WE8ISO8859P15 WE8MSWIN1252 WE8MSWIN1254 TR8MSWIN1254 TR8PC857 WE8PC850 EE8ISO8859P2 EE8MSWIN1250 CL8ISO8859P5 CL8MSWIN1251 AR8ISO8859P6 AR8MSWIN1256 BLT8MSWIN1257 EL8ISO8859P7 EL8MSWIN1253 IW8ISO8859P8 IW8MSWIN1255 JA16SJIS JA16SJISTILDE JA16EUC JA16EUCTILDE KO16MSWIN949 KO16KSC5601 ZHS16GBK ZHT16MSWIN950 ZHT16HKSCS TH8TISASCII VN8MSWIN1258"
    if [[ "$CHARACTERSET" == "WE8MSWIN1254" ]]; then
        record_error "The Oracle name of Windows-1254 is TR8MSWIN1254, not WE8MSWIN1254."
    elif ! in_list "$CHARACTERSET" $known; then
        record_error "CHARACTERSET '$CHARACTERSET' is not a database character set known to this script."
    elif [[ "$CHARACTERSET" != "AL32UTF8" ]]; then
        record_warning "CHARACTERSET is $CHARACTERSET. Changing it later means moving the data. Oracle recommends AL32UTF8."
    fi

    DATA_DIR=${DATA_DIR%/}
    check_path DATA_DIR "$DATA_DIR"
    if [[ "$ARCHIVELOG" == "yes" || -n "$FRA_DIR" ]]; then
        FRA_DIR=${FRA_DIR%/}
        [[ -n "$FRA_DIR" ]] || record_error "ARCHIVELOG=yes needs FRA_DIR."
        [[ -n "$FRA_SIZE_GB" ]] || record_error "ARCHIVELOG=yes needs FRA_SIZE_GB."
        [[ -n "$FRA_DIR" ]] && check_path FRA_DIR "$FRA_DIR"
        [[ -n "$FRA_SIZE_GB" ]] && check_number FRA_SIZE_GB "$FRA_SIZE_GB" 1 1000000
        [[ -n "$FRA_DIR" && "$FRA_DIR" == "$DATA_DIR" ]] && record_error "FRA_DIR and DATA_DIR must be different directories."
    fi
    for item in "$DATA_DIR" "$FRA_DIR"; do
        [[ -n "$item" && "$item/" == "$ORACLE_HOME/"* ]] && record_error "$item is inside ORACLE_HOME. Database files must not be there."
    done
    if [[ "$ARCHIVELOG" == "no" ]]; then
        record_warning "ARCHIVELOG=no: no online backup and no recovery to a point in time. Use it only for data you can lose."
    fi

    check_number REDO_SIZE_MB "$REDO_SIZE_MB" 50 65536
    check_number REDO_GROUPS "$REDO_GROUPS" 3 16
    case "$REDO_DIR_2" in
        auto) REDO_COPY_DIR=$FRA_DIR ;;
        none) REDO_COPY_DIR="" ;;
        *)
            REDO_COPY_DIR=${REDO_DIR_2%/}
            check_path REDO_DIR_2 "$REDO_COPY_DIR"
            [[ "$REDO_COPY_DIR" == "$DATA_DIR" ]] && record_error "REDO_DIR_2 must be different from DATA_DIR."
            ;;
    esac
    [[ -z "$REDO_COPY_DIR" ]] && record_warning "Redo logs will have only one copy. Set REDO_DIR_2 to a directory on another disk."

    check_number PROCESSES "$PROCESSES" 100 30000
    check_number LISTENER_PORT "$LISTENER_PORT" 1024 65535
    for item in ${INIT_PARAMS//;/ }; do
        [[ "$item" =~ ^[a-z_][a-z0-9_]*=[^\;]+$ ]] || record_error "INIT_PARAMS must look like name=value;name=value without spaces. Problem: '$item'."
    done

    check_first_day_settings
    check_backup_settings

    memory_mb=$(awk '/^MemTotal:/ {print int($2 / 1024)}' /proc/meminfo)
    check_number MEMORY_PERCENT "$MEMORY_PERCENT" 10 85 || return 1
    if [[ -z "$SGA_MB" && -z "$PGA_MB" ]]; then
        share=75
        [[ "$DB_TEMPLATE" == "dwh" ]] && share=60
        SGA_MB=$(( memory_mb * MEMORY_PERCENT / 100 * share / 100 / 64 * 64 ))
        PGA_MB=$(( memory_mb * MEMORY_PERCENT / 100 - SGA_MB ))
        log "Memory: $memory_mb MB in the server, $MEMORY_PERCENT% for Oracle: SGA $SGA_MB MB, PGA $PGA_MB MB."
        if pgrep -f '^ora_pmon_' >/dev/null 2>&1 && [[ -z "$(running_only_this)" ]]; then
            record_warning "Other databases run on this server and MEMORY_PERCENT does not count them. Set SGA_MB and PGA_MB yourself."
        fi
    elif [[ -z "$SGA_MB" || -z "$PGA_MB" ]]; then
        record_error "Set both SGA_MB and PGA_MB, or leave both empty."
        return 1
    fi
    check_number SGA_MB "$SGA_MB" 1024 16000000 || return 1
    check_number PGA_MB "$PGA_MB" 256 16000000 || return 1
    if (( SGA_MB + PGA_MB > memory_mb * 85 / 100 )); then
        record_error "SGA_MB + PGA_MB is $((SGA_MB + PGA_MB)) MB, more than 85% of the server memory ($memory_mb MB)."
    fi
    if [[ "$HUGEPAGES" == "auto" ]]; then
        HUGEPAGES="no"
        (( SGA_MB >= 8192 )) && HUGEPAGES="yes"
    fi
}

check_first_day_settings() {
    PASSWORD_LIFE_DAYS=${PASSWORD_LIFE_DAYS^^}
    if [[ -n "$PASSWORD_LIFE_DAYS" && "$PASSWORD_LIFE_DAYS" != "UNLIMITED" ]]; then
        check_number PASSWORD_LIFE_DAYS "$PASSWORD_LIFE_DAYS" 1 24000
    fi
    if [[ -n "$AWR_KEEP_DAYS" ]]; then
        check_number AWR_KEEP_DAYS "$AWR_KEEP_DAYS" 8 36500
        [[ "$EDITION" == "SE2" ]] && record_warning "AWR reports need the Diagnostics Pack, which cannot be bought for SE2."
    fi
    if [[ -n "$CONTROL_FILE_KEEP_DAYS" ]]; then
        check_number CONTROL_FILE_KEEP_DAYS "$CONTROL_FILE_KEEP_DAYS" 1 365
    fi
}

check_backup_settings() {
    local name item

    if [[ "$BACKUP" != "yes" ]]; then
        if [[ "$ARCHIVELOG" == "yes" ]]; then
            record_warning "BACKUP=no: nothing deletes the archive logs. When the FRA is full, the database stops. Set up a backup before you use this database."
        fi
        return 0
    fi

    [[ "$ARCHIVELOG" == "yes" ]] || record_error "BACKUP=yes needs ARCHIVELOG=yes."
    BACKUP_DIR=${BACKUP_DIR%/}
    if [[ -z "$BACKUP_DIR" ]]; then
        record_error "BACKUP=yes needs BACKUP_DIR."
    elif check_path BACKUP_DIR "$BACKUP_DIR"; then
        for item in "$DATA_DIR" "$FRA_DIR"; do
            [[ -n "$item" && ( "$BACKUP_DIR/" == "$item/"* || "$item/" == "$BACKUP_DIR/"* ) ]] &&
                record_error "BACKUP_DIR must not be inside $item or contain it."
        done
        [[ -d "$BACKUP_DIR" ]] || record_error "BACKUP_DIR $BACKUP_DIR does not exist. Mount the backup disk or create the directory first."
    fi
    BACKUP_TARGET="$BACKUP_DIR/${DB_UNIQUE_NAME^^}"

    check_number BACKUP_KEEP_DAYS "$BACKUP_KEEP_DAYS" 1 365
    if check_number BACKUP_KEEP_WEEKLY_DAYS "$BACKUP_KEEP_WEEKLY_DAYS" 1 356; then
        if [[ -z "$CONTROL_FILE_KEEP_DAYS" ]]; then
            CONTROL_FILE_KEEP_DAYS=$((BACKUP_KEEP_WEEKLY_DAYS + 9))
        elif [[ "$CONTROL_FILE_KEEP_DAYS" =~ ^[0-9]+$ ]] && (( CONTROL_FILE_KEEP_DAYS <= BACKUP_KEEP_WEEKLY_DAYS )); then
            record_error "CONTROL_FILE_KEEP_DAYS must be larger than BACKUP_KEEP_WEEKLY_DAYS ($BACKUP_KEEP_WEEKLY_DAYS). Otherwise Oracle forgets the backups before they expire."
        fi
    fi
    for name in BACKUP_DAILY_TIME BACKUP_WEEKLY_TIME; do
        [[ "${!name}" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] || record_error "$name must look like 19:30. It is '${!name}'."
    done
}

running_only_this() {
    local sids
    sids=$(pgrep -af '^ora_pmon_' 2>/dev/null | sed 's/.*ora_pmon_//' | sort -u)
    [[ "$sids" == "$DB_SID" ]] && echo yes
}

preinstall_command() {
    local tool="dnf"
    local repo="appstream"
    [[ "$OS_MAJOR" == "7" ]] && tool="yum" && repo="latest"
    if [[ "$OS_ID" == "ol" ]]; then
        echo "$tool -y install oracle-database-preinstall-19c"
    else
        echo "$tool -y install <the oracle-database-preinstall-19c .el$OS_MAJOR rpm from https://yum.oracle.com/repo/OracleLinux/OL$OS_MAJOR/$repo/x86_64/>"
    fi
}

check_operating_system() {
    local tool="dnf"

    [[ "$(uname -m)" == "x86_64" ]] || record_error "This script supports only x86_64, not $(uname -m)."
    OS_ID=$(. /etc/os-release && echo "${ID:-unknown}")
    OS_NAME=$(. /etc/os-release && echo "${PRETTY_NAME:-unknown}")
    OS_MAJOR=$(. /etc/os-release && echo "${VERSION_ID%%.*}")
    log "Operating system: $OS_NAME, kernel $(uname -r)."

    case "$OS_ID" in
        ol|rhel) ;;
        centos|rocky|almalinux) record_warning "$OS_NAME is not on Oracle's list of supported systems. The installation can work, but Oracle Support may refuse help." ;;
        *) record_error "Operating system '$OS_ID' is not supported by this script. Use Oracle Linux, RHEL or CentOS." ;;
    esac
    if ! in_list "$OS_MAJOR" 7 8 9; then
        record_error "Version $OS_MAJOR of the operating system is not supported by this script. Use 7, 8 or 9."
        return 1
    fi

    if rpm -q oracle-database-preinstall-19c >/dev/null 2>&1; then
        log "Preinstall package: $(rpm -q oracle-database-preinstall-19c)"
    else
        record_warning "The package oracle-database-preinstall-19c is not installed. It prepares the user, groups, kernel settings, limits and packages. Install it with: $(preinstall_command)"
    fi

    [[ "$OS_MAJOR" == "7" ]] && tool="yum"
    check_packages "$tool"
    check_user_and_groups
    check_kernel
    id "$ORACLE_USER" >/dev/null 2>&1 && check_limits
    check_host
}

check_packages() {
    local tool=$1
    local package missing=""
    local packages="bc binutils glibc glibc-devel ksh libaio libaio-devel libgcc libstdc++ libstdc++-devel libX11 libXau libXi libXtst libxcb make net-tools psmisc smartmontools sysstat unzip tar"

    case "$OS_MAJOR" in
        7) packages+=" compat-libcap1" ;;
        8) packages+=" libnsl" ;;
        9) packages+=" libnsl libnsl2 compat-openssl11" ;;
    esac
    for package in $packages; do
        rpm -q --whatprovides "$package" >/dev/null 2>&1 || missing+="$package "
    done
    if [[ -n "$missing" ]]; then
        record_error "Missing packages: ${missing% }. Install them with: $tool -y install ${missing% }"
    else
        log "Required packages: all installed."
    fi
}

check_user_and_groups() {
    local groups group

    if ! id "$ORACLE_USER" >/dev/null 2>&1; then
        record_error "The OS user '$ORACLE_USER' does not exist."
        return 1
    fi
    INSTALL_GROUP=$(id -gn "$ORACLE_USER")
    groups=" $(id -Gn "$ORACLE_USER") "
    [[ "$groups" == *" $OSDBA "* ]] || record_error "The OS user '$ORACLE_USER' is not in the group '$OSDBA'."
    OSOPER=""
    [[ "$groups" == *" oper "* ]] && OSOPER="oper"
    for group in backupdba dgdba kmdba racdba; do
        if [[ "$groups" == *" $group "* ]]; then
            printf -v "OS${group^^}" '%s' "$group"
        else
            printf -v "OS${group^^}" '%s' "$OSDBA"
        fi
    done
    log "OS user $ORACLE_USER, groups:$groups"
}

check_sysctl() {
    local key=$1
    local minimum=$2
    local value

    value=$(sysctl -n "$key" 2>/dev/null)
    if [[ ! "$value" =~ ^[0-9]+$ ]] || awk -v a="$value" -v b="$minimum" 'BEGIN {exit !(a < b)}'; then
        KERNEL_PROBLEMS+="$key is ${value:-not set}, needs at least $minimum; "
    fi
}

check_kernel() {
    local sem ports thp memory_kb
    local KERNEL_PROBLEMS=""

    memory_kb=$(awk '/^MemTotal:/ {print $2}' /proc/meminfo)
    check_sysctl fs.aio-max-nr 1048576
    check_sysctl fs.file-max 6815744
    check_sysctl kernel.shmmni 4096
    check_sysctl kernel.shmmax "$((memory_kb * 1024 / 2))"
    check_sysctl kernel.shmall "$((memory_kb * 1024 / 2 / $(getconf PAGE_SIZE)))"
    check_sysctl net.core.rmem_default 262144
    check_sysctl net.core.rmem_max 4194304
    check_sysctl net.core.wmem_default 262144
    check_sysctl net.core.wmem_max 1048576
    read -ra sem <<<"$(sysctl -n kernel.sem 2>/dev/null)"
    if (( ${sem[0]:-0} < 250 || ${sem[1]:-0} < 32000 || ${sem[2]:-0} < 100 || ${sem[3]:-0} < 128 )); then
        KERNEL_PROBLEMS+="kernel.sem is '${sem[*]:-not set}', needs at least 250 32000 100 128; "
    fi
    read -ra ports <<<"$(sysctl -n net.ipv4.ip_local_port_range 2>/dev/null)"
    if [[ "${ports[0]:-}" != "9000" || "${ports[1]:-0}" -lt 65500 ]]; then
        record_warning "net.ipv4.ip_local_port_range is '${ports[*]:-not set}'. Oracle recommends 9000 65500."
    fi
    if [[ -n "$KERNEL_PROBLEMS" ]]; then
        record_error "Kernel settings are too low: ${KERNEL_PROBLEMS%; }."
    else
        log "Kernel settings: fine."
    fi

    thp=$(sed -n 's/.*\[\(.*\)\].*/\1/p' /sys/kernel/mm/transparent_hugepage/enabled 2>/dev/null)
    if [[ "$thp" == "always" ]]; then
        record_warning "Transparent HugePages is 'always'. Oracle recommends turning it off (transparent_hugepage=never in the kernel command line, then reboot)."
    fi
}

check_limit() {
    local option=$1
    local minimum=$2
    local label=$3
    local value

    value=$(as_oracle bash -c "ulimit $option" 2>/dev/null)
    [[ "$value" == "unlimited" ]] && return 0
    if [[ ! "$value" =~ ^[0-9]+$ ]] || (( value < minimum )); then
        LIMIT_PROBLEMS+="$label is ${value:-unknown}, needs at least $minimum; "
    fi
}

check_limits() {
    local LIMIT_PROBLEMS=""

    check_limit -Sn 1024 "soft nofile"
    check_limit -Hn 65536 "hard nofile"
    check_limit -Su 2047 "soft nproc"
    check_limit -Hu 16384 "hard nproc"
    check_limit -Ss 10240 "soft stack"
    check_limit -Hs 32768 "hard stack"
    if wants_database && [[ "$HUGEPAGES" == "yes" && "$SGA_MB" =~ ^[0-9]+$ ]]; then
        check_limit -Hl "$((SGA_MB * 1024))" "hard memlock (for HugePages)"
    fi
    if [[ -n "$LIMIT_PROBLEMS" ]]; then
        record_error "Limits of the user '$ORACLE_USER' are too low (/etc/security/limits.d): ${LIMIT_PROBLEMS%; }."
    else
        log "Limits of $ORACLE_USER: fine."
    fi
}

check_host() {
    local address memory_mb swap_mb wanted started seconds

    HOST_FQDN=$(hostname -f 2>/dev/null || hostname)
    address=$(getent ahostsv4 "$HOST_FQDN" 2>/dev/null | awk '{print $1; exit}')
    if [[ -z "$address" ]]; then
        record_error "The host name $HOST_FQDN cannot be resolved. Add a line to /etc/hosts: <IP address> $HOST_FQDN $(hostname -s)"
    elif [[ "$address" == 127.* ]]; then
        record_error "The host name $HOST_FQDN resolves to $address. In /etc/hosts it must have the real IP address of the server."
    else
        log "Host name: $HOST_FQDN = $address"
        started=$(date +%s%N)
        getent ahosts "$HOST_FQDN" >/dev/null 2>&1
        getent ahosts "$(hostname -s)" >/dev/null 2>&1
        seconds=$(( ($(date +%s%N) - started) / 1000000000 ))
        if (( seconds >= 1 )); then
            record_error "Looking up the server's own name takes $seconds seconds, because DNS answers slowly. Oracle does this at every connection, so the installation and the database become slow. Add this line to /etc/hosts: $address $HOST_FQDN $(hostname -s)"
        fi
    fi

    memory_mb=$(awk '/^MemTotal:/ {print int($2 / 1024)}' /proc/meminfo)
    swap_mb=$(awk '/^SwapTotal:/ {print int($2 / 1024)}' /proc/meminfo)
    wanted=$memory_mb
    (( memory_mb > 16384 )) && wanted=16384
    (( memory_mb < 2048 )) && wanted=$((memory_mb * 3 / 2))
    (( memory_mb < 1800 )) && record_error "The server has only $memory_mb MB memory. Oracle 19c needs at least 2 GB."
    if (( swap_mb < wanted * 95 / 100 )); then
        record_warning "Swap is $swap_mb MB. Oracle recommends $wanted MB for this server."
    fi

    if [[ ! -d "$TMP_DIR" ]]; then
        record_error "TMP_DIR $TMP_DIR does not exist."
    elif findmnt -no OPTIONS -T "$TMP_DIR" 2>/dev/null | grep -w noexec >/dev/null; then
        record_error "$TMP_DIR is mounted with noexec and the installer cannot run programs there. Set TMP_DIR to another directory that $ORACLE_USER can write to."
    elif id "$ORACLE_USER" >/dev/null 2>&1 && ! as_oracle test -w "$TMP_DIR"; then
        record_error "$ORACLE_USER cannot write to TMP_DIR $TMP_DIR."
    fi
    need_space "$TMP_DIR" 1024 "TMP_DIR"
}

need_space() {
    local path=$1
    local megabytes=$2
    local label=$3
    local mount

    mount=$(mount_of "$path")
    MOUNT_NEEDS[$mount]=$(( ${MOUNT_NEEDS[$mount]:-0} + megabytes ))
    MOUNT_USERS[$mount]="${MOUNT_USERS[$mount]:+${MOUNT_USERS[$mount]}, }$label $megabytes MB"
}

check_space() {
    local mount available

    for mount in "${!MOUNT_NEEDS[@]}"; do
        available=$(df -Pm "$mount" | awk 'NR == 2 {print $4}')
        if (( available < MOUNT_NEEDS[$mount] )); then
            record_error "Not enough space in $mount: ${MOUNT_NEEDS[$mount]} MB needed (${MOUNT_USERS[$mount]}), $available MB free."
        else
            log "Space in $mount: ${MOUNT_NEEDS[$mount]} MB needed (${MOUNT_USERS[$mount]}), $available MB free."
        fi
    done
}

opatch_version_in_zip() {
    unzip -p "$1" OPatch/version.txt 2>/dev/null | tr -d '[:space:]' | sed 's/^OPATCH_VERSION://'
}

classify_description() {
    local text=${1^^}
    if [[ "$text" =~ ^DATABASE\ ([A-Z]{3}\ [0-9]{4}\ )?RELEASE\ UPDATE ]]; then
        echo "RU"
    elif [[ "$text" =~ ^OJVM\ .*RELEASE\ UPDATE|^OJVM\ RELEASE\ UPDATE ]]; then
        echo "OJVM"
    else
        echo "OTHER"
    fi
}

patches_in_zip() {
    local zip=$1
    local xml text description kind version minimum path

    while IFS= read -r xml; do
        path=${xml%/etc/config/inventory.xml}
        text=$(unzip -p "$zip" "$xml" 2>/dev/null | tr -d '\r')
        description=$(sed -n 's/.*<patch_description>\(.*\)<\/patch_description>.*/\1/p' <<<"$text" | head -1)
        kind=$(classify_description "$description")
        version=$(grep -oE '[0-9]+(\.[0-9]+){2,}' <<<"$description" | head -1)
        minimum=$(sed -n 's/.*<minimum_opatch_version>\(.*\)<\/minimum_opatch_version>.*/\1/p' <<<"$text" | head -1)
        echo "$kind|${path##*/}|$version|$minimum|$zip|$path"
    done < <(unzip -Z1 "$zip" 2>/dev/null | grep -E '(^|/)[0-9]+/etc/config/inventory\.xml$')
}

find_setup_files() {
    local zip listing version line kind id rest found others=0

    if [[ ! -d "$SETUP_DIR" ]]; then
        record_error "SETUP_DIR $SETUP_DIR does not exist. Create it and put the zip files there."
        return 1
    fi
    while IFS= read -r zip; do
        if ! as_oracle test -r "$zip"; then
            record_error "$ORACLE_USER cannot read $zip. Run: chown $ORACLE_USER:$INSTALL_GROUP $zip"
            continue
        fi
        if ! listing=$(unzip -Z1 "$zip" 2>/dev/null); then
            record_error "$zip cannot be read. The download may be incomplete."
            continue
        fi
        if grep -qx 'runInstaller' <<<"$listing" && grep -q '^assistants/dbca/' <<<"$listing"; then
            log "$(basename "$zip"): Oracle Database 19c home."
            HOME_ZIP=$zip
        elif grep -qx 'OPatch/version.txt' <<<"$listing"; then
            version=$(opatch_version_in_zip "$zip")
            log "$(basename "$zip"): OPatch $version"
            if [[ -z "$OPATCH_ZIP" ]] || version_newer "$version" "$OPATCH_ZIP_VERSION"; then
                OPATCH_ZIP=$zip
                OPATCH_ZIP_VERSION=$version
            fi
        else
            found=$(patches_in_zip "$zip")
            while IFS= read -r line; do
                [[ -n "$line" ]] || continue
                IFS='|' read -r kind id version rest <<<"$line"
                case "$kind" in
                    RU)
                        log "$(basename "$zip"): Release Update $id ($version)"
                        if [[ -z "$RU_LINE" ]] || version_newer "$version" "$(cut -d'|' -f3 <<<"$RU_LINE")"; then
                            RU_LINE=$line
                        fi
                        ;;
                    OJVM)
                        log "$(basename "$zip"): OJVM $id ($version)"
                        if [[ -z "$OJVM_LINE" ]] || version_newer "$version" "$(cut -d'|' -f3 <<<"$OJVM_LINE")"; then
                            OJVM_LINE=$line
                        fi
                        ;;
                    *) others=$((others + 1)) ;;
                esac
            done <<<"$found"
        fi
    done < <(find "$SETUP_DIR" -maxdepth 1 -type f -name "*.zip" -print | sort)

    if [[ -z "$HOME_ZIP" ]]; then
        record_error "No Oracle Database 19c home zip (LINUX.X64_193000_db_home.zip) in $SETUP_DIR."
    fi
    if (( others > 0 )); then
        log "$others other patches (one-off, MRP, Grid) are not installed by this script. Use oracle_patch.sh for one-offs and MRPs."
    fi
    check_patch_choice
}

check_ru_for_el9() {
    local version=$1
    local source=$2

    [[ "$OS_MAJOR" == "9" ]] || return 0
    if [[ -z "$version" ]] || version_newer "19.19" "$version"; then
        record_error "On version 9 of the operating system Oracle 19c needs at least Release Update 19.19. $source ${version:-has no Release Update}. Recommended: 19.22 or newer."
    elif version_newer "19.22" "$version"; then
        record_warning "$source $version. On version 9 of the operating system Oracle recommends 19.22 or newer; older ones can need extra one-off patches (My Oracle Support note 2982833.1)."
    fi
}

check_patch_choice() {
    local kind ru_version ru_minimum ojvm_version ojvm_id rest

    IFS='|' read -r kind rest ru_version ru_minimum rest <<<"$RU_LINE"
    IFS='|' read -r kind ojvm_id ojvm_version rest <<<"$OJVM_LINE"
    ru_version=$(minor_version "$ru_version")
    ojvm_version=$(minor_version "$ojvm_version")

    if [[ -z "$RU_LINE" ]]; then
        [[ "$OS_MAJOR" != "9" ]] && record_warning "No Release Update zip in $SETUP_DIR. The home stays at 19.3, which lacks years of security fixes."
        check_ru_for_el9 "" "$SETUP_DIR"
        if [[ -n "$OJVM_LINE" ]]; then
            record_error "OJVM $ojvm_id needs the Release Update $ojvm_version, which is not in $SETUP_DIR."
        fi
        return 0
    fi
    check_ru_for_el9 "$ru_version" "The Release Update in $SETUP_DIR is"
    if [[ -z "$OJVM_LINE" ]]; then
        record_warning "No OJVM patch in $SETUP_DIR. The Java part of the database is not patched. The combo zip contains both."
    elif [[ "$ojvm_version" != "$ru_version" ]]; then
        record_error "The newest Release Update is $ru_version but the newest OJVM is $ojvm_version. Put matching versions in $SETUP_DIR."
    fi
    if [[ -z "$OPATCH_ZIP" ]]; then
        record_error "Release Update $ru_version needs OPatch $ru_minimum or newer. Put p6880880_190000_Linux-x86-64.zip in $SETUP_DIR."
    elif version_newer "$ru_minimum" "$OPATCH_ZIP_VERSION"; then
        record_error "Release Update $ru_version needs OPatch $ru_minimum or newer. The zip in $SETUP_DIR has $OPATCH_ZIP_VERSION."
    fi
}

home_patches() {
    as_oracle "$ORACLE_HOME/OPatch/opatch" lspatches 2>/dev/null | grep -E '^[0-9]+;'
}

read_home_version() {
    local description
    description=$(home_patches | cut -d';' -f2- | grep -iE '^Database .*Release Update' | head -1)
    HOME_VERSION=$(minor_version "$(grep -oE '[0-9]+(\.[0-9]+){2,}' <<<"$description" | head -1)")
    [[ "$HOME_VERSION" == *[0-9]* ]] || HOME_VERSION="19.3"
}

home_in_inventory() {
    grep -q "LOC=\"$ORACLE_HOME\"" "$INVENTORY_DIR/ContentsXML/inventory.xml" 2>/dev/null &&
        ! grep "LOC=\"$ORACLE_HOME\"" "$INVENTORY_DIR/ContentsXML/inventory.xml" | grep 'REMOVED="T"' >/dev/null
}

check_home() {
    local owner

    if ! dir_has_content "$ORACLE_HOME"; then
        HOME_STATE="absent"
    elif [[ -x "$ORACLE_HOME/bin/oracle" && -s "$ORACLE_HOME/bin/oracle" ]] && home_in_inventory; then
        HOME_STATE="ready"
    else
        HOME_STATE="broken"
    fi

    case "$HOME_STATE" in
        ready)
            owner=$(stat -c %U "$ORACLE_HOME/bin/oracle")
            [[ "$owner" == "$ORACLE_USER" ]] || record_error "$ORACLE_HOME belongs to '$owner', not to '$ORACLE_USER'."
            if [[ ! -u "$ORACLE_HOME/bin/oracle" ]]; then
                HOME_STATE="root_pending"
                log "$ORACLE_HOME is installed, but root.sh has not run yet."
            fi
            read_home_version
            log "$ORACLE_HOME is already installed, version $HOME_VERSION. The software is not touched."
            check_ru_for_el9 "$HOME_VERSION" "The existing home is"
            ;;
        broken)
            record_error "$ORACLE_HOME is not empty, but it is not a finished Oracle home either. It may be left from an interrupted installation. Look at it, and if nobody needs it, delete it yourself. This script deletes nothing."
            ;;
        absent)
            if wants_software; then
                check_directory ORACLE_BASE "$ORACLE_BASE"
                check_directory ORACLE_HOME "$ORACLE_HOME"
                [[ -e "$ORAINST_LOC" ]] || check_directory INVENTORY_DIR "$INVENTORY_DIR"
                find_setup_files
                need_space "$ORACLE_HOME" "$HOME_NEEDED_MB" "Oracle home"
                [[ -n "$RU_LINE" ]] && need_space "$SETUP_DIR" 7000 "extracted patches"
            else
                record_error "There is no Oracle home in $ORACLE_HOME. Install the software first (--only software, or leave --only out)."
            fi
            ;;
    esac
}

state_value() {
    sed -n "s/^$1=//p" "$STATE_DIR/$DB_SID.state" 2>/dev/null
}

write_state() {
    mkdir -p "$STATE_DIR"
    cat >"$STATE_DIR/$DB_SID.state" <<EOF
status=$1
db_name=$DB_NAME
db_unique_name=$DB_UNIQUE_NAME
oracle_home=$ORACLE_HOME
data_dir=$DATA_DIR
dbid=${2:-}
EOF
}

check_existing_database() {
    local status listed dir dbid
    local -a used=()

    status=$(state_value status)
    listed=$(oratab_home_of "$DB_SID")

    if [[ -n "$status" && ( "$(state_value db_name)" != "$DB_NAME" || "$(state_value db_unique_name)" != "$DB_UNIQUE_NAME" || "$(state_value oracle_home)" != "$ORACLE_HOME" ) ]]; then
        record_error "This script created another database with the SID $DB_SID ($(state_value db_unique_name) in $(state_value oracle_home)). Use another DB_SID."
        return 1
    fi

    if [[ "$status" == "created" || "$status" == "complete" ]]; then
        if ! instance_is_running "$DB_SID"; then
            record_error "Database $DB_SID was created by this script but it is not running. Start it and run the script again."
            return 1
        fi
        dbid=$(sql_value "select dbid from v\$database")
        if [[ "$dbid" != "$(state_value dbid)" ]]; then
            record_error "The running database $DB_SID is not the one this script created (DBID ${dbid:-unknown}, expected $(state_value dbid)). It is not touched."
            return 1
        fi
        DB_STATE=$status
        return 0
    fi

    for dir in "$DATA_DIR" "$FRA_DIR" "$REDO_COPY_DIR"; do
        [[ -n "$dir" ]] && dir_has_content "$dir/$DB_FILES_NAME" && ! in_list "$dir/$DB_FILES_NAME" ${used[@]+"${used[@]}"} && used+=("$dir/$DB_FILES_NAME")
    done

    if [[ "$status" == "creating" ]] && [[ -n "$listed" || ${#used[@]} -gt 0 ]]; then
        record_error "An earlier run started to create $DB_SID and did not finish. Clean up first, then run the script again:"
        [[ -n "$listed" ]] && log "  - as $ORACLE_USER: export ORACLE_HOME=$ORACLE_HOME; \$ORACLE_HOME/bin/dbca -silent -deleteDatabase -sourceDB $DB_SID"
        for dir in ${used[@]+"${used[@]}"}; do
            log "  - delete what is left in $dir"
        done
        return 1
    fi

    if [[ -n "$listed" ]]; then
        record_error "$DB_SID is already in $ORATAB ($listed). This script does not touch existing databases."
    elif instance_is_running "$DB_SID"; then
        record_error "An instance named $DB_SID is already running. This script does not touch existing databases."
    fi
    for dir in ${used[@]+"${used[@]}"}; do
        record_error "$dir is not empty. It may hold files of another database. This script does not write there."
    done
    if [[ -e "$ORACLE_HOME/dbs/spfile$DB_SID.ora" || -e "$ORACLE_HOME/dbs/init$DB_SID.ora" ]]; then
        record_error "$ORACLE_HOME/dbs already has a parameter file for $DB_SID."
    fi
    DB_STATE="absent"
}

check_database() {
    local redo_mb fra_mb dir
    local -a db_dirs=()

    DB_FILES_NAME=${DB_UNIQUE_NAME^^}
    check_existing_database || return 1

    if ! listener_is_running && port_is_used "$LISTENER_PORT"; then
        record_error "Port $LISTENER_PORT is already used by another program: $(ss -Hltnp "sport = :$LISTENER_PORT" | sed -n 's/.*users:(("\([^"]*\)".*/\1/p' | head -1)."
    fi
    if [[ -f "$ORACLE_HOME/network/admin/listener.ora" ]] && ! listener_ora_is_usable; then
        record_error "$ORACLE_HOME/network/admin/listener.ora exists but has no LISTENER on port $LISTENER_PORT. Add it yourself or correct LISTENER_PORT."
    fi
    check_firewall

    if [[ "$DB_STATE" == "absent" ]]; then
        check_directory DATA_DIR "$DATA_DIR"
        check_directory FRA_DIR "$FRA_DIR"
        [[ "$REDO_COPY_DIR" == "$FRA_DIR" ]] || check_directory REDO_DIR_2 "$REDO_COPY_DIR"
        mapfile -t db_dirs < <(existing_db_dirs)
        for dir in ${db_dirs[@]+"${db_dirs[@]}"}; do
            check_directory "Database directory" "$dir"
        done
        if [[ "$BACKUP" == "yes" && -d "$BACKUP_DIR" ]]; then
            check_directory BACKUP_DIR "$BACKUP_TARGET"
        fi
        redo_mb=$((REDO_SIZE_MB * REDO_GROUPS))
        need_space "$DATA_DIR" "$((DATABASE_NEEDED_MB + redo_mb + ${#PDB_LIST[@]} * 1000))" "data files and redo"
        [[ -n "$REDO_COPY_DIR" ]] && need_space "$REDO_COPY_DIR" "$redo_mb" "second copy of the redo"
        if [[ -n "$FRA_DIR" && "$FRA_SIZE_GB" =~ ^[0-9]+$ ]]; then
            fra_mb=$((FRA_SIZE_GB * 1024))
            [[ "$REDO_COPY_DIR" == "$FRA_DIR" ]] && (( fra_mb < redo_mb + 2048 )) &&
                record_error "FRA_SIZE_GB=$FRA_SIZE_GB is too small. The second copy of the redo alone takes $redo_mb MB there."
            if (( fra_mb > $(df -Pm "$(existing_parent "$FRA_DIR")" | awk 'NR == 2 {print $2}') )); then
                record_error "FRA_SIZE_GB=$FRA_SIZE_GB is larger than the disk of $FRA_DIR."
            fi
            if [[ "$(mount_of "$FRA_DIR")" == "$(mount_of "$DATA_DIR")" ]]; then
                record_warning "DATA_DIR and FRA_DIR are on the same disk. If this disk is lost, the archive logs are lost together with the database."
            fi
        fi
        if [[ "$BACKUP" == "yes" && -d "$BACKUP_DIR" ]]; then
            need_space "$BACKUP_DIR" 3000 "first backup"
            if [[ "$(mount_of "$BACKUP_DIR")" == "$(mount_of "$DATA_DIR")" ]]; then
                record_warning "BACKUP_DIR and DATA_DIR are on the same disk. If this disk is lost, the backups are lost together with the database."
            fi
        fi
        [[ "$(mount_of "$DATA_DIR")" == "/" ]] && record_warning "DATA_DIR $DATA_DIR is on the root file system. If the database fills it, the server stops working too."
    fi

    check_hugepages
    [[ "$AUTOSTART" == "yes" ]] && find_service_files
    [[ "$BACKUP" == "yes" ]] && check_backup_tools
    return 0
}

oracle_scripts_dir() {
    echo "$(getent passwd "$ORACLE_USER" | cut -d: -f6)/scripts"
}

check_backup_tools() {
    local dir

    if ! command -v crontab >/dev/null; then
        record_error "BACKUP=yes needs cron. Install the package cronie."
    elif ! systemctl is-active --quiet crond 2>/dev/null; then
        record_error "BACKUP=yes needs cron, but crond is not running. Run: systemctl enable --now crond"
    fi
    for dir in "$(oracle_scripts_dir)" "$SCRIPT_DIR" "$SETUP_DIR" "$SCRIPT_DIR/../rman_backup"; do
        if [[ -r "$dir/rman_backup.sh" ]]; then
            BACKUP_SOURCE=$(cd "$dir" && pwd)
            return 0
        fi
    done
    record_error "BACKUP=yes, but rman_backup.sh is not next to this script or in $SETUP_DIR."
}

listener_ora_is_usable() {
    awk '{ sub(/#.*/, ""); printf "%s", $0 }' "$ORACLE_HOME/network/admin/listener.ora" | tr -d '[:space:]' |
        grep -iE "(^|\))LISTENER=.*\(PORT=$LISTENER_PORT\)" >/dev/null
}

check_firewall() {
    if systemctl is-active --quiet firewalld 2>/dev/null &&
        ! firewall-cmd --query-port="$LISTENER_PORT/tcp" >/dev/null 2>&1; then
        record_warning "The firewall blocks port $LISTENER_PORT. To allow connections from other servers: firewall-cmd --permanent --add-port=$LISTENER_PORT/tcp && firewall-cmd --reload"
    fi
}

meminfo() {
    awk -v key="$1:" '$1 == key {print $2}' /proc/meminfo
}

hugepages_target() {
    local size_kb needed total unused

    size_kb=$(meminfo Hugepagesize)
    needed=$(( SGA_MB * 1024 / size_kb + 8 ))
    total=$(meminfo HugePages_Total)
    unused=$(( $(meminfo HugePages_Free) - $(meminfo HugePages_Rsvd) ))
    if [[ "$DB_STATE" != "complete" ]] && (( unused < needed )); then
        echo $((total - unused + needed))
    else
        echo "$total"
    fi
}

check_hugepages() {
    local target size_kb other

    [[ "$HUGEPAGES" == "yes" && "$DB_STATE" == "absent" ]] || return 0
    size_kb=$(meminfo Hugepagesize)
    target=$(hugepages_target)
    if (( target * size_kb > $(meminfo MemTotal) * 80 / 100 )); then
        record_error "HugePages for all databases would take $((target * size_kb / 1024)) MB, more than 80% of the memory."
    fi
    other=$(grep -lsE '^[[:space:]]*vm\.nr_hugepages' /etc/sysctl.conf /etc/sysctl.d/*.conf | grep -vx "$HUGEPAGES_FILE")
    if [[ -n "$other" ]]; then
        record_error "vm.nr_hugepages is already set in $(tr '\n' ' ' <<<"$other"). Remove it there or use HUGEPAGES=no."
    fi
}

find_service_files() {
    local dir

    if systemctl cat "$SERVICE_NAME" >/dev/null 2>&1; then
        SERVICE_SOURCE="installed"
        return 0
    fi
    for dir in "$SCRIPT_DIR" "$SETUP_DIR" "$SCRIPT_DIR/../stop_start_scripts/start_with_service_nonrac"; do
        if [[ -r "$dir/db_start.sh" && -r "$dir/db_stop.sh" && -r "$dir/$SERVICE_NAME" ]]; then
            SERVICE_SOURCE=$(cd "$dir" && pwd)
            return 0
        fi
    done
    record_warning "AUTOSTART=yes, but db_start.sh, db_stop.sh and $SERVICE_NAME are not next to this script or in $SETUP_DIR. Only the :Y flag in $ORATAB will be set; the database will not start by itself after a reboot."
}

password_problem() {
    local value=$1

    if (( ${#value} < 8 || ${#value} > 30 )); then
        echo "must be 8 to 30 characters long"
    elif [[ "$value" == *[!A-Za-z0-9_\#.+=:,-]* ]]; then
        echo "may contain only letters, digits and _ # . + = : , -"
    elif [[ ! "$value" =~ [a-z] || ! "$value" =~ [A-Z] || ! "$value" =~ [0-9] ]]; then
        echo "must contain a small letter, a capital letter and a digit"
    fi
}

ask_password() {
    local variable=$1
    local label=$2
    local fallback=$3
    local first second problem

    while true; do
        read -rsp "$label password${fallback:+ (Enter = same as SYS)}: " first </dev/tty || return 1
        echo >/dev/tty
        if [[ -z "$first" && -n "$fallback" ]]; then
            printf -v "$variable" '%s' "$fallback"
            return 0
        fi
        problem=$(password_problem "$first")
        if [[ -n "$problem" ]]; then
            echo "The password $problem." >/dev/tty
            continue
        fi
        read -rsp "$label password again: " second </dev/tty || return 1
        echo >/dev/tty
        if [[ "$first" != "$second" ]]; then
            echo "The two passwords are different." >/dev/tty
            continue
        fi
        printf -v "$variable" '%s' "$first"
        return 0
    done
}

read_passwords() {
    local name problem mode
    local -a lines=()

    if [[ -n "$PASSWORD_FILE" ]]; then
        [[ -r "$PASSWORD_FILE" ]] || fail_start "Password file '$PASSWORD_FILE' cannot be read."
        mode=$(stat -Lc %a "$PASSWORD_FILE")
        [[ "$mode" =~ ^[0-7]?[0-7]00$ ]] || fail_start "Other users can read $PASSWORD_FILE. Run: chmod 600 $PASSWORD_FILE"
        mapfile -t lines < <(tr -d '\r' <"$PASSWORD_FILE")
        SYS_PASSWORD=${lines[0]:-}
        SYSTEM_PASSWORD=${lines[1]:-$SYS_PASSWORD}
        PDB_PASSWORD=${lines[2]:-$SYS_PASSWORD}
        for name in SYS_PASSWORD SYSTEM_PASSWORD PDB_PASSWORD; do
            problem=$(password_problem "${!name}")
            [[ -z "$problem" ]] || fail_start "$name in $PASSWORD_FILE $problem."
        done
        return 0
    fi

    { : </dev/tty; } 2>/dev/null || fail_start "There is no terminal to ask for the passwords. Use --password-file."
    ask_password SYS_PASSWORD "SYS" "" || fail_start "No password was given."
    ask_password SYSTEM_PASSWORD "SYSTEM" "$SYS_PASSWORD" || fail_start "No password was given."
    if (( ${#PDB_LIST[@]} > 0 )); then
        ask_password PDB_PASSWORD "PDBADMIN" "$SYS_PASSWORD" || fail_start "No password was given."
    fi
}

print_plan() {
    local kind id version rest

    title "Plan"
    if wants_software; then
        if [[ "$HOME_STATE" == "absent" ]]; then
            log "Oracle home:   $ORACLE_HOME ($EDITION), from $(basename "$HOME_ZIP")"
            if [[ -n "$RU_LINE" ]]; then
                IFS='|' read -r kind id version rest <<<"$RU_LINE"
                log "Patches:       Release Update $version ($id)"
            fi
            if [[ -n "$OJVM_LINE" ]]; then
                IFS='|' read -r kind id version rest <<<"$OJVM_LINE"
                log "               OJVM $version ($id)"
            fi
        else
            log "Oracle home:   $ORACLE_HOME, already installed ($HOME_VERSION)"
        fi
    fi
    wants_database || return 0
    case "$DB_STATE" in
        absent) log "Database:      create $DB_UNIQUE_NAME" ;;
        created) log "Database:      $DB_UNIQUE_NAME exists (created by this script), the last settings are still to be done" ;;
        complete) log "Database:      $DB_UNIQUE_NAME is already finished, only checked" ;;
    esac
    log "               name $DB_NAME, SID $DB_SID, $([[ "$CDB" == "yes" ]] && echo "CDB, PDBs: ${PDB_LIST[*]:-none}" || echo "non-CDB"), template $DB_TEMPLATE"
    log "Character set: $CHARACTERSET / $NCHARACTERSET"
    log "Data files:    $DATA_DIR/$DB_FILES_NAME (OMF: $OMF)"
    if [[ "$ARCHIVELOG" == "yes" ]]; then
        log "Archive log:   on, $FRA_DIR ($FRA_SIZE_GB GB)"
    else
        log "Archive log:   off"
    fi
    log "Redo:          $REDO_GROUPS groups x $REDO_SIZE_MB MB, second copy: ${REDO_COPY_DIR:-none}"
    log "Memory:        SGA $SGA_MB MB, PGA $PGA_MB MB, HugePages: $HUGEPAGES"
    if [[ "$BACKUP" == "yes" ]]; then
        log "Backup:        $BACKUP_TARGET, every day $BACKUP_DAILY_TIME (kept $BACKUP_KEEP_DAYS days), Wednesday $BACKUP_WEEKLY_TIME (kept $BACKUP_KEEP_WEEKLY_DAYS days)"
    else
        log "Backup:        none"
    fi
    log "Other:         processes $PROCESSES, force logging $FORCE_LOGGING, listener port $LISTENER_PORT, autostart $AUTOSTART${INIT_PARAMS:+, $INIT_PARAMS}"
}

make_dir() {
    local path=$1
    local mode=${2:-755}
    local parent

    [[ -d "$path" ]] && return 0
    parent=$(dirname "$path")
    [[ -d "$parent" ]] || make_dir "$parent" "$mode"
    install -d -m "$mode" -o "$ORACLE_USER" -g "$INSTALL_GROUP" "$path" || stop_now "Directory $path cannot be created."
}

make_dirs_for() {
    local path
    for path in "$@"; do
        [[ -n "$path" ]] || continue
        make_dir "$path"
        if ! oracle_can_write "$path" && is_unused_root_dir "$path"; then
            log "Changing the owner of the empty directory $path from root to $ORACLE_USER:$INSTALL_GROUP..."
            chown "$ORACLE_USER:$INSTALL_GROUP" "$path" && chmod u+rwx "$path"
        fi
        oracle_can_write "$path" || stop_now "$ORACLE_USER cannot write to $path. Run: chown $ORACLE_USER:$INSTALL_GROUP $path"
    done
}

stage_patch() {
    local line=$1
    local kind id version minimum zip path
    local stage="$SETUP_DIR/$STAGE_NAME"

    IFS='|' read -r kind id version minimum zip path <<<"$line"
    if [[ -f "$stage/$id/.complete" && ! "$zip" -nt "$stage/$id/.complete" ]]; then
        log "Patch $id is already extracted."
        return 0
    fi
    log "Extracting $kind $id from $(basename "$zip")..."
    install -d -m 755 -o "$ORACLE_USER" -g "$INSTALL_GROUP" "$stage" "$stage/$id"
    as_oracle unzip -o -q "$zip" "$path/*" -d "$stage/$id" || stop_now "Extracting patch $id from $zip failed."
    as_oracle touch "$stage/$id/.complete"
}

patch_dir() {
    local kind id version minimum zip path
    IFS='|' read -r kind id version minimum zip path <<<"$1"
    echo "$SETUP_DIR/$STAGE_NAME/$id/$path"
}

install_software() {
    local rc
    local -a patches=()
    local -a skip=()

    STEP="Oracle software"
    title "Installing the Oracle software"
    make_dirs_for "$ORACLE_BASE" "$ORACLE_HOME"
    [[ -e "$ORAINST_LOC" ]] || make_dir "$INVENTORY_DIR" 770

    if [[ -n "$RU_LINE" ]]; then
        stage_patch "$RU_LINE"
        patches+=(-applyRU "$(patch_dir "$RU_LINE")")
    fi
    if [[ -n "$OJVM_LINE" ]]; then
        stage_patch "$OJVM_LINE"
        patches+=(-applyOneOffs "$(patch_dir "$OJVM_LINE")")
    fi

    log "Extracting $(basename "$HOME_ZIP") into $ORACLE_HOME..."
    [[ -n "$OPATCH_ZIP" ]] && skip=(-x 'OPatch/*')
    as_oracle unzip -o -q "$HOME_ZIP" -d "$ORACLE_HOME" ${skip[@]+"${skip[@]}"} || stop_now "Extracting $HOME_ZIP failed."
    if [[ -n "$OPATCH_ZIP" ]]; then
        log "Extracting OPatch $OPATCH_ZIP_VERSION..."
        as_oracle unzip -o -q "$OPATCH_ZIP" -d "$ORACLE_HOME" || stop_now "Extracting $OPATCH_ZIP failed."
    fi

    log "Starting runInstaller..."
    run_with_heartbeat "runInstaller" as_oracle "$ORACLE_HOME/runInstaller" -silent -ignorePrereqFailure -waitforcompletion \
        ${patches[@]+"${patches[@]}"} \
        oracle.install.option=INSTALL_DB_SWONLY \
        UNIX_GROUP_NAME="$INSTALL_GROUP" \
        INVENTORY_LOCATION="$INVENTORY_DIR" \
        ORACLE_HOME="$ORACLE_HOME" ORACLE_BASE="$ORACLE_BASE" \
        oracle.install.db.InstallEdition="$EDITION" \
        oracle.install.db.OSDBA_GROUP="$OSDBA" \
        oracle.install.db.OSOPER_GROUP="$OSOPER" \
        oracle.install.db.OSBACKUPDBA_GROUP="$OSBACKUPDBA" \
        oracle.install.db.OSDGDBA_GROUP="$OSDGDBA" \
        oracle.install.db.OSKMDBA_GROUP="$OSKMDBA" \
        oracle.install.db.OSRACDBA_GROUP="$OSRACDBA" \
        oracle.install.db.rootconfig.executeRootScript=false
    rc=$?
    if [[ $rc -ne 0 && $rc -ne 6 ]]; then
        stop_now "runInstaller failed (exit code $rc). See the messages above and the logs in $INVENTORY_DIR/logs or $TMP_DIR/InstallActions*."
    fi
    [[ $rc -eq 6 ]] && log "Exit code 6 means 'finished with warnings'."
    run_root_scripts
    check_software
}

run_root_scripts() {
    STEP="root scripts"
    if [[ ! -e "$ORAINST_LOC" ]]; then
        [[ -x "$INVENTORY_DIR/orainstRoot.sh" ]] || stop_now "$INVENTORY_DIR/orainstRoot.sh does not exist."
        log "Running orainstRoot.sh..."
        "$INVENTORY_DIR/orainstRoot.sh" </dev/null || stop_now "orainstRoot.sh failed."
    fi
    log "Running root.sh..."
    "$ORACLE_HOME/root.sh" -silent </dev/null || stop_now "root.sh failed."
    [[ -u "$ORACLE_HOME/bin/oracle" ]] || stop_now "root.sh ran, but $ORACLE_HOME/bin/oracle does not have the setuid bit."
}

check_software() {
    local line kind id wanted patches missing

    STEP="software check"
    home_in_inventory || stop_now "$ORACLE_HOME is not in the inventory ($INVENTORY_DIR)."
    [[ -s "$ORACLE_HOME/bin/oracle" ]] || stop_now "$ORACLE_HOME/bin/oracle is empty: linking failed."
    missing=$(as_oracle ldd "$ORACLE_HOME/bin/oracle" "$ORACLE_HOME/bin/sqlplus" "$ORACLE_HOME/bin/tnslsnr" 2>/dev/null | awk '/not found/ {print $1}' | sort -u | tr '\n' ' ')
    [[ -z "$missing" ]] || stop_now "The Oracle programs miss these libraries: $missing"
    as_oracle sqlplus -V | grep 'Release 19' >/dev/null || stop_now "sqlplus does not start."
    patches=$(home_patches)
    echo "$patches"
    for line in "$RU_LINE" "$OJVM_LINE"; do
        [[ -n "$line" ]] || continue
        IFS='|' read -r kind id wanted <<<"$line"
        grep -q "^$id;" <<<"$patches" || stop_now "$kind $id is not in the home after the installation."
    done
    read_home_version
    HOME_STATE="ready"
    log "The Oracle home is ready, version $HOME_VERSION."
}

create_listener() {
    local file="$ORACLE_HOME/network/admin/listener.ora"
    local out

    STEP="listener"
    title "Listener"
    if [[ ! -f "$file" ]]; then
        log "Writing $file..."
        as_oracle tee "$file" >/dev/null <<EOF
LISTENER =
  (DESCRIPTION_LIST =
    (DESCRIPTION =
      (ADDRESS = (PROTOCOL = TCP)(HOST = $HOST_FQDN)(PORT = $LISTENER_PORT))
      (ADDRESS = (PROTOCOL = IPC)(KEY = EXTPROC$LISTENER_PORT))
    )
  )
EOF
    fi
    if listener_is_running; then
        log "The listener is already running."
        return 0
    fi
    out=$(as_oracle lsnrctl start LISTENER </dev/null 2>&1)
    if ! listener_is_running; then
        echo "$out"
        stop_now "The listener does not start."
    fi
    log "The listener is running on port $LISTENER_PORT."
}

run_dbca() {
    local -a passwords=("$SYS_PASSWORD" "$SYSTEM_PASSWORD")
    [[ "$CDB" == "yes" && ${#PDB_LIST[@]} -gt 0 ]] && passwords+=("$PDB_PASSWORD")
    printf '%s\n' "${passwords[@]}" | as_oracle dbca "$@"
}

create_database() {
    local rc dbid status
    local template="General_Purpose.dbc"
    local -a options=()
    local -a db_dirs=()

    STEP="database creation"
    title "Creating the database $DB_UNIQUE_NAME"
    make_dirs_for "$DATA_DIR" "$FRA_DIR" "$REDO_COPY_DIR"
    mapfile -t db_dirs < <(existing_db_dirs)
    make_dirs_for ${db_dirs[@]+"${db_dirs[@]}"}
    [[ "$DB_TEMPLATE" == "dwh" ]] && template="Data_Warehouse.dbc"

    if [[ "$CDB" == "yes" ]]; then
        options+=(-createAsContainerDatabase true -useLocalUndoForPDBs true)
        if (( ${#PDB_LIST[@]} > 0 )); then
            options+=(-numberOfPDBs 1 -pdbName "${PDB_LIST[0]}")
        else
            options+=(-numberOfPDBs 0)
        fi
    else
        options+=(-createAsContainerDatabase false)
    fi
    if [[ -n "$FRA_DIR" ]]; then
        options+=(-recoveryAreaDestination "$FRA_DIR" -recoveryAreaSize "$((FRA_SIZE_GB * 1024))")
    else
        options+=(-recoveryAreaDestination NONE)
    fi

    write_state creating
    run_with_heartbeat "dbca" run_dbca -silent -createDatabase \
        -templateName "$template" \
        -gdbName "$DB_NAME${DB_DOMAIN:+.$DB_DOMAIN}" -sid "$DB_SID" \
        -databaseConfigType SI \
        "${options[@]}" \
        -storageType FS -datafileDestination "$DATA_DIR" -useOMF "$([[ "$OMF" == "yes" ]] && echo true || echo false)" \
        -enableArchive "$([[ "$ARCHIVELOG" == "yes" ]] && echo true || echo false)" \
        -redoLogFileSize "$REDO_SIZE_MB" \
        -characterSet "$CHARACTERSET" -nationalCharacterSet "$NCHARACTERSET" \
        -memoryMgmtType AUTO_SGA -totalMemory "$((SGA_MB + PGA_MB))" \
        -initParams "db_unique_name=$DB_UNIQUE_NAME,sga_target=${SGA_MB}MB,pga_aggregate_target=${PGA_MB}MB,processes=$PROCESSES" \
        -sampleSchema false -emConfiguration NONE -ignorePreReqs
    rc=$?
    if [[ $rc -ne 0 && $rc -ne 6 ]]; then
        stop_now "dbca failed (exit code $rc). See the messages above and $ORACLE_BASE/cfgtoollogs/dbca/$DB_UNIQUE_NAME."
    fi
    status=$(sql_value "select status from v\$instance")
    [[ "$status" == "OPEN" ]] || stop_now "dbca finished, but the database is not open: ${status:-no answer}."
    dbid=$(sql_value "select dbid from v\$database") || stop_now "The DBID cannot be read: $dbid"
    write_state created "$dbid"
    DB_STATE="created"
}

create_missing_pdbs() {
    local pdb path out

    for pdb in ${PDB_LIST[@]+"${PDB_LIST[@]}"}; do
        [[ "$(sql_value "select count(*) from v\$pdbs where name='$pdb'")" == "0" ]] || continue
        log "Creating the PDB $pdb..."
        path=""
        if [[ "$OMF" == "no" ]]; then
            path=" file_name_convert=('/pdbseed/','/$pdb/')"
        fi
        out=$(sql_run <<EOF
create pluggable database $pdb admin user pdbadmin identified by "$PDB_PASSWORD"$path;
exit;
EOF
)
        if [[ "$out" == *ORA-* ]]; then
            echo "$out"
            record_error "The PDB $pdb could not be created."
        fi
    done
    (( ${#PDB_LIST[@]} > 0 )) || return 0
    if [[ "$(sql_value "select count(*) from v\$pdbs where name<>'PDB\$SEED' and open_mode<>'READ WRITE'")" != "0" ]]; then
        sql_exec "alter pluggable database all open"
    fi
    for pdb in "${PDB_LIST[@]}"; do
        create_users_tablespace "$pdb"
    done
    sql_exec "alter pluggable database all save state" || record_error "The open state of the PDBs could not be saved."
}

default_tablespace() {
    sql_value "select property_value from database_properties where property_name='DEFAULT_PERMANENT_TABLESPACE'" "$1"
}

create_users_tablespace() {
    local pdb=$1
    local file=""

    [[ "$(default_tablespace "$pdb")" == "SYSTEM" ]] || return 0
    [[ "$OMF" == "no" ]] && file=" '$DATA_DIR/$DB_FILES_NAME/$pdb/users01.dbf'"
    log "Creating the tablespace USERS in $pdb..."
    if [[ "$(sql_value "select count(*) from dba_tablespaces where tablespace_name='USERS'" "$pdb")" == "0" ]]; then
        sql_exec "create tablespace users datafile$file size 5M autoextend on next 1280K maxsize unlimited" "$pdb" ||
            record_error "The tablespace USERS could not be created in $pdb."
    fi
    sql_exec "alter pluggable database default tablespace users" "$pdb" || record_error "USERS could not be made the default tablespace of $pdb."
}

redo_group_is_right() {
    local wanted=1
    local where=""

    if [[ -n "$REDO_COPY_DIR" ]]; then
        wanted=2
        where=" and exists (select 1 from v\$logfile f where f.group#=l.group# and f.member like '$REDO_COPY_DIR/%')"
    fi
    [[ "$(sql_value "select count(*) from v\$log l where group#=$1 and bytes=$REDO_SIZE_MB*1024*1024 and members=$wanted$where")" == "1" ]]
}

redo_group_exists() {
    [[ "$(sql_value "select count(*) from v\$log where group#=$1")" == "1" ]]
}

drop_redo_group() {
    local group=$1
    local try out

    for (( try = 0; try < 60; try++ )); do
        out=$(sql_exec "alter database drop logfile group $group") && return 0
        if [[ "$(sql_value "select status from v\$log where group#=$group")" == "CURRENT" ]]; then
            sql_exec "alter system switch logfile"
        fi
        sql_exec "alter system checkpoint"
        sleep 1
    done
    echo "$out"
    return 1
}

add_redo_group() {
    local group=$1
    local files=""
    local number

    if [[ "$OMF" == "no" ]]; then
        printf -v number '%02d' "$group"
        files=" ('$DATA_DIR/$DB_FILES_NAME/redo$number.log'${REDO_COPY_DIR:+, '$REDO_COPY_DIR/$DB_FILES_NAME/redo${number}b.log'})"
    fi
    sql_exec "alter database add logfile group $group$files size ${REDO_SIZE_MB}M"
}

configure_redo() {
    local group number

    STEP="redo logs"
    log "Setting up $REDO_GROUPS redo groups of $REDO_SIZE_MB MB${REDO_COPY_DIR:+ with a second copy in $REDO_COPY_DIR}..."
    if [[ "$OMF" == "yes" ]]; then
        sql_exec "alter system set db_create_online_log_dest_1='$DATA_DIR' scope=both"
        [[ -n "$REDO_COPY_DIR" ]] && sql_exec "alter system set db_create_online_log_dest_2='$REDO_COPY_DIR' scope=both"
    elif [[ -n "$REDO_COPY_DIR" ]]; then
        make_dirs_for "$REDO_COPY_DIR/$DB_FILES_NAME"
    fi

    for (( group = 1; group <= REDO_GROUPS; group++ )); do
        redo_group_exists "$group" && continue
        add_redo_group "$group" || record_error "Redo group $group could not be added."
    done
    for (( group = 1; group <= REDO_GROUPS; group++ )); do
        redo_group_is_right "$group" && continue
        if [[ "$OMF" == "yes" ]]; then
            drop_redo_group "$group" && add_redo_group "$group" || record_error "Redo group $group could not be rebuilt."
        else
            printf -v number '%02d' "$group"
            sql_exec "alter database add logfile member '$REDO_COPY_DIR/$DB_FILES_NAME/redo${number}b.log' to group $group" ||
                record_error "The second copy of redo group $group could not be added."
        fi
    done
    for (( group = 1; group <= REDO_GROUPS; group++ )); do
        sql_exec "alter system switch logfile"
    done
}

configure_parameters() {
    local item name

    STEP="parameters"
    log "Setting the parameters..."
    if [[ "$FORCE_LOGGING" == "yes" && "$(sql_value "select force_logging from v\$database")" == "NO" ]]; then
        sql_exec "alter database force logging" || record_error "FORCE LOGGING could not be turned on."
    fi
    sql_exec "alter system set local_listener='(ADDRESS=(PROTOCOL=TCP)(HOST=$HOST_FQDN)(PORT=$LISTENER_PORT))' scope=both" ||
        record_error "local_listener could not be set."
    if [[ -n "$CONTROL_FILE_KEEP_DAYS" ]]; then
        sql_exec "alter system set control_file_record_keep_time=$CONTROL_FILE_KEEP_DAYS scope=both" ||
            record_error "control_file_record_keep_time could not be set."
    fi
    if [[ -n "$PASSWORD_LIFE_DAYS" ]]; then
        for name in $(open_containers); do
            sql_exec "alter profile default limit password_life_time $PASSWORD_LIFE_DAYS" "${name#-}" ||
                record_error "PASSWORD_LIFE_TIME could not be set in $name."
        done
    fi
    if [[ -n "$AWR_KEEP_DAYS" ]]; then
        sql_exec "exec dbms_workload_repository.modify_snapshot_settings(retention => $AWR_KEEP_DAYS * 1440)" ||
            record_error "The AWR retention could not be set."
    fi
    for item in ${INIT_PARAMS//;/ }; do
        name=${item%%=*}
        log "  $item"
        sql_exec "alter system set $item scope=spfile" || record_error "The parameter $name could not be set."
    done
}

configure_hugepages() {
    local target try

    [[ "$HUGEPAGES" == "yes" ]] || return 0
    STEP="HugePages"
    target=$(hugepages_target)
    log "HugePages: $(meminfo HugePages_Total) now, $target needed."
    if [[ -f "$HUGEPAGES_FILE" ]] && grep -qx "vm.nr_hugepages = $target" "$HUGEPAGES_FILE" && [[ "$(meminfo HugePages_Total)" == "$target" ]]; then
        return 0
    fi
    echo "vm.nr_hugepages = $target" >"$HUGEPAGES_FILE"
    sysctl -q -p "$HUGEPAGES_FILE"
    for (( try = 0; try < 5 && $(meminfo HugePages_Total) < target; try++ )); do
        [[ $try -eq 0 ]] && log "Only $(meminfo HugePages_Total) could be reserved, emptying the file cache and trying again..."
        sync
        echo 3 >/proc/sys/vm/drop_caches
        echo 1 >/proc/sys/vm/compact_memory 2>/dev/null
        sleep 2
        sysctl -q -p "$HUGEPAGES_FILE"
    done
    if (( $(meminfo HugePages_Total) < target )); then
        record_warning "Only $(meminfo HugePages_Total) of $target HugePages could be reserved. The setting is in $HUGEPAGES_FILE. Reboot the server, then run this script again."
    fi
}

set_oratab_flag() {
    local flag="N"
    [[ "$AUTOSTART" == "yes" ]] && flag="Y"
    if [[ -z "$(oratab_home_of "$DB_SID")" ]]; then
        echo "$DB_SID:$ORACLE_HOME:$flag" >>"$ORATAB"
    else
        sed -i "s|^$DB_SID:\([^:]*\):.*|$DB_SID:\1:$flag|" "$ORATAB"
    fi
}

write_env_file() {
    local dir file

    dir=$(getent passwd "$ORACLE_USER" | cut -d: -f6)
    file="$dir/$DB_SID.env"
    [[ -e "$file" ]] && return 0
    as_oracle tee "$file" >/dev/null <<EOF
export ORACLE_BASE=$ORACLE_BASE
export ORACLE_HOME=$ORACLE_HOME
export ORACLE_SID=$DB_SID
export PATH=\$ORACLE_HOME/bin:\$ORACLE_HOME/OPatch:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin
export LD_LIBRARY_PATH=\$ORACLE_HOME/lib
export CV_ASSUME_DISTID=$CV_ASSUME_DISTID
EOF
    log "Environment file: $file (use it with: . $file)"
}

install_service() {
    local target file

    [[ "$AUTOSTART" == "yes" && -n "$SERVICE_SOURCE" && "$SERVICE_SOURCE" != "installed" ]] || return 0
    STEP="autostart"
    target=$(oracle_scripts_dir)
    log "Installing $SERVICE_NAME from $SERVICE_SOURCE..."
    install -d -m 755 -o "$ORACLE_USER" -g "$INSTALL_GROUP" "$target"
    for file in db_start.sh db_stop.sh "$SERVICE_NAME"; do
        if [[ -e "$target/$file" ]]; then
            log "$target/$file exists, it is not overwritten."
            continue
        fi
        tr -d '\r' <"$SERVICE_SOURCE/$file" >"$target/$file"
        chown "$ORACLE_USER:$INSTALL_GROUP" "$target/$file"
        chmod "$([[ "$file" == *.sh ]] && echo 750 || echo 644)" "$target/$file"
    done
    if [[ "$target" != "/home/oracle/scripts" ]]; then
        record_warning "$SERVICE_NAME expects the scripts in /home/oracle/scripts, but they are in $target. Correct ExecStart and ExecStop."
    fi
    install -m 644 "$target/$SERVICE_NAME" "/etc/systemd/system/$SERVICE_NAME"
    systemctl daemon-reload
    systemctl enable "$SERVICE_NAME" || record_error "$SERVICE_NAME could not be enabled."
}

others_waiting_for_autostart() {
    local sid
    while IFS= read -r sid; do
        [[ "$sid" == "$DB_SID" ]] && continue
        instance_is_running "$sid" || echo "$sid"
    done < <(awk -F: '$1 !~ /^[[:space:]]*(#|\*|\+|$)/ && toupper(substr($3, 1, 1)) == "Y" {print $1}' "$ORATAB")
}

restart_database() {
    local out others

    STEP="restart"
    log "Restarting the database so that every setting takes effect..."
    out=$(sql_run <<<"shutdown immediate")
    if instance_is_running "$DB_SID"; then
        echo "$out"
        stop_now "The database could not be stopped."
    fi
    configure_hugepages
    STEP="restart"
    if [[ "$AUTOSTART" == "yes" ]] && systemctl is-enabled --quiet "$SERVICE_NAME" 2>/dev/null && ! systemctl is-active --quiet "$SERVICE_NAME"; then
        others=$(others_waiting_for_autostart)
        if [[ -z "$others" ]]; then
            log "Starting it with $SERVICE_NAME..."
            if [[ "$(pgrep -fc '^ora_pmon_')" == "0" ]]; then
                as_oracle lsnrctl stop LISTENER >/dev/null 2>&1
            fi
            systemctl start "$SERVICE_NAME" || record_error "$SERVICE_NAME could not be started."
        else
            record_warning "$SERVICE_NAME is not started now, because it would also start: $(tr '\n' ' ' <<<"$others"). It works from the next reboot on."
        fi
    fi
    if [[ "$(sql_value "select status from v\$instance")" != "OPEN" ]]; then
        out=$(sql_run <<<"startup")
        if [[ "$(sql_value "select status from v\$instance")" != "OPEN" ]]; then
            echo "$out"
            stop_now "The database does not open after the restart."
        fi
    fi
    if ! listener_is_running; then
        as_oracle lsnrctl start LISTENER </dev/null >/dev/null 2>&1
    fi
    sql_exec "alter system register"
}

open_containers() {
    if [[ "$CDB" == "yes" ]]; then
        sql_value "select name from v\$containers where open_mode='READ WRITE' order by con_id"
    else
        echo "-"
    fi
}

run_datapatch() {
    STEP="datapatch"
    [[ "$HOME_VERSION" == "19.3" ]] && return 0
    log "Running datapatch (the SQL part of the patches)..."
    ( cd "$ORACLE_HOME/OPatch" && run_with_heartbeat "datapatch" as_oracle ./datapatch -verbose ) || record_error "datapatch failed. See $ORACLE_BASE/cfgtoollogs/sqlpatch."
}

run_utlrp() {
    local name

    STEP="utlrp"
    for name in $(open_containers); do
        log "Recompiling invalid objects$([[ "$name" != "-" ]] && echo " in $name")..."
        sql_run >/dev/null <<EOF
$([[ "$name" != "-" ]] && echo "alter session set container=\"$name\";")
@?/rdbms/admin/utlrp.sql
exit;
EOF
    done
}

finish_database() {
    title "Finishing the database $DB_UNIQUE_NAME"
    [[ "$CDB" == "yes" ]] && create_missing_pdbs
    configure_redo
    configure_parameters
    set_oratab_flag
    write_env_file
    install_service
    restart_database
    run_datapatch
    run_utlrp
    [[ "$BACKUP" == "yes" ]] && setup_backup
}

files_without_backup() {
    sql_value "select count(*) from v\$datafile d where not exists (select 1 from v\$backup_datafile b where b.file#=d.file# and b.incremental_level=0)"
}

backup_cron_lines() {
    local command

    command="$(oracle_scripts_dir)/rman_backup.sh $(oracle_scripts_dir)/config/$DB_SID.cfg"
    echo "${BACKUP_DAILY_TIME#*:} ${BACKUP_DAILY_TIME%:*} * * * $command daily"
    echo "${BACKUP_WEEKLY_TIME#*:} ${BACKUP_WEEKLY_TIME%:*} * * 3 $command weekly"
    echo "20 * * * * $command arch"
}

oracle_crontab() {
    crontab -u "$ORACLE_USER" -l 2>/dev/null
}

setup_backup() {
    local target config channels=2

    STEP="backup"
    title "Backup"
    target=$(oracle_scripts_dir)
    config="$target/config/$DB_SID.cfg"
    make_dirs_for "$target" "$target/config" "$target/log"
    if [[ ! -d "$BACKUP_TARGET" ]] && ! as_oracle mkdir -m 750 "$BACKUP_TARGET" 2>/dev/null; then
        install -d -m 750 -o "$ORACLE_USER" -g "$INSTALL_GROUP" "$BACKUP_TARGET" || stop_now "$BACKUP_TARGET cannot be created."
    fi
    make_dirs_for "$BACKUP_TARGET"

    if [[ "$BACKUP_SOURCE" != "$target" ]]; then
        tr -d '\r' <"$BACKUP_SOURCE/rman_backup.sh" >"$target/rman_backup.sh"
        chown "$ORACLE_USER:$INSTALL_GROUP" "$target/rman_backup.sh"
        chmod 750 "$target/rman_backup.sh"
    fi
    if [[ -e "$config" ]]; then
        log "$config exists, it is not overwritten."
    else
        [[ "$EDITION" == "SE2" ]] && channels=1
        as_oracle tee "$config" >/dev/null <<EOF
ORACLE_SID=$DB_SID
ORACLE_BASE=$ORACLE_BASE
ORACLE_HOME=$ORACLE_HOME
BACKUP_LOC=$BACKUP_TARGET
LOG_DIR=$target/log
PARALLELISM=$channels
PITR_RET=$BACKUP_KEEP_DAYS
WEEKLY_RET=$BACKUP_KEEP_WEEKLY_DAYS
ARCH_LOCAL_RET=2
LOG_RET=30
L0_DAY=7
LOCK_WAIT_MIN=360
ARCH_DELETION_POLICY="BACKED UP 1 TIMES TO DEVICE TYPE DISK"
EOF
    fi

    if [[ "$(files_without_backup)" != "0" ]]; then
        log "Taking the first full backup into $BACKUP_TARGET..."
        if ! run_with_heartbeat "The backup" as_oracle "$target/rman_backup.sh" "$config" l0; then
            record_error "The first backup failed. See $target/log."
            return 1
        fi
    fi
    if ! oracle_crontab | grep -F "$config " >/dev/null; then
        { oracle_crontab; backup_cron_lines; } | crontab -u "$ORACLE_USER" - || record_error "The backup could not be added to the crontab of $ORACLE_USER."
    fi
}

compare() {
    local label=$1
    local wanted=$2
    local actual=${3//$'\n'/ }
    local result="OK"

    if [[ "${wanted^^}" != "${actual^^}" ]]; then
        result="DIFFERENT"
        ERRORS+=("$label is '$actual', wanted '$wanted'.")
    fi
    printf '%-22s %-34s %-34s %s\n' "$label" "$wanted" "${actual:--}" "$result"
}

parameter_mb() {
    sql_value "select round(to_number(value)/1048576) from v\$parameter where name='$1'"
}

verify_database() {
    local name pdb wanted item actual missing used

    STEP="verification"
    title "Result"
    printf '%-22s %-34s %-34s %s\n' "SETTING" "WANTED" "ACTUAL" ""
    compare "Edition" "$EDITION" "$(sql_value "select edition from v\$instance")"
    compare "DB name" "$DB_NAME" "$(sql_value "select name from v\$database")"
    compare "DB unique name" "$DB_UNIQUE_NAME" "$(sql_value "select db_unique_name from v\$database")"
    [[ -n "$DB_DOMAIN" ]] && compare "DB domain" "$DB_DOMAIN" "$(sql_value "select value from v\$parameter where name='db_domain'")"
    compare "CDB" "$CDB" "$(sql_value "select cdb from v\$database")"
    for pdb in ${PDB_LIST[@]+"${PDB_LIST[@]}"}; do
        actual="does not exist"
        [[ "$(sql_value "select count(*) from v\$pdbs where name='$pdb'")" == "1" ]] &&
            actual="$(sql_value "select open_mode||decode(restricted,'YES',' RESTRICTED') from v\$pdbs where name='$pdb'"), $(default_tablespace "$pdb")"
        compare "PDB $pdb" "READ WRITE, USERS" "$actual"
    done
    compare "Character set" "$CHARACTERSET" "$(sql_value "select value from nls_database_parameters where parameter='NLS_CHARACTERSET'")"
    compare "National char. set" "$NCHARACTERSET" "$(sql_value "select value from nls_database_parameters where parameter='NLS_NCHAR_CHARACTERSET'")"
    compare "Star transformation" "$([[ "$DB_TEMPLATE" == "dwh" ]] && echo TRUE || echo FALSE)" "$(sql_value "select value from v\$parameter where name='star_transformation_enabled'")"
    compare "Files outside data dir" "0" "$(sql_value "select count(*) from (select name from v\$datafile union all select name from v\$tempfile) where name not like '$DATA_DIR/%'")"
    compare "OMF" "$([[ "$OMF" == "yes" ]] && echo "$DATA_DIR" || echo off)" "$(sql_value "select nvl(value,'off') from v\$parameter where name='db_create_file_dest'")"
    compare "Archive log" "$([[ "$ARCHIVELOG" == "yes" ]] && echo ARCHIVELOG || echo NOARCHIVELOG)" "$(sql_value "select log_mode from v\$database")"
    compare "FRA" "${FRA_DIR:-off}" "$(sql_value "select nvl(value,'off') from v\$parameter where name='db_recovery_file_dest'")"
    [[ -n "$FRA_DIR" ]] && compare "FRA size (MB)" "$((FRA_SIZE_GB * 1024))" "$(parameter_mb db_recovery_file_dest_size)"
    compare "Force logging" "$FORCE_LOGGING" "$(sql_value "select force_logging from v\$database")"
    compare "Redo" "$REDO_GROUPS x $REDO_SIZE_MB MB x $([[ -n "$REDO_COPY_DIR" ]] && echo 2 || echo 1)" \
        "$(sql_value "select count(*)||' x '||max(bytes)/1048576||' MB x '||min(members) from v\$log having min(bytes)=max(bytes)")"
    compare "Broken redo files" "0" "$(sql_value "select count(*) from v\$logfile where status in ('INVALID','STALE','DELETED')")"
    compare "SGA (MB)" "$SGA_MB" "$(parameter_mb sga_target)"
    compare "PGA (MB)" "$PGA_MB" "$(parameter_mb pga_aggregate_target)"
    compare "Processes" "$PROCESSES" "$(sql_value "select value from v\$parameter where name='processes'")"
    for item in ${INIT_PARAMS//;/ }; do
        name=${item%%=*}
        wanted=${item#*=}
        wanted=${wanted#\'}
        wanted=${wanted%\'}
        actual=$(sql_value "select value||'|'||display_value from v\$parameter where name='$name'")
        [[ "${actual#*|}" == "${wanted^^}" ]] && actual=${wanted^^} || actual=${actual%%|*}
        compare "$name" "$wanted" "$actual"
    done
    if [[ "$HUGEPAGES" == "yes" ]]; then
        used=$(sql_value "select value from v\$parameter where name='use_large_pages'")
        actual=$(( ($(meminfo HugePages_Total) - $(meminfo HugePages_Free) + $(meminfo HugePages_Rsvd)) * $(meminfo Hugepagesize) / 1024 ))
        compare "SGA in HugePages" "yes" "$([[ "$used" != "FALSE" ]] && (( actual >= SGA_MB )) && echo yes || echo "no ($actual MB used)")"
    fi
    if [[ -n "$PASSWORD_LIFE_DAYS" ]]; then
        for name in $(open_containers); do
            compare "Password life${name:+ }${name#-}" "$PASSWORD_LIFE_DAYS" \
                "$(sql_value "select limit from dba_profiles where profile='DEFAULT' and resource_name='PASSWORD_LIFE_TIME'" "${name#-}")"
        done
    fi
    [[ -n "$AWR_KEEP_DAYS" ]] && compare "AWR retention (days)" "$AWR_KEEP_DAYS" \
        "$(sql_value "select extract(day from retention) from dba_hist_wr_control where dbid=(select dbid from v\$database)")"
    [[ -n "$CONTROL_FILE_KEEP_DAYS" ]] && compare "Control file keep time" "$CONTROL_FILE_KEEP_DAYS" \
        "$(sql_value "select value from v\$parameter where name='control_file_record_keep_time'")"
    if [[ "$BACKUP" == "yes" ]]; then
        compare "Files without backup" "0" "$(files_without_backup)"
        compare "Backup jobs in cron" "3" "$(oracle_crontab | grep -cF "/config/$DB_SID.cfg ")"
    fi
    wait_for_service
    compare "Listener service" "$DB_UNIQUE_NAME READY" "$(listener_status)"
    compare "$ORATAB" "$([[ "$AUTOSTART" == "yes" ]] && echo Y || echo N)" "$(awk -F: -v sid="$DB_SID" '$1 == sid {print substr($3, 1, 1); exit}' "$ORATAB")"
    if [[ "$AUTOSTART" == "yes" && -n "$SERVICE_SOURCE" ]]; then
        compare "$SERVICE_NAME" "enabled" "$(systemctl is-enabled "$SERVICE_NAME" 2>/dev/null)"
    fi
    verify_sql_patches
    compare "Invalid objects" "0" "$(sql_value "select count(*) from $([[ "$CDB" == "yes" ]] && echo cdb_objects || echo dba_objects) where status='INVALID'")"
    compare "Invalid components" "0" "$(sql_value "select count(*) from $([[ "$CDB" == "yes" ]] && echo cdb_registry || echo dba_registry) where status not in ('VALID','OPTION OFF')")"
}

listener_status() {
    as_oracle lsnrctl status LISTENER 2>/dev/null | awk -v name="$DB_UNIQUE_NAME${DB_DOMAIN:+.$DB_DOMAIN}" -v short="$DB_UNIQUE_NAME" -v sid="$DB_SID" '
        /^Service / {match($0, /"[^"]*"/); service = substr($0, RSTART + 1, RLENGTH - 2)}
        /Instance / && toupper(service) == toupper(name) && toupper($0) ~ "\"" toupper(sid) "\"" && /READY/ {print short " READY"; exit}'
}

wait_for_service() {
    local try
    for (( try = 0; try < 15; try++ )); do
        [[ -n "$(listener_status)" ]] && return 0
        sleep 2
    done
}

verify_sql_patches() {
    local id description kind missing

    [[ "$HOME_VERSION" == "19.3" ]] && return 0
    while IFS=';' read -r id description <&4; do
        kind=$(classify_description "$description")
        [[ "$kind" == "OTHER" ]] && continue
        missing=$(sql_value "select c.name from v\$containers c where c.open_mode='READ WRITE' and not exists (select 1 from (select con_id, patch_id, action, status, row_number() over (partition by con_id, patch_id order by action_time desc) rn from cdb_registry_sqlpatch) r where r.rn=1 and r.con_id=c.con_id and r.patch_id=$id and r.action='APPLY' and r.status='SUCCESS') order by c.con_id")
        compare "$kind $id in SQL" "SUCCESS" "$([[ -z "$missing" ]] && echo SUCCESS || tr '\n' ' ' <<<"missing in $missing")"
    done 4< <(home_patches)
}

print_summary() {
    local message

    SUMMARY_DONE="yes"
    title "Summary"
    if (( ${#WARNINGS[@]} > 0 )); then
        log "Warnings: ${#WARNINGS[@]}"
        for message in "${WARNINGS[@]}"; do
            log "  - $message"
        done
    fi
    if (( ${#ERRORS[@]} > 0 )); then
        log "Errors: ${#ERRORS[@]}"
        for message in "${ERRORS[@]}"; do
            log "  - $message"
        done
    else
        log "No errors."
    fi
    [[ -n "$LOG_FILE" ]] && log "Log file: $LOG_FILE"
}

on_exit() {
    local rc=$?
    local waited=0

    trap '' INT TERM
    if [[ -n "$STEP" ]]; then
        log "The script stopped during this step: $STEP."
        (( ${#ERRORS[@]} > 0 )) || record_error "The script was interrupted during this step: $STEP."
        rc=1
    fi
    [[ "$SUMMARY_DONE" == "yes" || -z "$TEE_PID" ]] || print_summary
    if [[ -n "$TEE_PID" ]]; then
        exec >&- 2>&-
        while kill -0 "$TEE_PID" 2>/dev/null && (( waited < 20 )); do
            sleep 0.1
            waited=$((waited + 1))
        done
    fi
    exit "$rc"
}

start_logging() {
    mkdir -p "$LOG_DIR" || fail_start "Log directory $LOG_DIR cannot be created."
    LOG_FILE="$LOG_DIR/oracle_install_$(date +%Y%m%d_%H%M%S).log"
    touch "$LOG_FILE" || fail_start "Log file $LOG_FILE cannot be written."
    chmod 640 "$LOG_FILE"
    exec > >(trap '' HUP INT TERM; exec tee -a "$LOG_FILE" 9<&-) 2>&1
    TEE_PID=$!
}

need_passwords() {
    local pdb

    wants_database || return 1
    [[ "$DB_STATE" == "absent" ]] && return 0
    [[ "$DB_STATE" == "created" ]] || return 1
    for pdb in ${PDB_LIST[@]+"${PDB_LIST[@]}"}; do
        [[ "$(sql_value "select count(*) from v\$pdbs where name='$pdb'")" == "1" ]] || return 0
    done
    return 1
}

main() {
    local command

    parse_arguments "$@"
    [[ "$(id -u)" -eq 0 ]] || fail_start "Run this script as root."
    for command in rpm runuser flock pgrep awk ss findmnt getent; do
        command -v "$command" >/dev/null || fail_start "Command '$command' is not installed."
    done
    command -v unzip >/dev/null || fail_start "Command 'unzip' is not installed. Install it with: dnf -y install unzip"
    exec 9>"$LOCK_FILE"
    flock -n 9 || fail_start "Another oracle_install.sh is running."

    trap on_exit EXIT
    trap 'exit 1' INT TERM
    start_logging
    title "oracle_install.sh $SCRIPT_VERSION$([[ "$ANALYZE_ONLY" == "yes" ]] && echo " - ANALYZE, nothing is changed")"
    log "Config: $CONFIG_FILE, part: $ONLY"

    check_software_settings
    wants_database && check_database_settings
    check_operating_system
    if [[ -n "$OS_MAJOR" ]] && id "$ORACLE_USER" >/dev/null 2>&1; then
        setup_env
        check_home
        wants_database && [[ -n "$DB_NAME" ]] && check_database
    fi
    check_space

    if (( ${#ERRORS[@]} > 0 )); then
        print_summary
        log "Nothing was changed. Solve the errors and run the script again."
        exit 2
    fi
    print_plan
    if [[ "$ANALYZE_ONLY" == "yes" ]]; then
        print_summary
        exit 0
    fi

    if need_passwords; then
        STEP="passwords"
        read_passwords
        STEP=""
    fi
    trap '' HUP

    if wants_software; then
        case "$HOME_STATE" in
            absent) install_software ;;
            root_pending) run_root_scripts; check_software ;;
        esac
    fi
    if wants_database; then
        if [[ "$DB_STATE" != "complete" ]]; then
            create_listener
            [[ "$DB_STATE" == "absent" ]] && create_database
            finish_database
        fi
        verify_database
        if (( ${#ERRORS[@]} == 0 )) && [[ "$DB_STATE" == "created" ]]; then
            write_state complete "$(sql_value "select dbid from v\$database")"
        fi
    fi

    STEP=""
    print_summary
    (( ${#ERRORS[@]} == 0 )) || exit 1
    exit 0
}

main "$@"
