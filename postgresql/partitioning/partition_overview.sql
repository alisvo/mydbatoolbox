WITH bounds AS (
    SELECT i.inhparent,
           c.oid,
           c.relkind,
           c.reltuples,
           pg_get_expr(c.relpartbound, c.oid) AS bound,
           (SELECT sum(pg_total_relation_size(t.relid))
            FROM pg_partition_tree(c.oid) t WHERE t.isleaf) AS bytes
    FROM pg_inherits i
    JOIN pg_class c              ON c.oid = i.inhrelid
    JOIN pg_partitioned_table pt ON pt.partrelid = i.inhparent
),
ends AS (
    SELECT b.*,
           coalesce(substring(b.bound FROM 'FROM \(''([^'']+)''\)'),
                    substring(b.bound FROM 'FROM \((-?[0-9.]+|MINVALUE)\)')) AS from_text,
           coalesce(substring(b.bound FROM 'TO \(''([^'']+)''\)'),
                    substring(b.bound FROM 'TO \((-?[0-9.]+|MAXVALUE)\)'))   AS to_text
    FROM bounds b
),
parts AS (
    SELECT e.*,
           CASE WHEN e.from_text ~ '^-?[0-9]+(\.[0-9]+)?$' THEN e.from_text::numeric END AS from_num,
           CASE WHEN e.to_text   ~ '^-?[0-9]+(\.[0-9]+)?$' THEN e.to_text::numeric   END AS to_num
    FROM ends e
)
SELECT
    n.nspname || '.' || c.relname                                          AS table_name,
    CASE WHEN c.relispartition THEN 'sub-partitioned' ELSE 'top level' END AS level,
    pg_get_partkeydef(c.oid)                                               AS partition_key,
    count(p.oid)                                                           AS partitions,
    pg_size_pretty(sum(p.bytes))                                           AS total_size,
    pg_size_pretty(max(p.bytes))                                           AS largest_partition,
    sum(greatest(p.reltuples, 0)) FILTER (WHERE p.relkind = 'r')::bigint   AS est_rows,
    (array_agg(p.from_text ORDER BY p.from_text = 'MINVALUE' DESC, p.from_num, p.from_text)
        FILTER (WHERE p.from_text IS NOT NULL))[1]                         AS first_from,
    (array_agg(p.to_text ORDER BY p.to_text = 'MAXVALUE' DESC, p.to_num DESC, p.to_text DESC)
        FILTER (WHERE p.to_text IS NOT NULL))[1]                           AS last_to,
    max(CASE WHEN p.bound = 'DEFAULT' THEN pg_size_pretty(p.bytes) END)    AS default_size
FROM pg_partitioned_table pt
JOIN pg_class c      ON c.oid = pt.partrelid
JOIN pg_namespace n  ON n.oid = c.relnamespace
LEFT JOIN parts p    ON p.inhparent = c.oid
GROUP BY c.oid, n.nspname, c.relname, c.relispartition
ORDER BY sum(p.bytes) DESC NULLS LAST, 1;
