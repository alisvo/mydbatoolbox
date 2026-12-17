WITH t AS (
    SELECT
        concat_ws(', ',
            'time ' || NULLIF(current_setting('recovery_target_time'), ''),
            'name ' || NULLIF(current_setting('recovery_target_name'), ''),
            'lsn '  || NULLIF(current_setting('recovery_target_lsn'), ''),
            'xid '  || NULLIF(current_setting('recovery_target_xid'), ''),
            NULLIF(current_setting('recovery_target'), ''))           AS target
)
SELECT
    CASE
        WHEN NOT pg_is_in_recovery()                                   THEN 'primary (not in recovery)'
        WHEN current_setting('primary_conninfo') <> ''                 THEN 'standby'
        ELSE 'archive recovery'
    END                                                                AS mode,
    CASE WHEN pg_is_in_recovery() THEN pg_get_wal_replay_pause_state() END AS replay,
    (SELECT timeline_id FROM pg_control_checkpoint())                  AS timeline,
    pg_last_wal_replay_lsn()                                           AS replayed_lsn,
    pg_last_xact_replay_timestamp()::timestamp(0)                      AS last_replayed_commit,
    CASE WHEN pg_is_in_recovery()
         THEN date_trunc('second', now() - pg_last_xact_replay_timestamp()) END AS behind_now_by,
    pg_last_wal_receive_lsn()                                          AS received_lsn,
    NULLIF(t.target, '')                                               AS recovery_target,
    CASE WHEN t.target <> '' THEN current_setting('recovery_target_action') END AS target_action,
    CASE WHEN t.target <> '' THEN current_setting('recovery_target_inclusive') END AS target_inclusive,
    NULLIF(current_setting('restore_command'), '')                     AS restore_command,
    CASE
        WHEN NOT pg_is_in_recovery() AND t.target <> ''
            THEN 'recovery is over; the recovery_target_* settings are ignored without recovery.signal, remove them to avoid confusion'
        WHEN NOT pg_is_in_recovery()
            THEN NULL
        WHEN pg_get_wal_replay_pause_state() = 'paused' AND t.target <> ''
            THEN 'paused at the target: check the data, then SELECT pg_wal_replay_resume(); to end recovery'
        WHEN pg_get_wal_replay_pause_state() <> 'not paused'
            THEN 'replay paused: SELECT pg_wal_replay_resume(); to continue'
        ELSE 'replaying WAL'
    END                                                                AS next_step
FROM t;
