\set ON_ERROR_STOP on
SET client_encoding TO 'UTF8';
CREATE SCHEMA IF NOT EXISTS src;
DROP FOREIGN TABLE IF EXISTS src.sales_orderline;
CREATE FOREIGN TABLE src.sales_orderline (
    orderid bigint,
    lineno smallint,
    productid integer,
    qty numeric,
    unitprice numeric,
    discountpct numeric
) SERVER mssql_source OPTIONS (query 'SELECT OrderId AS [orderid], [LineNo] AS [lineno], ProductId AS [productid], Qty AS [qty], UnitPrice AS [unitprice], DiscountPct AS [discountpct] FROM Sales.OrderLine');
TRUNCATE sales.orderline;
INSERT INTO sales.orderline (orderid, lineno, productid, qty, unitprice, discountpct)
SELECT orderid, lineno, productid, qty, unitprice, discountpct
  FROM src.sales_orderline;
