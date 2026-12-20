\set ON_ERROR_STOP on

SELECT cron.schedule_in_database('excoshop_refresh_balances', '0 2 * * *',
                                 $$CALL dbo.usp_recalcbalances('VIP')$$, 'excoshop', 'shop_owner');

SELECT cron.schedule_in_database('excoshop_purge_events', '0 3 * * 0',
                                 $$CALL dbo.usp_purgeevents(90)$$, 'excoshop', 'shop_owner');
