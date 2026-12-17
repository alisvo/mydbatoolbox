WITH params AS (
    SELECT
        'public.your_table'::regclass  AS table_name,
        false                          AS exact
),
rels AS (
    SELECT 1 AS ord, 'table' AS kind, c.oid, c.relname::text AS name, 100 AS ff_default, c.reloptions
    FROM params p JOIN pg_class c ON c.oid = p.table_name
    UNION ALL
    SELECT 2, 'toast', t.oid, t.relname::text, 100, t.reloptions
    FROM params p
    JOIN pg_class c ON c.oid = p.table_name
    JOIN pg_class t ON t.oid = c.reltoastrelid
    UNION ALL
    SELECT 3, 'index (' || am.amname || ')', ci.oid, ci.relname::text, 90, ci.reloptions
    FROM params p
    JOIN pg_index i  ON i.indrelid = p.table_name
    JOIN pg_class ci ON ci.oid = i.indexrelid
    JOIN pg_am am    ON am.oid = ci.relam
),
heap AS (
    SELECT r.oid, s.*
    FROM rels r
    CROSS JOIN params p
    CROSS JOIN LATERAL (
        SELECT a.table_len, a.approx_tuple_len::bigint AS live_len, a.dead_tuple_len,
               a.approx_free_space AS free_space, a.scanned_percent
        FROM pgstattuple_approx(r.oid) a
        WHERE NOT p.exact
        UNION ALL
        SELECT x.table_len, x.tuple_len, x.dead_tuple_len, x.free_space, 100
        FROM pgstattuple(r.oid) x
        WHERE p.exact
    ) s
    WHERE r.kind IN ('table', 'toast')
),
btree AS (
    SELECT r.oid, s.index_size, s.avg_leaf_density, s.leaf_pages, s.empty_pages, s.deleted_pages
    FROM rels r
    CROSS JOIN LATERAL pgstatindex(r.oid) s
    WHERE r.kind = 'index (btree)'
),
measured AS (
    SELECT
        r.ord, r.kind, r.name,
        COALESCE((SELECT substr(o, 12)::int
                  FROM unnest(r.reloptions) o
                  WHERE o LIKE 'fillfactor=%'), r.ff_default)          AS ff,
        pg_relation_size(r.oid)                                        AS size_bytes,
        h.live_len, h.dead_tuple_len, h.free_space, h.scanned_percent,
        b.avg_leaf_density, b.leaf_pages, b.empty_pages, b.deleted_pages,
        h.oid IS NOT NULL OR b.oid IS NOT NULL                         AS is_measured
    FROM rels r
    LEFT JOIN heap h  ON h.oid = r.oid
    LEFT JOIN btree b ON b.oid = r.oid
)
SELECT
    m.kind,
    m.name,
    round(m.size_bytes / 1048576.0, 1)                                 AS size_mb,
    round(m.live_len / 1048576.0, 1)                                   AS live_mb,
    round(m.dead_tuple_len / 1048576.0, 1)                             AS dead_mb,
    round(m.free_space / 1048576.0, 1)                                 AS free_mb,
    m.avg_leaf_density                                                 AS leaf_density_pct,
    CASE WHEN m.is_measured THEN m.ff END                              AS fillfactor,
    CASE
        WHEN m.live_len IS NOT NULL
            THEN round(GREATEST(m.free_space + m.dead_tuple_len
                                - m.size_bytes * (100 - m.ff) / 100.0, 0) / 1048576.0, 1)
        WHEN m.leaf_pages > 0 AND m.avg_leaf_density <> 'NaN'
            THEN round(GREATEST(m.size_bytes * (1 - m.avg_leaf_density::numeric / m.ff), 0)
                       / 1048576.0, 1)
    END                                                                AS est_reclaim_mb,
    concat_ws('; ',
        CASE WHEN m.scanned_percent < 100
             THEN 'approximate, ' || round(m.scanned_percent::numeric, 1) || '% of pages read' END,
        CASE WHEN m.leaf_pages IS NOT NULL
             THEN m.leaf_pages || ' leaf pages, ' || m.empty_pages || ' empty, '
                  || m.deleted_pages || ' deleted' END,
        CASE WHEN NOT m.is_measured
             THEN 'not measured: only btree indexes are' END
    )                                                                  AS note
FROM measured m
ORDER BY m.ord, m.size_bytes DESC;
