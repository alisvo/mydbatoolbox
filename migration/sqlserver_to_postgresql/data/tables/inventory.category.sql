\set ON_ERROR_STOP on
SET client_encoding TO 'UTF8';
CREATE SCHEMA IF NOT EXISTS src;
DROP FOREIGN TABLE IF EXISTS src.inventory_category;
CREATE FOREIGN TABLE src.inventory_category (
    categoryid integer,
    parentid integer,
    name text,
    node text,
    sortorder smallint
) SERVER mssql_source OPTIONS (query 'SELECT CategoryId AS [categoryid], ParentId AS [parentid], CASE WHEN Name IS NULL THEN NULL ELSE N''~'' + Name END AS [name], Node.ToString() AS [node], SortOrder AS [sortorder] FROM Inventory.Category');
TRUNCATE inventory.category;
INSERT INTO inventory.category (categoryid, parentid, name, node, sortorder)
SELECT categoryid, parentid, substr(name, 2), nullif(btrim(replace(node, '/', '.'), '.'), '')::public.ltree, sortorder
  FROM src.inventory_category;
