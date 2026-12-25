WITH
overview AS (
    SELECT '1. Overview'::text AS category, m.metric, m.value, 1 AS cat_order, m.sub_order::bigint AS sub_order
      FROM (VALUES
            (1, 'Database size (' || current_database() || ')', pg_size_pretty(pg_database_size(current_database()))),
            (2, 'Server version', current_setting('server_version')),
            (3, 'Role', CASE WHEN pg_is_in_recovery() THEN 'standby (in recovery)' ELSE 'primary' END),
            (4, 'Up since', to_char(pg_postmaster_start_time(), 'YYYY-MM-DD HH24:MI:SS')
                            || ' (' || date_trunc('second', now() - pg_postmaster_start_time()) || ')')
           ) AS m(sub_order, metric, value)
),
connections AS (
    SELECT '2. Connections'::text AS category, c.metric, c.value, 2 AS cat_order, c.sub_order
      FROM (SELECT 'In use / max_connections (all databases)' AS metric,
                   count(*) || ' / ' || current_setting('max_connections')
                   || ' (' || round(100.0 * count(*) / current_setting('max_connections')::int) || '%)' AS value,
                   1::bigint AS sub_order
              FROM pg_stat_activity
             WHERE backend_type = 'client backend'
            UNION ALL
            SELECT 'This database: ' || COALESCE(state, 'unknown'),
                   count(*)::text,
                   1 + row_number() OVER (ORDER BY count(*) DESC)
              FROM pg_stat_activity
             WHERE backend_type = 'client backend'
               AND datname = current_database()
             GROUP BY state) c
),
top_tables AS (
    SELECT '3. Largest tables (incl. indexes and TOAST)'::text AS category,
           n.nspname || '.' || c.relname
           || CASE c.relkind WHEN 'p' THEN ' [partitioned]' WHEN 'm' THEN ' [materialized view]' ELSE '' END AS metric,
           pg_size_pretty(s.bytes) AS value,
           3 AS cat_order,
           row_number() OVER (ORDER BY s.bytes DESC) AS sub_order
      FROM pg_class c
      JOIN pg_namespace n ON n.oid = c.relnamespace
     CROSS JOIN LATERAL (
            SELECT CASE WHEN c.relkind = 'p'
                        THEN (SELECT COALESCE(sum(pg_total_relation_size(t.relid)), 0)
                                FROM pg_partition_tree(c.oid) t
                               WHERE t.isleaf)
                        ELSE pg_total_relation_size(c.oid)
                   END AS bytes) s
     WHERE c.relkind IN ('r', 'm', 'p')
       AND NOT c.relispartition
       AND n.nspname NOT IN ('pg_catalog', 'information_schema')
       AND n.nspname !~ '^pg_(toast|temp)'
),
cache_hit AS (
    SELECT '4. Cache'::text AS category,
           'Cache hit ratio' || COALESCE(' (since stats reset ' || to_char(stats_reset, 'YYYY-MM-DD HH24:MI') || ')', '') AS metric,
           COALESCE(round(100.0 * blks_hit / NULLIF(blks_hit + blks_read, 0), 2) || '%', 'N/A') AS value,
           4 AS cat_order,
           1::bigint AS sub_order
      FROM pg_stat_database
     WHERE datname = current_database()
),
long_raw AS (
    SELECT pid, datname, usename, state,
           CASE WHEN state = 'active' THEN GREATEST(now() - query_start, now() - xact_start)
                ELSE now() - xact_start END AS duration,
           CASE WHEN state = 'active' AND now() - query_start <= interval '5 minutes'
                THEN ' (open transaction, current query '
                     || date_trunc('second', GREATEST(now() - query_start, interval '0')) || ')' END AS note,
           left(regexp_replace(query, '\s+', ' ', 'g'), 60) AS query
      FROM pg_stat_activity
     WHERE backend_type = 'client backend'
       AND pid <> pg_backend_pid()
       AND (   (state = 'active' AND now() - query_start > interval '5 minutes')
            OR (state <> 'idle' AND now() - xact_start > interval '5 minutes'))
),
long_running AS (
    SELECT '5. Long running (query > 5 min, open transaction > 5 min)'::text AS category,
           x.metric, x.value, 5 AS cat_order, x.sub_order
      FROM (SELECT 'pid ' || pid || ' ' || COALESCE(usename, '?') || '@' || COALESCE(datname, '?')
                   || ' [' || state || '] ' || COALESCE(query, ''),
                   date_trunc('second', duration)::text || COALESCE(note, ''),
                   row_number() OVER (ORDER BY duration DESC)
              FROM long_raw
            UNION ALL
            SELECT 'None', '-', 1
             WHERE NOT EXISTS (SELECT 1 FROM long_raw)) x(metric, value, sub_order)
     WHERE x.sub_order <= 5
),
blocked_raw AS (
    SELECT pid, datname, usename,
           pg_blocking_pids(pid) AS blockers,
           now() - query_start AS waited,
           left(regexp_replace(query, '\s+', ' ', 'g'), 60) AS query
      FROM pg_stat_activity
     WHERE cardinality(pg_blocking_pids(pid)) > 0
),
blocked AS (
    SELECT '6. Blocked sessions'::text AS category, x.metric, x.value, 6 AS cat_order, x.sub_order
      FROM (SELECT 'pid ' || pid || ' ' || COALESCE(usename, '?') || '@' || COALESCE(datname, '?')
                   || ' blocked by pid ' || array_to_string(blockers, ',') || ': ' || COALESCE(query, ''),
                   date_trunc('second', waited)::text,
                   row_number() OVER (ORDER BY waited DESC)
              FROM blocked_raw
            UNION ALL
            SELECT 'None', '-', 1
             WHERE NOT EXISTS (SELECT 1 FROM blocked_raw)) x(metric, value, sub_order)
     WHERE x.sub_order <= 5
),
dead_raw AS (
    SELECT schemaname || '.' || relname AS tbl,
           n_dead_tup,
           round(100.0 * n_dead_tup / NULLIF(n_live_tup + n_dead_tup, 0), 1) AS dead_pct,
           GREATEST(last_autovacuum, last_vacuum) AS last_vac
      FROM pg_stat_user_tables
     WHERE n_dead_tup > 0
),
dead_tuples AS (
    SELECT '7. Dead tuples (top 5)'::text AS category, x.metric, x.value, 7 AS cat_order, x.sub_order
      FROM (SELECT tbl,
                   n_dead_tup || ' dead (' || dead_pct || '%), last vacuum '
                   || COALESCE(to_char(last_vac, 'YYYY-MM-DD HH24:MI'), 'never'),
                   row_number() OVER (ORDER BY n_dead_tup DESC)
              FROM dead_raw
            UNION ALL
            SELECT 'None', '-', 1
             WHERE NOT EXISTS (SELECT 1 FROM dead_raw)) x(metric, value, sub_order)
     WHERE x.sub_order <= 5
),
wraparound AS (
    SELECT '8. Wraparound (top 3 databases)'::text AS category, x.metric, x.value, 8 AS cat_order, x.sub_order
      FROM (SELECT datname,
                   'xid age ' || age(datfrozenxid) || ' (' || round(100.0 * age(datfrozenxid) / 2147483648, 1) || '% of limit), '
                   || 'multixact age ' || mxid_age(datminmxid) || ' (' || round(100.0 * mxid_age(datminmxid) / 2147483648, 1) || '%)',
                   row_number() OVER (ORDER BY GREATEST(age(datfrozenxid), mxid_age(datminmxid)) DESC)
              FROM pg_database) x(metric, value, sub_order)
     WHERE x.sub_order <= 3
),
repl_raw AS (
    SELECT COALESCE(NULLIF(application_name, ''), 'replica') || ' ' || COALESCE(host(client_addr), 'local socket')
           || ' (' || state || COALESCE(', ' || sync_state, '') || ')' AS metric,
           'replay lag ' || COALESCE(pg_size_pretty(pg_wal_lsn_diff(
                   CASE WHEN pg_is_in_recovery() THEN pg_last_wal_receive_lsn() ELSE pg_current_wal_lsn() END,
                   replay_lsn)), '?')
           || COALESCE(', ' || date_trunc('second', replay_lag), '') AS value
      FROM pg_stat_replication
),
replication AS (
    SELECT '9. Replication'::text AS category, x.metric, x.value, 9 AS cat_order, x.sub_order
      FROM (SELECT 'This server is a standby, last replayed transaction',
                   COALESCE(date_trunc('second', now() - pg_last_xact_replay_timestamp())::text || ' ago', 'none yet'),
                   0::bigint
             WHERE pg_is_in_recovery()
            UNION ALL
            SELECT metric, value, row_number() OVER (ORDER BY metric)
              FROM repl_raw
            UNION ALL
            SELECT 'No streaming replicas connected', '-', 1
             WHERE NOT EXISTS (SELECT 1 FROM repl_raw)) x(metric, value, sub_order)
),
slots_raw AS (
    SELECT slot_name, slot_type, active, wal_status,
           pg_wal_lsn_diff(CASE WHEN pg_is_in_recovery() THEN pg_last_wal_replay_lsn() ELSE pg_current_wal_lsn() END,
                           restart_lsn) AS retained
      FROM pg_replication_slots
),
slots AS (
    SELECT '10. Replication slots'::text AS category, x.metric, x.value, 10 AS cat_order, x.sub_order
      FROM (SELECT slot_name || ' [' || slot_type || ', ' || CASE WHEN active THEN 'active' ELSE 'INACTIVE' END || ']',
                   'retains ' || COALESCE(pg_size_pretty(retained), '?') || ' of WAL'
                   || COALESCE(', wal_status ' || wal_status, ''),
                   row_number() OVER (ORDER BY active, retained DESC NULLS LAST)
              FROM slots_raw
            UNION ALL
            SELECT 'No replication slots', '-', 1
             WHERE NOT EXISTS (SELECT 1 FROM slots_raw)) x(metric, value, sub_order)
)
SELECT category, metric, value
  FROM (SELECT * FROM overview
        UNION ALL SELECT * FROM connections
        UNION ALL SELECT * FROM top_tables WHERE sub_order <= 5
        UNION ALL SELECT * FROM cache_hit
        UNION ALL SELECT * FROM long_running
        UNION ALL SELECT * FROM blocked
        UNION ALL SELECT * FROM dead_tuples
        UNION ALL SELECT * FROM wraparound
        UNION ALL SELECT * FROM replication
        UNION ALL SELECT * FROM slots) combined
 ORDER BY cat_order, sub_order;
