WITH RECURSIVE params AS (
    SELECT
        NULL::text  AS schema_name,
        10          AS min_size_mb,
        50          AS top_n
),
tbl AS (
    SELECT
        c.oid,
        n.nspname,
        c.relname,
        c.reltuples,
        c.reltoastrelid,
        pg_relation_size(c.oid)                                        AS heap_bytes,
        current_setting('block_size')::int                             AS bs,
        COALESCE((SELECT substr(o, 12)::int
                  FROM unnest(c.reloptions) o
                  WHERE o LIKE 'fillfactor=%'), 100)                   AS ff
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
    CROSS JOIN params p
    WHERE c.relkind IN ('r', 'm')
      AND c.relpersistence <> 't'
      AND n.nspname NOT IN ('pg_catalog', 'information_schema')
      AND n.nspname !~ '^pg_toast'
      AND (p.schema_name IS NULL OR n.nspname = p.schema_name)
      AND pg_relation_size(c.oid) >= p.min_size_mb * 1048576::bigint
),
cols AS (
    SELECT
        a.attrelid,
        row_number() OVER (PARTITION BY a.attrelid ORDER BY a.attnum)  AS rn,
        CASE WHEN a.attgenerated = 'v' THEN 1
             ELSE COALESCE(s.null_frac, 0) END::numeric                AS null_frac,
        CASE WHEN a.attgenerated = 'v' THEN 0
             ELSE COALESCE(s.avg_width, NULLIF(t.typlen, -1), 0) END   AS width,
        CASE
            WHEN t.typlen = -1 AND COALESCE(s.avg_width, 0) < 127 THEN 1
            WHEN t.typalign = 'd' THEN 8
            WHEN t.typalign = 'i' THEN 4
            WHEN t.typalign = 's' THEN 2
            ELSE 1
        END                                                            AS al,
        s.attname IS NULL AND a.attgenerated <> 'v'                    AS no_stats
    FROM pg_attribute a
    JOIN tbl          ON tbl.oid = a.attrelid
    JOIN pg_type t    ON t.oid = a.atttypid
    LEFT JOIN pg_stats s ON s.schemaname = tbl.nspname
                        AND s.tablename  = tbl.relname
                        AND s.attname    = a.attname
                        AND NOT s.inherited
    WHERE a.attnum > 0
      AND NOT a.attisdropped
),
layout AS (
    SELECT attrelid, rn,
           (width * (1 - null_frac))::numeric                          AS off
    FROM cols WHERE rn = 1
    UNION ALL
    SELECT c.attrelid, c.rn,
           CASE WHEN c.null_frac < 0.5
                THEN ceil(l.off / c.al) * c.al
                ELSE l.off END + c.width * (1 - c.null_frac)
    FROM layout l
    JOIN cols c ON c.attrelid = l.attrelid AND c.rn = l.rn + 1
),
row_size AS (
    SELECT
        c.attrelid,
        count(*)                                                       AS natts,
        bool_or(c.null_frac > 0)                                       AS has_nulls,
        bool_or(c.no_stats)                                            AS missing_stats,
        (SELECT l.off FROM layout l
         WHERE l.attrelid = c.attrelid
         ORDER BY l.rn DESC LIMIT 1)                                   AS data_bytes
    FROM cols c
    GROUP BY c.attrelid
),
est AS (
    SELECT
        t.*,
        r.missing_stats,
        ceil((ceil((23 + CASE WHEN r.has_nulls THEN ceil(r.natts / 8.0) ELSE 0 END) / 8) * 8
              + r.data_bytes) / 8) * 8 + 4                             AS tuple_bytes
    FROM tbl t
    JOIN row_size r ON r.attrelid = t.oid
),
pages AS (
    SELECT
        e.*,
        CASE WHEN e.reltuples >= 0 AND NOT e.missing_stats
             THEN ceil(e.reltuples::numeric
                       / GREATEST(1, LEAST(291, floor((e.bs - 24) * e.ff / 100.0 / e.tuple_bytes))))
        END                                                            AS est_pages
    FROM est e
),
bloat AS (
    SELECT
        p.*,
        CASE WHEN p.est_pages IS NOT NULL
             THEN GREATEST(p.heap_bytes - p.est_pages * p.bs, 0) END   AS bloat_bytes
    FROM pages p
)
SELECT
    b.nspname                                                          AS schema_name,
    b.relname                                                          AS table_name,
    round(b.heap_bytes / 1048576.0, 1)                                 AS heap_mb,
    round(b.est_pages * b.bs / 1048576.0, 1)                           AS est_needed_mb,
    round(b.bloat_bytes / 1048576.0, 1)                                AS est_bloat_mb,
    round(100.0 * b.bloat_bytes / NULLIF(b.heap_bytes, 0), 1)          AS est_bloat_pct,
    round(COALESCE(pg_total_relation_size(NULLIF(b.reltoastrelid, 0)), 0) / 1048576.0, 1) AS toast_mb,
    b.reltuples::bigint                                                AS est_rows,
    CASE WHEN b.est_pages IS NOT NULL THEN b.tuple_bytes::int END      AS est_row_bytes,
    b.ff                                                               AS fillfactor,
    CASE WHEN b.reltuples < 0 THEN 'never analyzed'
         WHEN b.missing_stats THEN 'column statistics missing'
    END                                                                AS note,
    GREATEST(s.last_vacuum, s.last_autovacuum)::timestamp(0)           AS last_vacuum,
    GREATEST(s.last_analyze, s.last_autoanalyze)::timestamp(0)         AS last_analyze
FROM bloat b
LEFT JOIN pg_stat_user_tables s ON s.relid = b.oid
ORDER BY b.bloat_bytes DESC NULLS LAST,
         b.heap_bytes DESC
LIMIT (SELECT top_n FROM params);
