SELECT
    r.application_name                                   AS replica,
    r.client_addr,
    CASE
        WHEN r.replay_lsn IS NULL              THEN 'Azure iç WAL alıcısı (replica değil)'
        WHEN r.sync_state IN ('sync','quorum') THEN 'HA Standby (senkron)'
        ELSE 'Read Replica (asenkron)'
    END                                                  AS replica_tipi,
    r.state,
    r.sync_state,
    pg_size_pretty(pg_wal_lsn_diff(pg_current_wal_lsn(), r.sent_lsn))   AS gonderilmeyen_wal,
    pg_size_pretty(pg_wal_lsn_diff(pg_current_wal_lsn(), r.replay_lsn)) AS uygulanmayan_wal,
    r.write_lag,
    r.flush_lag,
    r.replay_lag,
    now() - r.reply_time                                 AS son_yanittan_beri,
    CASE
        WHEN r.state <> 'streaming'                                  THEN 'KRİTİK: streaming değil'
        WHEN now() - r.reply_time > interval '60 seconds'            THEN 'KRİTİK: yanıt vermiyor'
        WHEN r.replay_lsn IS NULL                                    THEN 'SAĞLIKLI (replay yok, beklenen)'
        WHEN COALESCE(r.replay_lag, interval '0') > interval '5 min' THEN 'UYARI: yüksek replay gecikmesi'
        WHEN pg_wal_lsn_diff(pg_current_wal_lsn(), r.replay_lsn)
             > 1024^3                                                THEN 'UYARI: 1 GB üzeri WAL geride'
        ELSE 'SAĞLIKLI'
    END                                                  AS durum
FROM pg_stat_replication r
ORDER BY r.sync_state DESC, r.application_name;
