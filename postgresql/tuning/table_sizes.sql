WITH params AS (
    SELECT
        NULL::text  AS schema_name,
        50          AS top_n
),
rels AS (
    SELECT
        c.oid,
        COALESCE(pg_partition_root(c.oid)::oid, c.oid)                 AS root_oid,
        c.reltuples,
        COALESCE(pg_total_relation_size(NULLIF(c.reltoastrelid, 0)), 0) AS toast_bytes
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE c.relkind IN ('r', 'm')
      AND c.relpersistence <> 't'
      AND n.nspname NOT IN ('pg_catalog', 'information_schema')
      AND n.nspname !~ '^pg_toast'
),
grouped AS (
    SELECT
        r.root_oid,
        count(*)                                                       AS partition_count,
        sum(pg_total_relation_size(r.oid))                             AS total_bytes,
        sum(pg_table_size(r.oid) - r.toast_bytes)                      AS table_bytes,
        sum(pg_indexes_size(r.oid))                                    AS index_bytes,
        sum(r.toast_bytes)                                             AS toast_bytes,
        CASE WHEN bool_and(r.reltuples >= 0)
             THEN sum(r.reltuples)::bigint END                         AS est_rows,
        sum(s.n_live_tup)                                              AS live_rows,
        sum(s.n_dead_tup)                                              AS dead_rows,
        CASE WHEN bool_and(GREATEST(s.last_analyze, s.last_autoanalyze) IS NOT NULL)
             THEN min(GREATEST(s.last_analyze, s.last_autoanalyze)) END AS last_analyzed
    FROM rels r
    LEFT JOIN pg_stat_user_tables s ON s.relid = r.oid
    GROUP BY r.root_oid
)
SELECT
    n.nspname                                                          AS schema_name,
    c.relname                                                          AS table_name,
    CASE c.relkind WHEN 'p' THEN 'partitioned'
                   WHEN 'm' THEN 'materialized view'
                   ELSE 'table' END                                    AS kind,
    CASE WHEN c.relkind = 'p' THEN g.partition_count END               AS partitions,
    pg_size_pretty(g.total_bytes)                                      AS total_size,
    pg_size_pretty(g.table_bytes)                                      AS table_size,
    pg_size_pretty(g.index_bytes)                                      AS index_size,
    pg_size_pretty(g.toast_bytes)                                      AS toast_size,
    (SELECT count(*) FROM pg_index x WHERE x.indrelid = c.oid)         AS index_count,
    g.est_rows,
    g.dead_rows,
    round(100.0 * g.dead_rows / NULLIF(g.live_rows + g.dead_rows, 0), 1) AS dead_pct,
    g.last_analyzed::timestamp(0)                                      AS last_analyzed
FROM grouped g
JOIN pg_class     c ON c.oid = g.root_oid
JOIN pg_namespace n ON n.oid = c.relnamespace
CROSS JOIN params p
WHERE p.schema_name IS NULL OR n.nspname = p.schema_name
ORDER BY g.total_bytes DESC
LIMIT (SELECT top_n FROM params);
