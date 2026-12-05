#!/bin/bash
# -----------------------------------------------------------------------------
# Script Name: db_monitoring.sh
# Purpose: Monitor Oracle DB and send HTML Alerts via CURL (SMTP)
# Usage:   db_monitoring.sh          -> every running DB instance on this host
#          db_monitoring.sh <SID>    -> only that instance
#
# Running instances are found from their ora_pmon_<SID> processes, and each
# instance's ORACLE_HOME from the binary its pmon runs (/proc/<pid>/exe),
# falling back to /etc/oratab.
# -----------------------------------------------------------------------------

# --- Configuration Section ---
ORACLE_BASE="/home/oracle/scripts/monitoringv2"
LOG_DIR="${ORACLE_BASE}/log"
ORATAB="/etc/oratab"

# Email Settings
EMAIL_TO="dbateam@mycompmail.com"
EMAIL_FROM="oracle_alerts@mycompmail.com"
SMTP_URL="smtp://mycompmailserver.mycompmail.com:25"

# Timestamp & Environment
TIMESTAMP=$(date +'%Y%m%d_%H%M%S')
BASE_PATH="$PATH:/bin:/usr/bin:/usr/local/bin:."

mkdir -p "$LOG_DIR"

# --- Function: Send Email via CURL ---
send_alert() {
    local subject="$1"
    local log_file="$2"

    # 1. Check if the log contains error keywords (Case Insensitive)
    if grep -iqE 'SEND_MAIL|error|ERROR|ORA-' "$log_file"; then

        echo "[ALERT] Issues detected on $ORACLE_SID. Preparing email..."

        local email_temp="${LOG_DIR}/email_payload_${ORACLE_SID}_${TIMESTAMP}.eml"

        # 2. Construct Headers
        # Note: We use printf to ensure explicit CRLF (\r\n) in headers
        printf "From: %s\r\n" "$EMAIL_FROM" > "$email_temp"
        printf "To: %s\r\n" "$EMAIL_TO" >> "$email_temp"
        printf "Subject: %s\r\n" "$subject" >> "$email_temp"
        printf "MIME-Version: 1.0\r\n" >> "$email_temp"
        printf "Content-Type: text/html; charset=utf-8\r\n" >> "$email_temp"
        printf "\r\n" >> "$email_temp"

        # 3. Append Body (Cleaning and Converting to CRLF)
        # sed -n '/<html>/,$p' : Drops everything BEFORE the first <html> tag (removes blank lines)
        # sed 's/$/\r/'        : Adds a Carriage Return (\r) to the end of every line for SMTP compliance
        sed -n '/<html>/,$p' "$log_file" | sed 's/$/\r/' >> "$email_temp"

        # 4. Send via CURL
        curl --url "$SMTP_URL" \
             --mail-from "$EMAIL_FROM" \
             --mail-rcpt "$EMAIL_TO" \
             --upload-file "$email_temp" \
             --silent --show-error

        if [ $? -eq 0 ]; then
            echo "[SUCCESS] Email sent successfully."
            mv "$log_file" "${log_file}_${TIMESTAMP}"
        else
            echo "[ERROR] Failed to send email."
        fi

        # Cleanup
        rm -f "$email_temp"

    else
        echo "[INFO] System Healthy. No email needed."
        [ -f "$log_file" ] && rm -f "$log_file"
    fi
}

# --- Function: List running DB instances as "<SID> <PMON_PID>" lines ---
# Only ora_pmon_* processes count, so ASM (asm_pmon_), MGMTDB (mdb_pmon_)
# and APX instances are left out.
list_running_instances() {
    ps -eo pid=,args= | awk '$2 ~ /^ora_pmon_/ { sub(/^ora_pmon_/, "", $2); print $2, $1 }'
}

# --- Function: Find the ORACLE_HOME of a running instance ---
# 1) The binary the pmon process runs: /proc/<pid>/exe -> $ORACLE_HOME/bin/oracle
#    (readable only when the instance runs as the same OS user as this script)
# 2) /etc/oratab, by SID, then by the SID without its trailing RAC instance
#    number (ORCL1 -> ORCL), since RAC oratab entries usually hold the DB name
find_oracle_home() {
    local sid="$1" pid="$2" exe home name

    exe=$(readlink "/proc/${pid}/exe" 2>/dev/null)
    exe="${exe% (deleted)}"   # oracle binary relinked (e.g. patching) while the instance is up
    home="${exe%/bin/oracle}"
    if [[ -n "$exe" && "$home" != "$exe" && -x "${home}/bin/sqlplus" ]]; then
        echo "$home"
        return 0
    fi

    if [[ -r "$ORATAB" ]]; then
        for name in "$sid" "$(echo "$sid" | sed 's/[0-9]*$//')"; do
            [[ -z "$name" ]] && continue
            home=$(awk -F: -v n="$name" '$1 == n { print $2; exit }' "$ORATAB")
            if [[ -n "$home" && -x "${home}/bin/sqlplus" ]]; then
                echo "$home"
                return 0
            fi
        done
    fi

    return 1
}

# --- Function: Run the health checks for one instance and alert if needed ---
monitor_instance() {
    export ORACLE_SID="$1"
    export ORACLE_HOME="$2"
    export PATH="${ORACLE_HOME}/bin:${BASE_PATH}"

    local db_log="${LOG_DIR}/db_result_${ORACLE_SID}.html"

    echo "[INFO] Checking ${ORACLE_SID} (ORACLE_HOME=${ORACLE_HOME})"
    # stdin from /dev/null so sqlplus never reads the instance list of the loop
    sqlplus -s / as sysdba @monitoring.sql > "$db_log" 2>&1 < /dev/null
    send_alert "[Warning] DB Health Alert: $ORACLE_SID" "$db_log"
}

# --- Function: Alert about an instance that cannot be checked at all ---
report_problem() {
    export ORACLE_SID="$1"
    local msg="$2"
    local db_log="${LOG_DIR}/db_result_${ORACLE_SID}.html"

    echo "[ERROR] ${ORACLE_SID}: ${msg}"
    printf '<html><body><h2>Database Health Report: %s</h2><p>ERROR: %s</p></body></html>\n' \
           "$ORACLE_SID" "$msg" > "$db_log"
    send_alert "[Warning] DB Health Alert: $ORACLE_SID" "$db_log"
}

# =============================================================================
# Execution
# =============================================================================
cd "$ORACLE_BASE" || exit 1

TARGET_SID="$1"
INSTANCES=$(list_running_instances)

if [[ -n "$TARGET_SID" ]]; then
    PMON_PID=$(awk -v s="$TARGET_SID" '$1 == s { print $2; exit }' <<< "$INSTANCES")
    if [[ -z "$PMON_PID" ]]; then
        report_problem "$TARGET_SID" "Instance is not running on $(hostname) (no ora_pmon_${TARGET_SID} process)."
        exit 1
    fi
    INSTANCES="${TARGET_SID} ${PMON_PID}"
elif [[ -z "$INSTANCES" ]]; then
    echo "[INFO] No running database instance found on $(hostname)."
    exit 0
fi

while read -r sid pid; do
    home=$(find_oracle_home "$sid" "$pid")
    if [[ -z "$home" ]]; then
        report_problem "$sid" "ORACLE_HOME could not be determined (checked /proc/${pid}/exe and ${ORATAB})."
        continue
    fi
    monitor_instance "$sid" "$home"
done <<< "$INSTANCES"

exit 0
