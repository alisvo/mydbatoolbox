#!/usr/bin/env bash
set -uo pipefail

ORACLE_USER="oracle"
ORATAB="/etc/oratab"
SETUP_DIR=""
LOG_DIR=""

CONTROL_METHOD="auto"
ORACLE_SERVICE="oracle-db.service"
DB_START_TIMEOUT=300

RU_PATCH_ID=""
OJVM_PATCH_ID=""
ONEOFF_PATCH_IDS=""
ROLLBACK_PATCH_IDS=""

LISTENER_NAMES=""
DG_PREPARE="yes"
STANDBY_OPEN_MODE="previous"
STANDBY_START_APPLY="yes"
DGMGRL_TIMEOUT=180
BROKER_READY_TIMEOUT=120

START_AFTER_FAILED_PATCH="if_intact"
UTLRP_WHEN_NOTHING_TO_PATCH="yes"

SCRIPT_VERSION="5.2.0"
BASE_PATH=$PATH
ORIG_TNS_ADMIN=${TNS_ADMIN:-}
ANALYZE_ONLY="no"
ONLY_HOME=""
NEW_HOME=""
PREPARE_ONLY="no"
SWITCH_BACK_HOME=""
HOME_MARKER=".oracle_patch_home"
MOVED_FROM=""
MOVE_STAMP=""
IMAGE_DIR=""
SKIP_SQL="no"
CONTROL=""
STAGE_NAME=".oracle_patch_stage"
LOG_FILE=""
TEE_PID=""
SUMMARY_DONE="no"
STOPPED_HOME=""
SERVICE_STOPPED="no"
SERVICE_RESTARTED="no"
DECIDED=""
DECIDED_ROLLBACK=""
declare -a DECIDED_ONEOFFS=()
OPATCH_ZIP=""
OPATCH_ZIP_VERSION=""
DETACH=""
declare -a ERRORS=()
declare -a WARNINGS=()
declare -a UNIQUE_HOMES=()
declare -a HOMES_TO_PATCH=()
declare -a PATCHED_HOMES=()
declare -a FAILED_HOMES=()
declare -a PARTIAL_HOMES=()
declare -a RESTARTED_HOMES=()
declare -a STAGE_DIRS=()
declare -a MOVED_FILES=()
declare -A DAMAGED_HOMES=()
declare -A SETUP_SCAN=()
declare -A PLAN=()
declare -A HOME_LISTENERS=()
declare -A HOME_TNS_ADMIN=()
declare -A DB_WAS=()
declare -A DB_ROLE=()
declare -A DB_OPEN_MODE=()
declare -A DB_UNQ=()
declare -A DB_BROKER=()
declare -A DB_MRP=()
declare -A DB_PDBS=()
declare -A DB_INVALID=()
declare -A DG_BROKER_OFF=()
declare -A DG_DEFERRED=()

usage() {
    cat <<'EOF'
Usage: oracle_patch.sh [options]

  --analyze              check everything and prepare the patch files, change nothing
  --config FILE          read settings from FILE (same names as at the top of the script)
  --control METHOD       auto, systemd or sqlplus
  --service UNIT         systemd unit that stops and starts the listener and the databases
  --home ORACLE_HOME     patch only this home
  --ru PATCH_ID          use this Release Update instead of the newest one
  --ojvm PATCH_ID|none   use this OJVM patch, or leave OJVM out
  --oneoff IDS|none      install only these one-off patches (comma separated), or none
  --rollback IDS         roll back these installed one-off patches (comma separated)
  --new-home DIR         out-of-place: copy the home to DIR, patch DIR, move the databases to it
  --prepare              with --new-home: only create and patch DIR, stop nothing
  --switch-back DIR      move the databases back to the older home DIR
  --help                 show this text

Exit codes: 0 = no errors, 1 = finished with errors, 2 = could not start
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
    echo "ERROR: $1" >&2
    exit 2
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
    if [[ "$(id -u)" -eq 0 ]]; then
        $DETACH runuser -u "$ORACLE_USER" -- env "PATH=$PATH" "$@" 9<&-
    else
        $DETACH "$@" 9<&-
    fi
}

setup_env() {
    local sid=$1
    local oh=$2

    export ORACLE_HOME=$oh
    export PATH=$ORACLE_HOME/bin:/usr/local/bin:/usr/bin:/bin:$BASE_PATH

    if [[ -x "$ORACLE_HOME/bin/orabase" ]]; then
        ORACLE_BASE=$(as_oracle "$ORACLE_HOME/bin/orabase")
        export ORACLE_BASE
    fi
    export LD_LIBRARY_PATH=$ORACLE_HOME/lib:/usr/lib:/lib

    if [[ -n "${HOME_TNS_ADMIN[$oh]:-}" ]]; then
        export TNS_ADMIN=${HOME_TNS_ADMIN[$oh]}
    elif [[ -n "$ORIG_TNS_ADMIN" ]]; then
        export TNS_ADMIN=$ORIG_TNS_ADMIN
    else
        unset TNS_ADMIN
    fi

    if [[ -n "$sid" ]]; then
        export ORACLE_SID=$sid
    fi
}

oratab_entries() {
    awk -F: '$1 !~ /^[[:space:]]*(#|\*|\+|$)/ && $2 != "" {
        home = $2
        sub(/\/+$/, "", home)
        print $1 "|" home "|" toupper(substr($3, 1, 1))
    }' "$ORATAB"
}

homes_from_oratab() {
    oratab_entries | awk -F'|' '$3 == "Y" {print $2}' | sort -u
}

sids_for_home() {
    oratab_entries | awk -F'|' -v oh="$1" '$2 == oh && $3 == "Y" {print $1}'
}

warn_unlisted_instances() {
    local pid name sid exe oh

    while read -r pid name; do
        sid=${name#ora_pmon_}
        exe=$(readlink "/proc/$pid/exe" 2>/dev/null)
        oh=${exe%/bin/oracle*}
        [[ -n "$oh" ]] || oh=$(oratab_entries | awk -F'|' -v sid="$sid" '$1 == sid {print $2; exit}')
        if [[ -z "$oh" ]] || ! in_list "$oh" ${UNIQUE_HOMES[@]+"${UNIQUE_HOMES[@]}"}; then
            record_warning "Instance $sid is running${oh:+ from $oh}, but it has no ':Y' line in $ORATAB. This script does NOT patch it."
        fi
    done < <(pgrep -af '^ora_pmon_' 2>/dev/null)
}

running_sids_of_home() {
    local oh=$1
    local pid name sid exe

    while read -r pid name; do
        sid=${name#ora_pmon_}
        exe=$(readlink "/proc/$pid/exe" 2>/dev/null)
        if [[ -n "$exe" ]]; then
            [[ "$exe" == "$oh/bin/oracle"* ]] && echo "$sid"
        elif grep -qF "$sid|$oh|" <<<"$(oratab_entries)"; then
            echo "$sid"
        fi
    done < <(pgrep -af '^ora_pmon_' 2>/dev/null)
}

listener_is_running() {
    local oh=$1
    local name=${2:-}
    pgrep -f "^${oh}/bin/tnslsnr ${name}${name:+( |\$)}" >/dev/null 2>&1
}

home_is_running() {
    local oh=$1
    local sid
    local running=1

    for sid in $(running_sids_of_home "$oh"); do
        log "Instance $sid is still running from $oh."
        running=0
    done

    if listener_is_running "$oh"; then
        log "A listener is still running from $oh."
        running=0
    fi

    return $running
}

get_db_status() {
    local sid=$1
    local oh=$2
    setup_env "$sid" "$oh"

    local status
    status=$(as_oracle sqlplus -S -L / as sysdba 2>&1 <<EOF
set heading off feedback off pagesize 0 linesize 100
select status from v\$instance;
exit;
EOF
)

    status=$(echo "$status" | xargs 2>/dev/null)

    if [[ "$status" == *"Connected to an idle instance"* || "$status" == *"ORA-01034"* || "$status" == *"ORA-01081"* || -z "$status" ]]; then
        echo "DOWN"
    elif [[ "$status" == "OPEN" || "$status" == "MOUNTED" || "$status" == "STARTED" ]]; then
        echo "$status"
    else
        echo "ERROR: $status"
    fi
}

get_db_role() {
    local sid=$1
    local oh=$2
    setup_env "$sid" "$oh"

    local role
    role=$(as_oracle sqlplus -S -L / as sysdba 2>&1 <<EOF
set heading off feedback off pagesize 0 linesize 100
select database_role from v\$database;
exit;
EOF
)
    echo "$role" | xargs 2>/dev/null
}

sql_value() {
    local sid=$1
    local oh=$2
    local query=$3
    local out

    setup_env "$sid" "$oh"
    out=$(as_oracle sqlplus -S -L / as sysdba 2>&1 <<EOF
set heading off feedback off pagesize 0 linesize 300 trimspool on
$query;
exit;
EOF
)
    out=$(tr '\n' ' ' <<<"$out" | sed -e 's/[[:space:]]\{1,\}/ /g' -e 's/^ //' -e 's/ $//')
    echo "$out"
    [[ "$out" != *ORA-* && "$out" != *SP2-* ]]
}

sql_exec() {
    local sid=$1
    local oh=$2
    local statement=$3
    local out

    setup_env "$sid" "$oh"
    out=$(as_oracle sqlplus -S -L / as sysdba 2>&1 <<EOF
$statement;
exit;
EOF
)
    [[ -n "$out" ]] && echo "$out"
    [[ "$out" != *ORA-* && "$out" != *SP2-* ]]
}

wait_for_db() {
    local sid=$1
    local oh=$2
    local wanted=$3
    local timeout=$4
    local waited=0
    local status

    while true; do
        status=$(get_db_status "$sid" "$oh")
        if [[ " $wanted " == *" $status "* ]] || (( waited >= timeout )); then
            break
        fi
        sleep 10
        waited=$((waited + 10))
    done

    echo "$status"
}

dg_cmd() {
    local sid=$1
    local oh=$2
    local command=$3

    setup_env "$sid" "$oh"
    as_oracle timeout "$DGMGRL_TIMEOUT" dgmgrl -silent / "$command" 2>&1
}

broker_state() {
    local sid=$1
    local oh=$2
    local unq=$3

    dg_cmd "$sid" "$oh" "show database $unq" \
        | sed -n 's/^[[:space:]]*Intended State:[[:space:]]*//p' | head -1 | tr -d '[:space:]'
}

broker_wait_ready() {
    local sid=$1
    local oh=$2
    local unq=$3
    local waited=0
    local out

    while true; do
        out=$(dg_cmd "$sid" "$oh" "show database $unq")
        if [[ "$out" == *"Intended State:"* && "$out" != *ORA-* ]]; then
            log "[$sid] The broker is ready."
            return 0
        fi
        if (( waited >= BROKER_READY_TIMEOUT )); then
            log "[$sid] The broker reports a problem after ${waited}s. Continuing."
            return 1
        fi
        (( waited == 0 )) && log "[$sid] Waiting until the broker is ready (up to ${BROKER_READY_TIMEOUT}s)..."
        sleep 10
        waited=$((waited + 10))
    done
}

broker_set_state() {
    local sid=$1
    local oh=$2
    local unq=$3
    local state=$4
    local out current attempt

    [[ "$state" == *-ON ]] && broker_wait_ready "$sid" "$oh" "$unq"

    for attempt in 1 2 3 4 5 6; do
        log "[$sid] DGMGRL: edit database $unq set state='$state'"
        out=$(dg_cmd "$sid" "$oh" "edit database $unq set state='$state'")
        [[ -n "$out" ]] && echo "$out"
        current=$(broker_state "$sid" "$oh" "$unq")
        [[ "$current" == "$state" ]] && break
        [[ "$state" == *-ON ]] || break
        sleep 10
    done
    log "[$sid] Intended state is now: ${current:-unknown}"
    [[ "$current" == "$state" ]]
}

mrp_is_running() {
    local sid=$1
    local oh=$2
    local count

    count=$(sql_value "$sid" "$oh" "select count(*) from v\$managed_standby where process like 'MRP%'") || return 1
    [[ "$count" =~ ^[0-9]+$ && "$count" -gt 0 ]]
}

proc_env() {
    local pid=$1
    local name=$2
    tr '\0' '\n' 2>/dev/null < "/proc/$pid/environ" | sed -n "s/^${name}=//p" | head -1
}

detect_home_env() {
    local oh=$1
    local pid name sid
    local tns=""
    local listeners=""

    while read -r pid _ name _; do
        [[ -n "${name:-}" && "$name" != -* ]] || continue
        listeners+="$name "
        [[ -z "$tns" ]] && tns=$(proc_env "$pid" TNS_ADMIN)
    done < <(pgrep -af "^${oh}/bin/tnslsnr " 2>/dev/null)

    for sid in $(sids_for_home "$oh"); do
        [[ -n "$tns" ]] && break
        pid=$(pgrep -f "^ora_pmon_${sid}\$" 2>/dev/null | head -1)
        [[ -n "$pid" ]] && tns=$(proc_env "$pid" TNS_ADMIN)
    done

    [[ -n "$LISTENER_NAMES" ]] && listeners="$LISTENER_NAMES"
    HOME_LISTENERS[$oh]="${listeners% }"
    HOME_TNS_ADMIN[$oh]="$tns"
}

capture_db_state() {
    local sid=$1
    local oh=$2
    local status

    status=$(get_db_status "$sid" "$oh")
    DB_WAS[$sid]="$status"

    if [[ "$status" != "OPEN" && "$status" != "MOUNTED" ]]; then
        log "[$sid] status=$status"
        return 0
    fi

    DB_ROLE[$sid]=$(get_db_role "$sid" "$oh")
    DB_OPEN_MODE[$sid]=$(sql_value "$sid" "$oh" "select open_mode from v\$database")
    DB_UNQ[$sid]=$(sql_value "$sid" "$oh" "select db_unique_name from v\$database")
    DB_BROKER[$sid]=$(sql_value "$sid" "$oh" "select upper(value) from v\$parameter where name='dg_broker_start'")

    if [[ "$status" == "OPEN" ]]; then
        DB_PDBS[$sid]=$(sql_value "$sid" "$oh" "select name||':'||replace(open_mode,' ','_') from v\$pdbs where name<>'PDB\$SEED' and open_mode in ('READ WRITE','READ ONLY') order by con_id") || DB_PDBS[$sid]=""
        if [[ "${DB_ROLE[$sid]}" == "PRIMARY" ]]; then
            DB_INVALID[$sid]=$(count_invalid "$sid" "$oh")
        fi
    fi

    log "[$sid] status=$status role=${DB_ROLE[$sid]} open_mode=${DB_OPEN_MODE[$sid]} db_unique_name=${DB_UNQ[$sid]} broker=${DB_BROKER[$sid]} open PDBs: ${DB_PDBS[$sid]:-none}"
}

count_invalid() {
    local count
    count=$(sql_value "$1" "$2" "select count(*) from cdb_objects where status='INVALID'") || return 0
    [[ "$count" =~ ^[0-9]+$ ]] && echo "$count"
}

restore_pdbs() {
    local sid=$1
    local oh=$2
    local item name wanted current clause

    for item in ${DB_PDBS[$sid]:-}; do
        name=${item%%:*}
        wanted=${item#*:}
        current=$(sql_value "$sid" "$oh" "select replace(open_mode,' ','_') from v\$pdbs where name='$name'")
        [[ "$current" == "$wanted" ]] && continue

        clause=""
        [[ "$wanted" == "READ_ONLY" ]] && clause=" read only"
        if [[ "$current" == "MOUNTED" ]]; then
            log "[$sid] PDB $name was open before. Opening it again..."
            sql_exec "$sid" "$oh" "alter pluggable database \"$name\" open$clause"
            current=$(sql_value "$sid" "$oh" "select replace(open_mode,' ','_') from v\$pdbs where name='$name'")
        fi
        if [[ "$current" != "$wanted" ]]; then
            record_error "[$sid] PDB $name was ${wanted//_/ } before and is $current now."
        fi
    done
}

dg_prepare() {
    local sid=$1
    local oh=$2
    local role=${DB_ROLE[$sid]:-}
    local unq=${DB_UNQ[$sid]:-}
    local state dests dest

    if [[ "$role" == "PRIMARY" ]]; then
        if [[ "${DB_BROKER[$sid]:-}" == "TRUE" ]]; then
            state=$(broker_state "$sid" "$oh" "$unq")
            log "[$sid] PRIMARY with broker. Intended state: ${state:-unknown}"
            if [[ "$state" == "TRANSPORT-ON" ]]; then
                sql_exec "$sid" "$oh" "alter system archive log current" || log "WARNING: [$sid] archive log current failed."
                DG_BROKER_OFF[$sid]="TRANSPORT"
                if ! broker_set_state "$sid" "$oh" "$unq" "TRANSPORT-OFF"; then
                    log "WARNING: [$sid] Could not set TRANSPORT-OFF through the broker. Continuing with the shutdown."
                fi
            fi
        else
            dests=$(sql_value "$sid" "$oh" "select d.dest_id from v\$archive_dest d, v\$parameter p where p.name='log_archive_dest_state_'||d.dest_id and upper(p.value)='ENABLE' and d.target in ('STANDBY','REMOTE') and d.status<>'INACTIVE' order by d.dest_id") || dests=""
            if [[ -z "$dests" ]]; then
                log "[$sid] PRIMARY without broker and without an enabled standby destination. No Data Guard action."
                return 0
            fi
            log "[$sid] PRIMARY without broker. Enabled standby destination(s): $dests"
            sql_exec "$sid" "$oh" "alter system archive log current" || log "WARNING: [$sid] archive log current failed."
            for dest in $dests; do
                [[ "$dest" =~ ^[0-9]+$ ]] || continue
                log "[$sid] Deferring log_archive_dest_state_$dest (scope=memory)"
                if sql_exec "$sid" "$oh" "alter system set log_archive_dest_state_$dest=defer scope=memory"; then
                    DG_DEFERRED[$sid]="${DG_DEFERRED[$sid]:-}$dest "
                else
                    log "WARNING: [$sid] Could not defer log_archive_dest_state_$dest."
                fi
            done
        fi

    elif [[ "$role" == "PHYSICAL STANDBY" ]]; then
        if mrp_is_running "$sid" "$oh"; then
            DB_MRP[$sid]="yes"
        else
            DB_MRP[$sid]="no"
        fi

        if [[ "${DB_BROKER[$sid]:-}" == "TRUE" ]]; then
            state=$(broker_state "$sid" "$oh" "$unq")
            log "[$sid] PHYSICAL STANDBY with broker. Intended state: ${state:-unknown}, redo apply running: ${DB_MRP[$sid]}"
            if [[ "$state" == "APPLY-ON" ]]; then
                DG_BROKER_OFF[$sid]="APPLY"
                if broker_set_state "$sid" "$oh" "$unq" "APPLY-OFF"; then
                    return 0
                fi
                log "WARNING: [$sid] Could not set APPLY-OFF through the broker. Cancelling redo apply with SQL instead."
            fi
        else
            log "[$sid] PHYSICAL STANDBY without broker. Redo apply running: ${DB_MRP[$sid]}"
        fi

        if mrp_is_running "$sid" "$oh"; then
            log "[$sid] Cancelling managed recovery"
            sql_exec "$sid" "$oh" "alter database recover managed standby database cancel" \
                || log "WARNING: [$sid] Could not cancel managed recovery. Continuing with the shutdown."
        fi
    fi
}

stop_database() {
    local sid=$1
    local oh=$2
    local was=${DB_WAS[$sid]:-}
    local status

    if [[ "$was" == "DOWN" ]]; then
        log "[$sid] Database is already DOWN."
        return 0
    fi

    if [[ "$was" == ERROR:* ]]; then
        record_error "[$sid] Status could not be determined (${was#ERROR: }). Database is NOT shut down by the script."
        return 1
    fi

    log "[$sid] shutdown immediate..."
    sql_exec "$sid" "$oh" "shutdown immediate"

    status=$(get_db_status "$sid" "$oh")
    if [[ "$status" != "DOWN" ]]; then
        record_error "[$sid] Database is still $status after shutdown immediate."
        return 1
    fi
    log "[$sid] Database is down."
}

stop_home() {
    local oh=$1
    local sid name

    detect_home_env "$oh"

    for sid in $(sids_for_home "$oh"); do
        capture_db_state "$sid" "$oh"
        if [[ "$DG_PREPARE" == "yes" ]]; then
            dg_prepare "$sid" "$oh"
        fi
    done

    setup_env "" "$oh"
    if [[ -z "${HOME_LISTENERS[$oh]}" ]]; then
        log "No listener is running from this home."
    fi
    for name in ${HOME_LISTENERS[$oh]}; do
        log "Stopping listener $name..."
        as_oracle lsnrctl stop "$name" || log "WARNING: lsnrctl stop $name returned an error."
    done

    for sid in $(sids_for_home "$oh"); do
        stop_database "$sid" "$oh"
    done
}

dg_restore_primary() {
    local sid=$1
    local oh=$2
    local unq=${DB_UNQ[$sid]:-}
    local dest

    if [[ "${DG_BROKER_OFF[$sid]:-}" == "TRANSPORT" ]]; then
        if broker_set_state "$sid" "$oh" "$unq" "TRANSPORT-ON"; then
            DG_BROKER_OFF[$sid]=""
        else
            record_error "[$sid] Could not set TRANSPORT-ON again. Run in dgmgrl: edit database $unq set state='TRANSPORT-ON';"
        fi
    fi

    for dest in ${DG_DEFERRED[$sid]:-}; do
        log "[$sid] Enabling log_archive_dest_state_$dest (scope=memory)"
        if ! sql_exec "$sid" "$oh" "alter system set log_archive_dest_state_$dest=enable scope=memory"; then
            record_error "[$sid] Could not enable log_archive_dest_state_$dest again. Run: alter system set log_archive_dest_state_$dest=enable;"
        fi
    done
    DG_DEFERRED[$sid]=""
}

dg_restore_standby() {
    local sid=$1
    local oh=$2
    local unq broker state waited want_apply

    unq=${DB_UNQ[$sid]:-}
    [[ -n "$unq" ]] || unq=$(sql_value "$sid" "$oh" "select db_unique_name from v\$database")
    broker=${DB_BROKER[$sid]:-}
    [[ -n "$broker" ]] || broker=$(sql_value "$sid" "$oh" "select upper(value) from v\$parameter where name='dg_broker_start'")

    if [[ "$broker" == "TRUE" ]]; then
        if [[ "${DG_BROKER_OFF[$sid]:-}" == "APPLY" ]]; then
            if broker_set_state "$sid" "$oh" "$unq" "APPLY-ON"; then
                DG_BROKER_OFF[$sid]=""
            else
                record_error "[$sid] Could not set APPLY-ON again. Run in dgmgrl: edit database $unq set state='APPLY-ON';"
            fi
        fi

        state=$(broker_state "$sid" "$oh" "$unq")
        if [[ "$state" != "APPLY-ON" ]]; then
            log "[$sid] Broker intended state is ${state:-unknown}. Redo apply is not started."
            return 0
        fi

        waited=0
        until mrp_is_running "$sid" "$oh" || (( waited >= 30 )); do
            sleep 5
            waited=$((waited + 5))
        done
        want_apply="yes"
    else
        case "${DB_MRP[$sid]:-unknown}" in
            yes) want_apply="yes" ;;
            no)  want_apply="no" ;;
            *)   want_apply=$STANDBY_START_APPLY ;;
        esac
    fi

    if mrp_is_running "$sid" "$oh"; then
        log "[$sid] Redo apply is running."
        return 0
    fi

    if [[ "$want_apply" != "yes" ]]; then
        log "[$sid] Redo apply was not running before. It is not started."
        return 0
    fi

    log "[$sid] Starting managed recovery"
    if ! sql_exec "$sid" "$oh" "alter database recover managed standby database disconnect from session"; then
        record_error "[$sid] Could not start managed recovery on the standby."
    fi
}

start_database() {
    local sid=$1
    local oh=$2
    local status role want_ro

    status=$(get_db_status "$sid" "$oh")

    if [[ "$status" == "DOWN" ]]; then
        log "[$sid] startup mount..."
        sql_exec "$sid" "$oh" "startup mount"
        status=$(get_db_status "$sid" "$oh")
    fi

    if [[ "$status" != "MOUNTED" && "$status" != "OPEN" ]]; then
        record_error "[$sid] Database could not be mounted (status: $status)."
        return 1
    fi

    role=$(get_db_role "$sid" "$oh")
    log "[$sid] status=$status role=$role"

    if [[ "$role" == "PRIMARY" ]]; then
        if [[ "$status" != "OPEN" ]]; then
            log "[$sid] PRIMARY: alter database open..."
            sql_exec "$sid" "$oh" "alter database open"
            status=$(get_db_status "$sid" "$oh")
            if [[ "$status" != "OPEN" ]]; then
                record_error "[$sid] PRIMARY database could not be opened (status: $status)."
            fi
        fi
        restore_pdbs "$sid" "$oh"
        dg_restore_primary "$sid" "$oh"

    elif [[ "$role" == "PHYSICAL STANDBY" ]]; then
        case "$STANDBY_OPEN_MODE" in
            read_only) want_ro="yes" ;;
            mount)     want_ro="no" ;;
            *)
                if [[ "${DB_OPEN_MODE[$sid]:-READ ONLY}" == "MOUNTED" ]]; then
                    want_ro="no"
                else
                    want_ro="yes"
                fi
                ;;
        esac

        if [[ "$want_ro" == "yes" && "$status" == "MOUNTED" ]]; then
            if mrp_is_running "$sid" "$oh"; then
                log "[$sid] Redo apply is already running. Cancelling it to open the standby."
                sql_exec "$sid" "$oh" "alter database recover managed standby database cancel"
            fi
            log "[$sid] PHYSICAL STANDBY: alter database open read only..."
            sql_exec "$sid" "$oh" "alter database open read only"
            status=$(get_db_status "$sid" "$oh")
            if [[ "$status" != "OPEN" ]]; then
                record_error "[$sid] Standby could not be opened READ ONLY (status: $status)."
            fi
        elif [[ "$want_ro" != "yes" ]]; then
            log "[$sid] PHYSICAL STANDBY: left MOUNTED."
        fi
        dg_restore_standby "$sid" "$oh"

    else
        record_error "[$sid] Database role '$role' is not handled by this script. Database left $status."
        return 1
    fi
}

start_listener() {
    local oh=$1
    local name=$2
    local out

    if listener_is_running "$oh" "$name"; then
        log "Listener $name is already running."
        return 0
    fi

    log "Starting listener $name..."
    out=$(as_oracle mktemp)
    as_oracle bash -c 'lsnrctl start "$1" >"$2" 2>&1 </dev/null' _ "$name" "$out"
    cat "$out"
    as_oracle rm -f "$out"
    listener_is_running "$oh" "$name" || record_error "[$oh] Listener $name could not be started."
}

start_home() {
    local oh=$1
    local sid name

    setup_env "" "$oh"
    if [[ -z "${HOME_LISTENERS[$oh]:-}" ]]; then
        log "No listener was running from this home before. No listener is started."
    fi
    for name in ${HOME_LISTENERS[$oh]:-}; do
        start_listener "$oh" "$name"
    done

    for sid in $(sids_for_home "$oh"); do
        start_database "$sid" "$oh"
        restore_pdbs "$sid" "$oh"
    done
}

service_ctl() {
    local action=$1
    log "Running: systemctl $action $ORACLE_SERVICE"
    if systemctl "$action" "$ORACLE_SERVICE" 9<&-; then
        log "$ORACLE_SERVICE $action completed."
        return 0
    fi
    record_error "'systemctl $action $ORACLE_SERVICE' failed"
    return 1
}

may_start() {
    local oh

    [[ "$START_AFTER_FAILED_PATCH" == "always" ]] && return 0
    for oh in "$@"; do
        if [[ -n "${DAMAGED_HOMES[$oh]:-}" ]]; then
            record_error "[$oh] NOT started: opatch failed and the home may be half patched. Check the opatch log, repair the home, then start it yourself."
            return 1
        fi
    done
    return 0
}

start_service_and_databases() {
    local oh sid status

    if ! may_start ${HOMES_TO_PATCH[@]+"${HOMES_TO_PATCH[@]}"}; then
        SERVICE_STOPPED="no"
        return 1
    fi

    service_ctl start
    SERVICE_RESTARTED="yes"

    for oh in "${UNIQUE_HOMES[@]}"; do
        for sid in $(sids_for_home "$oh"); do
            [[ "${DB_WAS[$sid]:-DOWN}" == "OPEN" || "${DB_WAS[$sid]:-DOWN}" == "MOUNTED" ]] || continue
            log "Waiting for database $sid (timeout ${DB_START_TIMEOUT}s)..."
            status=$(wait_for_db "$sid" "$oh" "${DB_WAS[$sid]} OPEN" "$DB_START_TIMEOUT")
            if [[ "$status" == "MOUNTED" && "${DB_WAS[$sid]}" == "OPEN" && "${DB_ROLE[$sid]:-}" == "PRIMARY" ]]; then
                log "[$sid] PRIMARY is only MOUNTED. Opening it..."
                sql_exec "$sid" "$oh" "alter database open"
                status=$(get_db_status "$sid" "$oh")
            fi
            if [[ "$status" != "OPEN" && "$status" != "${DB_WAS[$sid]}" ]]; then
                record_error "[$sid] Database was ${DB_WAS[$sid]} before and is $status now."
                continue
            fi
            [[ "$status" == "OPEN" ]] && restore_pdbs "$sid" "$oh"
        done
    done
    SERVICE_STOPPED="no"
}

opatch_version_of() {
    local source=$1
    local raw=""
    if [[ -d "$source" ]]; then
        raw=$(cat "$source/version.txt" 2>/dev/null)
    elif [[ -f "$source" ]]; then
        raw=$(unzip -p "$source" OPatch/version.txt 2>/dev/null)
    fi
    raw=$(tr -d '[:space:]' <<<"$raw")
    echo "${raw#OPATCH_VERSION:}"
}

version_newer() {
    local a=$1
    local b=$2
    [[ "$a" != "$b" && "$(printf '%s\n%s\n' "$a" "$b" | sort -V | tail -1)" == "$a" ]]
}

find_opatch_zip() {
    local base=$1
    local zip version

    OPATCH_ZIP=""
    OPATCH_ZIP_VERSION=""
    while IFS= read -r zip; do
        version=$(opatch_version_of "$zip")
        if [[ -z "$version" ]]; then
            record_warning "Could not read the OPatch version inside $zip. The file is ignored."
            continue
        fi
        if [[ -z "$OPATCH_ZIP" ]] || version_newer "$version" "$OPATCH_ZIP_VERSION"; then
            OPATCH_ZIP=$zip
            OPATCH_ZIP_VERSION=$version
        fi
    done < <(find "$base" -maxdepth 1 -type f -name "p6880880_*.zip" -print | sort)
}

update_opatch() {
    local oh=$1
    local current backup=""

    current=$(opatch_version_of "$oh/OPatch")
    if [[ -z "$OPATCH_ZIP" ]]; then
        log "OPatch in this home is ${current:-unknown}. No p6880880 zip found, nothing to update."
        return 0
    fi
    if [[ -n "$current" ]] && ! version_newer "$OPATCH_ZIP_VERSION" "$current"; then
        log "OPatch in this home is $current, zip is $OPATCH_ZIP_VERSION: no update needed."
        return 0
    fi

    log "Updating OPatch from ${current:-unknown} to $OPATCH_ZIP_VERSION..."
    if [[ -d "$oh/OPatch" ]]; then
        backup="$oh/OPatch_bak_$(date +%Y%m%d_%H%M%S)"
        if ! as_oracle mv "$oh/OPatch" "$backup"; then
            record_error "[$oh] Could not back up the existing OPatch directory."
            return 1
        fi
    fi

    if ! as_oracle unzip -o -q "$OPATCH_ZIP" -d "$oh"; then
        record_error "[$oh] Extracting $OPATCH_ZIP failed."
        if [[ -n "$backup" ]]; then
            log "Restoring the previous OPatch..."
            as_oracle rm -rf "$oh/OPatch"
            as_oracle mv "$backup" "$oh/OPatch"
        fi
        return 1
    fi
}

setup_dir_for_home() {
    if [[ -n "$SETUP_DIR" ]]; then
        echo "${SETUP_DIR%/}"
    else
        awk -F/ '{print "/" $2 "/setup"}' <<<"$1"
    fi
}

home_major_version() {
    as_oracle "$1/bin/sqlplus" -V 2>/dev/null | sed -n 's/.*Release \([0-9]\{1,\}\)\..*/\1/p' | head -1
}

installed_patches() {
    local output
    output=$(as_oracle "$1/OPatch/opatch" lspatches 2>&1) || return 1
    grep -q "OPatch succeeded" <<<"$output" || return 1
    grep -E '^[0-9]+;' <<<"$output" | sort
    return 0
}

classify_description() {
    local text=${1^^}
    if [[ "$text" =~ ^DATABASE\ ([A-Z]{3}\ [0-9]{4}\ )?RELEASE\ UPDATE ]]; then
        echo "RU"
    elif [[ "$text" =~ ^OJVM\ .*RELEASE\ UPDATE|^OJVM\ RELEASE\ UPDATE ]]; then
        echo "OJVM"
    elif [[ "$text" == *"RELEASE UPDATE"* ]]; then
        echo "GRID"
    else
        echo "ONEOFF"
    fi
}

version_in_description() {
    grep -oE '[0-9]+(\.[0-9]+){2,}' <<<"$1" | head -1
}

prereqs_in_xml() {
    sed -n 's/.*<\(prereq\|overlay\) oneoff_id="\([0-9]*\)".*/\2/p' | sort -u | paste -sd, -
}

bugs_in_xml() {
    sed -n 's/.*<bug .*number="\([0-9]*\)".*/\1/p' | sort -u
}

installed_xml() {
    echo "$1/inventory/oneoffs/$2/etc/config/inventory.xml"
}

all_in() {
    local extra

    [[ -n "$1" && -n "$2" ]] || return 1
    extra=$(grep -vxF -f <(echo "$2") <<<"$1")
    [[ -z "$extra" ]]
}

patches_in_zip() {
    local zip=$1
    local listing=$2
    local xml path text description minimum prereqs target date

    while IFS= read -r xml; do
        path=${xml%/etc/config/inventory.xml}
        text=$(as_oracle unzip -p "$zip" "$xml" 2>/dev/null | tr -d '\r')
        description=$(sed -n 's/.*<patch_description>\(.*\)<\/patch_description>.*/\1/p' <<<"$text" | head -1)
        minimum=$(sed -n 's/.*<minimum_opatch_version>\(.*\)<\/minimum_opatch_version>.*/\1/p' <<<"$text" | head -1)
        prereqs=$(prereqs_in_xml <<<"$text")
        target=$(sed -n 's/.*<target [^>]*version="\([0-9.]*\)".*/\1/p' <<<"$text" | sort -V | tail -1)
        [[ -n "$target" ]] || target=$(sed -n 's/.*<component [^>]*version="\([0-9.]*\)".*/\1/p' <<<"$text" | sort -V | tail -1)
        date=$(sed -n 's/.*<date_of_patch day="\([0-9]*\)" month="\([A-Za-z]*\)".* year="\([0-9]*\)".*/\1 \2 \3/p' <<<"$text" | head -1)
        [[ -n "$date" ]] && date=$(date -d "$date" +%Y%m%d 2>/dev/null)
        printf '%s|%s|%s|%s|%s|%s|%s|%s|%s|%s\n' \
            "$(classify_description "$description")" "${path##*/}" "$(version_in_description "$description")" \
            "$minimum" "$zip" "$path" "$prereqs" "$target" "${date:-0}" "$description"
    done < <(grep -E '(^|/)[0-9]+/etc/config/inventory\.xml$' <<<"$listing")
}

scan_setup_dir() {
    local base=$1
    local zip listing found result=""
    local kind id version minimum file path prereqs target date description

    [[ -n "${SETUP_SCAN[$base]+set}" ]] && return 0

    while IFS= read -r zip; do
        if ! listing=$(as_oracle unzip -Z1 "$zip" 2>/dev/null); then
            record_error "$zip cannot be read. The download may be incomplete."
            continue
        fi
        found=$(patches_in_zip "$zip" "$listing")
        if [[ -z "$found" ]]; then
            log "$(basename "$zip"): no patch inside, ignored."
            continue
        fi
        while IFS='|' read -r kind id version minimum file path prereqs target date description; do
            log "$(basename "$zip"): $kind $id - ${description:-no description}"
        done <<<"$found"
        result+="$found"$'\n'
    done < <(find "$base" -maxdepth 1 -type f -name "p[0-9]*.zip" ! -name "p6880880_*" -print | sort)

    SETUP_SCAN[$base]=$result
}

decide_patch() {
    local oh=$1
    local kind=$2
    local major=$3
    local wanted=$4
    local installed=$5
    local scan=$6
    local line k id version rest description
    local best="" best_id="" best_version=""
    local have_id="" have_version=""

    DECIDED=""
    if [[ "$wanted" == "none" ]]; then
        log "$kind is left out as requested."
        return 0
    fi

    while IFS= read -r line; do
        IFS='|' read -r k id version rest <<<"$line"
        [[ "$k" == "$kind" ]] || continue
        [[ -z "$wanted" || "$id" == "$wanted" ]] || continue
        [[ -n "$version" && "${version%%.*}" == "$major" ]] || continue
        if [[ -z "$best" ]] || version_newer "$version" "$best_version"; then
            best=$line
            best_id=$id
            best_version=$version
        fi
    done <<<"$scan"

    while IFS=';' read -r id description; do
        [[ -n "$id" && "$(classify_description "$description")" == "$kind" ]] || continue
        have_id=$id
        have_version=$(version_in_description "$description")
    done <<<"$installed"

    if [[ -z "$best" ]]; then
        if [[ -n "$wanted" ]]; then
            record_error "[$oh] $kind $wanted for version $major was not found in the setup directory."
            return 1
        fi
        if [[ "$kind" == "RU" && -n "$have_id" ]] && { [[ -n "$ROLLBACK_PATCH_IDS" ]] || grep -q '^ONEOFF|' <<<"$scan"; }; then
            log "No Release Update for version $major in the setup directory. The home stays on ${have_version:-its Release Update}."
            return 0
        fi
        if [[ "$kind" == "RU" ]]; then
            record_error "[$oh] No Release Update for version $major was found in the setup directory. Installed: ${have_version:-none}."
            return 1
        fi
        log "No $kind patch for version $major in the setup directory. Installed: ${have_version:-none}."
        return 0
    fi

    if [[ "$have_id" == "$best_id" ]]; then
        log "$kind $best_id ($best_version): already installed."
        return 0
    fi
    if [[ -n "$have_id" && -z "$have_version" ]]; then
        record_error "[$oh] Version of the installed $kind $have_id cannot be read. Nothing is decided for this home."
        return 1
    fi
    if [[ -n "$have_version" ]] && ! version_newer "$best_version" "$have_version"; then
        log "$kind: home has $have_version, newest in the setup directory is $best_version. Nothing to do."
        return 0
    fi

    log "$kind $best_id ($best_version): needed. Installed: ${have_version:-none}."
    DECIDED=$best
    return 0
}

oneoff_is_wanted() {
    local id=$1
    local path=$2
    local wanted

    [[ -z "$ONEOFF_PATCH_IDS" ]] && return 0
    for wanted in ${ONEOFF_PATCH_IDS//,/ }; do
        [[ "/$path/" == *"/$wanted/"* ]] && return 0
    done
    return 1
}

decide_oneoffs() {
    local oh=$1
    local major=$2
    local installed=$3
    local scan=$4
    local planned_ru=$5
    local planned_ojvm=$6
    local kind id version minimum zip path prereqs target date description
    local old_ru="" old_version="" ru_id ru_version ru_bugs xml bugs missing item found
    local -a final=() rollback=()
    local -A best=() best_date=() is_installed=()

    DECIDED_ROLLBACK=""
    DECIDED_ONEOFFS=()

    while IFS=';' read -r id description; do
        [[ -n "$id" ]] || continue
        kind=$(classify_description "$description")
        is_installed[$id]=$kind
        [[ "$kind" == "RU" ]] && old_ru=$id && old_version=$(version_in_description "$description")
        [[ "$kind" == "RU" && -n "$planned_ru" ]] && continue
        [[ "$kind" == "OJVM" && -n "$planned_ojvm" ]] && continue
        final+=("$id")
    done <<<"$installed"

    ru_id=$old_ru
    ru_version=$old_version
    if [[ -n "$planned_ru" ]]; then
        IFS='|' read -r kind ru_id ru_version minimum zip path prereqs target date description <<<"$planned_ru"
        final+=("$ru_id")
        ru_bugs=$(as_oracle unzip -p "$zip" "$path/etc/config/inventory.xml" 2>/dev/null | bugs_in_xml)
    else
        ru_bugs=$(bugs_in_xml 2>/dev/null <"$(installed_xml "$oh" "$ru_id")")
    fi
    if [[ -n "$planned_ojvm" ]]; then
        IFS='|' read -r kind id item <<<"$planned_ojvm"
        final+=("$id")
    fi

    if [[ "$ONEOFF_PATCH_IDS" == "none" ]]; then
        log "One-off patches are left out as requested."
    else
        while IFS='|' read -r kind id version minimum zip path prereqs target date description; do
            [[ "$kind" == "ONEOFF" ]] || continue
            oneoff_is_wanted "$id" "$path" || continue

            missing=""
            for item in ${prereqs//,/ }; do
                in_list "$item" ${final[@]+"${final[@]}"} || missing+="$item "
            done
            if [[ -n "$missing" || ( -n "$target" && "${target%%.*}" != "$major" ) ]]; then
                if [[ -z "$ONEOFF_PATCH_IDS" && "${target%%.*}" == "$major" && -n "$ru_version" ]] && version_newer "$(cut -d. -f1,2 <<<"$target")" "$(cut -d. -f1,2 <<<"$ru_version")"; then
                    record_warning "[$oh] One-off $id is NOT installed: it needs Release Update $(cut -d. -f1,2 <<<"$target"), this home is on ${ru_version}$([[ -n "$planned_ru" ]] && echo " after this run")."
                else
                    log "One-off $id is made for ${target:-another version}${missing:+ and needs patch ${missing% }}. Ignored."
                fi
                continue
            fi
            if [[ -z "${best[$id]:-}" || "$date" -gt "${best_date[$id]}" ]]; then
                best[$id]="$kind|$id|$version|$minimum|$zip|$path|$prereqs|$target|$date|$description"
                best_date[$id]=$date
            fi
        done <<<"$scan"
    fi

    if [[ -n "$ONEOFF_PATCH_IDS" && "$ONEOFF_PATCH_IDS" != "none" ]]; then
        for item in ${ONEOFF_PATCH_IDS//,/ }; do
            found="no"
            for id in "${!best[@]}"; do
                IFS='|' read -r kind id version minimum zip path prereqs <<<"${best[$id]}"
                [[ "/$path/" == *"/$item/"* ]] && found="yes"
            done
            if [[ "$found" == "no" ]]; then
                record_error "[$oh] The setup directory has no one-off $item for this home."
                return 1
            fi
        done
    fi

    for id in ${ROLLBACK_PATCH_IDS//,/ }; do
        if [[ "${is_installed[$id]:-}" == "ONEOFF" ]]; then
            log "One-off $id: is rolled back as requested."
            rollback+=("$id")
            [[ -n "$planned_ru" ]] || unset "best[$id]"
        elif [[ -n "${is_installed[$id]:-}" ]]; then
            record_error "[$oh] Patch $id is not a one-off patch (${is_installed[$id]}). This script does not roll it back."
            return 1
        else
            log "One-off $id is not installed. Nothing to roll back."
            unset "best[$id]"
        fi
    done

    if [[ -n "$planned_ru" ]]; then
        for id in "${!is_installed[@]}"; do
            [[ "${is_installed[$id]}" == "ONEOFF" ]] || continue
            in_list "$id" ${rollback[@]+"${rollback[@]}"} && continue
            xml=$(installed_xml "$oh" "$id")
            if [[ ! -r "$xml" ]]; then
                record_error "[$oh] $xml cannot be read. Nothing is decided for one-off $id."
                return 1
            fi
            bugs=$(bugs_in_xml <"$xml")
            prereqs=$(prereqs_in_xml <"$xml")
            if all_in "$bugs" "$ru_bugs"; then
                log "One-off $id: Release Update $ru_version contains this fix. The one-off is rolled back."
                rollback+=("$id")
            elif [[ ",$prereqs," == *",$old_ru,"* ]]; then
                if [[ -n "${best[$id]:-}" ]]; then
                    log "One-off $id: is replaced by its version for $ru_version."
                    rollback+=("$id")
                else
                    record_error "[$oh] One-off $id is installed, but Release Update $ru_version does not contain this fix. Put its version for $ru_version into the setup directory, or give the fix up with: --rollback $id"
                    return 1
                fi
            else
                log "One-off $id: does not depend on the Release Update. It stays installed."
            fi
        done
    fi

    for id in $(printf '%s\n' "${!best[@]}" | sort -n); do
        IFS='|' read -r kind id version minimum zip path prereqs target date description <<<"${best[$id]}"
        if [[ -n "${is_installed[$id]:-}" ]] && ! in_list "$id" ${rollback[@]+"${rollback[@]}"}; then
            log "One-off $id: already installed."
            continue
        fi
        bugs=$(as_oracle unzip -p "$zip" "$path/etc/config/inventory.xml" 2>/dev/null | tr -d '\r' | bugs_in_xml)
        if all_in "$bugs" "$ru_bugs"; then
            log "One-off $id: Release Update $ru_version already contains this fix. Not needed."
            continue
        fi
        log "One-off $id: needed."
        DECIDED_ONEOFFS+=("${best[$id]}")
    done

    DECIDED_ROLLBACK=$(IFS=,; echo "${rollback[*]-}")
    return 0
}

enough_space_for() {
    local base=$1
    local id=$2
    local zip=$3
    local path=$4
    local needed available

    needed=$(as_oracle unzip -Zt "$zip" "$path/*" 2>/dev/null | sed -n 's/.* files\{0,1\}, \([0-9]\{1,\}\) bytes uncompressed.*/\1/p')
    available=$(df -Pk "$base" | awk 'NR == 2 {print $4}')
    if [[ -n "$needed" && -n "$available" ]] && (( needed / 1024 * 11 / 10 > available )); then
        record_error "Not enough space in $base to extract patch $id: $((needed / 1048576)) MB needed, $((available / 1024)) MB free."
        return 1
    fi
}

stage_patch() {
    local base=$1
    local id=$2
    local zip=$3
    local path=$4
    local stage="$base/$STAGE_NAME"

    in_list "$stage" ${STAGE_DIRS[@]+"${STAGE_DIRS[@]}"} || STAGE_DIRS+=("$stage")

    if [[ -f "$stage/$id/.complete" && ! "$zip" -nt "$stage/$id/.complete" ]]; then
        log "Patch $id is already extracted in $stage/$id."
        return 0
    fi

    enough_space_for "$base" "$id" "$zip" "$path" || return 1

    log "Extracting patch $id from $(basename "$zip")..."
    as_oracle rm -rf "$stage/$id"
    if ! as_oracle mkdir -p "$stage/$id" || ! as_oracle unzip -o -q "$zip" "$path/*" -d "$stage/$id"; then
        as_oracle rm -rf "$stage/$id"
        record_error "Extracting patch $id from $zip failed."
        return 1
    fi
    as_oracle touch "$stage/$id/.complete"
}

stage_oneoffs() {
    local base=$1
    local dir=$2
    local work="$dir.tmp"
    local stage="$base/$STAGE_NAME"
    local line kind id version minimum zip path rest

    in_list "$stage" ${STAGE_DIRS[@]+"${STAGE_DIRS[@]}"} || STAGE_DIRS+=("$stage")

    as_oracle rm -rf "$dir" "$work"
    as_oracle mkdir -p "$dir" "$work" || return 1
    for line in "${DECIDED_ONEOFFS[@]}"; do
        IFS='|' read -r kind id version minimum zip path rest <<<"$line"
        enough_space_for "$base" "$id" "$zip" "$path" || return 1
        log "Extracting one-off $id from $(basename "$zip")..."
        if ! as_oracle unzip -o -q "$zip" "$path/*" -d "$work" || ! as_oracle mv "$work/$path" "$dir/$id"; then
            record_error "Extracting one-off $id from $zip failed."
            return 1
        fi
    done
    as_oracle rm -rf "$work"
}

conflicts_in_output() {
    local text id

    text=$(cat)
    {
        grep -oE 'overlay patches \[[0-9, ]+\]' <<<"$text"
        grep -oE 'Conflict with [0-9]+' <<<"$text"
        awk '/merged patch of the patches/ {found = 1; next} found && NF {print; exit}' <<<"$text"
    } | grep -oE '[0-9]{5,}' | sort -u | while read -r id; do
        in_list "$id" "$@" || echo "$id"
    done
}

opatch_prereq() {
    local oh=$1
    local check=$2
    local dir=$3
    local flag=${4:--ph}
    local rolled_back=${5:-}
    local output conflicts id label="${dir##*/}"

    [[ "$flag" == "-phBaseDir" ]] && label="the one-off patches"
    output=$(cd "$dir" && as_oracle "$oh/OPatch/opatch" prereq "$check" "$flag" "$dir" 2>&1)
    if grep -qiE "Prereq \"$check\" (for patch [0-9]+ )?passed" <<<"$output" && ! grep -qiE "Prereq \"$check\" (for patch [0-9]+ )?(failed|not executed)" <<<"$output"; then
        log "opatch prereq $check for $label: passed."
        return 0
    fi
    if [[ "$check" == CheckConflictAgainst* && -n "$rolled_back" ]]; then
        conflicts=$(conflicts_in_output "${dir##*/}" $(find "$dir" -mindepth 1 -maxdepth 1 -type d -printf '%f ') <<<"$output")
        for id in $conflicts; do
            in_list "$id" ${rolled_back//,/ } || rolled_back=""
        done
        if [[ -n "$conflicts" && -n "$rolled_back" ]]; then
            log "opatch prereq $check for $label: conflicts only with patches that are rolled back first ($(xargs <<<"$conflicts"))."
            return 0
        fi
    fi
    grep -vF "$oh/" <<<"$output" | cut -c1-400
    record_error "[$oh] opatch prereq $check failed for $label. This home is NOT patched."
    return 1
}

check_build_tools() {
    local oh=$1
    local command missing=""

    for command in make ar ld perl; do
        as_oracle bash -c "command -v $command" >/dev/null 2>&1 || missing+="$command "
    done
    if [[ -z "$missing" ]] && ! as_oracle perl -MFile::Copy -MFile::Basename -MFile::Path -e 1 >/dev/null 2>&1; then
        missing="perl modules File::Copy, File::Basename, File::Path"
    fi
    if [[ -n "$missing" ]]; then
        record_error "[$oh] opatch relinks the binaries and needs: ${missing% }. Install them first. This home is NOT patched."
        return 1
    fi
}

check_unmanaged_databases() {
    local oh=$1
    local sid
    local managed result=0

    managed=$(sids_for_home "$oh")
    for sid in $(running_sids_of_home "$oh"); do
        grep -qxF "$sid" <<<"$managed" && continue
        if [[ "$CONTROL" == "sqlplus" ]]; then
            record_error "[$oh] Instance $sid runs from this home but is not marked ':Y' in $ORATAB, so it would not be stopped. This home is NOT patched."
            result=1
        else
            record_warning "[$oh] Instance $sid runs from this home but is not marked ':Y' in $ORATAB. $ORACLE_SERVICE must stop it, otherwise the home is skipped."
        fi
    done
    return $result
}

enough_space_in_home() {
    local oh=$1
    local dir=$2
    local needed available

    needed=$(du -sk "$dir" 2>/dev/null | cut -f1)
    available=$(df -Pk "$oh" | awk 'NR == 2 {print $4}')
    if [[ -n "$needed" && -n "$available" ]] && (( needed * 3 + 1048576 > available )); then
        record_error "[$oh] Not enough space in the home for the one-off patches: $((needed * 3 / 1024 + 1024)) MB needed, $((available / 1024)) MB free. This home is NOT patched."
        return 1
    fi
}

remind_standbys() {
    local oh=$1
    local sid standbys text

    for sid in $(sids_for_home "$oh"); do
        [[ "$(get_db_role "$sid" "$oh")" == "PRIMARY" ]] || continue
        standbys=$(sql_value "$sid" "$oh" "select c.db_unique_name from v\$dataguard_config c, v\$database d where upper(c.db_unique_name)<>upper(d.db_unique_name)") || continue
        [[ -n "$standbys" ]] || continue
        text="[$sid] This primary has standby databases: $standbys. Patch their servers first: datapatch changes the database here and the standbys receive the change."
        if [[ "$ANALYZE_ONLY" == "yes" ]]; then
            record_warning "$text"
        else
            log "REMINDER: $text"
        fi
    done
}

analyze_home() {
    local oh=$1
    local base installed scan major line
    local kind id ids version minimum zip path rest description planned_ru planned_ojvm
    local opatch_version dir plan="" opatch_too_old="no" result=0 read_only="no"
    local -a needed=()

    if [[ "$ANALYZE_ONLY" == "yes" || ( -n "$NEW_HOME" && "$oh" != "$NEW_HOME" ) ]]; then
        read_only="yes"
    fi
    setup_env "" "$oh"

    if [[ ! -x "$oh/bin/oracle" ]]; then
        record_error "[$oh] $oh/bin/oracle does not exist. Check $ORATAB."
        return 1
    fi
    if ! installed=$(installed_patches "$oh"); then
        record_error "[$oh] 'opatch lspatches' failed. The patch level is unknown, so this home is NOT patched."
        as_oracle "$oh/OPatch/opatch" lspatches
        return 1
    fi
    while IFS=';' read -r id description; do
        [[ -n "$id" ]] && log "Installed: $(classify_description "$description") $id - $description"
    done <<<"$installed"

    major=$(home_major_version "$oh")
    if [[ -z "$major" ]]; then
        record_error "[$oh] The Oracle version of this home cannot be read."
        return 1
    fi

    base=$(setup_dir_for_home "$oh")
    log "Oracle version: $major, setup directory: $base"
    if [[ ! -d "$base" ]]; then
        record_error "[$oh] Setup directory $base does not exist. The patch level cannot be checked."
        return 1
    fi
    scan_setup_dir "$base"
    scan=${SETUP_SCAN[$base]}

    decide_patch "$oh" RU "$major" "$RU_PATCH_ID" "$installed" "$scan" || return 1
    planned_ru=$DECIDED
    decide_patch "$oh" OJVM "$major" "$OJVM_PATCH_ID" "$installed" "$scan" || return 1
    planned_ojvm=$DECIDED
    decide_oneoffs "$oh" "$major" "$installed" "$scan" "$planned_ru" "$planned_ojvm" || return 1
    [[ -n "$planned_ru" ]] && needed+=("$planned_ru")
    [[ -n "$planned_ojvm" ]] && needed+=("$planned_ojvm")

    if [[ ${#needed[@]} -eq 0 && ${#DECIDED_ONEOFFS[@]} -eq 0 && -z "$DECIDED_ROLLBACK" ]]; then
        log "==> Binary patching is NOT needed for this home."
        return 0
    fi

    check_build_tools "$oh" || return 1
    if [[ -z "$NEW_HOME" ]]; then
        check_unmanaged_databases "$oh" || return 1
    fi

    [[ -n "$DECIDED_ROLLBACK" ]] && plan+="ROLLBACK|$DECIDED_ROLLBACK|$oh"$'\n'
    for line in ${needed[@]+"${needed[@]}"}; do
        IFS='|' read -r kind id version minimum zip path rest <<<"$line"
        stage_patch "$base" "$id" "$zip" "$path" || return 1
        plan+="$kind|$id|$base/$STAGE_NAME/$id/$path"$'\n'
    done
    if [[ ${#DECIDED_ONEOFFS[@]} -gt 0 ]]; then
        dir="$base/$STAGE_NAME/oneoffs$(tr '/' '_' <<<"$oh")"
        stage_oneoffs "$base" "$dir" || return 1
        ids=$(printf '%s\n' "${DECIDED_ONEOFFS[@]}" | cut -d'|' -f2 | paste -sd, -)
        plan+="ONEOFF|$ids|$dir"$'\n'
        needed+=("${DECIDED_ONEOFFS[@]}")
    fi

    find_opatch_zip "$base"
    if [[ "$read_only" == "no" ]]; then
        update_opatch "$oh" || return 1
    fi
    opatch_version=$(opatch_version_of "$oh/OPatch")
    for line in ${needed[@]+"${needed[@]}"}; do
        IFS='|' read -r kind id version minimum zip path rest <<<"$line"
        [[ -n "$minimum" ]] || continue
        if [[ -z "$opatch_version" ]] || version_newer "$minimum" "$opatch_version"; then
            if [[ "$read_only" == "yes" && -n "$OPATCH_ZIP_VERSION" ]] && ! version_newer "$minimum" "$OPATCH_ZIP_VERSION"; then
                log "$kind $id needs OPatch $minimum, the home has ${opatch_version:-unknown}. The real run updates it to $OPATCH_ZIP_VERSION."
                opatch_too_old="yes"
            else
                record_error "[$oh] $kind $id needs OPatch $minimum or newer, the home has ${opatch_version:-unknown}. Put a newer p6880880 zip into $base."
                return 1
            fi
        fi
    done

    if [[ "$opatch_too_old" == "yes" && "$ANALYZE_ONLY" == "no" ]]; then
        log "The conflict check is done in the new home, after OPatch is updated there."
    elif [[ "$opatch_too_old" == "yes" ]]; then
        record_warning "[$oh] The conflict check needs the newer OPatch. It is done at the start of the real run, before anything is stopped."
    else
        while IFS='|' read -r kind id dir; do
            case "$kind" in
                RU|OJVM)
                    opatch_prereq "$oh" CheckConflictAgainstOHWithDetail "$dir" -ph "$DECIDED_ROLLBACK" || result=1
                    opatch_prereq "$oh" CheckSystemSpace "$dir" || result=1
                    ;;
                ONEOFF)
                    opatch_prereq "$oh" CheckPatchApplicableOnCurrentPlatform "$dir" -phBaseDir || result=1
                    if [[ "$id" == *,* ]]; then
                        opatch_prereq "$oh" CheckConflictAmongPatchesWithDetail "$dir" -phBaseDir || result=1
                    fi
                    enough_space_in_home "$oh" "$dir" || result=1
                    if [[ -n "$planned_ru" ]]; then
                        log "The one-off patches are made for the new Release Update. opatch checks them against the home after the Release Update is installed."
                    else
                        opatch_prereq "$oh" CheckApplicable "$dir" -phBaseDir || result=1
                        opatch_prereq "$oh" CheckConflictAgainstOHWithDetail "$dir" -phBaseDir "$DECIDED_ROLLBACK" || result=1
                    fi
                    ;;
            esac
        done <<<"$plan"
        [[ $result -eq 0 ]] || return 1
    fi

    PLAN[$oh]=$plan
    HOMES_TO_PATCH+=("$oh")
    log "==> Binary patching IS needed for this home."
    remind_standbys "$oh"
}

home_is_intact() {
    local oh=$1
    local before=$2
    local output_file=$3
    local rc=$4
    local now

    (( rc < 128 )) || return 1
    now=$(installed_patches "$oh") || return 1
    [[ "$now" == "$before" ]] || return 1
    as_oracle "$oh/bin/sqlplus" -V >/dev/null 2>&1 || return 1
    grep -qiE "not able to restore|failed to restore|re-link fails|failed to run make" "$output_file" && return 1
    if grep -qi "restor" "$output_file" && ! grep -qi "able to restore" "$output_file"; then
        return 1
    fi
    return 0
}

patches_are_in_place() {
    local oh=$1
    local kind=$2
    local ids=$3
    local now id

    now=$(installed_patches "$oh") || return 1
    for id in ${ids//,/ }; do
        if [[ "$kind" == "ROLLBACK" ]]; then
            grep -q "^$id;" <<<"$now" && return 1
        else
            grep -q "^$id;" <<<"$now" || return 1
        fi
    done
    return 0
}

apply_patch() {
    local oh=$1
    local kind=$2
    local id=$3
    local dir=$4
    local before output_file rc
    local -a command=(apply -silent -local)

    case "$kind" in
        ROLLBACK) command=(nrollback -silent -local -id "$id") ;;
        ONEOFF)   command=(napply "$dir" -silent -local) ;;
    esac

    if ! before=$(installed_patches "$oh"); then
        record_error "[$oh] 'opatch lspatches' failed before: $kind $id."
        return 1
    fi

    output_file=$(mktemp)
    if [[ "$kind" == "ROLLBACK" ]]; then
        log "--> Rolling back one-off $id (Ctrl+C is ignored until opatch ends)"
    else
        log "--> Applying $kind $id from $dir (Ctrl+C is ignored until opatch ends)"
    fi
    trap '' INT TERM
    ( DETACH="setsid"; cd "$dir" && as_oracle "$oh/OPatch/opatch" "${command[@]}" 2>&1 ) | tee "$output_file"
    rc=${PIPESTATUS[0]}
    trap 'exit 130' INT TERM

    if [[ $rc -eq 0 ]] && patches_are_in_place "$oh" "$kind" "$id"; then
        if [[ "$kind" == "ROLLBACK" ]]; then
            log "One-off $id is rolled back."
        else
            log "$kind $id is installed."
        fi
        rm -f "$output_file"
        return 0
    fi

    record_error "[$oh] opatch ${command[0]} FAILED for $kind $id (exit code $rc)."
    if home_is_intact "$oh" "$before" "$output_file" "$rc"; then
        log "This step changed nothing: same patch list as before it."
    else
        DAMAGED_HOMES[$oh]="yes"
        record_error "[$oh] The home is NOT in a known good state after the failed opatch."
    fi
    rm -f "$output_file"
    return 1
}

apply_home() {
    local oh=$1
    local kind id dir done_steps=""

    setup_env "" "$oh"
    while IFS='|' read -r kind id dir <&3; do
        [[ -n "$id" ]] || continue
        if ! apply_patch "$oh" "$kind" "$id" "$dir"; then
            if [[ -n "$done_steps" && -z "${DAMAGED_HOMES[$oh]:-}" ]]; then
                record_error "[$oh] Only a part of the plan is done:$done_steps. Fix the problem and run the script again."
                PARTIAL_HOMES+=("$oh")
            fi
            return 1
        fi
        done_steps+=" $kind $id"
    done 3<<<"${PLAN[$oh]}"
}

patch_stopped_home() {
    local oh=$1

    title "Binary patching: $oh"
    if home_is_running "$oh"; then
        record_error "[$oh] Home is still in use after the shutdown. Binary patching skipped."
        return 0
    fi
    if apply_home "$oh"; then
        PATCHED_HOMES+=("$oh")
        log "Binary patching completed: $oh"
        return 0
    fi
    FAILED_HOMES+=("$oh")
    log "STOPPING binary patching. Remaining homes (if any) are left untouched."
    return 1
}

patch_with_systemd() {
    local oh sid

    for oh in "${UNIQUE_HOMES[@]}"; do
        detect_home_env "$oh"
        for sid in $(sids_for_home "$oh"); do
            capture_db_state "$sid" "$oh"
        done
    done

    SERVICE_STOPPED="yes"
    service_ctl stop
    sleep 5

    for oh in "${HOMES_TO_PATCH[@]}"; do
        patch_stopped_home "$oh" || break
    done

    title "Starting $ORACLE_SERVICE"
    start_service_and_databases
}

patch_with_sqlplus() {
    local oh rc

    for oh in "${HOMES_TO_PATCH[@]}"; do
        title "Stopping listener(s) and database(s): $oh"
        STOPPED_HOME=$oh
        stop_home "$oh"

        patch_stopped_home "$oh"
        rc=$?

        title "Starting listener(s) and database(s): $oh"
        if may_start "$oh"; then
            start_home "$oh"
            RESTARTED_HOMES+=("$oh")
        fi
        STOPPED_HOME=""

        [[ $rc -eq 0 ]] || break
    done
}

home_pattern() {
    printf '%s\\([^A-Za-z0-9_.-]\\|$\\)' "${1//./\\.}"
}

mentions_home() {
    grep -q -- "$(home_pattern "$2")" "$1" 2>/dev/null
}

replace_home_in_file() {
    local file=$1
    local from=$2
    local to=$3
    local pattern

    pattern=$(home_pattern "$from")
    sed -i -e "s#$pattern#$to\\1#g" "$file"
}

is_empty_dir() {
    [[ ! -e "$1" ]] || [[ -d "$1" && -z "$(ls -A "$1")" ]]
}

existing_parent() {
    local path=$1
    while [[ ! -d "$path" ]]; do
        path=$(dirname "$path")
    done
    echo "$path"
}

home_options() {
    local oh=$1
    ar -t "$oh/rdbms/lib/libknlopt.a" 2>/dev/null | sort
    find "$oh/rdbms/lib/odm" -type f -o -type l 2>/dev/null | sed 's|.*/||' | sort
}

home_group() {
    sed -n "s/^[[:space:]]*#define[[:space:]]*SS_$2_GRP[[:space:]]*\"\\(.*\\)\".*/\\1/p" "$1/rdbms/lib/config.c" | head -1
}

files_with_old_home() {
    local oh=$1
    local user_dir file

    user_dir=$(getent passwd "$ORACLE_USER" | cut -d: -f6)
    {
        find /etc/systemd/system /etc/init.d -maxdepth 2 -type f -size -200k 2>/dev/null
        find "$user_dir" -maxdepth 4 -type f -size -200k \( -name '.bash*' -o -name '.profile' -o -name '*.env' -o -name '*.cfg' -o -name '*.conf' -o -name '*.sh' \) ! -name '.bash_history' 2>/dev/null
        find /var/spool/cron -type f 2>/dev/null
    } | sort -u | while IFS= read -r file; do
        mentions_home "$file" "$oh" && echo "$file"
    done
}

check_source_home() {
    local oh=$1
    local target=$2
    local sid status config parameters file result=0

    if [[ -e /etc/oracle/ocr.loc || -e /etc/oracle/olr.loc ]]; then
        record_error "Grid Infrastructure is installed here. Moving databases to another home is only for servers without it."
        return 1
    fi
    if [[ "$target/" == "$oh/"* || "$oh/" == "$target/"* ]]; then
        record_error "$target and $oh must be two separate directories."
        return 1
    fi
    setup_env "" "$oh"
    config=$(as_oracle "$oh/bin/orabaseconfig" 2>/dev/null)
    if [[ "$config" != "$oh" ]]; then
        record_error "[$oh] This is a read-only home (its configuration is in ${config:-an unknown place}). Moving it is not supported by this script."
        return 1
    fi

    for sid in $(sids_for_home "$oh"); do
        status=$(get_db_status "$sid" "$oh")
        if [[ "$status" != "OPEN" && "$status" != "MOUNTED" ]]; then
            record_error "[$sid] The database must be running before it is moved to another home (status: $status)."
            result=1
            continue
        fi
        parameters=$(sql_value "$sid" "$oh" "select name||'='||value from v\$spparameter where isspecified='TRUE' and instr(value||'/', '$oh/') > 0")
        if [[ -n "$parameters" ]]; then
            record_error "[$sid] These parameters point into $oh: $parameters. Reset them or move the files out of the home first."
            result=1
        fi
    done
    for sid in $(running_sids_of_home "$oh"); do
        in_list "$sid" $(sids_for_home "$oh") || record_warning "[$oh] Instance $sid has no ':Y' line in $ORATAB. It is not moved and stays on the old home."
    done
    if [[ "$ANALYZE_ONLY" == "yes" ]]; then
        while IFS= read -r file; do
            record_warning "$file mentions $oh. Correct it yourself after the databases are moved."
        done < <(files_with_old_home "$oh")
    fi
    return $result
}

check_space_for_new_home() {
    local oh=$1
    local base=$2
    local size parent stage_free home_free needed

    size=$(du -sk "$oh" 2>/dev/null | cut -f1)
    parent=$(existing_parent "$NEW_HOME")
    stage_free=$(df -Pk "$base" | awk 'NR == 2 {print $4}')
    home_free=$(df -Pk "$parent" | awk 'NR == 2 {print $4}')
    needed=$((size * 12 / 10 + 2097152))
    if [[ "$(df -Pk "$base" | awk 'NR == 2 {print $6}')" == "$(df -Pk "$parent" | awk 'NR == 2 {print $6}')" ]]; then
        needed=$((needed + size * 6 / 10))
    elif (( size * 6 / 10 > stage_free )); then
        record_error "Not enough space in $base for the copy of the home: $((size * 6 / 10240)) MB needed, $((stage_free / 1024)) MB free."
        return 1
    fi
    if (( needed > home_free )); then
        record_error "Not enough space for the new home in $parent: $((needed / 1024)) MB needed, $((home_free / 1024)) MB free."
        return 1
    fi
    log "Space for the new home: $((needed / 1024)) MB needed, $((home_free / 1024)) MB free."
}

installer_distribution() {
    local major

    if [[ -n "${CV_ASSUME_DISTID:-}" ]]; then
        echo "$CV_ASSUME_DISTID"
        return 0
    fi
    major=$(sed -n 's/^VERSION_ID="\{0,1\}\([0-9]*\).*/\1/p' /etc/os-release 2>/dev/null)
    if [[ "$major" == "9" ]]; then
        echo "OL8"
    else
        echo "OEL7.8"
    fi
}

explain_unfinished_home() {
    local oh=$1
    local inventory

    inventory=$(sed -n 's/^inventory_loc=//p' /etc/oraInst.loc 2>/dev/null)
    log "Check that $NEW_HOME holds nothing you need. Then remove it with:"
    if grep -qF "LOC=\"$NEW_HOME\"" "$inventory/ContentsXML/inventory.xml" 2>/dev/null; then
        log "  su - $ORACLE_USER -c '$oh/oui/bin/runInstaller -silent -detachHome ORACLE_HOME=$NEW_HOME'"
    fi
    log "  rm -rf $NEW_HOME"
}

check_new_home() {
    local oh=$1
    local base

    if [[ -e "$NEW_HOME/$HOME_MARKER" ]]; then
        log "$NEW_HOME was created by an earlier run. It is used again."
        return 0
    fi
    if ! is_empty_dir "$NEW_HOME"; then
        record_error "$NEW_HOME is not empty and was not completed by this script. Choose another directory, or remove it if it is left over from an interrupted run."
        explain_unfinished_home "$oh"
        return 1
    fi
    base=$(setup_dir_for_home "$oh")
    check_space_for_new_home "$oh" "$base"
}

create_new_home() {
    local oh=$1
    local base image zip edition group rc name source_patches new_patches difference
    local -a groups=()

    [[ -e "$NEW_HOME/$HOME_MARKER" ]] && return 0
    base=$(setup_dir_for_home "$oh")
    image="$base/$STAGE_NAME/goldimage"
    in_list "$base/$STAGE_NAME" ${STAGE_DIRS[@]+"${STAGE_DIRS[@]}"} || STAGE_DIRS+=("$base/$STAGE_NAME")

    name=$(sids_for_home "$oh" | head -1)
    edition="EE"
    [[ "$(sql_value "$name" "$oh" "select banner from v\$version")" == *"Standard Edition"* ]] && edition="SE2"
    for name in DBA:OSDBA OPER:OSOPER BKP:OSBACKUPDBA DGD:OSDGDBA KMT:OSKMDBA RAC:OSRACDBA; do
        group=$(home_group "$oh" "${name%%:*}")
        groups+=("oracle.install.db.${name#*:}_GROUP=$group")
    done

    setup_env "" "$oh"
    log "Copying $oh into an image file. This takes a few minutes, the databases keep running..."
    as_oracle rm -rf "$image"
    as_oracle mkdir -p "$image" || return 1
    IMAGE_DIR=$image
    as_oracle env CV_ASSUME_DISTID="$(installer_distribution)" "$oh/runInstaller" -silent -createGoldImage -destinationLocation "$image" </dev/null
    rc=$?
    IMAGE_DIR=""
    zip=$(find "$image" -maxdepth 1 -name '*.zip' | head -1)
    if [[ $rc -ne 0 || -z "$zip" ]]; then
        record_error "The image of $oh could not be created (exit code $rc)."
        return 1
    fi

    log "Extracting the image into $NEW_HOME..."
    if [[ ! -d "$NEW_HOME" ]]; then
        rc=$(existing_parent "$NEW_HOME")
        as_oracle mkdir -p "$NEW_HOME" 2>/dev/null || install -d -m 755 -o "$ORACLE_USER" -g "$(stat -c %G "$oh")" "$NEW_HOME"
    fi
    if ! as_oracle unzip -q -o "$zip" -d "$NEW_HOME"; then
        record_error "Extracting the image into $NEW_HOME failed."
        return 1
    fi
    as_oracle rm -rf "$image"

    log "Installing the software in $NEW_HOME (edition $edition)..."
    ( setup_env "" "$NEW_HOME"
      as_oracle env CV_ASSUME_DISTID="$(installer_distribution)" "$NEW_HOME/runInstaller" -silent -ignorePrereqFailure -waitforcompletion \
          oracle.install.option=INSTALL_DB_SWONLY \
          UNIX_GROUP_NAME="$(stat -c %G "$oh")" \
          ORACLE_HOME="$NEW_HOME" ORACLE_BASE="$ORACLE_BASE" \
          oracle.install.db.InstallEdition="$edition" \
          "${groups[@]}" \
          oracle.install.db.rootconfig.executeRootScript=false </dev/null )
    rc=$?
    if [[ $rc -ne 0 && $rc -ne 6 ]]; then
        record_error "runInstaller failed in $NEW_HOME (exit code $rc)."
        return 1
    fi
    log "Running $NEW_HOME/root.sh..."
    if ! "$NEW_HOME/root.sh" -silent </dev/null || [[ ! -u "$NEW_HOME/bin/oracle" ]]; then
        record_error "$NEW_HOME/root.sh failed."
        return 1
    fi

    source_patches=$(installed_patches "$oh")
    new_patches=$(installed_patches "$NEW_HOME")
    if [[ -z "$new_patches" || "$new_patches" != "$source_patches" ]]; then
        record_error "$NEW_HOME does not have the same patches as $oh."
        return 1
    fi
    difference=$(diff <(home_options "$oh") <(home_options "$NEW_HOME") | grep '^[<>]' | xargs)
    if [[ -n "$difference" ]]; then
        record_warning "The options linked into the two homes are different (< old, > new): $difference. Relink the option in $NEW_HOME if you need it."
    fi
    echo "$oh" | as_oracle tee "$NEW_HOME/$HOME_MARKER" >/dev/null
    log "The new home is ready to be patched: $NEW_HOME"
}

prepare_new_home() {
    local oh=$1

    SETUP_DIR=$(setup_dir_for_home "$oh")
    if ! create_new_home "$oh"; then
        is_empty_dir "$NEW_HOME" || explain_unfinished_home "$oh"
        return 1
    fi
    HOMES_TO_PATCH=()
    title "Patching the new home: $NEW_HOME"
    analyze_home "$NEW_HOME" || return 1
    if [[ ${#HOMES_TO_PATCH[@]} -gt 0 ]]; then
        apply_home "$NEW_HOME" || return 1
    fi
    HOMES_TO_PATCH=()
    log "$NEW_HOME is patched and ready."
}

place_file() {
    local source=$1
    local target_dir=$2
    local target="$target_dir/${source##*/}"

    if [[ -e "$target" || -L "$target" ]]; then
        diff -rq "$source" "$target" >/dev/null 2>&1 && return 0
        mv "$target" "$target.bak_$MOVE_STAMP" || return 1
    fi
    cp -a "$source" "$target"
}

copy_home_files() {
    local from=$1
    local to=$2
    local sid file unq

    for sid in $(sids_for_home "$from"); do
        unq=${DB_UNQ[$sid]:-$sid}
        while IFS= read -r file; do
            log "Copying dbs/${file##*/}"
            place_file "$file" "$to/dbs" || return 1
            [[ "${file##*/}" == init*.ora ]] && replace_home_in_file "$to/dbs/${file##*/}" "$from" "$to"
        done < <(find "$from/dbs" -maxdepth 1 \( -name "spfile$sid.ora" -o -name "init$sid.ora" -o -name "orapw$sid" -o -name orapw -o -iname "dr1$unq.dat" -o -iname "dr2$unq.dat" \) | sort)
    done
    while IFS= read -r file; do
        log "Copying network/admin/${file##*/}"
        place_file "$file" "$to/network/admin" || return 1
        file="$to/network/admin/${file##*/}"
        if [[ -L "$file" ]]; then
            mentions_home "$file" "$from" && record_warning "$file is a link and its target mentions $from. Correct it yourself."
        elif [[ -f "$file" ]] && mentions_home "$file" "$from"; then
            log "Replacing the old home path in $file"
            replace_home_in_file "$file" "$from" "$to"
        fi
    done < <(find "$from/network/admin" -mindepth 1 -maxdepth 1 ! -name samples ! -name shrept.lst ! -name '*.bak_*' | sort)
    return 0
}

edit_shared_tns_files() {
    local from=$1
    local to=$2
    local dir=${HOME_TNS_ADMIN[$from]:-}
    local file

    [[ -n "$dir" && "$dir/" != "$from/"* ]] || return 0
    for file in "$dir/listener.ora" "$dir/sqlnet.ora" "$dir/tnsnames.ora"; do
        [[ -f "$file" ]] && mentions_home "$file" "$from" || continue
        log "Replacing the old home path in $file (backup: $file.bak_$MOVE_STAMP)"
        cp -a "$file" "$file.bak_$MOVE_STAMP" || return 1
        MOVED_FILES+=("$file")
        replace_home_in_file "$file" "$from" "$to"
    done
    return 0
}

move_oratab() {
    local from=$1
    local to=$2
    local text

    text=$(awk -F: -v OFS=: -v from="$from" -v to="$to" '{
        home = $2
        sub(/\/+$/, "", home)
        if ($1 !~ /^[[:space:]]*#/ && home == from && toupper(substr($3, 1, 1)) == "Y") $2 = to
        print
    }' "$ORATAB") || return 1
    [[ -n "$text" ]] || return 1
    log "Changing $ORATAB from $from to $to"
    printf '%s\n' "$text" >"$ORATAB"
}

use_home() {
    local from=$1
    local to=$2
    local i

    HOME_LISTENERS[$to]=${HOME_LISTENERS[$from]:-}
    HOME_TNS_ADMIN[$to]=${HOME_TNS_ADMIN[$from]:-}
    [[ "${HOME_TNS_ADMIN[$to]}/" == "$from/"* ]] && HOME_TNS_ADMIN[$to]="$to${HOME_TNS_ADMIN[$from]#"$from"}"
    for i in "${!UNIQUE_HOMES[@]}"; do
        [[ "${UNIQUE_HOMES[$i]}" == "$from" ]] && UNIQUE_HOMES[$i]=$to
    done
    if [[ "$CONTROL" == "sqlplus" ]]; then
        STOPPED_HOME=$to
    fi
}

managed_parts_running() {
    local oh=$1
    local sid name
    local running=1

    for sid in $(sids_for_home "$oh"); do
        if pgrep -f "^ora_pmon_${sid}\$" >/dev/null 2>&1; then
            record_error "[$sid] The instance is still running."
            running=0
        fi
    done
    for name in ${HOME_LISTENERS[$oh]:-}; do
        if listener_is_running "$oh" "$name"; then
            record_error "[$oh] Listener $name is still running."
            running=0
        fi
    done
    return $running
}

started_as_before() {
    local oh=$1
    local sid status name
    local result=0

    for sid in $(sids_for_home "$oh"); do
        status=$(get_db_status "$sid" "$oh")
        if [[ "$status" != "OPEN" && "$status" != "${DB_WAS[$sid]:-}" ]]; then
            record_error "[$sid] The database was ${DB_WAS[$sid]:-unknown} before and is $status on $oh."
            result=1
        fi
    done
    for name in ${HOME_LISTENERS[$oh]:-}; do
        if ! listener_is_running "$oh" "$name"; then
            record_error "Listener $name does not run from $oh."
            result=1
        fi
    done
    return $result
}

start_moved_home() {
    local oh=$1

    if [[ "$CONTROL" == "systemd" ]]; then
        start_service_and_databases
    else
        start_home "$oh"
    fi
    started_as_before "$oh"
}

stop_failed_home() {
    local oh=$1
    local sid name

    if [[ "$CONTROL" == "systemd" ]]; then
        SERVICE_STOPPED="yes"
        service_ctl stop
    fi
    setup_env "" "$oh"
    for name in ${HOME_LISTENERS[$oh]:-}; do
        listener_is_running "$oh" "$name" && as_oracle lsnrctl stop "$name"
    done
    for sid in $(sids_for_home "$oh"); do
        [[ "$(get_db_status "$sid" "$oh")" == "DOWN" ]] && ! pgrep -f "^ora_pmon_${sid}\$" >/dev/null 2>&1 && continue
        sql_exec "$sid" "$oh" "shutdown immediate"
        pgrep -f "^ora_pmon_${sid}\$" >/dev/null 2>&1 && sql_exec "$sid" "$oh" "shutdown abort"
    done
}

return_to_old_home() {
    local from=$1
    local to=$2
    local file

    title "Going back to $from"
    stop_failed_home "$to"
    for file in ${MOVED_FILES[@]+"${MOVED_FILES[@]}"}; do
        cp -a "$file.bak_$MOVE_STAMP" "$file"
    done
    move_oratab "$to" "$from"
    use_home "$to" "$from"
    if start_moved_home "$from"; then
        record_error "The databases did not start from $to. They run from $from again, nothing in them was changed."
    else
        record_error "The databases could not be started from $from either. Start them yourself."
    fi
    STOPPED_HOME=""
}

move_databases() {
    local from=$1
    local to=$2
    local sid

    title "Stopping the databases of $from"
    MOVE_STAMP=$(date +%Y%m%d_%H%M%S)
    MOVED_FILES=()
    detect_home_env "$from"
    if [[ "$CONTROL" == "systemd" ]]; then
        for sid in $(sids_for_home "$from"); do
            capture_db_state "$sid" "$from"
        done
        SERVICE_STOPPED="yes"
        service_ctl stop
        sleep 5
    else
        STOPPED_HOME=$from
        stop_home "$from"
    fi

    if managed_parts_running "$from" || ! copy_home_files "$from" "$to" || ! edit_shared_tns_files "$from" "$to" || ! move_oratab "$from" "$to"; then
        record_error "The databases were not moved. Starting them from $from again."
        for sid in ${MOVED_FILES[@]+"${MOVED_FILES[@]}"}; do
            cp -a "$sid.bak_$MOVE_STAMP" "$sid"
        done
        start_moved_home "$from"
        STOPPED_HOME=""
        return 1
    fi

    use_home "$from" "$to"
    title "Starting the databases from $to"
    if ! start_moved_home "$to"; then
        return_to_old_home "$from" "$to"
        return 1
    fi
    STOPPED_HOME=""
    RESTARTED_HOMES+=("$to")
    MOVED_FROM=$from
    log "The databases run from $to."
}

fix_directories() {
    local sid=$1
    local oh=$2
    local from=$3
    local query name output left containers="-"

    [[ "$(get_db_role "$sid" "$oh")" == "PRIMARY" ]] || return 0
    query="from cdb_directories where instr(directory_path||'/', '$from/') > 0"
    [[ "$(sql_value "$sid" "$oh" "select count(*) $query")" == "0" ]] && return 0

    if [[ -f "$oh/rdbms/admin/utlfixdirs.sql" ]]; then
        log "[$sid] Correcting the Oracle directory objects that point to the old home (utlfixdirs.sql)..."
        [[ "$(sql_value "$sid" "$oh" "select cdb from v\$database")" == "YES" ]] && containers=$(open_containers "$sid" "$oh")
        for name in $containers; do
            output=$(as_oracle sqlplus -S -L / as sysdba 2>&1 <<EOF
whenever sqlerror exit failure
$([[ "$name" != "-" ]] && echo "alter session set container=\"$name\";")
@?/rdbms/admin/utlfixdirs.sql
exit;
EOF
)
            [[ $? -eq 0 ]] || echo "$output"
        done
    fi
    left=$(sql_value "$sid" "$oh" "select distinct con_id||':'||directory_name $query order by 1")
    [[ -n "$left" ]] && record_warning "[$sid] These directory objects still point to $from (container:name): $left"
    return 0
}

finish_move() {
    local oh sid file

    for oh in "${UNIQUE_HOMES[@]}"; do
        for sid in $(sids_for_home "$oh"); do
            fix_directories "$sid" "$oh" "$MOVED_FROM"
        done
    done
    while IFS= read -r file; do
        record_warning "$file still mentions $MOVED_FROM. Correct it yourself."
    done < <(files_with_old_home "$MOVED_FROM")
}

patch_out_of_place() {
    local oh=${HOMES_TO_PATCH[0]}

    title "STEP 2: Creating and patching $NEW_HOME. The databases keep running."
    SKIP_SQL="yes"
    if ! prepare_new_home "$oh"; then
        record_error "The new home is not ready. The databases were not stopped, they still run from $oh."
        return 1
    fi
    if [[ "$PREPARE_ONLY" == "yes" ]]; then
        log "Only the new home was prepared. Run the same command without --prepare to move the databases."
        return 0
    fi
    move_databases "$oh" "$NEW_HOME" || return 1
    PATCHED_HOMES+=("$NEW_HOME")
    SKIP_SQL="no"
}

switch_back() {
    local oh=${UNIQUE_HOMES[0]}
    local installed id description

    title "STEP 1: Checking $oh and $SWITCH_BACK_HOME"
    SKIP_SQL="yes"
    detect_home_env "$oh"
    check_source_home "$oh" "$SWITCH_BACK_HOME" || return 1
    if [[ ! -u "$SWITCH_BACK_HOME/bin/oracle" ]] || ! installed=$(installed_patches "$SWITCH_BACK_HOME"); then
        record_error "$SWITCH_BACK_HOME is not a working Oracle home."
        return 1
    fi
    while IFS=';' read -r id description; do
        [[ -n "$id" ]] && log "In $SWITCH_BACK_HOME: $(classify_description "$description") $id - $description"
    done <<<"$installed"
    if [[ "$ANALYZE_ONLY" == "yes" ]]; then
        title "STEP 2: Skipped (analyze only). Would move: $(sids_for_home "$oh" | xargs) to $SWITCH_BACK_HOME"
        return 0
    fi
    title "STEP 2: Moving the databases to $SWITCH_BACK_HOME"
    move_databases "$oh" "$SWITCH_BACK_HOME" || return 1
    PATCHED_HOMES+=("$SWITCH_BACK_HOME")
    SKIP_SQL="no"
}

datapatch_needed() {
    local oh=$1
    local output queue pending

    if ! output=$( cd "$oh/OPatch" && as_oracle ./datapatch -prereq 2>&1 ); then
        echo "$output"
        log "datapatch -prereq returned an error. Treating datapatch as needed."
        return 0
    fi
    echo "$output"

    queue=$(sed -n '/Installation queue:/,$p' <<<"$output")

    if ! grep -q 'No release update patches need to be installed' <<<"$queue"; then
        return 0
    fi

    pending=$(grep -Ev '^[[:space:]]*$|Installation queue:|For the following PDBs|No interim patches need to be rolled back|No release update patches need to be installed|No interim patches need to be applied|SQL Patching tool complete' <<<"$queue")
    if [[ -n "$pending" ]]; then
        return 0
    fi

    return 1
}

open_containers() {
    sql_value "$1" "$2" "select name from v\$containers where open_mode='READ WRITE' order by con_id"
}

run_utlrp() {
    local sid=$1
    local oh=$2
    local cdb containers name before after output

    before=${DB_INVALID[$sid]:-$(count_invalid "$sid" "$oh")}
    cdb=$(sql_value "$sid" "$oh" "select cdb from v\$database")
    containers="-"
    [[ "$cdb" == "YES" ]] && containers=$(open_containers "$sid" "$oh")

    for name in $containers; do
        log "[$sid] Recompiling invalid objects${cdb:+ }$([[ "$name" != "-" ]] && echo "in $name")..."
        output=$(as_oracle sqlplus -S -L / as sysdba 2>&1 <<EOF
whenever sqlerror exit failure
$([[ "$name" != "-" ]] && echo "alter session set container=\"$name\";")
whenever sqlerror continue
@?/rdbms/admin/utlrp.sql
exit;
EOF
)
        if [[ $? -ne 0 || "$output" == *"SP2-0310"* ]]; then
            echo "$output"
            record_error "[$sid] utlrp.sql could not be run${name:+ ($name)}."
        fi
    done

    after=$(count_invalid "$sid" "$oh")
    log "[$sid] Invalid objects: ${before:-unknown} before, ${after:-unknown} now."
    if [[ -n "$before" && -n "$after" ]] && (( after > before )); then
        record_warning "[$sid] There are more invalid objects than before: $before -> $after."
    fi
}

sql_patches_of_home() {
    local id description kind

    while IFS=';' read -r id description; do
        [[ -n "$id" && -d "$1/sqlpatch/$id" ]] || continue
        kind=$(classify_description "$description")
        [[ "$kind" == "GRID" ]] || echo "$kind|$id"
    done < <(installed_patches "$1")
}

check_sql_patches() {
    local sid=$1
    local oh=$2
    local kind id missing closed restricted

    while IFS='|' read -r kind id <&4; do
        [[ -n "$id" ]] || continue
        if ! missing=$(sql_value "$sid" "$oh" "select c.name from v\$containers c where c.open_mode='READ WRITE' and not exists (select 1 from (select con_id, patch_id, action, status, row_number() over (partition by con_id, patch_id order by action_time desc) rn from cdb_registry_sqlpatch) r where r.rn=1 and r.con_id=c.con_id and r.patch_id=$id and r.action='APPLY' and r.status='SUCCESS') order by c.con_id"); then
            record_error "[$sid] The SQL patch registry cannot be read: $missing"
        elif [[ -z "$missing" ]]; then
            log "[$sid] $kind $id is registered as SUCCESS in every open container."
        elif [[ "$ANALYZE_ONLY" == "yes" ]]; then
            log "[$sid] $kind $id is in the home but its SQL part is missing in: $missing. The real run executes datapatch."
        else
            record_error "[$sid] $kind $id is not registered as SUCCESS in: $missing"
        fi
    done 4< <(sql_patches_of_home "$oh")

    closed=$(sql_value "$sid" "$oh" "select name from v\$pdbs where name<>'PDB\$SEED' and open_mode<>'READ WRITE' order by con_id")
    if [[ -n "$closed" ]]; then
        record_warning "[$sid] datapatch cannot patch PDBs that are not open read write: $closed. Open them and run this script again."
    fi
    restricted=$(sql_value "$sid" "$oh" "select name from v\$pdbs where restricted='YES' order by con_id")
    if [[ -n "$restricted" ]]; then
        record_warning "[$sid] PDBs open in restricted mode: $restricted. Check PDB_PLUG_IN_VIOLATIONS."
    fi
}

run_datapatch() {
    local sid=$1
    local oh=$2
    local started failed

    started=$(sql_value "$sid" "$oh" "select to_char(systimestamp,'YYYYMMDDHH24MISS') from dual")
    log "[$sid] Running datapatch..."
    if ! ( cd "$oh/OPatch" && as_oracle ./datapatch -verbose ); then
        record_error "[$sid] datapatch failed. See \$ORACLE_BASE/cfgtoollogs/sqlpatch."
    fi

    if [[ "$started" =~ ^[0-9]{14}$ ]]; then
        failed=$(sql_value "$sid" "$oh" "select patch_id||'/con_id='||con_id||'/'||replace(status,' ','_') from cdb_registry_sqlpatch where action_time>=to_timestamp('$started','YYYYMMDDHH24MISS') and status<>'SUCCESS'")
        [[ -n "$failed" ]] && record_error "[$sid] datapatch left patches that are not SUCCESS: $failed"
    fi
}

post_patch_db() {
    local sid=$1
    local oh=$2
    local mode=$3
    local status role

    status=$(get_db_status "$sid" "$oh")
    if [[ "$status" != "OPEN" && "$status" != "MOUNTED" ]]; then
        record_error "[$sid] Database is not up (status: $status). datapatch/utlrp skipped."
        return 1
    fi

    role=$(get_db_role "$sid" "$oh")
    log "[$sid] status=$status role=$role"
    case "$role" in
        PRIMARY) ;;
        "PHYSICAL STANDBY"|"SNAPSHOT STANDBY"|"LOGICAL STANDBY")
            log "[$sid] Role is $role: datapatch and utlrp are skipped. SQL changes arrive from the primary."
            return 0
            ;;
        *)
            record_error "[$sid] Database role cannot be read (${role:-no answer}). datapatch/utlrp skipped."
            return 1
            ;;
    esac

    if [[ "$status" != "OPEN" ]]; then
        record_error "[$sid] PRIMARY database is $status, not OPEN. datapatch/utlrp skipped."
        return 1
    fi

    setup_env "$sid" "$oh"

    if [[ "$ANALYZE_ONLY" == "yes" ]]; then
        check_sql_patches "$sid" "$oh"
        return 0
    fi

    if [[ "$mode" == "check" ]]; then
        log "[$sid] Checking with 'datapatch -prereq' whether SQL changes are pending..."
        if ! datapatch_needed "$oh"; then
            log "==> [$sid] datapatch is NOT needed."
            [[ "$UTLRP_WHEN_NOTHING_TO_PATCH" == "yes" ]] && run_utlrp "$sid" "$oh"
            check_sql_patches "$sid" "$oh"
            return 0
        fi
        log "==> [$sid] datapatch IS needed."
    fi

    run_datapatch "$sid" "$oh"
    run_utlrp "$sid" "$oh"
    check_sql_patches "$sid" "$oh"
}

print_summary() {
    local item

    SUMMARY_DONE="yes"
    title "Summary"
    if [[ "$ANALYZE_ONLY" == "yes" ]]; then
        log "Mode              : ANALYZE ONLY, nothing was changed"
        log "Homes to patch    : ${HOMES_TO_PATCH[*]:-none}"
    else
        log "Patched homes     : ${PATCHED_HOMES[*]:-none}"
        [[ -n "$MOVED_FROM" ]] && log "Databases moved   : from $MOVED_FROM (kept, not deleted)"
        if [[ "$CONTROL" == "systemd" ]]; then
            log "Service restarted : $SERVICE_RESTARTED"
        else
            log "Restarted homes   : ${RESTARTED_HOMES[*]:-none}"
        fi
    fi
    log "Log file          : ${LOG_FILE:-none}"
    if [[ ${#WARNINGS[@]} -gt 0 ]]; then
        log "WARNINGS: ${#WARNINGS[@]}"
        for item in "${WARNINGS[@]}"; do
            log "  - $item"
        done
    fi
    if [[ ${#ERRORS[@]} -gt 0 ]]; then
        log "RESULT: COMPLETED WITH ${#ERRORS[@]} ERROR(S):"
        for item in "${ERRORS[@]}"; do
            log "  - $item"
        done
    elif [[ ${#WARNINGS[@]} -gt 0 ]]; then
        log "RESULT: SUCCESS, but read the warnings above."
    else
        log "RESULT: SUCCESS - no errors recorded."
    fi
}

on_exit() {
    local rc=$?
    local oh=$STOPPED_HOME
    local waited=0

    trap '' INT TERM
    if [[ -n "$oh" || "$SERVICE_STOPPED" == "yes" ]]; then
        record_error "The script was interrupted while databases were stopped."
        if [[ -n "$oh" ]]; then
            STOPPED_HOME=""
            may_start "$oh" && start_home "$oh"
        else
            start_service_and_databases
        fi
    fi
    if [[ -n "$IMAGE_DIR" ]]; then
        pkill -u "$ORACLE_USER" -f -- "$IMAGE_DIR"
    fi
    if [[ -n "$CONTROL" && "$SUMMARY_DONE" == "no" ]]; then
        [[ "$rc" -eq 130 && ${#ERRORS[@]} -eq 0 ]] && record_error "The script was interrupted before it finished."
        print_summary
    fi
    if [[ -n "$TEE_PID" ]]; then
        exec >&- 2>&-
        while kill -0 "$TEE_PID" 2>/dev/null && (( waited < 20 )); do
            sleep 0.1
            waited=$((waited + 1))
        done
    fi
    exit "$rc"
}

parse_arguments() {
    local config=""
    local -a args=("$@")
    local i

    for (( i = 0; i < ${#args[@]}; i++ )); do
        if [[ "${args[i]}" == "--config" ]]; then
            config=${args[i + 1]:-}
            [[ -r "$config" ]] || fail_start "Config file '$config' cannot be read."
        fi
    done
    if [[ -n "$config" ]]; then
        source "$config" || fail_start "Config file '$config' has an error."
    fi

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --analyze) ANALYZE_ONLY="yes"; shift; continue ;;
            --prepare) PREPARE_ONLY="yes"; shift; continue ;;
            --help|-h) usage; exit 0 ;;
        esac
        [[ $# -ge 2 ]] || fail_start "Unknown option or missing value: $1 (see --help)"
        case "$1" in
            --config) ;;
            --control) CONTROL_METHOD=$2 ;;
            --service) ORACLE_SERVICE=$2 ;;
            --home) ONLY_HOME=${2%/} ;;
            --ru) RU_PATCH_ID=$2 ;;
            --ojvm) OJVM_PATCH_ID=$2 ;;
            --oneoff) ONEOFF_PATCH_IDS=$2 ;;
            --rollback) ROLLBACK_PATCH_IDS=$2 ;;
            --new-home) NEW_HOME=${2%/} ;;
            --switch-back) SWITCH_BACK_HOME=${2%/} ;;
            *) fail_start "Unknown option: $1 (see --help)" ;;
        esac
        shift 2
    done
}

check_settings() {
    local command

    id "$ORACLE_USER" >/dev/null 2>&1 || fail_start "OS user '$ORACLE_USER' does not exist."
    if [[ "$(id -u)" -ne 0 && "$(id -un)" != "$ORACLE_USER" ]]; then
        fail_start "Run this script as root or as '$ORACLE_USER'. Current user is $(id -un)."
    fi
    [[ -r "$ORATAB" ]] || fail_start "$ORATAB cannot be read."
    for command in unzip flock pgrep awk setsid; do
        command -v "$command" >/dev/null || fail_start "Command '$command' is not installed."
    done
    [[ "$RU_PATCH_ID" =~ ^[0-9]*$ ]] || fail_start "RU_PATCH_ID must be a patch number."
    [[ "$OJVM_PATCH_ID" =~ ^([0-9]*|none)$ ]] || fail_start "OJVM_PATCH_ID must be a patch number or 'none'."
    [[ "$ONEOFF_PATCH_IDS" =~ ^(|none|[0-9]+(,[0-9]+)*)$ ]] || fail_start "ONEOFF_PATCH_IDS must be 'none' or patch numbers separated by commas."
    [[ "$ROLLBACK_PATCH_IDS" =~ ^(|[0-9]+(,[0-9]+)*)$ ]] || fail_start "ROLLBACK_PATCH_IDS must be patch numbers separated by commas."
    [[ "$START_AFTER_FAILED_PATCH" =~ ^(if_intact|always)$ ]] || fail_start "START_AFTER_FAILED_PATCH must be if_intact or always."
    [[ "$STANDBY_OPEN_MODE" =~ ^(previous|read_only|mount)$ ]] || fail_start "STANDBY_OPEN_MODE must be previous, read_only or mount."

    if [[ -n "$NEW_HOME$SWITCH_BACK_HOME" ]]; then
        [[ "$(id -u)" -eq 0 ]] || fail_start "--new-home and --switch-back need root."
        [[ "$NEW_HOME$SWITCH_BACK_HOME" =~ ^/[A-Za-z0-9._/-]+$ ]] || fail_start "The home must be a full path with letters, digits and . _ / - only."
        [[ -z "$NEW_HOME" || -z "$SWITCH_BACK_HOME" ]] || fail_start "--new-home and --switch-back cannot be used together."
        for command in ar df du find; do
            command -v "$command" >/dev/null || fail_start "Command '$command' is not installed."
        done
    fi
    [[ "$PREPARE_ONLY" == "no" || -n "$NEW_HOME" ]] || fail_start "--prepare needs --new-home."

    case "$CONTROL_METHOD" in
        auto)
            if [[ "$(id -u)" -eq 0 ]] && systemctl is-active --quiet "$ORACLE_SERVICE" 2>/dev/null; then
                CONTROL="systemd"
            else
                CONTROL="sqlplus"
            fi
            ;;
        systemd)
            [[ "$(id -u)" -eq 0 ]] || fail_start "CONTROL_METHOD=systemd needs root."
            systemctl cat "$ORACLE_SERVICE" >/dev/null 2>&1 || fail_start "systemd unit $ORACLE_SERVICE does not exist."
            CONTROL="systemd"
            ;;
        sqlplus) CONTROL="sqlplus" ;;
        *) fail_start "CONTROL_METHOD must be auto, systemd or sqlplus." ;;
    esac
}

start_logging() {
    if [[ -z "$LOG_DIR" ]]; then
        if [[ "$(id -u)" -eq 0 ]]; then
            LOG_DIR="/var/log/oracle_patch"
        else
            LOG_DIR="$HOME/oracle_patch_logs"
        fi
    fi
    mkdir -p "$LOG_DIR" || fail_start "Log directory $LOG_DIR cannot be created."
    LOG_FILE="$LOG_DIR/oracle_patch_$(date +%Y%m%d_%H%M%S).log"
    touch "$LOG_FILE" || fail_start "Log file $LOG_FILE cannot be written."
    exec > >(trap '' HUP INT TERM; exec tee -a "$LOG_FILE" 9<&-) 2>&1
    TEE_PID=$!
}

remove_stage_dirs() {
    local dir
    for dir in ${STAGE_DIRS[@]+"${STAGE_DIRS[@]}"}; do
        log "Removing extracted patch files: $dir"
        as_oracle rm -rf "$dir"
    done
}

main() {
    local oh sid mode

    parse_arguments "$@"
    check_settings

    exec 9<"$ORATAB"
    flock -n 9 || fail_start "Another run of this script is active."

    start_logging
    trap '' HUP
    trap 'exit 130' INT TERM
    trap on_exit EXIT

    title "Oracle patching script v$SCRIPT_VERSION on $(hostname -s)"
    log "Stop/start method : $CONTROL$([[ "$CONTROL" == "systemd" ]] && echo " ($ORACLE_SERVICE)")"
    log "Log file          : $LOG_FILE"
    cd /tmp || exit 2

    while IFS= read -r oh; do
        [[ -z "$ONLY_HOME" || "$oh" == "$ONLY_HOME" ]] && UNIQUE_HOMES+=("$oh")
    done < <(homes_from_oratab)
    [[ -z "$ONLY_HOME" ]] && warn_unlisted_instances
    if [[ ${#UNIQUE_HOMES[@]} -eq 0 ]]; then
        if [[ -n "$ONLY_HOME" ]]; then
            record_error "$ONLY_HOME has no ':Y' entry in $ORATAB."
            print_summary
            exit 1
        fi
        log "No ORACLE_HOME with ':Y' found in $ORATAB. Nothing to do."
        print_summary
        exit 0
    fi

    if [[ -n "$NEW_HOME$SWITCH_BACK_HOME" && ${#UNIQUE_HOMES[@]} -gt 1 ]]; then
        record_error "There are several homes in $ORATAB. Choose one with --home: ${UNIQUE_HOMES[*]}"
        print_summary
        exit 1
    fi
    if [[ "${UNIQUE_HOMES[0]}" == "$NEW_HOME$SWITCH_BACK_HOME" ]]; then
        record_error "The databases already use $NEW_HOME$SWITCH_BACK_HOME."
        print_summary
        exit 1
    fi

    if [[ -n "$SWITCH_BACK_HOME" ]]; then
        switch_back
    else
        for oh in "${UNIQUE_HOMES[@]}"; do
            title "STEP 1: Analysing $oh (databases: $(sids_for_home "$oh" | xargs))"
            detect_home_env "$oh"
            if [[ -n "$NEW_HOME" ]] && ! check_source_home "$oh" "$NEW_HOME"; then
                SKIP_SQL="yes"
                continue
            fi
            analyze_home "$oh"
        done
    fi
    if [[ -n "$NEW_HOME" && ${#HOMES_TO_PATCH[@]} -gt 0 ]] && ! check_new_home "${HOMES_TO_PATCH[0]}"; then
        HOMES_TO_PATCH=()
        SKIP_SQL="yes"
    fi

    if [[ -n "$SWITCH_BACK_HOME" ]]; then
        :
    elif [[ ${#HOMES_TO_PATCH[@]} -eq 0 ]]; then
        title "STEP 2: No home will be patched. Nothing is stopped."
    elif [[ "$ANALYZE_ONLY" == "yes" ]]; then
        title "STEP 2: Skipped (analyze only). Would $([[ -n "$NEW_HOME" ]] && echo "copy ${HOMES_TO_PATCH[*]} to $NEW_HOME and patch the copy" || echo "patch: ${HOMES_TO_PATCH[*]}")"
    elif [[ -n "$NEW_HOME" ]]; then
        if patch_out_of_place; then
            remove_stage_dirs
        fi
    else
        title "STEP 2: Binary patching: ${HOMES_TO_PATCH[*]}"
        if [[ "$CONTROL" == "systemd" ]]; then
            patch_with_systemd
        else
            patch_with_sqlplus
        fi
        if [[ ${#PATCHED_HOMES[@]} -eq ${#HOMES_TO_PATCH[@]} ]]; then
            remove_stage_dirs
        fi
    fi

    for oh in "${UNIQUE_HOMES[@]}"; do
        if [[ "$SKIP_SQL" == "yes" ]]; then
            title "STEP 3: Skipped, nothing changes inside the databases."
            break
        fi
        title "STEP 3: SQL changes for the databases of $oh"
        if in_list "$oh" ${FAILED_HOMES[@]+"${FAILED_HOMES[@]}"} && ! in_list "$oh" ${PARTIAL_HOMES[@]+"${PARTIAL_HOMES[@]}"}; then
            log "Skipped, because opatch failed for this home. Fix the problem and run the script again."
            continue
        fi
        mode="check"
        in_list "$oh" ${PATCHED_HOMES[@]+"${PATCHED_HOMES[@]}"} ${PARTIAL_HOMES[@]+"${PARTIAL_HOMES[@]}"} && mode="force"
        for sid in $(sids_for_home "$oh"); do
            post_patch_db "$sid" "$oh" "$mode"
        done
    done

    [[ -n "$MOVED_FROM" ]] && finish_move
    print_summary
    [[ ${#ERRORS[@]} -eq 0 ]] || exit 1
    exit 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
