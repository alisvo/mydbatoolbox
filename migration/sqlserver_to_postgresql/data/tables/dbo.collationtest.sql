\set ON_ERROR_STOP on
SET client_encoding TO 'UTF8';
CREATE SCHEMA IF NOT EXISTS src;
DROP FOREIGN TABLE IF EXISTS src.dbo_collationtest;
CREATE FOREIGN TABLE src.dbo_collationtest (
    id integer,
    vname text,
    nname text
) SERVER mssql_source OPTIONS (query 'SELECT Id AS [id], CASE WHEN VName IS NULL THEN NULL ELSE N''~'' + VName END AS [vname], CASE WHEN NName IS NULL THEN NULL ELSE N''~'' + NName END AS [nname] FROM dbo.CollationTest');
TRUNCATE dbo.collationtest;
INSERT INTO dbo.collationtest (id, vname, nname)
SELECT id, substr(vname, 2), substr(nname, 2)
  FROM src.dbo_collationtest;
