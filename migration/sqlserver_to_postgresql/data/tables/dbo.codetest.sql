\set ON_ERROR_STOP on
SET client_encoding TO 'UTF8';
CREATE SCHEMA IF NOT EXISTS src;
DROP FOREIGN TABLE IF EXISTS src.dbo_codetest;
CREATE FOREIGN TABLE src.dbo_codetest (
    code text
) SERVER mssql_source OPTIONS (query 'SELECT CASE WHEN Code IS NULL THEN NULL ELSE N''~'' + Code END AS [code] FROM dbo.CodeTest');
TRUNCATE dbo.codetest;
INSERT INTO dbo.codetest (code)
SELECT substr(code, 2)
  FROM src.dbo_codetest;
