\set ON_ERROR_STOP on
SET client_encoding TO 'UTF8';
CREATE SCHEMA IF NOT EXISTS src;
DROP FOREIGN TABLE IF EXISTS src.inventory_product;
CREATE FOREIGN TABLE src.inventory_product (
    productid integer,
    sku text,
    categoryid integer,
    name text,
    description text,
    unitprice numeric,
    listprice numeric,
    weightkg numeric,
    attributes text,
    specxml text,
    image bytea,
    discontinued smallint,
    createdat text
) SERVER mssql_source OPTIONS (query 'SELECT ProductId AS [productid], CASE WHEN Sku IS NULL THEN NULL ELSE N''~'' + Sku END AS [sku], CategoryId AS [categoryid], CASE WHEN Name IS NULL THEN NULL ELSE N''~'' + Name END AS [name], CASE WHEN Description IS NULL THEN NULL ELSE N''~'' + Description END AS [description], UnitPrice AS [unitprice], CAST(ListPrice AS decimal(19, 4)) AS [listprice], WeightKg AS [weightkg], CASE WHEN Attributes IS NULL THEN NULL ELSE N''~'' + Attributes END AS [attributes], CASE WHEN CAST(SpecXml AS nvarchar(max)) IS NULL THEN NULL ELSE N''~'' + CAST(SpecXml AS nvarchar(max)) END AS [specxml], CASE WHEN CAST(Image AS varbinary(max)) IS NULL THEN NULL ELSE 0x00 + CAST(Image AS varbinary(max)) END AS [image], CAST(Discontinued AS tinyint) AS [discontinued], CONVERT(varchar(19), CreatedAt, 126) AS [createdat] FROM Inventory.Product');
TRUNCATE inventory.product;
INSERT INTO inventory.product (productid, sku, categoryid, name, description, unitprice, listprice, weightkg, attributes, specxml, image, discontinued, createdat)
SELECT productid, substr(sku, 2), categoryid, substr(name, 2), substr(description, 2), unitprice, listprice, weightkg, substr(attributes, 2)::jsonb, substr(specxml, 2)::xml, substr(image, 2), discontinued <> 0, createdat::timestamp(0)
  FROM src.inventory_product;
