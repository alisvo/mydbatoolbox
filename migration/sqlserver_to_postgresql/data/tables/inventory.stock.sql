\set ON_ERROR_STOP on
SET client_encoding TO 'UTF8';
CREATE SCHEMA IF NOT EXISTS src;
DROP FOREIGN TABLE IF EXISTS src.inventory_stock;
CREATE FOREIGN TABLE src.inventory_stock (
    warehouseid smallint,
    productid integer,
    qtyonhand numeric,
    reorderlevel numeric,
    lastcounted text
) SERVER mssql_source OPTIONS (query 'SELECT WarehouseId AS [warehouseid], ProductId AS [productid], QtyOnHand AS [qtyonhand], ReorderLevel AS [reorderlevel], CONVERT(varchar(19), LastCounted, 126) AS [lastcounted] FROM Inventory.Stock');
TRUNCATE inventory.stock;
INSERT INTO inventory.stock (warehouseid, productid, qtyonhand, reorderlevel, lastcounted)
SELECT warehouseid, productid, qtyonhand, reorderlevel, lastcounted::timestamp(0)
  FROM src.inventory_stock;
