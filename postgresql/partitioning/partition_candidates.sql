WITH params AS (
    SELECT 1024 AS min_size_mb,
           50   AS top_n
),
time_cols AS (
    SELECT a.attrelid,
           string_agg(format('%s (correlation %s)', a.attname, coalesce(round(s.correlation::numeric, 2)::text, 'unknown')),
                      ', ' ORDER BY a.attnum) AS cols
    FROM pg_attribute a
    JOIN pg_class c          ON c.oid = a.attrelid
    JOIN pg_namespace n      ON n.oid = c.relnamespace
    LEFT JOIN pg_stats s     ON s.schemaname = n.nspname AND s.tablename = c.relname AND s.attname = a.attname
    WHERE a.attnum > 0
      AND NOT a.attisdropped
      AND a.atttypid IN ('date'::regtype, 'timestamp'::regtype, 'timestamptz'::regtype)
    GROUP BY a.attrelid
)
SELECT
    n.nspname || '.' || c.relname                                      AS table_name,
    pg_size_pretty(pg_total_relation_size(c.oid))                      AS total_size,
    c.reltuples::bigint                                                AS est_rows,
    st.n_tup_ins                                                       AS inserts,
    st.n_tup_del                                                       AS deletes,
    t.cols                                                             AS time_columns,
    (SELECT pg_get_constraintdef(k.oid) FROM pg_constraint k
     WHERE k.conrelid = c.oid AND k.contype = 'p')                     AS primary_key,
    (SELECT count(*) FROM pg_index i
     WHERE i.indrelid = c.oid AND i.indisunique AND NOT i.indisprimary) AS other_unique_indexes,
    (SELECT string_agg(DISTINCT k.conrelid::regclass::text, ', ') FROM pg_constraint k
     WHERE k.confrelid = c.oid AND k.contype = 'f' AND k.conparentid = 0) AS referenced_by
FROM params p
CROSS JOIN pg_class c
JOIN pg_namespace n               ON n.oid = c.relnamespace
LEFT JOIN pg_stat_user_tables st  ON st.relid = c.oid
LEFT JOIN time_cols t             ON t.attrelid = c.oid
WHERE c.relkind = 'r'
  AND NOT c.relispartition
  AND n.nspname NOT IN ('pg_catalog', 'information_schema')
  AND n.nspname NOT LIKE 'pg\_%'
  AND pg_total_relation_size(c.oid) >= p.min_size_mb * 1024 * 1024::bigint
ORDER BY pg_total_relation_size(c.oid) DESC
LIMIT (SELECT top_n FROM params);
