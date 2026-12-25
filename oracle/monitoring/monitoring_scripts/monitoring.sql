DEFINE mon_version = "2.9.0"

SET TERMOUT ON
SET TRIMSPOOL ON
SET FEEDBACK OFF
SET VERIFY OFF
SET LINESIZE 2000
SET PAGESIZE 9999
SET SERVEROUTPUT ON SIZE UNLIMITED
SET MARKUP HTML OFF

DEFINE alert_window_min = 30
DEFINE alert_max_rows = 20
DEFINE alert_crit_codes = "600|7445|700|4031|4030|1578|353|210|221|227|27072|27041|27063|257|16038|19809|19804|1652|1653|1654|1688|1691|20|18|445|27300|27301|27302"
DEFINE alert_crit_codes_primary = "312|313|321|27037"
DEFINE alert_crit_text = "terminating the instance due to (ORA )?error"
DEFINE alert_info_codes = "60|1555"
DEFINE alert_info_text = "Checkpoint not complete|cannot allocate new log|Starting ORACLE instance|Shutting down ORACLE instance|terminating the instance|Instance terminated by"
DEFINE asm_used_pct = 90
DEFINE asm_ignore_groups = "NONE"
DEFINE backup_on_role = "PRIMARY"
DEFINE dg_daily_from = "'0800'"
DEFINE dg_daily_to = "'0829'"
DEFINE dg_msg_severity = "'Error','Fatal'"
DEFINE dg_transport_lag_min = 15
DEFINE dg_apply_lag_min = 30
DEFINE dg_seq_gap = 3
DEFINE dg_stat_stale_min = 30
DEFINE dg_msg_window_min = 120
DEFINE dg_msg_max_rows = 20
DEFINE block_max_blockers = 20
DEFINE block_max_blocked = 10

COLUMN INSTANCE_NAME NEW_VALUE INSTANCE_NAME NOPRINT;
COLUMN host_name NEW_VALUE host_name NOPRINT;
select INSTANCE_NAME, TRIM(HOST_NAME) host_name from v$instance;

COLUMN current_database NEW_VALUE current_database NOPRINT;
SELECT rpad(name, 17) current_database FROM v$database;

COLUMN current_date NEW_VALUE current_date NOPRINT;
ALTER session set nls_date_format='DD-MON-YYYY HH24:MI:SS';
SELECT sysdate current_date FROM v$database;

COLUMN db_role      NEW_VALUE db_role      NOPRINT;
COLUMN db_open_mode NEW_VALUE db_open_mode NOPRINT;
COLUMN db_uname NEW_VALUE db_uname NOPRINT;
SELECT database_role db_role,
       open_mode     db_open_mode,
       db_unique_name db_uname
  FROM v$database;

COLUMN dg_enabled NEW_VALUE dg_enabled NOPRINT;
SELECT CASE
          WHEN TRIM('&db_role') <> 'PRIMARY'                                          THEN 'YES'
          WHEN (SELECT COUNT(*) FROM v$archive_dest
                 WHERE target = 'STANDBY' AND destination IS NOT NULL) > 0      THEN 'YES'
          WHEN (SELECT COUNT(*) FROM v$dataguard_config) > 1                    THEN 'YES'
          ELSE 'NO'
       END dg_enabled
  FROM dual;

COLUMN report_inst    NEW_VALUE report_inst    NOPRINT;
COLUMN is_report_inst NEW_VALUE is_report_inst NOPRINT;
SELECT TO_CHAR(r.report_inst) report_inst,
       CASE WHEN r.report_inst = TO_NUMBER(SYS_CONTEXT('USERENV', 'INSTANCE'))
            THEN 'YES' ELSE 'NO'
       END is_report_inst
  FROM (SELECT NVL((SELECT MIN(inst_id) FROM gv$managed_standby WHERE process LIKE 'MRP%'),
                   (SELECT MIN(inst_id) FROM gv$instance)) report_inst
          FROM dual) r;

PROMPT <html>
PROMPT <head>
PROMPT <style type='text/css'>
PROMPT body {font:10pt Arial,Helvetica,sans-serif; color:black; background:white;}
PROMPT table {border-collapse:collapse; width:95%; border:1px solid #ccc; margin-bottom:20px;}
PROMPT th {background:#005c99; color:white; padding:8px; border:1px solid #ccc; text-align:left;}
PROMPT td {padding:5px; border:1px solid #ccc;}
PROMPT h3 {color:#005c99; border-bottom: 2px solid #005c99; padding-bottom: 5px; margin-top: 30px;}
PROMPT h3.dg {color:#8a4b00; border-bottom: 2px solid #8a4b00;}
PROMPT .log-text {font-family: 'Courier New', monospace; background: #f4f4f4; padding: 10px; border: 1px solid #ddd;}
PROMPT </style>
PROMPT </head>
PROMPT <body>

PROMPT <h2>Database Health Report: &INSTANCE_NAME on &host_name</h2>
PROMPT <b>Host:</b> &host_name | <b>Instance:</b> &INSTANCE_NAME | <b>DB Unique Name:</b> &db_uname
PROMPT <br><b>Date:</b> &current_date
PROMPT <br><b>Role:</b> &db_role | <b>Open Mode:</b> &db_open_mode | <b>Data Guard:</b> &dg_enabled
PROMPT <br><b>Database-wide checks run on instance:</b> &report_inst (this one: &is_report_inst)
PROMPT <br><span style='color:#777'>monitoring release &mon_version</span>
PROMPT <hr>

SET MARKUP HTML ON HEAD "" BODY "" TABLE "border='1'" ENTMAP OFF

PROMPT <h3>Tablespace Usage (>90%)</h3>
PROMPT <div class='log-text'><pre>

DECLARE
   TYPE t_refcur IS REF CURSOR;
   c_ts      t_refcur;
   v_sql     VARCHAR2(4000);
   v_con     VARCHAR2(128);
   v_name    VARCHAR2(128);
   v_used    NUMBER;
   v_max     NUMBER;
   v_pct     NUMBER;
   v_header  BOOLEAN := FALSE;
BEGIN
   IF TRIM('&is_report_inst') <> 'YES' THEN
      DBMS_OUTPUT.PUT_LINE('Skipped: database-wide check, reported by instance &report_inst');
      RETURN;
   END IF;

   IF TRIM('&db_role') = 'PHYSICAL STANDBY' THEN
      DBMS_OUTPUT.PUT_LINE('Skipped: physical standby, tablespace usage is checked on the primary.');
      RETURN;
   END IF;

   IF TRIM('&db_open_mode') NOT LIKE 'READ%' THEN
      DBMS_OUTPUT.PUT_LINE('Skipped: database is not open, dictionary views are not available.');
      RETURN;
   END IF;

   v_sql :=
      'SELECT NVL(c.name, ''-''),
              m.tablespace_name,
              ROUND(m.used_space      * t.block_size / 1024 / 1024),
              ROUND(m.tablespace_size * t.block_size / 1024 / 1024),
              ROUND(m.used_percent, 2)
         FROM cdb_tablespace_usage_metrics m
         JOIN cdb_tablespaces t
           ON t.con_id          = m.con_id
          AND t.tablespace_name = m.tablespace_name
         LEFT JOIN v$containers c
           ON c.con_id = m.con_id
        WHERE t.contents = ''PERMANENT''
          AND NVL(c.name, ''-'') <> ''PDB$SEED''
          AND m.used_percent > 90
        ORDER BY m.used_percent DESC';

   OPEN c_ts FOR v_sql;
   LOOP
      FETCH c_ts INTO v_con, v_name, v_used, v_max, v_pct;
      EXIT WHEN c_ts%NOTFOUND;

      IF NOT v_header THEN
         DBMS_OUTPUT.PUT_LINE(RPAD('CONTAINER', 20) || RPAD('TABLESPACE', 32)
                           || LPAD('USED_MB', 14) || LPAD('MAX_MB', 14)
                           || LPAD('PCT_USED', 10));
         DBMS_OUTPUT.PUT_LINE(RPAD('-', 90, '-'));
         v_header := TRUE;
      END IF;

      DBMS_OUTPUT.PUT_LINE(RPAD(v_con, 20)
                        || RPAD(v_name, 32)
                        || LPAD(TO_CHAR(v_used, '99999999990'), 14)
                        || LPAD(TO_CHAR(v_max,  '99999999990'), 14)
                        || LPAD(TO_CHAR(v_pct,  '990.99'), 10)
                        || '   SEND_MAIL');
   END LOOP;
   CLOSE c_ts;
END;
/
PROMPT </pre></div>

PROMPT <h3>ASM Disk Group Usage (>&asm_used_pct%)</h3>
SELECT name, type, state, total_mb, free_mb, required_mirror_free_mb, usable_file_mb,
       pct_used,
       'SEND_MAIL' mail_check
  FROM (SELECT name, type, state, total_mb, free_mb, required_mirror_free_mb, usable_file_mb,
               ROUND((total_mb - free_mb) * 100 / NULLIF(total_mb - required_mirror_free_mb, 0), 1) pct_used
          FROM v$asm_diskgroup)
 WHERE pct_used > &asm_used_pct
   AND INSTR(',' || UPPER(REPLACE('&asm_ignore_groups', ' ')) || ',', ',' || name || ',') = 0
   AND TRIM('&is_report_inst') = 'YES'
 ORDER BY pct_used DESC;

PROMPT <h3>Recovery Area Usage (>90%)</h3>
SELECT name,
       ceil( space_limit / 1024 / 1024) SIZE_M,
       ceil( space_used  / 1024 / 1024) USED_M,
       ceil( space_reclaimable  / 1024 / 1024) RECLAIMABLE_M,
       decode( nvl( space_used, 0), 0, 0, ceil ( ( ( space_used - space_reclaimable ) / space_limit) * 100) ) PCT_USED,
       'SEND_MAIL' mail_check
  FROM v$recovery_file_dest
WHERE decode( nvl( space_used, 0), 0, 0, ceil ( ( ( space_used - space_reclaimable ) / space_limit) * 100) ) > 90
  AND TRIM('&is_report_inst') = 'YES'
ORDER BY name;

PROMPT <h3>Backup Issues (Last 1 Hour) </h3>
SELECT NVL(object_type, operation) operation,
       mbytes_processed,
       ROUND(input_bytes / 1024 / 1024, 2) input_mb,
       ROUND(output_bytes / 1024 / 1024, 2) output_mb,
       start_time, end_time,
       STATUS,
       'SEND_MAIL' mail_check
  FROM v$rman_status
 WHERE operation != 'RMAN'
   AND NVL(end_time, SYSDATE) >= SYSDATE - 1/24
   AND output_device_type IS NOT NULL
   AND status NOT IN ('COMPLETED', 'RUNNING', 'COMPLETED WITH WARNINGS', 'RUNNING WITH WARNINGS')
   AND TRIM('&is_report_inst') = 'YES'
UNION ALL
SELECT 'BACKUP DOESNT EXIST' operation, 0, 0, 0,
       last_backup start_time, SYSDATE end_time,
       'MISSING' STATUS,
       'SEND_MAIL' mail_check
  FROM (SELECT MAX(end_time) last_backup
          FROM v$rman_status
         WHERE operation LIKE 'BACKUP%'
           AND object_type IN ('DB FULL', 'DB INCR')
           AND status IN ('COMPLETED', 'COMPLETED WITH WARNINGS'))
 WHERE TRIM('&db_role') = '&backup_on_role'
   AND TRIM('&is_report_inst') = 'YES'
   AND NVL(last_backup, DATE '1900-01-01') < SYSDATE - 1
UNION ALL
SELECT 'ARCHIVELOG BACKUP MISSING > 5h' operation, 0, 0, 0,
       last_backup start_time, SYSDATE end_time,
       'MISSING' STATUS,
       'SEND_MAIL' mail_check
  FROM (SELECT MAX(end_time) last_backup
          FROM v$rman_status
         WHERE operation LIKE 'BACKUP%'
           AND object_type LIKE 'ARCHIVELOG%'
           AND status IN ('COMPLETED', 'COMPLETED WITH WARNINGS'))
 WHERE TRIM('&db_role') = '&backup_on_role'
   AND TRIM('&is_report_inst') = 'YES'
   AND NVL(last_backup, DATE '1900-01-01') < SYSDATE - 5/24;

PROMPT <h3>High PGA Usage Check</h3>
PROMPT <div class='log-text'><pre>

DECLARE
    pga_target_mb   NUMBER;
    pga_limit_mb    NUMBER;
    mem_target_mb   NUMBER;
    sga_used_mb     NUMBER;
    pga_alloc_mb    NUMBER;

    limit_type      VARCHAR2(20);
    effective_limit NUMBER;
    is_danger       BOOLEAN;
BEGIN
    FOR i IN (SELECT inst_id FROM gv$instance
               WHERE inst_id = TO_NUMBER(SYS_CONTEXT('USERENV', 'INSTANCE'))) LOOP

        SELECT ROUND(TO_NUMBER(value)/1024/1024, 0)
          INTO pga_target_mb
          FROM gv$parameter
         WHERE name = 'pga_aggregate_target'
           AND inst_id = i.inst_id;

        SELECT ROUND(TO_NUMBER(value)/1024/1024, 0)
          INTO mem_target_mb
          FROM gv$parameter
         WHERE name = 'memory_target'
           AND inst_id = i.inst_id;

        SELECT ROUND(TO_NUMBER(value)/1024/1024, 0)
          INTO pga_limit_mb
          FROM gv$parameter
         WHERE name = 'pga_aggregate_limit'
           AND inst_id = i.inst_id;

        SELECT ROUND(GREATEST(
                   NVL((SELECT value FROM gv$pgastat
                         WHERE name = 'total PGA allocated' AND inst_id = i.inst_id), 0),
                   NVL((SELECT SUM(pga_alloc_mem) FROM gv$process
                         WHERE inst_id = i.inst_id), 0)
               ) / 1024 / 1024, 0)
          INTO pga_alloc_mb
          FROM dual;

        is_danger       := FALSE;
        effective_limit := NULL;

        IF pga_limit_mb > 0 THEN
            limit_type      := 'HARD_LIMIT';
            effective_limit := pga_limit_mb;
            IF pga_alloc_mb >= pga_limit_mb * 0.90 THEN
                is_danger := TRUE;
            END IF;

        ELSIF mem_target_mb > 0 THEN
            limit_type := 'MEM_TARGET';

            SELECT ROUND(SUM(bytes)/1024/1024, 0)
              INTO sga_used_mb
              FROM gv$sgastat
             WHERE inst_id = i.inst_id
               AND name <> 'free memory';

            effective_limit := GREATEST(mem_target_mb - sga_used_mb, 0);
            IF effective_limit > 0 AND pga_alloc_mb >= effective_limit * 0.95 THEN
                is_danger := TRUE;
            END IF;

        ELSE
            limit_type      := 'SOFT_TARGET';
            effective_limit := pga_target_mb;
            IF pga_target_mb > 0 AND pga_alloc_mb > pga_target_mb THEN
                is_danger := TRUE;
            END IF;
        END IF;

        IF is_danger THEN
            DBMS_OUTPUT.PUT_LINE(
                'High PGA (' || limit_type || ') on Inst ' || i.inst_id ||
                ' | Used: ' || pga_alloc_mb || 'MB / Limit: ' || effective_limit || 'MB - SEND_MAIL'
            );

            FOR r IN (
                SELECT s.sid, s.serial#, NVL(s.username, 'background') AS username,
                       ROUND(p.pga_alloc_mem/1024/1024, 2) pga_mb
                  FROM gv$process p
                  JOIN gv$session s
                    ON s.paddr   = p.addr
                   AND s.inst_id = p.inst_id
                 WHERE s.inst_id = i.inst_id
                 ORDER BY p.pga_alloc_mem DESC
                 FETCH FIRST 1 ROWS ONLY
            ) LOOP
                DBMS_OUTPUT.PUT_LINE(
                    ' -> Top Session: ' || r.sid || ',' || r.serial# || ',@' || i.inst_id ||
                    ' (' || r.username || ') using ' || r.pga_mb || ' MB'
                );
            END LOOP;
        END IF;

    END LOOP;
END;
/
PROMPT </pre></div>

PROMPT <h3>Blocking Sessions (>300 secs)</h3>
PROMPT <div class='log-text'><pre>

SET SERVEROUTPUT ON SIZE 1000000

DECLARE
   v_object   VARCHAR2(600);
BEGIN
   DBMS_OUTPUT.enable(1000000);

   IF TRIM('&is_report_inst') <> 'YES' THEN
      DBMS_OUTPUT.put_line('Skipped: database-wide check, reported by instance &report_inst');
      RETURN;
   END IF;

   FOR do_loop IN (
        SELECT
            b.inst_id       AS inst,
            b.sid           AS session_id,
            b.serial#       AS serial,
            b.username      AS blocker_user,
            b.sql_id        AS blocker_sql_id,
            b.program       AS blocker_program,
            MAX(s.seconds_in_wait) AS secs,
            COUNT(*)        AS blocked_count,
            CASE
                WHEN b.program LIKE '%(J%)%' THEN 'DONT_MAIL'
                ELSE 'SEND_MAIL'
            END AS mail_check
        FROM gv$session s
        JOIN gv$session b
          ON b.inst_id = s.blocking_instance
         AND b.sid     = s.blocking_session
        WHERE s.blocking_session_status = 'VALID'
          AND s.seconds_in_wait > 300
          AND NVL(b.username, '-') NOT IN ('SYS', 'SYSTEM', 'SYSMAN')
        GROUP BY
            b.inst_id,
            b.sid,
            b.serial#,
            b.username,
            b.sql_id,
            b.program
        ORDER BY MAX(s.seconds_in_wait) DESC
        FETCH FIRST &block_max_blockers ROWS ONLY
   ) LOOP

        DBMS_OUTPUT.put_line(
            'Blocking Session : ' ||
            do_loop.session_id || ' @' || do_loop.inst ||
            ' for ' || do_loop.secs || ' secs - ' ||
            do_loop.mail_check
        );

        DBMS_OUTPUT.put_line('Blocker User  : ' || do_loop.blocker_user);
        DBMS_OUTPUT.put_line('Blocker SQL   : ' || do_loop.blocker_sql_id);
        DBMS_OUTPUT.put_line('Program       : ' || do_loop.blocker_program);
        DBMS_OUTPUT.put_line('Blocked Count : ' || do_loop.blocked_count);

        DBMS_OUTPUT.put_line(
            'Kill Script : ALTER SYSTEM KILL SESSION ''' ||
            do_loop.session_id || ',' || do_loop.serial || ',@' || do_loop.inst ||
            ''' IMMEDIATE;'
        );

        IF do_loop.mail_check = 'SEND_MAIL' THEN

            FOR next_loop IN (
                SELECT
                    s.inst_id,
                    s.sid,
                    s.serial#,
                    s.username,
                    s.seconds_in_wait,
                    s.event,
                    s.sql_id,
                    s.program,
                    s.row_wait_obj#   AS obj_id,
                    s.con_id          AS con_id
                FROM gv$session s
                WHERE s.blocking_session_status = 'VALID'
                  AND s.blocking_instance = do_loop.inst
                  AND s.blocking_session  = do_loop.session_id
                  AND s.seconds_in_wait > 300
                ORDER BY s.seconds_in_wait DESC
                FETCH FIRST &block_max_blocked ROWS ONLY
            ) LOOP

                DBMS_OUTPUT.put_line(
                    '   -> Blocked Session : ' ||
                    next_loop.sid || ' @' || next_loop.inst_id ||
                    ' for ' || next_loop.seconds_in_wait || ' secs'
                );

                DBMS_OUTPUT.put_line('      Blocked User : ' || next_loop.username);
                DBMS_OUTPUT.put_line('      Blocked SQL  : ' || next_loop.sql_id);
                DBMS_OUTPUT.put_line('      Wait Event   : ' || next_loop.event);
                DBMS_OUTPUT.put_line('      Program      : ' || next_loop.program);

                v_object := NULL;
                IF NVL(next_loop.obj_id, -1) > 0 THEN
                   BEGIN
                      EXECUTE IMMEDIATE
                         'SELECT o.owner || ''.'' || o.object_name || '' ('' || o.object_type || '')'''
                      || '       || DECODE(o.con_id, 0, NULL, '' in '' || c.name)'
                      || '  FROM cdb_objects o'
                      || '  LEFT JOIN v$containers c ON c.con_id = o.con_id'
                      || ' WHERE o.object_id = :1 AND o.con_id = :2 AND ROWNUM = 1'
                         INTO v_object USING next_loop.obj_id, next_loop.con_id;
                   EXCEPTION
                      WHEN OTHERS THEN v_object := NULL;
                   END;
                END IF;

                IF v_object IS NOT NULL THEN
                    DBMS_OUTPUT.put_line('      Object       : ' || v_object);
                ELSE
                    DBMS_OUTPUT.put_line('      Object       : N/A');
                END IF;

            END LOOP;

        END IF;

        DBMS_OUTPUT.put_line('----------------------------------------');

   END LOOP;
END;
/

PROMPT </pre></div>

PROMPT <h3>Parameter Limits (>90%)</h3>

select inst_id, resource_name, current_utilization, max_utilization, limit_value,
       round(pct) current_pct,
       'SEND_MAIL' mail_check
  from (select inst_id, resource_name, current_utilization, max_utilization, limit_value,
               current_utilization * 100
                 / NULLIF(TO_NUMBER(limit_value DEFAULT NULL ON CONVERSION ERROR), 0) pct
          from gv$resource_limit
         where resource_name in ('sessions', 'processes')
           and inst_id = TO_NUMBER(SYS_CONTEXT('USERENV', 'INSTANCE')))
 where pct > 90;

PROMPT <h3>Archiver Status</h3>
SELECT instance_name, archiver, database_status, 'SEND_MAIL' mail_check
  FROM v$instance
 WHERE archiver = 'FAILED'
    OR database_status <> 'ACTIVE';

PROMPT <h3>Alert Log - Critical Messages (last &alert_window_min min)</h3>
SELECT '<code>' || REPLACE(REPLACE(REPLACE(msg_key, CHR(38), CHR(38) || 'amp;'),
                                                    '<',     CHR(38) || 'lt;'),
                                                    '>',     CHR(38) || 'gt;') || '</code>' msg_key,
       container,
       cnt times,
       TO_CHAR(first_ts, 'DD-MON-YYYY HH24:MI:SS') first_seen,
       TO_CHAR(last_ts,  'DD-MON-YYYY HH24:MI:SS') last_seen,
       '<code>' || REPLACE(REPLACE(REPLACE(sample, CHR(38), CHR(38) || 'amp;'),
                                                   '<',     CHR(38) || 'lt;'),
                                                   '>',     CHR(38) || 'gt;') || '</code>' last_message,
       'SEND_MAIL' mail_check
  FROM (
        SELECT c.msg_key,
               c.container,
               COUNT(*) cnt,
               MIN(c.ts) first_ts,
               MAX(c.ts) last_ts,
               MAX(SUBSTR(c.txt, 1, 400)) KEEP (DENSE_RANK LAST ORDER BY c.ts) sample
          FROM (
                SELECT m.*,
                       NVL2(REGEXP_SUBSTR(txt, 'ORA-[0-9]+'),
                            'ORA-' || LPAD(REGEXP_SUBSTR(txt, 'ORA-0*([0-9]+)', 1, 1, NULL, 1), 5, '0'),
                            SUBSTR(txt, 1, 40)) msg_key,
                       CASE
                          WHEN REGEXP_LIKE(txt, 'ORA-0*(&alert_crit_codes)([^0-9]|$)') THEN 'CRIT'
                          WHEN REGEXP_LIKE(txt, '&alert_crit_text')                    THEN 'CRIT'
                          WHEN REGEXP_LIKE(txt, 'ORA-0*(&alert_crit_codes_primary)([^0-9]|$)')
                               OR lvl = 1
                               THEN CASE WHEN TRIM('&db_role') = 'PRIMARY' THEN 'CRIT' ELSE 'INFO' END
                          WHEN REGEXP_LIKE(txt, 'ORA-0*(&alert_info_codes)([^0-9]|$)') THEN 'INFO'
                          WHEN REGEXP_LIKE(txt, '&alert_info_text')                    THEN 'INFO'
                       END cls
                  FROM (
                        SELECT a.originating_timestamp ts,
                               NVL(a.container_name, '-') container,
                               a.message_level lvl,
                               REPLACE(REPLACE(RTRIM(a.message_text, CHR(10) || CHR(13) || ' '), CHR(13)), CHR(10), ' | ') txt
                          FROM x$dbgalertext a
                         WHERE a.originating_timestamp > SYSTIMESTAMP - NUMTODSINTERVAL(&alert_window_min, 'MINUTE')) m) c
         WHERE c.cls = 'CRIT'
         GROUP BY c.msg_key, c.container)
 ORDER BY last_ts DESC
 FETCH FIRST &alert_max_rows ROWS ONLY;

PROMPT <h3>Alert Log - Other Notable Messages (informational, last &alert_window_min min)</h3>
SELECT '<code>' || REPLACE(REPLACE(REPLACE(msg_key, CHR(38), CHR(38) || 'amp;'),
                                                    '<',     CHR(38) || 'lt;'),
                                                    '>',     CHR(38) || 'gt;') || '</code>' msg_key,
       container,
       cnt times,
       TO_CHAR(first_ts, 'DD-MON-YYYY HH24:MI:SS') first_seen,
       TO_CHAR(last_ts,  'DD-MON-YYYY HH24:MI:SS') last_seen,
       '<code>' || REPLACE(REPLACE(REPLACE(sample, CHR(38), CHR(38) || 'amp;'),
                                                   '<',     CHR(38) || 'lt;'),
                                                   '>',     CHR(38) || 'gt;') || '</code>' last_message
  FROM (SELECT c.msg_key,
               c.container,
               COUNT(*) cnt,
               MIN(c.ts) first_ts,
               MAX(c.ts) last_ts,
               MAX(SUBSTR(c.txt, 1, 400)) KEEP (DENSE_RANK LAST ORDER BY c.ts) sample
          FROM (SELECT m.*,
                       NVL2(REGEXP_SUBSTR(txt, 'ORA-[0-9]+'),
                            'ORA-' || LPAD(REGEXP_SUBSTR(txt, 'ORA-0*([0-9]+)', 1, 1, NULL, 1), 5, '0'),
                            SUBSTR(txt, 1, 40)) msg_key,
                       CASE
                          WHEN REGEXP_LIKE(txt, 'ORA-0*(&alert_crit_codes)([^0-9]|$)') THEN 'CRIT'
                          WHEN REGEXP_LIKE(txt, '&alert_crit_text')                    THEN 'CRIT'
                          WHEN REGEXP_LIKE(txt, 'ORA-0*(&alert_crit_codes_primary)([^0-9]|$)')
                               OR lvl = 1
                               THEN CASE WHEN TRIM('&db_role') = 'PRIMARY' THEN 'CRIT' ELSE 'INFO' END
                          WHEN REGEXP_LIKE(txt, 'ORA-0*(&alert_info_codes)([^0-9]|$)') THEN 'INFO'
                          WHEN REGEXP_LIKE(txt, '&alert_info_text')                    THEN 'INFO'
                       END cls
                  FROM (SELECT a.originating_timestamp ts,
                               NVL(a.container_name, '-') container,
                               a.message_level lvl,
                               REPLACE(REPLACE(RTRIM(a.message_text, CHR(10) || CHR(13) || ' '), CHR(13)), CHR(10), ' | ') txt
                          FROM x$dbgalertext a
                         WHERE a.originating_timestamp > SYSTIMESTAMP - NUMTODSINTERVAL(&alert_window_min, 'MINUTE')) m) c
         WHERE c.cls = 'INFO'
         GROUP BY c.msg_key, c.container)
 ORDER BY last_ts DESC
 FETCH FIRST &alert_max_rows ROWS ONLY;

PROMPT <h3 class='dg'>Data Guard Configuration Summary</h3>
SELECT db_unique_name,
       database_role,
       open_mode,
       protection_mode,
       protection_level,
       dataguard_broker broker,
       switchover_status,
       force_logging,
       flashback_on
  FROM v$database
 WHERE TRIM('&dg_enabled') = 'YES'
   AND TRIM('&is_report_inst') = 'YES';

PROMPT <h3 class='dg'>Data Guard Role and Process Checks</h3>
SELECT dg_check, dg_detail, 'SEND_MAIL' mail_check
  FROM (
        SELECT 'REDO APPLY IS NOT RUNNING (no MRP process)' dg_check,
               'Standby ' || (SELECT db_unique_name FROM v$database)
                          || ' - start with: ALTER DATABASE RECOVER MANAGED STANDBY DATABASE DISCONNECT FROM SESSION' dg_detail
          FROM dual
         WHERE TRIM('&db_role') = 'PHYSICAL STANDBY'
           AND NOT EXISTS (SELECT 1 FROM gv$managed_standby WHERE process LIKE 'MRP%')
        UNION ALL
        SELECT 'REDO APPLY PROCESS IN BAD STATE: ' || m.process,
               'inst=' || m.inst_id || ' status=' || m.status
                       || ' thread=' || m.thread# || ' sequence=' || m.sequence#
          FROM gv$managed_standby m
         WHERE TRIM('&db_role') = 'PHYSICAL STANDBY'
           AND m.process LIKE 'MRP%'
           AND m.status NOT IN ('APPLYING_LOG', 'WAIT_FOR_LOG', 'IDLE')
        UNION ALL
        SELECT 'REDO IS NOT ARRIVING (no RFS process on standby)',
               'Check listener / tnsnames / log_archive_dest on the primary'
          FROM dual
         WHERE TRIM('&db_role') = 'PHYSICAL STANDBY'
           AND NOT EXISTS (SELECT 1 FROM gv$managed_standby WHERE process = 'RFS')
        UNION ALL
        SELECT 'STANDBY REDO LOGS ARE MISSING',
               'Real-time apply is not possible, apply lag will always be at least one log'
               || ' (config check, reported once a day)'
          FROM dual
         WHERE TRIM('&db_role') = 'PHYSICAL STANDBY'
           AND TO_CHAR(SYSDATE, 'HH24MI') BETWEEN &dg_daily_from AND &dg_daily_to
           AND NOT EXISTS (SELECT 1 FROM v$standby_log)
        UNION ALL
        SELECT 'DATA GUARD STATISTICS ARE STALE',
               'apply lag last computed at ' || time_computed
          FROM v$dataguard_stats
         WHERE TRIM('&db_role') = 'PHYSICAL STANDBY'
           AND name = 'apply lag'
           AND time_computed IS NOT NULL
           AND CASE WHEN VALIDATE_CONVERSION(time_computed AS DATE,
                                             'MM/DD/YYYY HH24:MI:SS') = 1
                    THEN (SYSDATE - TO_DATE(time_computed,
                                            'MM/DD/YYYY HH24:MI:SS')) * 1440
                    ELSE 0
               END > &dg_stat_stale_min
        UNION ALL
        SELECT 'PROTECTION LEVEL DOES NOT MATCH PROTECTION MODE',
               'mode=' || protection_mode || ' level=' || protection_level
          FROM v$database
         WHERE TRIM('&db_role') = 'PRIMARY'
           AND TRIM('&dg_enabled') = 'YES'
           AND protection_mode <> protection_level
        UNION ALL
        SELECT 'FORCE LOGGING IS DISABLED ON PRIMARY',
               'force_logging=' || force_logging
               || ' (config check, reported once a day)'
          FROM v$database
         WHERE TRIM('&db_role') = 'PRIMARY'
           AND TRIM('&dg_enabled') = 'YES'
           AND TO_CHAR(SYSDATE, 'HH24MI') BETWEEN &dg_daily_from AND &dg_daily_to
           AND force_logging <> 'YES'
       )
 WHERE TRIM('&is_report_inst') = 'YES';

PROMPT <h3 class='dg'>Data Guard Lag (transport over &dg_transport_lag_min min / apply over &dg_apply_lag_min min)</h3>
SELECT dg_stat,
       lag_value,
       ROUND(lag_min, 1) lag_minutes,
       time_computed,
       'SEND_MAIL' mail_check
  FROM (SELECT name  dg_stat,
               value lag_value,
               time_computed,
               CASE WHEN REGEXP_LIKE(value, '^\+[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}$')
                    THEN EXTRACT(DAY    FROM TO_DSINTERVAL(value)) * 1440
                       + EXTRACT(HOUR   FROM TO_DSINTERVAL(value)) * 60
                       + EXTRACT(MINUTE FROM TO_DSINTERVAL(value))
                       + EXTRACT(SECOND FROM TO_DSINTERVAL(value)) / 60
                    ELSE 0
               END lag_min
          FROM v$dataguard_stats
         WHERE TRIM('&db_role') = 'PHYSICAL STANDBY'
           AND name IN ('transport lag', 'apply lag'))
 WHERE TRIM('&is_report_inst') = 'YES'
   AND (   (dg_stat = 'transport lag' AND lag_min > &dg_transport_lag_min)
        OR (dg_stat = 'apply lag'     AND lag_min > &dg_apply_lag_min))
 ORDER BY dg_stat;

PROMPT <h3 class='dg'>Data Guard Archive Gap</h3>
SELECT thread#,
       low_sequence#,
       high_sequence#,
       high_sequence# - low_sequence# + 1 missing_logs,
       'SEND_MAIL' mail_check
  FROM v$archive_gap
 WHERE TRIM('&db_role') = 'PHYSICAL STANDBY'
   AND TRIM('&is_report_inst') = 'YES';

PROMPT <h3 class='dg'>Data Guard Apply Sequence Gap (more than &dg_seq_gap logs)</h3>
SELECT thread#,
       max_received_seq,
       max_applied_seq,
       NVL(max_received_seq, 0) - NVL(max_applied_seq, 0) logs_behind,
       'SEND_MAIL' mail_check
  FROM (SELECT thread#,
               MAX(sequence#) max_received_seq,
               MAX(CASE WHEN applied IN ('YES', 'IN-MEMORY') THEN sequence# END) max_applied_seq
          FROM v$archived_log
         WHERE TRIM('&db_role') = 'PHYSICAL STANDBY'
           AND TRIM('&is_report_inst') = 'YES'
           AND resetlogs_change# = (SELECT resetlogs_change# FROM v$database)
         GROUP BY thread#)
 WHERE NVL(max_received_seq, 0) - NVL(max_applied_seq, 0) > &dg_seq_gap;

PROMPT <h3 class='dg'>Data Guard Transport Destinations (Primary)</h3>
SELECT s.inst_id,
       s.dest_id,
       s.dest_name,
       s.destination,
       s.status,
       s.type,
       s.gap_status,
       s.database_mode,
       s.recovery_mode,
       SUBSTR(s.error, 1, 200) dest_message,
       'SEND_MAIL' mail_check
  FROM gv$archive_dest_status s
 WHERE TRIM('&db_role') = 'PRIMARY'
   AND TRIM('&is_report_inst') = 'YES'
   AND s.destination IS NOT NULL
   AND (s.inst_id, s.dest_id) IN (SELECT d.inst_id, d.dest_id
                                    FROM gv$archive_dest d
                                   WHERE d.target = 'STANDBY'
                                     AND d.destination IS NOT NULL)
   AND (s.status <> 'VALID' OR NVL(s.gap_status, 'NO GAP') <> 'NO GAP');

PROMPT <h3 class='dg'>Data Guard Messages (informational, last &dg_msg_window_min min)</h3>

SELECT 'Showing the newest &dg_msg_max_rows of ' || COUNT(*)
       || ' messages in the window. Full list: v$dataguard_status' note
  FROM v$dataguard_status
 WHERE TRIM('&dg_enabled') = 'YES'
   AND severity IN (&dg_msg_severity)
   AND timestamp > SYSDATE - &dg_msg_window_min/1440
HAVING COUNT(*) > &dg_msg_max_rows;

SELECT facility,
       severity,
       message_num,
       TO_CHAR(timestamp, 'DD-MON-YYYY HH24:MI:SS') event_time,
       SUBSTR(message, 1, 200) dg_message
  FROM v$dataguard_status
 WHERE TRIM('&dg_enabled') = 'YES'
   AND severity IN (&dg_msg_severity)
   AND timestamp > SYSDATE - &dg_msg_window_min/1440
 ORDER BY timestamp DESC
 FETCH FIRST &dg_msg_max_rows ROWS ONLY;

SET MARKUP HTML OFF
PROMPT <br><br>
PROMPT </body></html>
exit
