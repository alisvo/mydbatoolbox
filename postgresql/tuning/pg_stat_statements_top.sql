WITH params AS (
    SELECT
        NULL::text  AS database_name,
        50          AS top_n
),
info AS (
    SELECT stats_reset, dealloc
    FROM pg_stat_statements_info
),
raw AS (
    SELECT s.*, to_jsonb(s) AS js
    FROM pg_stat_statements s
),
base AS (
    SELECT
        r.dbid,
        r.userid,
        r.queryid,
        sum(r.calls)                                                   AS calls,
        sum(r.total_exec_time)                                         AS total_ms,
        max(r.max_exec_time)                                           AS max_ms,
        max(r.stddev_exec_time)                                        AS stddev_ms,
        sum(r.total_plan_time)                                         AS plan_ms,
        sum(r.rows)                                                    AS rows_,
        sum(r.shared_blks_hit)                                         AS blks_hit,
        sum(r.shared_blks_read)                                        AS blks_read,
        sum(r.temp_blks_read + r.temp_blks_written)                    AS temp_blks,
        sum(r.wal_bytes)                                               AS wal_bytes,
        sum(COALESCE((r.js ->> 'shared_blk_read_time')::float8,  (r.js ->> 'blk_read_time')::float8,  0)
          + COALESCE((r.js ->> 'shared_blk_write_time')::float8, (r.js ->> 'blk_write_time')::float8, 0)) AS io_ms,
        regexp_replace(max(r.query), '\s+', ' ', 'g')                  AS query_text
    FROM raw r
    CROSS JOIN params p
    LEFT JOIN pg_database d ON d.oid = r.dbid
    WHERE p.database_name IS NULL OR d.datname = p.database_name
    GROUP BY r.dbid, r.userid, r.queryid
),
metrics AS (
    SELECT
        b.*,
        extract(epoch FROM now() - i.stats_reset) / 3600.0             AS window_hours,
        sum(b.total_ms) OVER ()                                        AS workload_ms,
        b.total_ms / NULLIF(b.calls, 0)                                AS avg_ms
    FROM base b
    CROSS JOIN info i
)
SELECT
    COALESCE(d.datname, m.dbid::text)                                  AS database_name,
    COALESCE(r.rolname, m.userid::text)                                AS user_name,
    m.queryid,
    CASE
        WHEN m.io_ms = 0 AND m.blks_read > 0                       THEN 'no I/O timing (track_io_timing off?)'
        WHEN m.io_ms / NULLIF(m.total_ms, 0) > 0.5                 THEN 'I/O-bound'
        WHEN m.calls / NULLIF(m.window_hours, 0) >= 5000
             AND m.avg_ms < 20                                     THEN 'chatty (many short calls, N+1?)'
        WHEN m.avg_ms > 1000                                       THEN 'heavy single run'
        ELSE 'CPU-bound'
    END                                                                AS profile,
    m.calls,
    round((m.calls / NULLIF(m.window_hours, 0))::numeric, 1)           AS calls_per_hour,
    round((m.total_ms / 1000)::numeric, 1)                             AS total_sec,
    round((m.total_ms / 1000 / NULLIF(m.window_hours, 0))::numeric, 1) AS sec_per_hour,
    round((100 * m.total_ms / NULLIF(m.workload_ms, 0))::numeric, 2)   AS pct_of_workload,
    round(m.avg_ms::numeric, 2)                                        AS avg_ms,
    round(m.max_ms::numeric, 2)                                        AS max_ms,
    round(m.stddev_ms::numeric, 2)                                     AS stddev_ms,
    round((m.plan_ms / NULLIF(m.calls, 0))::numeric, 2)                AS avg_plan_ms,
    round((100 * m.io_ms / NULLIF(m.total_ms, 0))::numeric, 1)         AS io_pct,
    round(((m.total_ms - m.io_ms) / 1000)::numeric, 1)                 AS est_cpu_sec,
    round((m.rows_ / NULLIF(m.calls, 0))::numeric, 1)                  AS rows_per_call,
    round(100.0 * m.blks_hit / NULLIF(m.blks_hit + m.blks_read, 0), 1) AS hit_pct,
    round((m.blks_hit + m.blks_read) * current_setting('block_size')::numeric / 1024 / NULLIF(m.calls, 0), 1) AS buffer_kb_per_call,
    round(m.blks_read * current_setting('block_size')::numeric / 1024 / NULLIF(m.calls, 0), 1)                AS disk_read_kb_per_call,
    round(m.temp_blks * current_setting('block_size')::numeric / 1024 / 1024 / NULLIF(m.calls, 0), 2)        AS temp_mb_per_call,
    round(m.wal_bytes / 1024 / 1024, 1)                                AS wal_mb,
    i.stats_reset::timestamp(0)                                        AS counting_since,
    i.dealloc                                                          AS evicted_entries,
    left(m.query_text, 3000)                                           AS query_text
FROM metrics m
CROSS JOIN info i
LEFT JOIN pg_database d ON d.oid = m.dbid
LEFT JOIN pg_roles    r ON r.oid = m.userid
ORDER BY m.total_ms DESC
LIMIT (SELECT top_n FROM params);
