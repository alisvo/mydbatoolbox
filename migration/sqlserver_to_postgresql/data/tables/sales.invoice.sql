\set ON_ERROR_STOP on
SET client_encoding TO 'UTF8';
CREATE SCHEMA IF NOT EXISTS src;
DROP FOREIGN TABLE IF EXISTS src.sales_invoice;
CREATE FOREIGN TABLE src.sales_invoice (
    invoiceid integer,
    invoiceno text,
    orderid bigint,
    invoicedate text,
    amount numeric,
    taxamount numeric,
    pdfdoc bytea
) SERVER mssql_source OPTIONS (query 'SELECT InvoiceId AS [invoiceid], CASE WHEN InvoiceNo IS NULL THEN NULL ELSE N''~'' + InvoiceNo END AS [invoiceno], OrderId AS [orderid], CONVERT(char(10), InvoiceDate, 23) AS [invoicedate], CAST(Amount AS decimal(19, 4)) AS [amount], CAST(TaxAmount AS decimal(10, 4)) AS [taxamount], CASE WHEN CAST(PdfDoc AS varbinary(max)) IS NULL THEN NULL ELSE 0x00 + CAST(PdfDoc AS varbinary(max)) END AS [pdfdoc] FROM Sales.Invoice');
TRUNCATE sales.invoice;
INSERT INTO sales.invoice (invoiceid, invoiceno, orderid, invoicedate, amount, taxamount, pdfdoc)
SELECT invoiceid, substr(invoiceno, 2), orderid, invoicedate::date, amount, taxamount, substr(pdfdoc, 2)
  FROM src.sales_invoice;
