\set ON_ERROR_STOP on

REVOKE EXECUTE ON ALL FUNCTIONS  IN SCHEMA sales, inventory, hr, dbo, tsql FROM PUBLIC;
REVOKE EXECUTE ON ALL PROCEDURES IN SCHEMA sales, inventory, hr, dbo, tsql FROM PUBLIC;
ALTER DEFAULT PRIVILEGES REVOKE EXECUTE ON ROUTINES FROM PUBLIC;

GRANT USAGE ON SCHEMA sales, inventory, dbo, tsql TO shop_read, shop_write;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA tsql TO shop_read, shop_write;
GRANT EXECUTE ON FUNCTION dbo.fncustomertier(numeric) TO shop_read, shop_write;

GRANT SELECT ON ALL TABLES IN SCHEMA sales, inventory TO shop_read;
GRANT EXECUTE ON FUNCTION sales.usp_gettopcustomers(integer)  TO shop_read;
GRANT EXECUTE ON FUNCTION sales.usp_customersummary(integer)  TO shop_read;
GRANT EXECUTE ON FUNCTION sales.fncustomerorders(integer)     TO shop_read;
GRANT EXECUTE ON FUNCTION sales.fnsalesbymonth(timestamp, timestamp) TO shop_read;

GRANT SELECT, INSERT, UPDATE, DELETE ON sales."order", sales.orderline TO shop_write;
GRANT SELECT, INSERT, UPDATE         ON sales.payment                  TO shop_write;
GRANT INSERT ON dbo.eventlog TO shop_write;
GRANT USAGE ON SEQUENCE sales.orderseq TO shop_write;
GRANT USAGE ON TYPE sales.orderitemtype TO shop_write;
GRANT EXECUTE ON PROCEDURE sales.usp_createorder(integer, sales.orderitemtype[], varchar, bigint) TO shop_write;
GRANT EXECUTE ON PROCEDURE sales.usp_payorder(bigint, varchar)    TO shop_write;
GRANT EXECUTE ON PROCEDURE sales.usp_shiporder(bigint, smallint)  TO shop_write;
GRANT EXECUTE ON PROCEDURE sales.usp_cancelorder(bigint, varchar) TO shop_write;
