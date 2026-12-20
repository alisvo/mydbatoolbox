\set ON_ERROR_STOP on
SET client_encoding TO 'UTF8';
CREATE SCHEMA IF NOT EXISTS src;
DROP FOREIGN TABLE IF EXISTS src.inventory_productprice;
CREATE FOREIGN TABLE src.inventory_productprice (
    productid integer,
    price numeric,
    validfrom text,
    validto text
) SERVER mssql_source OPTIONS (query 'SELECT ProductId AS [productid], Price AS [price], CONVERT(varchar(23), ValidFrom, 126) AS [validfrom], CONVERT(varchar(23), ValidTo, 126) AS [validto] FROM Inventory.ProductPrice');
TRUNCATE inventory.productprice;
INSERT INTO inventory.productprice (productid, price, validfrom, validto)
SELECT productid, price, validfrom::timestamp(3), validto::timestamp(3)
  FROM src.inventory_productprice;
