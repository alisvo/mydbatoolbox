WITH params AS (
    SELECT
        'Europe/Istanbul'::text       AS display_tz,
        16::numeric * 1024 * 1024     AS ready_lag_bytes
),
st AS (
    SELECT
        pg_is_in_recovery()                                            AS standby,
        pg_has_role(current_user, 'pg_read_all_stats', 'USAGE')       AS can_see
),
wr AS (SELECT * FROM pg_stat_wal_receiver),
cp AS (SELECT * FROM pg_control_checkpoint()),
tl AS (
    SELECT CASE
               WHEN st.standby
                   THEN COALESCE((SELECT received_tli FROM wr), (SELECT timeline_id FROM cp))
               ELSE ('x' || substr(pg_walfile_name(pg_current_wal_lsn()), 1, 8))::bit(32)::int
           END                                                         AS tli
    FROM st
),
me AS (
    SELECT CASE
               WHEN st.standby THEN GREATEST(pg_last_wal_receive_lsn(), pg_last_wal_replay_lsn())
               ELSE pg_current_wal_lsn()
           END                                                         AS lsn
    FROM st
),
hist AS (
    SELECT name, modification
    FROM pg_ls_waldir()
    WHERE name = lpad(upper(to_hex((SELECT tli FROM tl))), 8, '0') || '.history'
),
rep AS (
    SELECT
        r.*,
        COALESCE(r.state = 'streaming' AND r.replay_lsn IS NULL
                 AND r.write_lsn IS NOT NULL, false)                   AS receiver_only,
        pg_wal_lsn_diff((SELECT lsn FROM me), r.replay_lsn)            AS replay_behind
    FROM pg_stat_replication r
),
sb AS (
    SELECT rep.*, row_number() OVER (ORDER BY backend_start, pid)      AS n
    FROM rep
    WHERE NOT receiver_only
),
fmt AS (
    SELECT p.display_tz, 'YYYY-MM-DD HH24:MI:SS'::text AS f
    FROM params p
)
SELECT item AS "Check", value AS "Value"
FROM (
    SELECT 1 AS s, 0::bigint AS sub, 'Role'::text AS item,
           CASE WHEN st.standby THEN 'STANDBY / REPLICA (read-only)'
                ELSE 'PRIMARY (read-write)' END::text AS value
    FROM st
    UNION ALL SELECT 2, 0, 'Server address',
           COALESCE(host(inet_server_addr()) || ':' || inet_server_port(), 'local socket')
    UNION ALL SELECT 3, 0, 'PostgreSQL version', current_setting('server_version')
    UNION ALL SELECT 4, 0, 'Now (' || fmt.display_tz || ')',
           to_char(now() AT TIME ZONE fmt.display_tz, fmt.f)
    FROM fmt
    UNION ALL SELECT 5, 0, 'Timeline', (SELECT tli::text FROM tl)
    UNION ALL SELECT 6, 0,
           CASE WHEN st.standby THEN 'Timeline history received (not the promote time)'
                ELSE 'Promoted at (timeline history)' END,
           COALESCE((SELECT to_char(modification AT TIME ZONE fmt.display_tz, fmt.f) || '  (' || name || ')' FROM hist),
                    CASE WHEN (SELECT tli FROM tl) = 1 THEN 'none (timeline 1, never promoted)'
                         ELSE 'history file not found' END)
    FROM st, fmt
    UNION ALL SELECT 7, 0, 'Server started', to_char(pg_postmaster_start_time() AT TIME ZONE fmt.display_tz, fmt.f)
    FROM fmt
    UNION ALL SELECT 8, 0, 'Uptime', date_trunc('second', now() - pg_postmaster_start_time())::text
    UNION ALL SELECT 9, 0,
           CASE WHEN st.standby THEN 'Last restartpoint' ELSE 'Last checkpoint' END,
           to_char((SELECT checkpoint_time FROM cp) AT TIME ZONE fmt.display_tz, fmt.f)
    FROM st, fmt
    UNION ALL SELECT 10, 0, 'Privilege: pg_read_all_stats',
           CASE WHEN st.can_see THEN 'yes'
                ELSE 'NO: replication details are hidden' END
    FROM st

    UNION ALL SELECT 20, 0, 'Connected standbys', (SELECT count(*)::text FROM sb)
    UNION ALL SELECT 21, sb.n, 'Standby ' || sb.n || COALESCE(' (' || sb.application_name || ')', ''),
           COALESCE(host(sb.client_addr), 'local')
           || ' | ' || COALESCE(sb.state, '?') || '/' || COALESCE(sb.sync_state, '?')
           || ' | connected ' || COALESCE(to_char(sb.backend_start AT TIME ZONE fmt.display_tz, fmt.f), '?')
           || ' | replay behind ' || COALESCE(pg_size_pretty(sb.replay_behind), '?')
           || ' | lag write/flush/replay ' || COALESCE(date_trunc('millisecond', sb.write_lag)::text, 'idle')
           || ' / ' || COALESCE(date_trunc('millisecond', sb.flush_lag)::text, 'idle')
           || ' / ' || COALESCE(date_trunc('millisecond', sb.replay_lag)::text, 'idle')
    FROM sb, fmt
    UNION ALL SELECT 22, 0, 'WAL receivers without replay',
           COALESCE((SELECT string_agg(COALESCE(application_name, '?') || ' (' || COALESCE(host(client_addr), 'local') || ')',
                                       ', ' ORDER BY pid)
                     FROM rep WHERE receiver_only), 'none')

    UNION ALL SELECT 30, 0, 'WAL receiver',
           COALESCE((SELECT status || ' from ' || COALESCE(sender_host, '?')
                            || ' | timeline ' || COALESCE(received_tli::text, '?')
                            || ' | last message ' || COALESCE(to_char(last_msg_receipt_time AT TIME ZONE fmt.display_tz, fmt.f), '?')
                     FROM wr),
                    CASE WHEN st.standby THEN 'NOT RUNNING' ELSE 'none (normal on a primary)' END)
    FROM st, fmt
    UNION ALL SELECT 31, 0, 'Received but not replayed',
           CASE WHEN st.standby
                THEN COALESCE(pg_size_pretty(pg_wal_lsn_diff(pg_last_wal_receive_lsn(), pg_last_wal_replay_lsn())), '?')
                ELSE 'n/a (primary)' END
    FROM st
    UNION ALL SELECT 32, 0, 'Since last replayed transaction',
           CASE WHEN st.standby
                THEN COALESCE(date_trunc('second', now() - pg_last_xact_replay_timestamp())::text, '?')
                     || '  (grows on its own while the primary is idle)'
                ELSE 'n/a (primary)' END
    FROM st

    UNION ALL SELECT 40, 0, 'Replication slots',
           COALESCE((SELECT string_agg(slot_name || ' (' || slot_type || ', '
                                       || CASE WHEN active THEN 'active' ELSE 'INACTIVE' END
                                       || COALESCE(', keeps ' || pg_size_pretty(pg_wal_lsn_diff((SELECT lsn FROM me), restart_lsn)), '')
                                       || ')', E'\n' ORDER BY slot_name)
                     FROM pg_replication_slots), 'none')

    UNION ALL SELECT 99, 0, '>> STATUS',
           CASE
               WHEN st.standby AND EXISTS (SELECT 1 FROM wr WHERE status = 'streaming')
                   THEN 'STANDBY: receiving WAL from the primary, replication works'
               WHEN st.standby
                   THEN 'STANDBY: WAL receiver is not streaming, check it'
               WHEN NOT st.can_see AND EXISTS (SELECT 1 FROM rep)
                   THEN 'PRIMARY: connections exist but their details are hidden (needs pg_read_all_stats)'
               WHEN NOT EXISTS (SELECT 1 FROM sb)
                   THEN 'PRIMARY: no standby connected; reverse replication is not set up yet (Azure may still be building it)'
               WHEN EXISTS (SELECT 1 FROM sb WHERE state = 'streaming' AND replay_behind < p.ready_lag_bytes)
                   THEN 'PRIMARY: standby streaming and less than ' || pg_size_pretty(p.ready_lag_bytes) || ' behind, ready to switch back'
               ELSE 'PRIMARY: standby connected but not caught up yet'
           END
    FROM st, params p
) t
ORDER BY s, sub;
