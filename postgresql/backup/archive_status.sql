WITH a AS (
    SELECT * FROM pg_stat_archiver
),
ready AS (
    SELECT count(*)          AS ready_files,
           min(modification) AS oldest_ready
    FROM pg_ls_archive_statusdir()
    WHERE name LIKE '%.ready'
),
wal AS (
    SELECT count(*)  AS wal_files,
           sum(size) AS wal_bytes
    FROM pg_ls_waldir()
)
SELECT
    CASE
        WHEN current_setting('archive_mode') = 'off'                     THEN 'ARCHIVING OFF'
        WHEN pg_is_in_recovery() AND current_setting('archive_mode') <> 'always'
                                                                         THEN 'STANDBY, NOT ARCHIVING'
        WHEN a.last_failed_time > COALESCE(a.last_archived_time, '-infinity') THEN 'FAILING'
        WHEN r.ready_files > 10                                          THEN 'BEHIND'
        ELSE 'OK'
    END                                                                  AS status,
    current_setting('archive_mode')                                      AS archive_mode,
    COALESCE(NULLIF(current_setting('archive_library', true), ''),
             current_setting('archive_command'))                         AS archive_command,
    a.last_archived_wal,
    a.last_archived_time::timestamp(0)                                   AS last_archived_time,
    date_trunc('second', now() - a.last_archived_time)                   AS since_last_archived,
    a.last_failed_wal,
    a.last_failed_time::timestamp(0)                                     AS last_failed_time,
    r.ready_files                                                        AS waiting_to_archive,
    date_trunc('second', now() - r.oldest_ready)                         AS oldest_waiting_for,
    CASE WHEN NOT pg_is_in_recovery()
         THEN pg_walfile_name(pg_current_wal_lsn()) END                  AS current_wal,
    w.wal_files,
    pg_size_pretty(w.wal_bytes)                                          AS pg_wal_size,
    current_setting('max_wal_size')                                      AS max_wal_size,
    a.archived_count,
    a.failed_count,
    a.stats_reset::timestamp(0)                                          AS counters_since
FROM a
CROSS JOIN ready r
CROSS JOIN wal w;
