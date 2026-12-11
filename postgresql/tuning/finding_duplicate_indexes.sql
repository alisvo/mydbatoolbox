WITH index_info AS (
  SELECT n.nspname AS schema_name,
         t.relname AS table_name,
         ix.indrelid,
         ix.indexrelid,
         ic.relname AS index_name,
         ic.relkind AS index_relkind,
         am.amname  AS index_method,
         ix.indisprimary,
         ix.indisunique,
         ix.indimmediate,
         COALESCE((to_jsonb(ix) ->> 'indnullsnotdistinct')::boolean, false) AS indnullsnotdistinct,
         ix.indisreplident,
         ix.indkey::text        AS indkey,
         ix.indclass::text      AS indclass,
         ix.indcollation::text  AS indcollation,
         ix.indoption::text     AS indoption,
         ix.indnkeyatts,
         ix.indnatts,
         pg_get_expr(ix.indexprs, ix.indrelid) AS index_exprs,
         pg_get_expr(ix.indpred,  ix.indrelid) AS index_predicate,
         pg_get_indexdef(ix.indexrelid)        AS indexdef,
         pg_relation_size(ix.indexrelid)       AS index_size_bytes,
         COALESCE(s.idx_scan, 0)               AS idx_scan,
         EXISTS (SELECT 1 FROM pg_constraint c
                 WHERE c.conindid = ix.indexrelid)   AS has_constraint,
         EXISTS (SELECT 1 FROM pg_inherits inh
                 WHERE inh.inhrelid = ix.indexrelid) AS attached_to_parent
  FROM pg_index ix
  JOIN pg_class     t  ON t.oid  = ix.indrelid
  JOIN pg_namespace n  ON n.oid  = t.relnamespace
  JOIN pg_class     ic ON ic.oid = ix.indexrelid
  JOIN pg_am        am ON am.oid = ic.relam
  LEFT JOIN pg_stat_user_indexes s ON s.indexrelid = ix.indexrelid
  WHERE n.nspname NOT IN ('pg_catalog','information_schema','pg_toast')
    AND t.relpersistence <> 't'
    AND ix.indisvalid
    AND ix.indisready
),
ranked AS (
  SELECT i.*,
         first_value(indexrelid) OVER w AS keeper_oid,
         row_number()            OVER w AS rn
  FROM index_info i
  WINDOW w AS (
    PARTITION BY indrelid, index_method, indkey, indclass, indcollation,
                 indoption, indnkeyatts, indnatts, index_exprs, index_predicate
    ORDER BY indisprimary DESC, has_constraint DESC, attached_to_parent DESC,
             indisreplident DESC, indisunique DESC,
             idx_scan DESC, index_size_bytes DESC, indexrelid
  )
)
SELECT d.schema_name,
       d.table_name,
       k.index_name AS keep_index,
       CASE WHEN k.indisprimary   THEN 'PRIMARY KEY'
            WHEN k.has_constraint THEN 'CONSTRAINT'
            WHEN k.indisreplident THEN 'REPLICA IDENTITY'
            WHEN k.indisunique    THEN 'UNIQUE'
            ELSE 'NORMAL' END AS keep_type,
       k.idx_scan   AS keep_scans,
       d.index_name AS duplicate_index,
       d.idx_scan   AS duplicate_scans,
       pg_size_pretty(d.index_size_bytes) AS duplicate_size,
       k.indexdef   AS keep_def,
       d.indexdef   AS duplicate_def,
       CASE
         WHEN d.has_constraint THEN
           'MANUAL: a constraint or foreign key uses this index'
         WHEN d.index_relkind = 'I' THEN
           'DROP INDEX IF EXISTS ' || quote_ident(d.schema_name) || '.' || quote_ident(d.index_name) || ';'
         ELSE
           'DROP INDEX CONCURRENTLY IF EXISTS ' || quote_ident(d.schema_name) || '.' || quote_ident(d.index_name) || ';'
       END AS suggested_drop
FROM ranked d
JOIN ranked k ON k.indexrelid = d.keeper_oid
WHERE d.rn > 1
  AND NOT d.indisprimary
  AND NOT d.indisreplident
  AND NOT d.attached_to_parent
  AND (NOT d.indisunique
       OR (k.indisunique
           AND k.indimmediate        = d.indimmediate
           AND k.indnullsnotdistinct = d.indnullsnotdistinct))
ORDER BY d.schema_name, d.table_name, d.index_size_bytes DESC;
