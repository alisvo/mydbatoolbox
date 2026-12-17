WITH blockers AS (
    SELECT
        'session'                                                      AS source,
        a.pid::text                                                    AS name,
        a.datname::text                                                AS database,
        GREATEST(age(a.backend_xid), age(a.backend_xmin))              AS xmin_age,
        now() - a.xact_start                                           AS held_for,
        a.state                                                        AS state,
        concat_ws(' | ', a.usename, NULLIF(a.application_name, ''),
                  host(a.client_addr), left(a.query, 100))             AS detail
    FROM pg_stat_activity a
    WHERE (a.backend_xmin IS NOT NULL OR a.backend_xid IS NOT NULL)
      AND a.backend_type NOT IN ('walsender', 'autovacuum worker')
      AND a.pid <> pg_backend_pid()
    UNION ALL
    SELECT
        'prepared transaction',
        p.gid,
        p.database::text,
        age(p.transaction),
        now() - p.prepared,
        'prepared',
        'owner ' || p.owner || ' | finish with COMMIT PREPARED or ROLLBACK PREPARED'
    FROM pg_prepared_xacts p
    UNION ALL
    SELECT
        'replication slot (' || s.slot_type || ')',
        s.slot_name::text,
        s.database::text,
        age(s.xmin),
        NULL,
        CASE WHEN s.active THEN 'active' ELSE 'inactive' END,
        concat_ws(' | ', 'xmin from hot_standby_feedback', 'wal_status ' || s.wal_status)
    FROM pg_replication_slots s
    WHERE s.xmin IS NOT NULL
    UNION ALL
    SELECT
        'replication slot (' || s.slot_type || ')',
        s.slot_name::text,
        s.database::text,
        age(s.catalog_xmin),
        NULL,
        CASE WHEN s.active THEN 'active' ELSE 'inactive' END,
        concat_ws(' | ', 'catalog_xmin: holds back system catalogs only',
                  'plugin ' || s.plugin, 'wal_status ' || s.wal_status)
    FROM pg_replication_slots s
    WHERE s.catalog_xmin IS NOT NULL
    UNION ALL
    SELECT
        'standby feedback',
        r.application_name::text,
        NULL,
        age(r.backend_xmin),
        NULL,
        r.state,
        concat_ws(' | ', host(r.client_addr), 'hot_standby_feedback = on on the standby')
    FROM pg_stat_replication r
    WHERE r.backend_xmin IS NOT NULL
)
SELECT
    source,
    name,
    database,
    xmin_age,
    date_trunc('second', held_for)                                     AS held_for,
    state,
    detail
FROM blockers
ORDER BY xmin_age DESC NULLS LAST;
