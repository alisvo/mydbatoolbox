\set ON_ERROR_STOP on
SET client_encoding TO 'UTF8';
CREATE SCHEMA IF NOT EXISTS src;
DROP FOREIGN TABLE IF EXISTS src.inventory_warehouse;
CREATE FOREIGN TABLE src.inventory_warehouse (
    warehouseid smallint,
    code text,
    city text
) SERVER mssql_source OPTIONS (query 'SELECT WarehouseId AS [warehouseid], CASE WHEN Code IS NULL THEN NULL ELSE N''~'' + Code END AS [code], CASE WHEN City IS NULL THEN NULL ELSE N''~'' + City END AS [city] FROM Inventory.Warehouse');
TRUNCATE inventory.warehouse;
INSERT INTO inventory.warehouse (warehouseid, code, city)
SELECT warehouseid, substr(code, 2), substr(city, 2)
  FROM src.inventory_warehouse;
