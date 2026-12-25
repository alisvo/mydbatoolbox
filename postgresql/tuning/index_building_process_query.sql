SELECT p.pid,
       p.datname,
       CASE WHEN p.datname = current_database() THEN p.relid::regclass::text
            ELSE 'oid ' || p.relid || ' in database ' || p.datname END                     AS table_name,
       CASE WHEN p.datname = current_database() THEN NULLIF(p.index_relid, 0)::regclass::text
            ELSE 'oid ' || NULLIF(p.index_relid, 0) || ' in database ' || p.datname END    AS index_name,
       p.command,
       p.phase,
       COALESCE(round(100.0 * p.blocks_done / nullif(p.blocks_total, 0), 1),
                round(100.0 * p.tuples_done / nullif(p.tuples_total, 0), 1)) AS phase_pct,
       p.blocks_done, p.blocks_total,
       p.tuples_done, p.tuples_total,
       CASE WHEN p.partitions_total > 0
            THEN p.partitions_done || '/' || p.partitions_total END AS partitions,
       date_trunc('second', now() - b.query_start) AS elapsed,
       b.wait_event_type,
       b.wait_event,
       p.lockers_done, p.lockers_total,
       p.current_locker_pid,
       l.state AS locker_state,
       date_trunc('second', now() - l.xact_start) AS locker_xact_age,
       l.query AS locker_query
FROM pg_stat_progress_create_index p
LEFT JOIN pg_stat_activity b ON b.pid = p.pid
LEFT JOIN pg_stat_activity l ON l.pid = NULLIF(p.current_locker_pid, 0)
ORDER BY p.pid;
