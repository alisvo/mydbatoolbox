WITH params AS (
    SELECT
        now() - interval '24 hours' AS from_ts,
        now()                       AS to_ts,
        'Europe/Istanbul'::text     AS display_tz,
        NULL::text                  AS database_name,
        50                          AS top_n
),
base AS (
    SELECT
        q.db_id,
        q.user_id,
        q.query_id,
        max(q.query_type)                                              AS query_type,
        count(DISTINCT q.plan_id)                                      AS plan_count,
        string_agg(DISTINCT q.plan_id::text, ', ')                     AS plan_ids,
        min(q.start_time)                                              AS first_seen,
        max(q.end_time)                                                AS last_seen,
        sum(q.calls)                                                   AS calls,
        sum(q.total_time)                                              AS total_ms,
        max(q.max_time)                                                AS max_ms,
        sum(q.rows)                                                    AS rows_,
        sum(q.shared_blks_hit)                                         AS blks_hit,
        sum(q.shared_blks_read)                                        AS blks_read,
        sum(q.temp_blks_read + q.temp_blks_written)                    AS temp_blks,
        sum(COALESCE(q.blk_read_time, 0) + COALESCE(q.blk_write_time, 0)) AS io_ms,
        regexp_replace(max(q.query_sql_text), '\s+', ' ', 'g')         AS query_text
    FROM query_store.qs_view q
    CROSS JOIN params p
    LEFT JOIN pg_database d ON d.oid = q.db_id
    WHERE q.start_time >= p.from_ts
      AND q.start_time <  p.to_ts
      AND q.is_system_query IS FALSE
      AND (p.database_name IS NULL OR d.datname = p.database_name)
    GROUP BY q.db_id, q.user_id, q.query_id
),
metrics AS (
    SELECT
        b.*,
        extract(epoch FROM p.to_ts - p.from_ts) / 3600.0               AS window_hours,
        sum(b.total_ms) OVER ()                                        AS workload_ms,
        b.total_ms / NULLIF(b.calls, 0)                                AS avg_ms
    FROM base b
    CROSS JOIN params p
)
SELECT
    COALESCE(d.datname, m.db_id::text)                                 AS database_name,
    COALESCE(r.rolname, m.user_id::text)                               AS user_name,
    m.query_id,
    m.query_type,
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
    round((100 * m.io_ms / NULLIF(m.total_ms, 0))::numeric, 1)         AS io_pct,
    round(((m.total_ms - m.io_ms) / 1000)::numeric, 1)                 AS est_cpu_sec,
    round((m.rows_ / NULLIF(m.calls, 0))::numeric, 1)                  AS rows_per_call,
    round((m.blks_hit + m.blks_read) * current_setting('block_size')::numeric / 1024 / NULLIF(m.calls, 0), 1) AS buffer_kb_per_call,
    round(m.blks_read * current_setting('block_size')::numeric / 1024 / NULLIF(m.calls, 0), 1)                AS disk_read_kb_per_call,
    round(m.temp_blks * current_setting('block_size')::numeric / 1024 / 1024 / NULLIF(m.calls, 0), 2)        AS temp_mb_per_call,
    m.plan_count,
    m.plan_ids,
    (m.first_seen AT TIME ZONE p.display_tz)::timestamp(0)             AS first_seen,
    (m.last_seen  AT TIME ZONE p.display_tz)::timestamp(0)             AS last_seen,
    left(m.query_text, 3000)                                           AS query_text
FROM metrics m
CROSS JOIN params p
LEFT JOIN pg_database d ON d.oid = m.db_id
LEFT JOIN pg_roles    r ON r.oid = m.user_id
ORDER BY m.total_ms DESC
LIMIT (SELECT top_n FROM params);
