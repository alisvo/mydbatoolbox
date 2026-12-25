WITH busy AS (
    SELECT l.relation, string_agg(DISTINCT l.pid::text, ', ') AS pids
    FROM pg_locks l
    WHERE l.locktype = 'relation'
      AND l.database = (SELECT oid FROM pg_database WHERE datname = current_database())
      AND l.mode = 'ShareUpdateExclusiveLock'
      AND l.granted
    GROUP BY l.relation
)
SELECT
    'invalid index'                                                    AS leftover,
    n.nspname || '.' || ct.relname                                     AS table_name,
    ci.relname                                                         AS object_name,
    pg_size_pretty(pg_relation_size(ci.oid))                           AS size,
    CASE
        WHEN b.relation IS NOT NULL
            THEN 'not a leftover yet: CREATE INDEX, REINDEX or VACUUM is running on the table (pid ' || b.pids || ')'
        WHEN ci.relkind = 'I' THEN 'index on a partitioned table: missing or invalid on at least one partition'
        WHEN ci.relname ~ '_ccnew[0-9]*$' THEN 'interrupted REINDEX CONCURRENTLY (new copy)'
        WHEN ci.relname ~ '_ccold[0-9]*$' THEN 'interrupted REINDEX CONCURRENTLY (old copy)'
        ELSE 'failed or interrupted CREATE INDEX CONCURRENTLY'
    END
    || CASE WHEN i.indisready AND ci.relkind = 'i' AND b.relation IS NULL THEN '; still updated by every write' ELSE '' END AS cause,
    CASE
        WHEN b.relation IS NOT NULL
            THEN 'wait until it ends, then run this script again'
        WHEN ci.relkind = 'I'
            THEN format('attach the missing partition indexes (see partition_problems.sql)  or  DROP INDEX %I.%I;',
                        n.nspname, ci.relname)
        WHEN ci.relispartition
            THEN format('REINDEX INDEX CONCURRENTLY %I.%I;', n.nspname, ci.relname)
        WHEN ci.relname ~ '_cc(new|old)[0-9]*$'
            THEN format('DROP INDEX CONCURRENTLY %I.%I;', n.nspname, ci.relname)
        ELSE format('DROP INDEX CONCURRENTLY %I.%I;  or  REINDEX INDEX CONCURRENTLY %I.%I;',
                    n.nspname, ci.relname, n.nspname, ci.relname)
    END                                                                AS fix
FROM pg_index i
JOIN pg_class ci    ON ci.oid = i.indexrelid
JOIN pg_class ct    ON ct.oid = i.indrelid
JOIN pg_namespace n ON n.oid = ci.relnamespace
LEFT JOIN busy b    ON b.relation = i.indrelid
WHERE NOT i.indisvalid
UNION ALL
SELECT
    'pg_repack trigger',
    n.nspname || '.' || c.relname,
    t.tgname,
    NULL,
    'interrupted pg_repack; the table cannot be repacked again and every write also goes to a log table',
    'DROP EXTENSION pg_repack CASCADE; CREATE EXTENSION pg_repack;'
FROM pg_trigger t
JOIN pg_class c     ON c.oid = t.tgrelid
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE t.tgname LIKE '%repack_trigger'
UNION ALL
SELECT
    'pg_repack work table',
    NULL,
    n.nspname || '.' || c.relname,
    pg_size_pretty(pg_total_relation_size(c.oid)),
    'interrupted pg_repack',
    'DROP EXTENSION pg_repack CASCADE; CREATE EXTENSION pg_repack;'
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'repack'
  AND c.relkind = 'r'
  AND (c.relname LIKE 'log\_%' OR c.relname LIKE 'table\_%')
ORDER BY 1, 2, 3;
