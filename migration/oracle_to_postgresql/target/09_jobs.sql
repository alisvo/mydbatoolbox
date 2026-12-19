\set ON_ERROR_STOP on

SELECT cron.schedule_in_database('job_refresh_daily_sales', '0 2 * * *',
                                 'REFRESH MATERIALIZED VIEW CONCURRENTLY exco.mv_daily_sales',
                                 'exco', 'exco');

SELECT cron.schedule_in_database('job_refresh_product_prices', '*/15 * * * *',
                                 'REFRESH MATERIALIZED VIEW CONCURRENTLY exco.mv_product_prices',
                                 'exco', 'exco');

SELECT cron.schedule_in_database('job_purge_events', '0 3 * * 0',
                                 'CALL exco.p_purge_old_events(90)',
                                 'exco', 'exco');
