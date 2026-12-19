\set ON_ERROR_STOP on
SET search_path = exco, public;

REVOKE EXECUTE ON ALL FUNCTIONS  IN SCHEMA exco, pkg_util, pkg_order, pkg_report, oracompat FROM PUBLIC;
REVOKE EXECUTE ON ALL PROCEDURES IN SCHEMA exco, pkg_util, pkg_order, pkg_report, oracompat FROM PUBLIC;
ALTER DEFAULT PRIVILEGES FOR ROLE exco REVOKE EXECUTE ON ROUTINES FROM PUBLIC;

GRANT USAGE ON SCHEMA exco, pkg_report, oracompat TO exco_read;
GRANT USAGE ON SCHEMA exco, pkg_order, pkg_util, oracompat TO exco_write;

GRANT EXECUTE ON FUNCTION exco.f_customer_tier(numeric) TO exco_read;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA oracompat TO exco_read, exco_write;

GRANT SELECT ON customers, orders, order_items, products, v_customer_orders, mv_daily_sales TO exco_read;
GRANT SELECT ON public.exco_orders TO exco_read;
GRANT EXECUTE ON ALL FUNCTIONS  IN SCHEMA pkg_report TO exco_read;
GRANT EXECUTE ON ALL PROCEDURES IN SCHEMA pkg_report TO exco_read;

GRANT SELECT, INSERT, UPDATE, DELETE ON orders, order_items TO exco_write;
GRANT SELECT, INSERT, UPDATE         ON payments            TO exco_write;
GRANT USAGE ON SEQUENCE orders_seq TO exco_write;
GRANT EXECUTE ON ALL FUNCTIONS  IN SCHEMA pkg_order TO exco_write;
GRANT EXECUTE ON ALL PROCEDURES IN SCHEMA pkg_order TO exco_write;
