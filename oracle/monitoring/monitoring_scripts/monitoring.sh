#!/bin/bash
ORACLE_BASE="/home/oracle/scripts/monitoring"
LOG_DIR="${ORACLE_BASE}/log"
SQL_SCRIPT="monitoring.sql"
ORATAB="/etc/oratab"

SQLPLUS_TIMEOUT_SEC=600

LOG_RETENTION_DAYS=30

MAX_MAIL_KB=512

EMAIL_TO="databaseteam@mycomp.com"
EMAIL_FROM="oraclealerting@mycomp.com"
SMTP_URL="smtp://mailsender.mycomp.com:25"

TIMESTAMP=$(date +'%Y%m%d_%H%M%S')

BASE_PATH="$PATH:/bin:/usr/bin:/usr/local/bin:."
export PATH="$BASE_PATH"

HOST_SHORT=$(hostname -s 2>/dev/null || uname -n 2>/dev/null)
[[ -z "$HOST_SHORT" ]] && HOST_SHORT="unknown-host"

if [[ ! -f "${ORACLE_BASE}/${SQL_SCRIPT}" ]]; then
    echo "Error: ${ORACLE_BASE}/${SQL_SCRIPT} not found."
    exit 1
fi

mkdir -p "$LOG_DIR"

MON_VERSION=$(awk -F'"' '/^DEFINE[ \t]+mon_version/ {print $2; exit}' "${ORACLE_BASE}/${SQL_SCRIPT}")
[[ -z "$MON_VERSION" ]] && MON_VERSION="unknown"

send_alert() {
    local subject="$1"
    local log_file="$2"

    if [[ "$SQLPLUS_RC" -ne 0 ]] || grep -qE 'SEND_MAIL|^ERROR|^SP2-' "$log_file"; then

        echo "[ALERT] Issues detected on $ORACLE_SID. Preparing email..."

        local email_temp="${LOG_DIR}/email_payload_${ORACLE_SID}_${TIMESTAMP}.eml"

        printf "From: %s\r\n" "$EMAIL_FROM" > "$email_temp"
        printf "To: %s\r\n" "$EMAIL_TO" >> "$email_temp"
        printf "Subject: %s\r\n" "$subject" >> "$email_temp"
        printf "MIME-Version: 1.0\r\n" >> "$email_temp"
        printf "Content-Type: text/html; charset=utf-8\r\n" >> "$email_temp"
        printf "\r\n" >> "$email_temp"

        local body_bytes
        body_bytes=$(wc -c < "$log_file")

        if [[ "$MAX_MAIL_KB" -gt 0 ]] && (( body_bytes > MAX_MAIL_KB * 1024 )); then
            echo "[WARN] Report is $(( body_bytes / 1024 )) KB, cutting the mail at ${MAX_MAIL_KB} KB."
            sed -n '/<html>/,$p' "$log_file" \
                | head -c $(( MAX_MAIL_KB * 1024 )) \
                | sed 's/$/\r/' >> "$email_temp"
            printf '<hr><p style="color:#8a4b00"><b>[MAIL TRUNCATED]</b> The report was %s KB and was cut at %s KB.<br>Full report on %s: %s</p>\r\n' \
                   "$(( body_bytes / 1024 ))" "$MAX_MAIL_KB" "$HOST_SHORT" "${log_file}_${TIMESTAMP}" >> "$email_temp"
            printf '</body></html>\r\n' >> "$email_temp"
        else
            sed -n '/<html>/,$p' "$log_file" | sed 's/$/\r/' >> "$email_temp"
        fi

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

        rm -f "$email_temp"

    else
        echo "[INFO] System Healthy. No email needed."
        [ -f "$log_file" ] && rm -f "$log_file"
    fi
}

list_running_instances() {
    ps -eo pid=,args= | awk '$2 ~ /^ora_pmon_/ { sub(/^ora_pmon_/, "", $2); print $2, $1 }'
}

find_oracle_home() {
    local sid="$1" pid="$2" exe home name

    exe=$(readlink "/proc/${pid}/exe" 2>/dev/null)
    exe="${exe% (deleted)}"
    home="${exe%/bin/oracle}"
    if [[ -n "$exe" && "$home" != "$exe" && -x "${home}/bin/sqlplus" ]]; then
        echo "$home"
        return 0
    fi

    if [[ -r "$ORATAB" ]]; then
        for name in "$sid" "$(echo "$sid" | sed -E 's/_?[0-9]+$//')"; do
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

list_oratab_entries() {
    [[ -r "$ORATAB" ]] || return 0
    awk -F: '{
        name = $1; flag = $3
        gsub(/^[ \t]+|[ \t]+$/, "", name); gsub(/^[ \t]+/, "", flag)
        if (name != "" && name !~ /^[#*+-]/) print name, toupper(substr(flag, 1, 1))
    }' "$ORATAB"
}

instance_is_running() {
    awk -v n="$1" -v names="$ORATAB_NAMES" '
        BEGIN { split(names, a, " "); for (i in a) known[a[i]] = 1 }
        $1 == n { found = 1 }
        !($1 in known) && $1 ~ ("^" n "_?[0-9]+$") { found = 1 }
        END { exit !found }' <<< "$INSTANCES"
}

listener_is_running() {
    ps -eo args= | awk '$1 ~ /(^|\/)tnslsnr$/ { found = 1 } END { exit !found }'
}

check_host() {
    local name flag oracle_on_host=""

    ORATAB_ENTRIES=$(list_oratab_entries)
    ORATAB_NAMES=$(awk '{ print $1 }' <<< "$ORATAB_ENTRIES" | tr '\n' ' ')
    [[ -n "$INSTANCES" ]] && oracle_on_host=yes

    while read -r name flag; do
        [[ "$flag" == "Y" ]] || continue
        oracle_on_host=yes
        instance_is_running "$name" && continue
        report_problem "$name" "Instance is not running on ${HOST_SHORT}, but ${ORATAB} marks it to start automatically (:Y). Set it to :N there if it is down on purpose."
    done <<< "$ORATAB_ENTRIES"

    if [[ -n "$oracle_on_host" ]] && ! listener_is_running; then
        report_problem "LISTENER" "No listener process (tnslsnr) is running on ${HOST_SHORT}."
    fi
}

monitor_instance() {
    export ORACLE_SID="$1"
    export ORACLE_HOME="$2"
    export PATH="${ORACLE_HOME}/bin:${BASE_PATH}"

    local db_log="${LOG_DIR}/db_result_${ORACLE_SID}.html"
    local runner=()

    echo "[INFO] Checking ${ORACLE_SID} (ORACLE_HOME=${ORACLE_HOME}, release ${MON_VERSION})"

    if [[ "$SQLPLUS_TIMEOUT_SEC" -gt 0 ]] && command -v timeout >/dev/null 2>&1; then
        runner=(timeout -k 30 "$SQLPLUS_TIMEOUT_SEC")
    fi

    "${runner[@]}" sqlplus -s / as sysdba @"${SQL_SCRIPT}" > "$db_log" 2>&1 < /dev/null 9>&-
    SQLPLUS_RC=$?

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

    if [[ "$SQLPLUS_RC" -eq 124 || "$SQLPLUS_RC" -eq 137 ]]; then
        echo "[ERROR] ${ORACLE_SID}: sqlplus did not finish within ${SQLPLUS_TIMEOUT_SEC}s and was killed."
        printf '<hr><p style="color:#b00000"><b>sqlplus did not finish within %s seconds and was killed.</b> The database may be hung and the report above is incomplete. SEND_MAIL</p>\n' \
               "$SQLPLUS_TIMEOUT_SEC" >> "$db_log"
    fi

    send_alert "[Warning] DB Health Alert: ${ORACLE_SID} @ ${HOST_SHORT}" "$db_log"
}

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

cd "$ORACLE_BASE" || exit 1

TARGET_SID="$1"

LOCK_FILE="${LOG_DIR}/.monitoring_${TARGET_SID:-ALL}.lock"
if command -v flock >/dev/null 2>&1; then
    exec 9>"$LOCK_FILE"
    if ! flock -n 9; then
        echo "[WARN] Previous run for ${TARGET_SID:-all instances} is still active, skipping this run."
        exit 0
    fi
fi

INSTANCES=$(list_running_instances)

if [[ -n "$TARGET_SID" ]]; then
    PMON_PID=$(awk -v s="$TARGET_SID" '$1 == s { print $2; exit }' <<< "$INSTANCES")
    if [[ -z "$PMON_PID" ]]; then
        report_problem "$TARGET_SID" "Instance is not running on ${HOST_SHORT} (no ora_pmon_${TARGET_SID} process)."
        INSTANCES=""
    else
        INSTANCES="${TARGET_SID} ${PMON_PID}"
    fi
else
    [[ -z "$INSTANCES" ]] && echo "[INFO] No running database instance found on ${HOST_SHORT}."
    check_host
fi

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

if [[ "$LOG_RETENTION_DAYS" -gt 0 ]]; then
    find "$LOG_DIR" -maxdepth 1 -type f \
         \( -name "db_result_*.html_*" -o -name "email_payload_*.eml" \) \
         -mtime +"$LOG_RETENTION_DAYS" -delete 2>/dev/null
fi

exit 0
