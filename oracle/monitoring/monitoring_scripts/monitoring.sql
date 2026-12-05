-- =============================================================================
-- monitoring.sql
-- Oracle database health report (incl. Data Guard), called by monitoring.sh.
-- Location : /home/oracle/scripts/monitoring
-- Runtime  : monitoring.sh + monitoring.sql. Nothing else is read at run time.
-- History  : CHANGELOG.txt in the same directory (documentation only).
--
-- VERSION - single source of truth for the whole package. monitoring.sh reads
-- this DEFINE, so the shell and the SQL can never report different versions.
-- On every change: bump it, describe the change in the block below, and move
-- the previous block to the top of CHANGELOG.txt.
-- =============================================================================
DEFINE mon_version = "2.6.0"

-- -----------------------------------------------------------------------------
-- THIS RELEASE ONLY - full history is in CHANGELOG.txt
-- -----------------------------------------------------------------------------
-- 2.6.0  2026-12-05
--        + RAC: one mail per issue instead of one per node. Database-wide
--          checks (tablespace, ASM, FRA, backups, blocking sessions, Data
--          Guard) run on one reporting instance only: the redo apply (MRP)
--          instance on a standby, otherwise the lowest inst_id that is up.
--          PGA and parameter limits now report the local instance only; every
--          instance runs its own copy. Single instance: no change.
--        + RAC Data Guard: MRP / RFS are looked up in GV$MANAGED_STANDBY and
--          primary destinations in GV$ARCHIVE_DEST(_STATUS), so a process or
--          destination on another node is no longer missed or falsely
--          reported as missing.
--        + Tablespace check reads CDB_TABLESPACE_USAGE_METRICS: every open PDB
--          is covered (DBA_DATA_FILES in the root only saw the root), UNDO and
--          TEMP are excluded by type instead of by name, and usage can no
--          longer exceed 100% when maxbytes < bytes. Works on non-CDB too.
--        + Backup: "no DB backup" counted 'DATABASE FULL', which does not
--          exist (the value is 'DB FULL'), and CONTROLFILE, which could hide a
--          missing database backup. Now 'DB FULL' and 'DB INCR'.
--        + Backup: failed jobs are matched on END time, so a long job that
--          started more than an hour ago and failed just now is reported.
--        + monitoring.sh: sqlplus runs under timeout (SQLPLUS_TIMEOUT_SEC) and
--          mails when it is killed; flock stops overlapping runs; a sqlplus
--          failure before the report starts no longer sends an empty mail.
--        + New DEFINE backup_on_role (default PRIMARY): the role on which
--          "no recent backup" is checked. Set it to PHYSICAL STANDBY when
--          backups are taken on the standby - their records exist only in the
--          standby controlfile, so the primary alerted forever.
--        + Tested on a 19c CDB Data Guard lab (primary, Active Data Guard
--          standby, mounted standby). Fixed there:
--            - Blocking: the locked object was looked up in the root's
--              DBA_OBJECTS, so a PDB table was reported as an unrelated SYS
--              view. Now CDB_OBJECTS with the session's con_id, plus the PDB.
--            - Parameter limits: ORA-01722 on a MOUNTED standby on every run
--              (also in 2.4.1) - ' UNLIMITED' limits of other resources were
--              divided before the resource_name filter. Conversion made safe.
--            - PGA: GV$PGASTAT reads 0 on a MOUNTED database, so the check was
--              blind there. The live GV$PROCESS total is used as well.
--            - Tablespace: skipped on a physical standby with a note. The
--              usage metrics view is empty on Active Data Guard, and the
--              datafiles are the primary's anyway.
-- -----------------------------------------------------------------------------

-- 1. SETUP (HTML IS OFF INITIALLY)
SET TERMOUT ON
SET TRIMSPOOL ON
SET FEEDBACK OFF
SET VERIFY OFF
SET LINESIZE 2000
SET PAGESIZE 9999
SET SERVEROUTPUT ON SIZE UNLIMITED
SET MARKUP HTML OFF

-- -----------------------------------------------------------------------------
-- 1b. THRESHOLDS  (tune here, no need to touch the queries)
-- -----------------------------------------------------------------------------
-- IMPORTANT: never put an inline comment on a DEFINE line. SQLPlus takes
-- everything after the "=" as the value, so the comment text would end up
-- inside the WHERE clauses and comment out the rest of the line.
--
-- dg_transport_lag_min : alert if redo transport lag exceeds N minutes
-- dg_apply_lag_min     : alert if redo apply lag exceeds N minutes
-- dg_seq_gap           : alert if standby is more than N archive logs behind
-- dg_stat_stale_min    : alert if v$dataguard_stats has not refreshed for N minutes
-- dg_msg_window_min    : how far back to show v$dataguard_status events. These
--                        are INFORMATIONAL since 2.4.0 - they no longer trigger
--                        a mail - so the window is no longer tied to the cron
--                        interval. 120 gives useful history in a mail that some
--                        other check raised.
-- dg_msg_severity      : which v$dataguard_status severities are shown. They no
--                        longer cost anything in mail volume, so adding
--                        'Warning' back is now free context if you want it:
--                        DEFINE dg_msg_severity = "'Error','Fatal','Warning'"
-- dg_msg_max_rows      : hard cap on how many v$dataguard_status rows are
--                        printed. During a transport storm that view can hold
--                        hundreds of entries; an unbounded section would make
--                        the mail unusable, or too big to be delivered at all.
--                        A note above the table says how many were suppressed.
-- block_max_blockers /  : hard caps on the blocking-session section, the other
-- block_max_blocked       genuinely unbounded part of the report. N blockers,
--                         and N blocked sessions listed under each of them.
-- dg_daily_from /       : window in which the CONFIG level checks are allowed to
-- dg_daily_to             report (standby redo logs missing, force logging off).
--                         Those two stay true until a DBA fixes them, so without
--                         this gate they would mail 48 times a day. The window is
--                         30 minutes wide = exactly one cron run, whatever minute
--                         the crontab entry actually fires on. DB server time.
-- backup_on_role        : the database role on which RMAN backups are TAKEN, and
--                         so the only role on which "no recent backup" is
--                         checked. Backup records live in the controlfile of the
--                         database that took them: when backups are offloaded
--                         to the standby, the primary never sees them and would
--                         alert forever. Set to PHYSICAL STANDBY in that case.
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

-- 2. GET VARIABLES (Silent Mode - No Empty Tables)
COLUMN INSTANCE_NAME NEW_VALUE INSTANCE_NAME NOPRINT;
COLUMN host_name NEW_VALUE host_name NOPRINT;
select INSTANCE_NAME, TRIM(HOST_NAME) host_name from v$instance;

COLUMN current_database NEW_VALUE current_database NOPRINT;
SELECT rpad(name, 17) current_database FROM v$database;

COLUMN current_date NEW_VALUE current_date NOPRINT;
ALTER session set nls_date_format='DD-MON-YYYY HH24:MI:SS';
SELECT sysdate current_date FROM v$database;

-- -----------------------------------------------------------------------------
-- 2b. DATA GUARD / ROLE DETECTION
--     Every value below is guaranteed NOT NULL, otherwise SQLPlus would stop
--     and prompt for input (which would hang / fail under cron).
-- -----------------------------------------------------------------------------
COLUMN db_role      NEW_VALUE db_role      NOPRINT;
COLUMN db_open_mode NEW_VALUE db_open_mode NOPRINT;
COLUMN db_uname NEW_VALUE db_uname NOPRINT;
SELECT database_role db_role,
       open_mode     db_open_mode,
       db_unique_name db_uname
  FROM v$database;

-- dg_enabled = YES when this database takes part in a Data Guard configuration.
-- On a standalone (non-DG) database it is NO and every DG check below returns
-- zero rows, so nothing is ever mailed.
COLUMN dg_enabled NEW_VALUE dg_enabled NOPRINT;
SELECT CASE
          WHEN TRIM('&db_role') <> 'PRIMARY'                                          THEN 'YES'
          WHEN (SELECT COUNT(*) FROM v$archive_dest
                 WHERE target = 'STANDBY' AND destination IS NOT NULL) > 0      THEN 'YES'
          WHEN (SELECT COUNT(*) FROM v$dataguard_config) > 1                    THEN 'YES'
          ELSE 'NO'
       END dg_enabled
  FROM dual;

-- -----------------------------------------------------------------------------
-- 2c. REPORTING INSTANCE (RAC)
--     The same script runs on every RAC node. Database-wide checks (space,
--     backups, blocking sessions, Data Guard) would otherwise mail once per
--     node, so they run on ONE instance only: on a standby the instance running
--     redo apply (MRP), otherwise the lowest inst_id that is up. Instance-level
--     checks (PGA, parameter limits, archiver) run on every instance, and each
--     instance reports only itself.
--     On a single-instance database this instance is always the reporting one,
--     so every check runs exactly as before.
-- -----------------------------------------------------------------------------
COLUMN report_inst    NEW_VALUE report_inst    NOPRINT;
COLUMN is_report_inst NEW_VALUE is_report_inst NOPRINT;
SELECT TO_CHAR(r.report_inst) report_inst,
       CASE WHEN r.report_inst = TO_NUMBER(SYS_CONTEXT('USERENV', 'INSTANCE'))
            THEN 'YES' ELSE 'NO'
       END is_report_inst
  FROM (SELECT NVL((SELECT MIN(inst_id) FROM gv$managed_standby WHERE process LIKE 'MRP%'),
                   (SELECT MIN(inst_id) FROM gv$instance)) report_inst
          FROM dual) r;

-- 3. MANUALLY PRINT HTML HEADER & CSS
-- We print this manually so SQLPlus doesn't add <br> tags inside the CSS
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
-- NOTE: never write HTML entities such as the ampersand-nbsp form in a PROMPT
-- line - SQLPlus would treat it as a substitution variable and stop to prompt.
PROMPT <br><b>Role:</b> &db_role | <b>Open Mode:</b> &db_open_mode | <b>Data Guard:</b> &dg_enabled
PROMPT <br><b>Database-wide checks run on instance:</b> &report_inst (this one: &is_report_inst)
PROMPT <br><span style='color:#777'>monitoring release &mon_version</span>
PROMPT <hr>

-- 4. TURN ON HTML FOR DATA TABLES
-- HEAD "" BODY "" prevents it from printing a second set of <html><body> tags
SET MARKUP HTML ON HEAD "" BODY "" TABLE "border='1'" ENTMAP OFF

-- =============================================================================
-- BEGIN REPORT
-- =============================================================================

PROMPT <h3>Tablespace Usage (>90%)</h3>
PROMPT <div class='log-text'><pre>

-- Source: CDB_TABLESPACE_USAGE_METRICS. Usage is measured against the MAXIMUM
-- size (autoextend included), PERMANENT tablespaces only (UNDO and TEMP are
-- excluded by type, not by name).
--   * CDB    : connected to the root, so every open PDB is covered; the
--              CONTAINER column says which one. PDB$SEED is left out.
--   * non-CDB: CDB_ views exist there too (12c+) and show the database itself.
-- The view is refreshed by MMON every few minutes, close enough for a 30 min run.
--
-- Dictionary views are only readable when the database is OPEN. On a MOUNTED
-- physical standby a static reference would raise ORA-01219 at PARSE time - a
-- runtime IF cannot prevent that, which is why the query is opened with
-- dynamic SQL. The block returns before touching the dictionary when the
-- database is not open.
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

   -- A physical standby has the same datafiles as its primary, so the primary
   -- reports their usage. On an Active Data Guard standby the usage metrics are
   -- not computed at all (the view returns no rows - verified in the lab), so
   -- running the query there would only produce a silently empty section.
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


PROMPT <h3>ASM Usage - DATA and FRA (>90%)</h3>
select NAME, STATE, TOTAL_MB, USABLE_FILE_MB,
       100 - ROUND(USABLE_FILE_MB*100/TOTAL_MB) PCT_OF_TOTAL_USE,
       'SEND_MAIL' mail_check
  from v$asm_diskgroup
where 100 - ROUND(USABLE_FILE_MB*100/TOTAL_MB) > 90
  and NAME IN ('DATA','FRA')
  and TRIM('&is_report_inst') = 'YES'
order by 100 - ROUND(USABLE_FILE_MB*100/TOTAL_MB) desc;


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
   -- By END time: a long backup that started hours ago and failed just now must
   -- still be reported. Still-running rows (no end time yet) count as now.
   AND NVL(end_time, SYSDATE) >= SYSDATE - 1/24
   AND output_device_type IS NOT NULL
   AND status NOT IN ('COMPLETED', 'RUNNING', 'COMPLETED WITH WARNINGS', 'RUNNING WITH WARNINGS')
   AND TRIM('&is_report_inst') = 'YES'
UNION ALL
-- "No recent backup" is checked only on the role where backups are taken
-- (backup_on_role, PRIMARY by default). Checking every role does not work: a
-- standby controlfile can still carry stale RMAN records inherited from the
-- primary, which made this fire on one standby and not on another.
--
-- The role test and the NVL both sit in the OUTER query on purpose:
--   * the inline view always returns exactly one row (aggregate, no GROUP BY),
--     so NVL turns "never backed up" into an alert instead of silence. The old
--     HAVING MAX(end_time) < SYSDATE-1 compared NULL and therefore reported
--     nothing at all when there was not a single backup record.
--   * putting the role test inside the aggregate would NOT work: on a standby
--     it would filter every row away, MAX would be NULL, and the NVL would then
--     raise a false alert on exactly the databases we are trying to exclude.
SELECT 'BACKUP DOESNT EXIST' operation, 0, 0, 0,
       last_backup start_time, SYSDATE end_time,
       'MISSING' STATUS,
       'SEND_MAIL' mail_check
  FROM (SELECT MAX(end_time) last_backup
          FROM v$rman_status
         WHERE operation LIKE 'BACKUP%'
           -- 'DB FULL' = BACKUP DATABASE, 'DB INCR' = incremental level 0/1.
           -- A controlfile-only backup is NOT a database backup and must not
           -- hide a missing one, so CONTROLFILE is deliberately not listed.
           AND object_type IN ('DB FULL', 'DB INCR')
           AND status IN ('COMPLETED', 'COMPLETED WITH WARNINGS'))
 WHERE TRIM('&db_role') = '&backup_on_role'
   AND TRIM('&is_report_inst') = 'YES'
   AND NVL(last_backup, DATE '1900-01-01') < SYSDATE - 1
UNION ALL
-- Same shape as the check above (role test and NVL in the outer query), for
-- archivelog backups: none completed in the last 5 hours.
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


-- 5. PL/SQL SECTIONS (Wrap in PRE tags manually)
PROMPT <h3>High PGA Usage Check</h3>
PROMPT <div class='log-text'><pre>

-- Which limit PGA is compared against, per instance (first one that is set):
--   1) pga_aggregate_limit  HARD_LIMIT  alert at >= 90%  (sessions get killed
--                                        by Oracle when it is reached)
--   2) memory_target        MEM_TARGET  alert at >= 95% of memory_target minus
--                                        the SGA in use (AMM)
--   3) pga_aggregate_target SOFT_TARGET alert when it is exceeded
-- Only gv$ views are used, so the block also runs on a MOUNTED standby.
-- Instance-level check: each RAC instance reports only itself.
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
    -- This instance only (the other RAC instances run their own copy)
    FOR i IN (SELECT inst_id FROM gv$instance
               WHERE inst_id = TO_NUMBER(SYS_CONTEXT('USERENV', 'INSTANCE'))) LOOP

        -- Parameters of THIS instance (bytes -> MB)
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

        -- Current usage. GV$PGASTAT is not maintained while the database is
        -- only MOUNTED (verified in the lab: 0 bytes on a mounted standby with
        -- 300+ MB really allocated), so the live per-process total from
        -- GV$PROCESS is taken as well and the larger of the two is used.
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

        -- Output + top PGA session of that instance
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
   -- DBA_OBJECTS is looked up with dynamic SQL so that this block still
   -- COMPILES on a MOUNTED physical standby (static reference would raise
   -- ORA-01219 at compile time and mail a false alert every 30 minutes).
   v_object   VARCHAR2(600);
BEGIN
   DBMS_OUTPUT.enable(1000000);

   -- Database-wide check: gv$session already shows every RAC instance.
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

                -- Object ids are only unique WITHIN a container. In a CDB the
                -- blocked session usually sits in a PDB, and looking its id up
                -- in the root's DBA_OBJECTS returned an unrelated root object
                -- (seen in the lab: a PDB table reported as a SYS view). So the
                -- lookup goes to CDB_OBJECTS with the session's own con_id.
                -- Non-CDB: both con_ids are 0, so the same query works there.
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

-- LIMIT_VALUE is VARCHAR2 and reads ' UNLIMITED' on most other resources.
-- Oracle does not promise to apply the resource_name filter before the
-- division, and on a MOUNTED standby it did not: ORA-01722 on every run (seen
-- in the lab, in 2.4.1 as well). The conversion is therefore made safe, so a
-- non-numeric limit simply yields NULL.
-- Instance-level check: each RAC instance reports only itself.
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


-- =============================================================================
-- DATA GUARD SECTION
-- -----------------------------------------------------------------------------
-- Every query below is guarded by '&dg_enabled' and/or '&db_role', so on a
-- non-Data-Guard database they all return zero rows and only the (empty)
-- headings are printed - exactly like the ASM section on a non-ASM database.
-- NOTE: do NOT put the words "error" or "ORA-" into any PROMPT line here -
-- monitoring.sh greps the whole file for them and would mail every 30 min.
-- =============================================================================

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
        -- MRP and RFS are looked up in GV$MANAGED_STANDBY: on a RAC standby
        -- MRP runs on one instance and RFS may run on another, so a local
        -- V$ lookup would report them missing on the other nodes.
        --
        -- Redo apply (MRP) is not running at all on the standby
        SELECT 'REDO APPLY IS NOT RUNNING (no MRP process)' dg_check,
               'Standby ' || (SELECT db_unique_name FROM v$database)
                          || ' - start with: ALTER DATABASE RECOVER MANAGED STANDBY DATABASE DISCONNECT FROM SESSION' dg_detail
          FROM dual
         WHERE TRIM('&db_role') = 'PHYSICAL STANDBY'
           AND NOT EXISTS (SELECT 1 FROM gv$managed_standby WHERE process LIKE 'MRP%')
        UNION ALL
        -- MRP exists but is in a state that means apply is not progressing
        SELECT 'REDO APPLY PROCESS IN BAD STATE: ' || m.process,
               'inst=' || m.inst_id || ' status=' || m.status
                       || ' thread=' || m.thread# || ' sequence=' || m.sequence#
          FROM gv$managed_standby m
         WHERE TRIM('&db_role') = 'PHYSICAL STANDBY'
           AND m.process LIKE 'MRP%'
           AND m.status NOT IN ('APPLYING_LOG', 'WAIT_FOR_LOG', 'IDLE')
        UNION ALL
        -- No RFS process means redo is not arriving from the primary
        SELECT 'REDO IS NOT ARRIVING (no RFS process on standby)',
               'Check listener / tnsnames / log_archive_dest on the primary'
          FROM dual
         WHERE TRIM('&db_role') = 'PHYSICAL STANDBY'
           AND NOT EXISTS (SELECT 1 FROM gv$managed_standby WHERE process = 'RFS')
        UNION ALL
        -- Without standby redo logs real-time apply is impossible.
        -- Config-level finding: stays true until a DBA fixes it, so it is
        -- reported only in the daily window instead of 48 times a day.
        SELECT 'STANDBY REDO LOGS ARE MISSING',
               'Real-time apply is not possible, apply lag will always be at least one log'
               || ' (config check, reported once a day)'
          FROM dual
         WHERE TRIM('&db_role') = 'PHYSICAL STANDBY'
           AND TO_CHAR(SYSDATE, 'HH24MI') BETWEEN &dg_daily_from AND &dg_daily_to
           AND NOT EXISTS (SELECT 1 FROM v$standby_log)
        UNION ALL
        -- v$dataguard_stats has stopped refreshing -> apply/monitoring stuck.
        -- TIME_COMPUTED is a VARCHAR2(20) holding TEXT, not a date, and Oracle
        -- writes it in a FIXED 'MM/DD/YYYY HH24:MI:SS' format that ignores the
        -- session NLS_DATE_FORMAT (verified on 19c: session was DD-MON-RR and
        -- the column still read 09/14/2026 08:26:48). Parsing it without an
        -- explicit mask raised ORA-01843 on the standby.
        -- VALIDATE_CONVERSION is kept as a belt-and-braces guard: the CASE
        -- short-circuits, so if a future release ever changes the format the
        -- check quietly yields 0 (no alert) instead of mailing an error.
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
        -- Primary side: protection level has dropped below the configured mode
        SELECT 'PROTECTION LEVEL DOES NOT MATCH PROTECTION MODE',
               'mode=' || protection_mode || ' level=' || protection_level
          FROM v$database
         WHERE TRIM('&db_role') = 'PRIMARY'
           AND TRIM('&dg_enabled') = 'YES'
           AND protection_mode <> protection_level
        UNION ALL
        -- Primary side: NOLOGGING operations would corrupt the standby.
        -- Config-level finding: same daily-window treatment as the SRL check.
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
               -- v$dataguard_stats.value is an interval string '+DD HH:MI:SS'.
               -- The CASE guarantees TO_DSINTERVAL is never called on a value
               -- that is empty or in an unexpected format (would raise ORA-01867).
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
-- NOTE: V$ARCHIVE_DEST_STATUS has NO "target" column - that one lives on
-- V$ARCHIVE_DEST. Standby destinations are therefore selected by dest_id.
-- GV$ on purpose: on a RAC primary every instance ships its own redo thread,
-- so a destination can be broken on one instance and fine on another.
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


-- REMOVED in 2.3.1: "Standby Apply Progress seen from Primary".
-- It compared ARCHIVED_SEQ# with APPLIED_SEQ# in V$ARCHIVE_DEST_STATUS on the
-- primary. APPLIED_SEQ# there is not a live figure - the primary only learns it
-- when the standby acknowledges - and with real-time apply the standby applies
-- redo straight from the standby redo logs, before the log is archived. During
-- normal log switching the two columns therefore drift by a few sequences on a
-- standby that is perfectly in sync, which produced a false alert (41921 vs
-- 41917) on a healthy DR node.
-- Apply progress is measured on the standby instead, where it is real: the
-- "Data Guard Lag" section reads apply lag in minutes from V$DATAGUARD_STATS,
-- and the sequence gap section reads V$ARCHIVED_LOG locally. The same script
-- runs on both nodes, so nothing is left uncovered. Transport health stays on
-- the primary in the "Transport Destinations" section (status, gap_status).


-- INFORMATIONAL - deliberately carries NO mail_check column.
--
-- v$dataguard_status is an event log: it records that something happened at a
-- point in time, not that anything is wrong now. Data Guard retries transport
-- and fetches missing logs by itself, so a single "Error NNNNN archiving LNO:x"
-- is usually already healed by the time anyone reads the mail - confirmed in
-- the field, where such a message appeared while the standby showed no lag and
-- the primary's destination status was VALID.
--
-- So these rows no longer trigger anything. They ride along in a mail that some
-- OTHER check already raised, and answer the question that mail creates: what
-- happened just before. If nothing else fired, nothing is sent.
-- This only works because monitoring.sh greps for SEND_MAIL rather than for the
-- word "error" anywhere in the file - see the comment on that grep.
PROMPT <h3 class='dg'>Data Guard Messages (informational, last &dg_msg_window_min min)</h3>

-- Shown only when the window held more messages than we print. During a
-- transport storm this view can hold hundreds of entries and an unbounded
-- section would produce a mail too big to be useful - or to be delivered.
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


-- 6. CLOSING TAGS
-- Markup is turned OFF first. While HTML markup is ON, SQLPlus appends a <br>
-- to every PROMPT line - which is what left a stray <br> AFTER </html>.
SET MARKUP HTML OFF
PROMPT <br><br>
PROMPT </body></html>
exit
