\set ON_ERROR_STOP on
SET client_encoding TO 'UTF8';
CREATE SCHEMA IF NOT EXISTS src;
DROP FOREIGN TABLE IF EXISTS src.sales_order;
CREATE FOREIGN TABLE src.sales_order (
    orderid bigint,
    customerid integer,
    orderdate text,
    status text,
    channel text,
    currency text,
    totalamount numeric,
    shipts text,
    note text
) SERVER mssql_source OPTIONS (query 'SELECT OrderId AS [orderid], CustomerId AS [customerid], CONVERT(varchar(23), OrderDate, 126) AS [orderdate], CASE WHEN Status IS NULL THEN NULL ELSE N''~'' + Status END AS [status], CASE WHEN Channel IS NULL THEN NULL ELSE N''~'' + Channel END AS [channel], Currency AS [currency], TotalAmount AS [totalamount], CONVERT(varchar(26), CAST(ShipTs AS datetime2(7)), 126) + DATENAME(tzoffset, ShipTs) AS [shipts], CASE WHEN Note IS NULL THEN NULL ELSE N''~'' + Note END AS [note] FROM Sales.[Order]');
TRUNCATE sales."order";
INSERT INTO sales."order" (orderid, customerid, orderdate, status, channel, currency, totalamount, shipts, note)
SELECT orderid, customerid, orderdate::timestamp(3), substr(status, 2), substr(channel, 2), currency, totalamount, shipts::timestamptz, substr(note, 2)
  FROM src.sales_order;
