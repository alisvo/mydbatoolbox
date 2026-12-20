\set ON_ERROR_STOP on
SET client_encoding TO 'UTF8';
CREATE SCHEMA IF NOT EXISTS src;
DROP FOREIGN TABLE IF EXISTS src.sales_payment;
CREATE FOREIGN TABLE src.sales_payment (
    paymentid bigint,
    orderid bigint,
    method text,
    amount numeric,
    paidat text,
    reference text,
    cardlast4 text,
    status text
) SERVER mssql_source OPTIONS (query 'SELECT PaymentId AS [paymentid], OrderId AS [orderid], CASE WHEN Method IS NULL THEN NULL ELSE N''~'' + Method END AS [method], Amount AS [amount], CONVERT(varchar(23), PaidAt, 126) AS [paidat], CONVERT(char(36), Reference) AS [reference], CardLast4 AS [cardlast4], CASE WHEN Status IS NULL THEN NULL ELSE N''~'' + Status END AS [status] FROM Sales.Payment');
TRUNCATE sales.payment;
INSERT INTO sales.payment (paymentid, orderid, method, amount, paidat, reference, cardlast4, status)
SELECT paymentid, orderid, substr(method, 2), amount, paidat::timestamp(3), reference::uuid, cardlast4, substr(status, 2)
  FROM src.sales_payment;
