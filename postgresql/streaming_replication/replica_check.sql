WITH params AS (
    SELECT
        interval '60 seconds'         AS max_reply_age,
        interval '5 minutes'          AS max_replay_lag,
        1024::numeric * 1024 * 1024   AS max_behind_bytes
),
node AS (
    SELECT
        pg_has_role(current_user, 'pg_read_all_stats', 'USAGE')       AS can_see,
        CASE WHEN pg_is_in_recovery()
             THEN GREATEST(pg_last_wal_receive_lsn(), pg_last_wal_replay_lsn())
             ELSE pg_current_wal_lsn() END                             AS cur_lsn
),
conn AS (
    SELECT
        r.application_name                                             AS replica,
        r.client_addr,
        CASE
            WHEN NOT n.can_see                                         THEN 'unknown'
            WHEN s.slot_type = 'logical'                               THEN 'logical replication'
            WHEN r.state = 'backup'                                    THEN 'base backup'
            WHEN r.state = 'streaming' AND r.replay_lsn IS NULL
                 AND r.write_lsn IS NOT NULL                           THEN 'WAL receiver (no replay)'
            WHEN r.sync_state IN ('sync', 'quorum')                    THEN 'synchronous standby'
            WHEN r.sync_state = 'potential'                            THEN 'standby (potential sync)'
            ELSE 'asynchronous standby'
        END                                                            AS connection_type,
        r.state,
        r.sync_state,
        s.slot_name,
        pg_wal_lsn_diff(n.cur_lsn, r.sent_lsn)                         AS sent_behind,
        pg_wal_lsn_diff(n.cur_lsn, r.replay_lsn)                       AS replay_behind,
        pg_wal_lsn_diff(n.cur_lsn, s.restart_lsn)                      AS retained_wal,
        r.write_lag,
        r.flush_lag,
        r.replay_lag,
        date_trunc('second', now() - r.reply_time)                     AS last_reply_age,
        n.can_see
    FROM pg_stat_replication r
    CROSS JOIN node n
    LEFT JOIN pg_replication_slots s ON s.active_pid = r.pid
),
checked AS (
    SELECT
        c.replica, c.client_addr, c.connection_type, c.state, c.sync_state, c.slot_name,
        c.sent_behind, c.replay_behind, c.retained_wal,
        c.write_lag, c.flush_lag, c.replay_lag, c.last_reply_age,
        CASE
            WHEN NOT c.can_see
                THEN 'UNKNOWN: details hidden, the user needs pg_read_all_stats'
            WHEN c.state = 'backup'
                THEN 'OK: base backup running'
            WHEN c.state IN ('startup', 'catchup')
                THEN 'WARNING: ' || c.state || ', not caught up yet'
            WHEN c.state <> 'streaming'
                THEN 'CRITICAL: state ' || c.state
            WHEN c.last_reply_age > p.max_reply_age
                THEN 'CRITICAL: no reply for ' || c.last_reply_age
            WHEN c.connection_type = 'WAL receiver (no replay)'
                THEN CASE WHEN c.sent_behind > p.max_behind_bytes
                          THEN 'WARNING: ' || pg_size_pretty(c.sent_behind) || ' not sent yet'
                          ELSE 'OK' END
            WHEN COALESCE(c.replay_lag, interval '0') > p.max_replay_lag
                THEN 'WARNING: replay lag ' || date_trunc('second', c.replay_lag)
            WHEN c.replay_behind > p.max_behind_bytes
                THEN 'WARNING: ' || pg_size_pretty(c.replay_behind) || ' not replayed yet'
            ELSE 'OK'
        END                                                            AS status
    FROM conn c
    CROSS JOIN params p
    UNION ALL
    SELECT
        s.slot_name,
        NULL::inet,
        'inactive ' || s.slot_type || ' slot',
        NULL, NULL,
        s.slot_name,
        NULL, NULL,
        pg_wal_lsn_diff(n.cur_lsn, s.restart_lsn),
        NULL, NULL, NULL, NULL,
        CASE
            WHEN s.wal_status = 'lost'
                THEN 'CRITICAL: slot lost its WAL, the replica must be rebuilt'
            WHEN s.wal_status = 'unreserved'
                THEN 'CRITICAL: nothing connected, WAL is about to be removed'
            ELSE 'WARNING: nothing connected, the slot keeps '
                 || COALESCE(pg_size_pretty(pg_wal_lsn_diff(n.cur_lsn, s.restart_lsn)), '0 bytes') || ' of WAL'
        END
    FROM pg_replication_slots s
    CROSS JOIN node n
    WHERE NOT s.active
)
SELECT
    replica,
    client_addr,
    connection_type,
    state,
    sync_state,
    slot_name,
    pg_size_pretty(sent_behind)                                        AS sent_behind,
    pg_size_pretty(replay_behind)                                      AS replay_behind,
    pg_size_pretty(retained_wal)                                       AS retained_wal,
    write_lag,
    flush_lag,
    replay_lag,
    last_reply_age,
    status
FROM checked
ORDER BY CASE split_part(status, ':', 1)
             WHEN 'CRITICAL' THEN 1 WHEN 'UNKNOWN' THEN 2 WHEN 'WARNING' THEN 3 ELSE 4 END,
         replica;
