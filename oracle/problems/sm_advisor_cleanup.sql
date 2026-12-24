SET ECHO OFF VERIFY OFF FEEDBACK OFF TIMING OFF DEFINE ON
SET LINESIZE 160 PAGESIZE 100 TRIMSPOOL ON TAB OFF
SET SERVEROUTPUT ON SIZE UNLIMITED FORMAT WRAPPED

DEFINE min_size_mb    = 1024
DEFINE min_sysaux_pct = 20
DEFINE min_task_pct   = 80
DEFINE copy_ts        = SYSAUX

VARIABLE step      NUMBER
VARIABLE task_id   NUMBER
VARIABLE keep_rows NUMBER
VARIABLE size_mb   NUMBER
VARIABLE cols      VARCHAR2(4000)

EXEC :step := 0;

COLUMN db_name      FORMAT A12
COLUMN container    FORMAT A20
COLUMN version_full FORMAT A14
COLUMN open_mode    FORMAT A12
COLUMN segment_name FORMAT A32
COLUMN segment_type FORMAT A18
COLUMN lob_of_table FORMAT A32
COLUMN task_name    FORMAT A32
COLUMN keep_days    FORMAT A12
COLUMN size_mb      FORMAT 999,999,990
COLUMN used_mb      FORMAT 999,999,990
COLUMN row_count    FORMAT 999,999,999,990
COLUMN pct          FORMAT 990.0
COLUMN pct_of_used  FORMAT 990.0

PROMPT
PROMPT === Database ===
SELECT d.name AS db_name,
       SYS_CONTEXT('USERENV', 'CON_NAME') AS container,
       i.version_full,
       d.open_mode
FROM   v$database d CROSS JOIN v$instance i;

PROMPT
PROMPT === SYSAUX ===
SELECT (SELECT SUM(bytes) / 1048576 FROM dba_data_files WHERE tablespace_name = 'SYSAUX') AS size_mb,
       (SELECT SUM(bytes) / 1048576 FROM dba_segments WHERE tablespace_name = 'SYSAUX') AS used_mb
FROM   dual;

PROMPT
PROMPT === Ten largest segments in SYSAUX ===
SELECT s.segment_name,
       s.segment_type,
       (SELECT MAX(l.table_name) FROM dba_lobs l WHERE l.owner = s.owner AND l.segment_name = s.segment_name) AS lob_of_table,
       s.bytes / 1048576 AS size_mb,
       s.pct_of_used
FROM  (SELECT owner, segment_name, segment_type, bytes, 100 * RATIO_TO_REPORT(bytes) OVER () AS pct_of_used
       FROM  (SELECT owner, segment_name, segment_type, SUM(bytes) AS bytes
              FROM   dba_segments
              WHERE  tablespace_name = 'SYSAUX'
              GROUP  BY owner, segment_name, segment_type)
       ORDER  BY bytes DESC) s
WHERE  ROWNUM <= 10;

PROMPT
PROMPT === Who owns the rows in WRI$_ADV_OBJECTS ===
SELECT task_name, row_count, pct
FROM  (SELECT NVL(t.name, '(no task, id ' || o.task_id || ')') AS task_name,
              o.row_count,
              100 * RATIO_TO_REPORT(o.row_count) OVER () AS pct
       FROM  (SELECT task_id, COUNT(*) AS row_count FROM sys.wri$_adv_objects GROUP BY task_id) o
              LEFT JOIN sys.wri$_adv_tasks t ON t.id = o.task_id
       ORDER  BY o.row_count DESC)
WHERE  ROWNUM <= 10;

PROMPT
PROMPT === AUTO_STATS_ADVISOR_TASK history ===
SELECT h.executions,
       h.oldest,
       h.newest,
       (SELECT MAX(parameter_value)
        FROM   dba_advisor_parameters
        WHERE  owner = 'SYS'
        AND    task_name = 'AUTO_STATS_ADVISOR_TASK'
        AND    parameter_name = 'EXECUTION_DAYS_TO_EXPIRE') AS keep_days
FROM  (SELECT COUNT(*) AS executions, MIN(execution_start) AS oldest, MAX(execution_start) AS newest
       FROM   dba_advisor_executions
       WHERE  owner = 'SYS'
       AND    task_name = 'AUTO_STATS_ADVISOR_TASK') h;

PROMPT
PROMPT === Decision ===
DECLARE
  l_failed     PLS_INTEGER := 0;
  l_open_mode  VARCHAR2(30);
  l_sysaux_mb  NUMBER;
  l_rows       NUMBER;
  l_task_rows  NUMBER;
  l_copies     NUMBER;
  l_copy_rows  NUMBER;
  l_jobs       NUMBER;
  l_sysaux_pct NUMBER;
  l_task_pct   NUMBER;

  PROCEDURE check_that(p_ok BOOLEAN, p_text VARCHAR2) IS
  BEGIN
    IF p_ok THEN
      DBMS_OUTPUT.PUT_LINE('  [OK] ' || p_text);
    ELSE
      DBMS_OUTPUT.PUT_LINE('  [NO] ' || p_text);
      l_failed := l_failed + 1;
    END IF;
  END;
BEGIN
  SELECT open_mode INTO l_open_mode FROM v$database;
  SELECT MAX(id) INTO :task_id FROM sys.wri$_adv_tasks WHERE name = 'AUTO_STATS_ADVISOR_TASK' AND owner_name = 'SYS';
  SELECT COUNT(*), COUNT(CASE WHEN task_id = :task_id THEN 1 END) INTO l_rows, l_task_rows FROM sys.wri$_adv_objects;
  SELECT NVL(SUM(bytes), 0) / 1048576 INTO l_sysaux_mb FROM dba_segments WHERE tablespace_name = 'SYSAUX';
  SELECT NVL(SUM(bytes), 0) / 1048576
  INTO   :size_mb
  FROM   dba_segments
  WHERE  owner = 'SYS'
  AND    segment_name IN (SELECT 'WRI$_ADV_OBJECTS' FROM dual
                          UNION ALL
                          SELECT index_name FROM dba_indexes WHERE table_owner = 'SYS' AND table_name = 'WRI$_ADV_OBJECTS'
                          UNION ALL
                          SELECT segment_name FROM dba_lobs WHERE owner = 'SYS' AND table_name = 'WRI$_ADV_OBJECTS');
  SELECT LISTAGG('"' || column_name || '"', ',') WITHIN GROUP (ORDER BY column_id)
  INTO   :cols
  FROM   dba_tab_cols
  WHERE  owner = 'SYS'
  AND    table_name = 'WRI$_ADV_OBJECTS'
  AND    virtual_column = 'NO'
  AND    hidden_column = 'NO';
  SELECT COUNT(*) INTO l_copies FROM dba_tables WHERE owner = 'SYS' AND table_name = 'WRI$_ADV_OBJECTS_NEW';
  SELECT COUNT(*) INTO l_jobs FROM dba_scheduler_running_jobs WHERE job_name LIKE 'ORA$AT_OS_OPT_SY%';

  :keep_rows   := l_rows - l_task_rows;
  l_sysaux_pct := ROUND(100 * :size_mb / NULLIF(l_sysaux_mb, 0), 1);
  l_task_pct   := NVL(ROUND(100 * l_task_rows / NULLIF(l_rows, 0), 1), 0);

  check_that(USER = 'SYS', 'Connected as SYS (now: ' || USER || ')');
  check_that(l_open_mode = 'READ WRITE', 'Database is open read write (now: ' || l_open_mode || ')');
  check_that(:task_id IS NOT NULL, 'AUTO_STATS_ADVISOR_TASK exists');
  check_that(:size_mb >= &min_size_mb, 'WRI$_ADV_OBJECTS with its indexes is at least &min_size_mb MB (now: ' || ROUND(:size_mb) || ' MB)');
  check_that(l_sysaux_pct >= &min_sysaux_pct, 'It is at least &min_sysaux_pct% of the used space in SYSAUX (now: ' || TO_CHAR(l_sysaux_pct, 'FM990.0') || '%)');
  check_that(l_task_pct >= &min_task_pct, 'At least &min_task_pct% of its rows belong to AUTO_STATS_ADVISOR_TASK (now: ' || TO_CHAR(l_task_pct, 'FM990.0') || '%)');
  check_that(l_jobs = 0, 'The automatic statistics job is not running');
  check_that(l_copies = 0, 'No WRI$_ADV_OBJECTS_NEW table is left from an earlier run');

  DBMS_OUTPUT.PUT_LINE(CHR(10));
  IF l_failed = 0 THEN
    :step := 1;
    DBMS_OUTPUT.PUT_LINE('RESULT: YES. AUTO_STATS_ADVISOR_TASK fills SYSAUX. The cleanup starts now.');
    DBMS_OUTPUT.PUT_LINE('Rows to remove: ' || l_task_rows || ', rows to keep: ' || :keep_rows);
  ELSE
    DBMS_OUTPUT.PUT_LINE('RESULT: NO. ' || l_failed || ' check(s) failed. Nothing was changed.');
  END IF;

  IF l_copies > 0 THEN
    EXECUTE IMMEDIATE 'SELECT COUNT(*) FROM sys.wri$_adv_objects_new' INTO l_copy_rows;
    DBMS_OUTPUT.PUT_LINE('WRI$_ADV_OBJECTS_NEW has ' || l_copy_rows || ' rows, WRI$_ADV_OBJECTS has ' || :keep_rows || ' rows of other tasks.');
    DBMS_OUTPUT.PUT_LINE('WRI$_ADV_OBJECTS_NEW may be the only copy of those rows. Compare the two tables before you drop it.');
  END IF;
END;
/

DECLARE
  l_rows NUMBER;
BEGIN
  IF :step = 1 THEN
    DBMS_OUTPUT.PUT_LINE(CHR(10) || '=== Step 1: Copy the rows to keep into WRI$_ADV_OBJECTS_NEW ===');
    EXECUTE IMMEDIATE 'CREATE TABLE sys.wri$_adv_objects_new TABLESPACE &copy_ts AS SELECT ' || :cols || ' FROM sys.wri$_adv_objects WHERE task_id IS NULL OR task_id <> '
                      || TO_CHAR(:task_id);
    EXECUTE IMMEDIATE 'SELECT COUNT(*) FROM sys.wri$_adv_objects_new' INTO l_rows;
    :keep_rows := l_rows;
    :step := 2;
    DBMS_OUTPUT.PUT_LINE('Rows copied: ' || l_rows);
  END IF;
END;
/

DECLARE
  l_rows NUMBER;
BEGIN
  IF :step = 2 THEN
    DBMS_OUTPUT.PUT_LINE(CHR(10) || '=== Step 2: Compare the copy and truncate WRI$_ADV_OBJECTS ===');
    SELECT COUNT(*) INTO l_rows FROM sys.wri$_adv_objects WHERE task_id IS NULL OR task_id <> :task_id;
    IF l_rows <> :keep_rows THEN
      EXECUTE IMMEDIATE 'DROP TABLE sys.wri$_adv_objects_new PURGE';
      RAISE_APPLICATION_ERROR(-20001, 'WRI$_ADV_OBJECTS changed during the copy (' || :keep_rows || ' rows copied, ' || l_rows || ' rows now). Nothing was removed. Run the script again.');
    END IF;
    EXECUTE IMMEDIATE 'ALTER SESSION SET ddl_lock_timeout = 30';
    BEGIN
      EXECUTE IMMEDIATE 'TRUNCATE TABLE sys.wri$_adv_objects';
    EXCEPTION
      WHEN OTHERS THEN
        SELECT COUNT(*) INTO l_rows FROM sys.wri$_adv_objects WHERE task_id IS NULL OR task_id <> :task_id;
        IF l_rows >= :keep_rows THEN
          EXECUTE IMMEDIATE 'DROP TABLE sys.wri$_adv_objects_new PURGE';
          DBMS_OUTPUT.PUT_LINE('The truncate failed. WRI$_ADV_OBJECTS still has all its rows. Run the script again later.');
        END IF;
        RAISE;
    END;
    :step := 3;
    DBMS_OUTPUT.PUT_LINE('WRI$_ADV_OBJECTS is truncated.');
  END IF;
END;
/

DECLARE
  l_rows NUMBER;

  PROCEDURE print_columns IS
    l_line VARCHAR2(200);
  BEGIN
    FOR i IN 1 .. CEIL(REGEXP_COUNT(:cols, '[^,]+') / 8) LOOP
      l_line := REGEXP_SUBSTR(:cols, '([^,]+,?){1,8}', 1, i);
      DBMS_OUTPUT.PUT_LINE('    ' || l_line);
    END LOOP;
  END;
BEGIN
  IF :step = 3 THEN
    DBMS_OUTPUT.PUT_LINE(CHR(10) || '=== Step 3: Put the kept rows back ===');
    EXECUTE IMMEDIATE 'INSERT INTO sys.wri$_adv_objects (' || :cols || ') SELECT ' || :cols || ' FROM sys.wri$_adv_objects_new';
    l_rows := SQL%ROWCOUNT;
    IF l_rows <> :keep_rows THEN
      RAISE_APPLICATION_ERROR(-20002, l_rows || ' rows were put back instead of ' || :keep_rows || '.');
    END IF;
    COMMIT;
    :step := 4;
    DBMS_OUTPUT.PUT_LINE('Rows put back: ' || l_rows);
  END IF;
EXCEPTION
  WHEN OTHERS THEN
    ROLLBACK;
    DBMS_OUTPUT.PUT_LINE('The rows could not be put back. DO NOT DROP WRI$_ADV_OBJECTS_NEW, it is the only copy.');
    DBMS_OUTPUT.PUT_LINE('Correct the error below, then run:');
    DBMS_OUTPUT.PUT_LINE('  INSERT INTO sys.wri$_adv_objects (');
    print_columns;
    DBMS_OUTPUT.PUT_LINE('  ) SELECT');
    print_columns;
    DBMS_OUTPUT.PUT_LINE('  FROM sys.wri$_adv_objects_new;');
    DBMS_OUTPUT.PUT_LINE('It must report ' || :keep_rows || ' rows. If it does, run COMMIT and then:');
    DBMS_OUTPUT.PUT_LINE('  DROP TABLE sys.wri$_adv_objects_new PURGE;');
    RAISE;
END;
/

BEGIN
  IF :step = 4 THEN
    DBMS_OUTPUT.PUT_LINE(CHR(10) || '=== Step 4: Rebuild the indexes ===');
    FOR i IN (SELECT index_name
              FROM   dba_indexes
              WHERE  table_owner = 'SYS'
              AND    table_name = 'WRI$_ADV_OBJECTS'
              AND    index_type <> 'LOB'
              ORDER  BY index_name) LOOP
      EXECUTE IMMEDIATE 'ALTER INDEX sys.' || i.index_name || ' REBUILD';
      DBMS_OUTPUT.PUT_LINE(i.index_name || ' is rebuilt.');
    END LOOP;
    :step := 5;
  END IF;
END;
/

DECLARE
  l_missing NUMBER;
  l_size_mb NUMBER;
BEGIN
  IF :step = 5 THEN
    DBMS_OUTPUT.PUT_LINE(CHR(10) || '=== Step 5: Verify and drop the copy ===');
    EXECUTE IMMEDIATE 'SELECT COUNT(*) FROM (SELECT task_id, id FROM sys.wri$_adv_objects_new MINUS SELECT task_id, id FROM sys.wri$_adv_objects)'
      INTO l_missing;
    IF l_missing > 0 THEN
      RAISE_APPLICATION_ERROR(-20003, l_missing || ' rows are missing in WRI$_ADV_OBJECTS. WRI$_ADV_OBJECTS_NEW was not dropped.');
    END IF;
    EXECUTE IMMEDIATE 'DROP TABLE sys.wri$_adv_objects_new PURGE';
    SELECT NVL(SUM(bytes), 0) / 1048576
    INTO   l_size_mb
    FROM   dba_segments
    WHERE  owner = 'SYS'
    AND    segment_name IN (SELECT 'WRI$_ADV_OBJECTS' FROM dual
                            UNION ALL
                            SELECT index_name FROM dba_indexes WHERE table_owner = 'SYS' AND table_name = 'WRI$_ADV_OBJECTS'
                            UNION ALL
                            SELECT segment_name FROM dba_lobs WHERE owner = 'SYS' AND table_name = 'WRI$_ADV_OBJECTS');
    :step := 6;
    DBMS_OUTPUT.PUT_LINE('No row is missing. The copy is dropped.');
    DBMS_OUTPUT.PUT_LINE(CHR(10) || 'DONE. WRI$_ADV_OBJECTS with its indexes: ' || ROUND(:size_mb) || ' MB before, ' || ROUND(l_size_mb) || ' MB now.');
  ELSIF :step > 0 THEN
    DBMS_OUTPUT.PUT_LINE(CHR(10) || 'STOPPED at step ' || :step || '. The later steps were not run. Read the error above.');
  END IF;
END;
/

SET FEEDBACK ON
