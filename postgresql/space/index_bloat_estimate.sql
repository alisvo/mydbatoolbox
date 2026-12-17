WITH RECURSIVE params AS (
    SELECT
        NULL::text  AS schema_name,
        10          AS min_size_mb,
        50          AS top_n
),
idx AS (
    SELECT
        i.indexrelid,
        i.indrelid,
        i.indkey,
        i.indnkeyatts,
        i.indnatts,
        i.indisunique,
        n.nspname,
        ct.relname                                                     AS table_name,
        ci.relname                                                     AS index_name,
        ci.reltuples::numeric                                          AS reltuples,
        ct.reltuples::numeric                                          AS table_rows,
        pg_relation_size(ci.oid)                                       AS index_bytes,
        current_setting('block_size')::int                             AS bs,
        COALESCE((SELECT substr(o, 12)::int
                  FROM unnest(ci.reloptions) o
                  WHERE o LIKE 'fillfactor=%'), 90)                    AS ff,
        COALESCE((SELECT substr(o, 19)::boolean
                  FROM unnest(ci.reloptions) o
                  WHERE o LIKE 'deduplicate_items=%'), true)           AS dedup_on
    FROM pg_index i
    JOIN pg_class ci     ON ci.oid = i.indexrelid
    JOIN pg_class ct     ON ct.oid = i.indrelid
    JOIN pg_namespace n  ON n.oid = ci.relnamespace
    JOIN pg_am am        ON am.oid = ci.relam
    CROSS JOIN params p
    WHERE am.amname = 'btree'
      AND i.indisvalid
      AND ci.relpersistence <> 't'
      AND n.nspname NOT IN ('pg_catalog', 'information_schema')
      AND n.nspname !~ '^pg_toast'
      AND (p.schema_name IS NULL OR n.nspname = p.schema_name)
      AND pg_relation_size(ci.oid) >= p.min_size_mb * 1048576::bigint
),
cols AS (
    SELECT
        x.indexrelid,
        ia.attnum                                                      AS rn,
        ia.attnum <= x.indnkeyatts                                     AS is_key,
        COALESCE(s.null_frac, 0)::numeric                              AS null_frac,
        COALESCE(s.avg_width, NULLIF(t.typlen, -1), 0)                 AS width,
        CASE
            WHEN t.typlen = -1 AND COALESCE(s.avg_width, 0) < 127 THEN 1
            WHEN t.typalign = 'd' THEN 8
            WHEN t.typalign = 'i' THEN 4
            WHEN t.typalign = 's' THEN 2
            ELSE 1
        END                                                            AS al,
        CASE WHEN s.n_distinct < 0 THEN -s.n_distinct * x.table_rows
             ELSE s.n_distinct END::numeric                            AS ndistinct,
        t.typname IN ('numeric', 'jsonb', 'float4', 'float8')
            OR t.typcategory IN ('A', 'C', 'R')                        AS no_dedup_type,
        s.attname IS NULL                                              AS no_stats
    FROM idx x
    JOIN pg_attribute ia ON ia.attrelid = x.indexrelid AND ia.attnum > 0
    JOIN pg_type t       ON t.oid = ia.atttypid
    LEFT JOIN pg_attribute ta ON ta.attrelid = x.indrelid
                             AND ta.attnum = x.indkey[ia.attnum - 1]
                             AND x.indkey[ia.attnum - 1] > 0
    LEFT JOIN pg_stats s ON s.schemaname = x.nspname
                        AND NOT s.inherited
                        AND (   (ta.attname IS NOT NULL AND s.tablename = x.table_name AND s.attname = ta.attname)
                             OR (ta.attname IS NULL     AND s.tablename = x.index_name AND s.attname = ia.attname))
),
layout AS (
    SELECT indexrelid, rn,
           width * (1 - null_frac)                                     AS off
    FROM cols WHERE rn = 1
    UNION ALL
    SELECT c.indexrelid, c.rn,
           CASE WHEN c.null_frac < 0.5
                THEN ceil(l.off / c.al) * c.al
                ELSE l.off END + c.width * (1 - c.null_frac)
    FROM layout l
    JOIN cols c ON c.indexrelid = l.indexrelid AND c.rn = l.rn + 1
),
row_size AS (
    SELECT
        c.indexrelid,
        bool_or(c.null_frac > 0)                                       AS has_nulls,
        bool_or(c.no_stats)                                            AS missing_stats,
        bool_or(c.no_dedup_type)                                       AS no_dedup_type,
        exp(sum(ln(GREATEST(c.ndistinct, 1))) FILTER (WHERE c.is_key)) AS key_distinct,
        (SELECT l.off FROM layout l
         WHERE l.indexrelid = c.indexrelid
         ORDER BY l.rn DESC LIMIT 1)                                   AS data_bytes
    FROM cols c
    GROUP BY c.indexrelid
),
est AS (
    SELECT
        x.*,
        r.missing_stats,
        ceil((CASE WHEN r.has_nulls THEN 16 ELSE 8 END + r.data_bytes) / 8) * 8 AS tuple_bytes,
        x.dedup_on AND NOT x.indisunique AND x.indnkeyatts = x.indnatts
            AND NOT r.no_dedup_type                                    AS dedup,
        LEAST(x.reltuples, GREATEST(r.key_distinct, 1))                AS distinct_keys
    FROM idx x
    JOIN row_size r ON r.indexrelid = x.indexrelid
),
leaf AS (
    SELECT
        e.*,
        CASE
            WHEN e.reltuples < 0 OR e.missing_stats THEN NULL
            WHEN e.dedup AND e.reltuples / e.distinct_keys >= 2 THEN
                e.distinct_keys
                * ceil(e.reltuples / e.distinct_keys
                       / GREATEST(1, floor((floor(e.bs * 0.1 / 8) * 8 - 4 - e.tuple_bytes) / 6)))
                * (e.tuple_bytes + 4 + 4)
                + e.reltuples * 6
            ELSE e.reltuples * (e.tuple_bytes + 4)
        END                                                            AS leaf_bytes
    FROM est e
),
total AS (
    SELECT
        l.*,
        ceil(l.leaf_bytes / ((l.bs - 40) * l.ff / 100.0))              AS leaf_pages
    FROM leaf l
),
pages AS (
    SELECT
        t.*,
        t.leaf_pages
        + ceil(t.leaf_pages / GREATEST(1, floor((t.bs - 40) * 0.7 / (t.tuple_bytes + 4))))
        + 1                                                            AS est_pages
    FROM total t
),
bloat AS (
    SELECT
        p.*,
        CASE WHEN p.est_pages IS NOT NULL
             THEN GREATEST(p.index_bytes - p.est_pages * p.bs, 0) END  AS bloat_bytes
    FROM pages p
)
SELECT
    b.nspname                                                          AS schema_name,
    b.table_name,
    b.index_name,
    round(b.index_bytes / 1048576.0, 1)                                AS index_mb,
    round(b.est_pages * b.bs / 1048576.0, 1)                           AS est_needed_mb,
    round(b.bloat_bytes / 1048576.0, 1)                                AS est_bloat_mb,
    round(100.0 * b.bloat_bytes / NULLIF(b.index_bytes, 0), 1)         AS est_bloat_pct,
    b.reltuples::bigint                                                AS est_entries,
    CASE WHEN b.dedup AND b.est_pages IS NOT NULL
         THEN round(b.distinct_keys)::bigint END                       AS est_distinct_keys,
    b.ff                                                               AS fillfactor,
    concat_ws('; ',
        CASE WHEN b.reltuples < 0 THEN 'never vacuumed or analyzed' END,
        CASE WHEN b.missing_stats THEN 'column statistics missing' END,
        CASE WHEN b.dedup AND b.indnkeyatts > 1 AND b.est_pages IS NOT NULL
             THEN 'multi-column: distinct keys assumed independent' END
    )                                                                  AS note,
    s.idx_scan
FROM bloat b
LEFT JOIN pg_stat_user_indexes s ON s.indexrelid = b.indexrelid
ORDER BY b.bloat_bytes DESC NULLS LAST,
         b.index_bytes DESC
LIMIT (SELECT top_n FROM params);
