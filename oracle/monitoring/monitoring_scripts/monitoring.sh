#!/bin/bash
# -----------------------------------------------------------------------------
# Script Name : monitoring.sh
# Location    : /home/oracle/scripts/monitoring
# Purpose     : Monitor Oracle DB (incl. Data Guard) and send HTML alerts via
#               CURL (SMTP). Run from crontab every 30 minutes.
#
# Usage       : ./monitoring.sh            every running DB instance on this host
#               ./monitoring.sh <SID>      only that instance (mails if it is down)
# Crontab     : */30 * * * * /home/oracle/scripts/monitoring/monitoring.sh
#
# Nothing database specific is configured here. Running instances are found
# from their ora_pmon_<SID> processes, and each instance's ORACLE_HOME from the
# binary its pmon runs (/proc/<pid>/exe), falling back to /etc/oratab.
#
# Release version is defined ONCE, in monitoring.sql (DEFINE mon_version).
# This script reads it from there, so the two can never drift apart.
# Bump it on every change and add a CHANGELOG line in monitoring.sql.
# -----------------------------------------------------------------------------

# --- Configuration Section ---
ORACLE_BASE="/home/oracle/scripts/monitoring"
LOG_DIR="${ORACLE_BASE}/log"
SQL_SCRIPT="monitoring.sql"
ORATAB="/etc/oratab"

# A hung database would hang sqlplus - and with it this script - forever: no
# mail at all. sqlplus is killed after this many seconds and a mail says so.
# Set to 0 to disable.
SQLPLUS_TIMEOUT_SEC=600

# Housekeeping: delete rotated alert logs older than N days.
# Set to 0 to keep everything forever.
LOG_RETENTION_DAYS=30

# Last line of defence on mail size. monitoring.sql already caps its unbounded
# sections, so this should never fire - but an oversized mail can be rejected by
# the SMTP server, and a monitoring alert that never arrives is the worst
# possible outcome. Beyond this the body is cut and the mail says where the full
# report was kept. Set to 0 to disable.
MAX_MAIL_KB=512

# Email Settings
EMAIL_TO="databaseteam@mycomp.com"
EMAIL_FROM="oraclealerting@mycomp.com"
SMTP_URL="smtp://mailsender.mycomp.com:25"

# Timestamp
TIMESTAMP=$(date +'%Y%m%d_%H%M%S')

# Base PATH. Each instance gets its own ORACLE_HOME/bin in front of it, so the
# homes of different instances never pile up in PATH.
BASE_PATH="$PATH:/bin:/usr/bin:/usr/local/bin:."
export PATH="$BASE_PATH"

# Short hostname - goes into the mail subject so a full inbox stays readable.
# Resolved AFTER the PATH export: cron starts with a minimal PATH and this must
# not silently come back empty.
HOST_SHORT=$(hostname -s 2>/dev/null || uname -n 2>/dev/null)
[[ -z "$HOST_SHORT" ]] && HOST_SHORT="unknown-host"

# --- Input Validation ---
if [[ ! -f "${ORACLE_BASE}/${SQL_SCRIPT}" ]]; then
    echo "Error: ${ORACLE_BASE}/${SQL_SCRIPT} not found."
    exit 1
fi

mkdir -p "$LOG_DIR"

# --- Read the release version from the SQL script (single source of truth) ---
MON_VERSION=$(awk -F'"' '/^DEFINE[ \t]+mon_version/ {print $2; exit}' "${ORACLE_BASE}/${SQL_SCRIPT}")
[[ -z "$MON_VERSION" ]] && MON_VERSION="unknown"

# --- Function: Send Email via CURL ---
send_alert() {
    local subject="$1"
    local log_file="$2"

    # 1. Decide whether this run is worth a mail.
    #
    #    CASE SENSITIVE and anchored on purpose. The old pattern was
    #        grep -iqE 'SEND_MAIL|error|ERROR|ORA-'
    #    which matched the word "error" ANYWHERE in the file, including inside
    #    reported data. That made it impossible to print anything informational:
    #    a Data Guard message whose severity reads "Error" mailed on its own,
    #    even with no SEND_MAIL anywhere. Now:
    #
    #      SEND_MAIL      - a check deliberately raised an alert. The only
    #                       trigger that comes from the report itself.
    #      ^ERROR         - SQLPlus prints "ERROR at line N:" before a failed
    #                       statement and "ERROR:" before a failed logon, both
    #                       at the start of a line. This is the safety net that
    #                       surfaces a broken script (bad column, bad
    #                       ORACLE_HOME, logon denied). Data cells never match:
    #                       the severity value is "Error", not "ERROR".
    #      ^SP2-          - SQLPlus level failures, e.g. a missing script file.
    #
    #    A sqlplus binary that will not even start prints nothing we could grep,
    #    so its exit code is checked separately below.
    if [[ "$SQLPLUS_RC" -ne 0 ]] || grep -qE 'SEND_MAIL|^ERROR|^SP2-' "$log_file"; then

        echo "[ALERT] Issues detected on $ORACLE_SID. Preparing email..."

        # SID is part of the name: several instances on the same host can alert
        # in the same second, and they must not share (or delete) each other's
        # payload file while curl is still uploading it.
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
        # sed -n '/<html>/,$p' : Drops everything BEFORE the first <html> tag
        # sed 's/$/\r/'        : Adds a Carriage Return to every line for SMTP compliance
        local body_bytes
        body_bytes=$(wc -c < "$log_file")

        if [[ "$MAX_MAIL_KB" -gt 0 ]] && (( body_bytes > MAX_MAIL_KB * 1024 )); then
            echo "[WARN] Report is $(( body_bytes / 1024 )) KB, cutting the mail at ${MAX_MAIL_KB} KB."
            sed -n '/<html>/,$p' "$log_file" \
                | head -c $(( MAX_MAIL_KB * 1024 )) \
                | sed 's/$/\r/' >> "$email_temp"
            # The log file is renamed to this path right after a successful send.
            printf '<hr><p style="color:#8a4b00"><b>[MAIL TRUNCATED]</b> The report was %s KB and was cut at %s KB.<br>Full report on %s: %s</p>\r\n' \
                   "$(( body_bytes / 1024 ))" "$MAX_MAIL_KB" "$HOST_SHORT" "${log_file}_${TIMESTAMP}" >> "$email_temp"
            printf '</body></html>\r\n' >> "$email_temp"
        else
            sed -n '/<html>/,$p' "$log_file" | sed 's/$/\r/' >> "$email_temp"
        fi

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
# Only ora_pmon_* processes count, so ASM (asm_pmon_), MGMTDB (mdb_pmon_) and
# APX instances are left out.
list_running_instances() {
    ps -eo pid=,args= | awk '$2 ~ /^ora_pmon_/ { sub(/^ora_pmon_/, "", $2); print $2, $1 }'
}

# --- Function: Find the ORACLE_HOME of a running instance ---
# 1) The binary the pmon process runs: /proc/<pid>/exe -> $ORACLE_HOME/bin/oracle
#    (readable only when the instance runs as the same OS user as this script)
# 2) /etc/oratab, by SID, then by the SID without its trailing RAC instance
#    number (PRODDB1 -> PRODDB), since RAC oratab entries usually hold the DB name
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

# --- Function: Run the health report for one instance and mail if needed ---
monitor_instance() {
    export ORACLE_SID="$1"
    export ORACLE_HOME="$2"
    export PATH="${ORACLE_HOME}/bin:${BASE_PATH}"

    local db_log="${LOG_DIR}/db_result_${ORACLE_SID}.html"
    local runner=()

    echo "[INFO] Checking ${ORACLE_SID} (ORACLE_HOME=${ORACLE_HOME}, release ${MON_VERSION})"

    # timeout sends TERM after SQLPLUS_TIMEOUT_SEC and KILL 30 seconds later.
    if [[ "$SQLPLUS_TIMEOUT_SEC" -gt 0 ]] && command -v timeout >/dev/null 2>&1; then
        runner=(timeout -k 30 "$SQLPLUS_TIMEOUT_SEC")
    fi

    # The exit code is kept: if sqlplus cannot start at all there is nothing in
    # the log for grep to find, and a silent monitoring script is worse than a
    # noisy one. stdin comes from /dev/null so sqlplus can never read the
    # instance list that feeds the loop below. 9>&- closes the lock file for
    # sqlplus: a server process it leaves behind must not keep holding the lock
    # and silently block every later run.
    "${runner[@]}" sqlplus -s / as sysdba @"${SQL_SCRIPT}" > "$db_log" 2>&1 < /dev/null 9>&-
    SQLPLUS_RC=$?

    # A sqlplus that failed before printing the report (logon denied, hung at
    # connect and killed) leaves no <html> line. send_alert keeps only what
    # follows <html>, so the mail would arrive EMPTY. Wrap the raw output so the
    # mail shows what sqlplus said.
    if ! grep -q '<html>' "$db_log"; then
        local raw="${db_log}.raw"
        mv "$db_log" "$raw"
        {
            printf '<html><body><h2>Database Health Report: %s on %s</h2>\n' "$ORACLE_SID" "$HOST_SHORT"
            printf '<p>sqlplus exited with code %s before printing the report. Its output:</p><pre>\n' "$SQLPLUS_RC"
            sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' "$raw"
            printf '</pre>\n<span style="color:#777">monitoring release %s</span></body></html>\n' "$MON_VERSION"
        } > "$db_log"
        rm -f "$raw"
    fi

    # 124 = killed by TERM, 137 = still alive after TERM and killed by KILL
    if [[ "$SQLPLUS_RC" -eq 124 || "$SQLPLUS_RC" -eq 137 ]]; then
        echo "[ERROR] ${ORACLE_SID}: sqlplus did not finish within ${SQLPLUS_TIMEOUT_SEC}s and was killed."
        printf '<hr><p style="color:#b00000"><b>sqlplus did not finish within %s seconds and was killed.</b> The database may be hung and the report above is incomplete. SEND_MAIL</p>\n' \
               "$SQLPLUS_TIMEOUT_SEC" >> "$db_log"
    fi

    send_alert "[Warning] DB Health Alert: ${ORACLE_SID} @ ${HOST_SHORT}" "$db_log"
}

# --- Function: Mail about an instance that cannot be checked at all ---
report_problem() {
    export ORACLE_SID="$1"
    local msg="$2"
    local db_log="${LOG_DIR}/db_result_${ORACLE_SID}.html"

    echo "[ERROR] ${ORACLE_SID}: ${msg}"
    printf '<html><body><h2>Database Health Report: %s on %s</h2>\n<p>%s - SEND_MAIL</p>\n<span style="color:#777">monitoring release %s</span></body></html>\n' \
           "$ORACLE_SID" "$HOST_SHORT" "$msg" "$MON_VERSION" > "$db_log"
    SQLPLUS_RC=0
    send_alert "[Warning] DB Health Alert: ${ORACLE_SID} @ ${HOST_SHORT}" "$db_log"
}

# =============================================================================
# Execution
# =============================================================================
cd "$ORACLE_BASE" || exit 1

TARGET_SID="$1"

# One run at a time per target. A run that is still busy (many instances, a
# slow database) and the next cron run would otherwise overlap. Lock files are
# per target, so separate crontab lines for different SIDs never block each
# other. sqlplus' timeout bounds how long a run can hold the lock.
LOCK_FILE="${LOG_DIR}/.monitoring_${TARGET_SID:-ALL}.lock"
if command -v flock >/dev/null 2>&1; then
    exec 9>"$LOCK_FILE"
    if ! flock -n 9; then
        echo "[WARN] Previous run for ${TARGET_SID:-all instances} is still active, skipping this run."
        exit 0
    fi
fi

INSTANCES=$(list_running_instances)

# 1. Decide which instances to check
if [[ -n "$TARGET_SID" ]]; then
    PMON_PID=$(awk -v s="$TARGET_SID" '$1 == s { print $2; exit }' <<< "$INSTANCES")
    if [[ -z "$PMON_PID" ]]; then
        report_problem "$TARGET_SID" "Instance is not running on ${HOST_SHORT} (no ora_pmon_${TARGET_SID} process)."
        INSTANCES=""
    else
        INSTANCES="${TARGET_SID} ${PMON_PID}"
    fi
elif [[ -z "$INSTANCES" ]]; then
    echo "[INFO] No running database instance found on ${HOST_SHORT}."
fi

# 2. Check each instance with its own ORACLE_HOME
if [[ -n "$INSTANCES" ]]; then
    while read -r sid pid; do
        home=$(find_oracle_home "$sid" "$pid")
        if [[ -z "$home" ]]; then
            report_problem "$sid" "ORACLE_HOME could not be determined (checked /proc/${pid}/exe and ${ORATAB})."
            continue
        fi
        monitor_instance "$sid" "$home"
    done <<< "$INSTANCES"
fi

# 3. Housekeeping - rotated alert logs would otherwise grow without limit
if [[ "$LOG_RETENTION_DAYS" -gt 0 ]]; then
    find "$LOG_DIR" -maxdepth 1 -type f \
         \( -name "db_result_*.html_*" -o -name "email_payload_*.eml" \) \
         -mtime +"$LOG_RETENTION_DAYS" -delete 2>/dev/null
fi

exit 0
