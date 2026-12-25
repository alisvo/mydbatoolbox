WITH params AS (
    SELECT
        0::bigint   AS max_scans,
        true        AS only_droppable,
        NULL::text  AS schema_name
),
busy AS (
    SELECT DISTINCT l.relation
    FROM pg_locks l
    WHERE l.locktype = 'relation'
      AND l.database = (SELECT oid FROM pg_database WHERE datname = current_database())
      AND l.mode = 'ShareUpdateExclusiveLock'
      AND l.granted
),
idx AS (
    SELECT
        s.indexrelid,
        s.relid,
        s.idx_scan,
        (to_jsonb(s) ->> 'last_idx_scan')::timestamptz                 AS last_idx_scan,
        pg_relation_size(s.indexrelid)                                 AS size_bytes,
        COALESCE(pg_partition_root(s.indexrelid)::oid, s.indexrelid)   AS root_oid
    FROM pg_stat_user_indexes s
    JOIN pg_class t ON t.oid = s.relid
    WHERE t.relpersistence <> 't'
),
grouped AS (
    SELECT
        i.root_oid,
        sum(i.idx_scan)                                                AS idx_scan,
        max(i.last_idx_scan)                                           AS last_idx_scan,
        sum(i.size_bytes)                                              AS size_bytes,
        count(*)                                                       AS index_count,
        sum(t.n_tup_ins + t.n_tup_upd + t.n_tup_del)                   AS table_writes,
        bool_or(x.indisreplident)                                      AS any_replident,
        bool_and(x.indisvalid)                                         AS all_valid,
        bool_or(NOT x.indisvalid AND b.relation IS NOT NULL)           AS maybe_building
    FROM idx i
    JOIN pg_index x ON x.indexrelid = i.indexrelid
    LEFT JOIN pg_stat_user_tables t ON t.relid = i.relid
    LEFT JOIN busy b ON b.relation = i.relid
    GROUP BY i.root_oid
),
info AS (
    SELECT
        g.*,
        n.nspname                                                      AS schema_name,
        tc.relname                                                     AS table_name,
        ic.relname                                                     AS index_name,
        ic.relkind                                                     AS index_relkind,
        x.indisvalid AND g.all_valid                                   AS is_valid,
        CASE
            WHEN NOT (x.indisvalid AND g.all_valid)
                 AND ic.relkind = 'i'                                  THEN NULL
            WHEN x.indisprimary                                        THEN 'primary key'
            WHEN EXISTS (SELECT 1 FROM pg_constraint c
                         WHERE c.conindid = g.root_oid)                THEN 'constraint'
            WHEN g.any_replident                                       THEN 'replica identity'
            WHEN x.indisunique                                         THEN 'unique'
        END                                                            AS protected_by,
        pg_get_indexdef(g.root_oid)                                    AS indexdef
    FROM grouped g
    JOIN pg_index     x  ON x.indexrelid = g.root_oid
    JOIN pg_class     ic ON ic.oid = g.root_oid
    JOIN pg_class     tc ON tc.oid = x.indrelid
    JOIN pg_namespace n  ON n.oid = tc.relnamespace
)
SELECT
    i.schema_name,
    i.table_name,
    i.index_name,
    i.idx_scan                                                         AS scans,
    i.last_idx_scan::timestamp(0)                                      AS last_scan,
    pg_size_pretty(i.size_bytes)                                       AS index_size,
    CASE WHEN i.index_relkind = 'I' THEN i.index_count END             AS partitions,
    i.table_writes,
    CASE WHEN i.maybe_building THEN 'INVALID, may still be building'
         WHEN NOT i.is_valid THEN 'INVALID' END                        AS status,
    i.protected_by,
    i.indexdef,
    CASE
        WHEN i.protected_by IS NOT NULL OR i.maybe_building THEN NULL
        WHEN i.index_relkind = 'I' THEN
            'DROP INDEX IF EXISTS ' || quote_ident(i.schema_name) || '.' || quote_ident(i.index_name) || ';'
        ELSE
            'DROP INDEX CONCURRENTLY IF EXISTS ' || quote_ident(i.schema_name) || '.' || quote_ident(i.index_name) || ';'
    END                                                                AS suggested_drop,
    (SELECT stats_reset FROM pg_stat_database
     WHERE datname = current_database())::timestamp(0)                 AS stats_reset,
    pg_postmaster_start_time()::timestamp(0)                           AS server_started
FROM info i
CROSS JOIN params p
WHERE (p.max_scans IS NULL OR i.idx_scan <= p.max_scans OR NOT i.is_valid)
  AND (NOT p.only_droppable OR i.protected_by IS NULL)
  AND (p.schema_name IS NULL OR i.schema_name = p.schema_name)
ORDER BY i.size_bytes DESC, i.schema_name, i.table_name, i.index_name;
