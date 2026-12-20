\set ON_ERROR_STOP on
SET client_encoding TO 'UTF8';
CREATE SCHEMA IF NOT EXISTS src;
DROP FOREIGN TABLE IF EXISTS src.inventory_productpricehistory;
CREATE FOREIGN TABLE src.inventory_productpricehistory (
    productid integer,
    price numeric,
    validfrom text,
    validto text
) SERVER mssql_source OPTIONS (query 'SELECT ProductId AS [productid], Price AS [price], CONVERT(varchar(23), ValidFrom, 126) AS [validfrom], CONVERT(varchar(23), ValidTo, 126) AS [validto] FROM Inventory.ProductPriceHistory');
TRUNCATE inventory.productpricehistory;
INSERT INTO inventory.productpricehistory (productid, price, validfrom, validto)
SELECT productid, price, validfrom::timestamp(3), validto::timestamp(3)
  FROM src.inventory_productpricehistory;
