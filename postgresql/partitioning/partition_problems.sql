WITH params AS (
    SELECT interval '45 days' AS min_ahead,
           interval '30 days' AS max_analyze_age
),
parents AS (
    SELECT c.oid,
           pt.partdefid,
           pt.partstrat,
           pt.partnatts,
           n.nspname || '.' || c.relname AS table_name,
           a.atttypid
    FROM pg_partitioned_table pt
    JOIN pg_class c     ON c.oid = pt.partrelid
    JOIN pg_namespace n ON n.oid = c.relnamespace
    LEFT JOIN pg_attribute a ON a.attrelid = c.oid AND a.attnum = pt.partattrs[0] AND a.attnum > 0
),
bounds AS (
    SELECT i.inhparent,
           pg_get_expr(c.relpartbound, c.oid) AS bound
    FROM pg_inherits i
    JOIN pg_class c ON c.oid = i.inhrelid
),
last_bounds AS (
    SELECT p.oid,
           p.table_name,
           p.partdefid,
           max(substring(b.bound FROM 'TO \(''([^'']+)''\)')::timestamptz) AS last_to,
           bool_or(b.bound LIKE '%TO (MAXVALUE)')                          AS open_ended
    FROM parents p
    JOIN bounds b ON b.inhparent = p.oid
    WHERE p.partstrat = 'r'
      AND p.partnatts = 1
      AND p.atttypid IN ('date'::regtype, 'timestamp'::regtype, 'timestamptz'::regtype)
    GROUP BY p.oid, p.table_name, p.partdefid
)
SELECT
    'partitions run out'                                           AS problem,
    l.table_name,
    'last partition ends at ' || l.last_to
        || CASE WHEN l.partdefid <> 0 THEN '; later rows go to the default partition'
                ELSE '; later rows fail with "no partition of relation found"' END AS detail,
    'create_future_partitions.sql'                                 AS fix
FROM last_bounds l
CROSS JOIN params
WHERE NOT l.open_ended
  AND l.last_to < now() + params.min_ahead
UNION ALL
SELECT
    'default partition holds data',
    p.table_name,
    p.partdefid::regclass || ' is ' || pg_size_pretty(pg_table_size(p.partdefid)),
    'move the rows to their own partitions (see the runbook)'
FROM parents p
JOIN pg_class d ON d.oid = p.partdefid
WHERE d.relkind = 'r'
  AND pg_relation_size(p.partdefid) > 0
UNION ALL
SELECT
    'interrupted DETACH CONCURRENTLY',
    p.table_name,
    i.inhrelid::regclass || ' is no longer visible through the parent',
    format('ALTER TABLE %s DETACH PARTITION %s FINALIZE;', p.oid::regclass, i.inhrelid::regclass)
FROM parents p
JOIN pg_inherits i ON i.inhparent = p.oid
WHERE i.inhdetachpending
UNION ALL
SELECT
    'parent statistics missing or old',
    p.table_name,
    coalesce('last ANALYZE: ' || s.last_analyze::timestamp(0), 'no ANALYZE recorded')
        || '; autovacuum never analyzes the parent',
    format('ANALYZE %s;', p.oid::regclass)
FROM parents p
CROSS JOIN params
LEFT JOIN pg_stat_all_tables s ON s.relid = p.oid
WHERE (s.last_analyze IS NULL OR s.last_analyze < now() - params.max_analyze_age)
  AND EXISTS (SELECT 1 FROM pg_partition_tree(p.oid) t WHERE t.isleaf AND pg_relation_size(t.relid) > 0)
UNION ALL
SELECT
    'invalid index on parent',
    p.table_name,
    i.indexrelid::regclass || ' is missing on: '
        || coalesce((SELECT string_agg(ch.inhrelid::regclass::text, ', ' ORDER BY ch.inhrelid::regclass::text)
                     FROM pg_inherits ch
                     WHERE ch.inhparent = p.oid
                       AND NOT EXISTS (SELECT 1
                                       FROM pg_inherits ii
                                       JOIN pg_index ci ON ci.indexrelid = ii.inhrelid
                                       WHERE ii.inhparent = i.indexrelid
                                         AND ci.indrelid = ch.inhrelid)), 'none (an attached index is invalid)'),
    'CREATE INDEX CONCURRENTLY on each listed partition, then ALTER INDEX ... ATTACH PARTITION'
FROM parents p
JOIN pg_index i ON i.indrelid = p.oid
WHERE NOT i.indisvalid
ORDER BY 1, 2;
