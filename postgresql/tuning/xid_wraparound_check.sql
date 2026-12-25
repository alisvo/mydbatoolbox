SELECT
    datname,
    datallowconn AS allows_connections,
    age(datfrozenxid) AS xid_age,
    round(100.0 * age(datfrozenxid) / current_setting('autovacuum_freeze_max_age')::numeric, 1) AS xid_pct_of_freeze_max_age,
    round(100.0 * age(datfrozenxid) / 2147483648, 1) AS xid_pct_of_wraparound_limit,
    mxid_age(datminmxid) AS multixact_age,
    round(100.0 * mxid_age(datminmxid) / current_setting('autovacuum_multixact_freeze_max_age')::numeric, 1) AS multixact_pct_of_freeze_max_age,
    round(100.0 * mxid_age(datminmxid) / 2147483648, 1) AS multixact_pct_of_wraparound_limit
FROM pg_database
ORDER BY GREATEST(age(datfrozenxid), mxid_age(datminmxid)) DESC;

SELECT
    n.nspname AS schema_name,
    c.relname AS table_name,
    CASE WHEN c.relpersistence = 't' THEN 'temporary'
         WHEN c.relkind = 'm' THEN 'materialized view'
         ELSE 'table' END AS kind,
    age(c.relfrozenxid) AS table_xid_age,
    age(t.relfrozenxid) AS toast_xid_age,
    x.xid_age AS effective_xid_age,
    round(100.0 * x.xid_age / current_setting('autovacuum_freeze_max_age')::numeric, 1) AS xid_pct_of_freeze_max_age,
    mxid_age(c.relminmxid) AS multixact_age,
    round(100.0 * mxid_age(c.relminmxid) / current_setting('autovacuum_multixact_freeze_max_age')::numeric, 1) AS multixact_pct_of_freeze_max_age,
    pg_size_pretty(pg_total_relation_size(c.oid)) AS total_size,
    GREATEST(s.last_vacuum, s.last_autovacuum) AS last_any_vacuum
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
LEFT JOIN pg_class t ON t.oid = c.reltoastrelid
LEFT JOIN pg_stat_all_tables s ON s.relid = c.oid
CROSS JOIN LATERAL (SELECT GREATEST(age(c.relfrozenxid), COALESCE(age(t.relfrozenxid), 0)) AS xid_age) x
WHERE c.relkind IN ('r', 'm')
ORDER BY x.xid_age DESC
LIMIT 50;
