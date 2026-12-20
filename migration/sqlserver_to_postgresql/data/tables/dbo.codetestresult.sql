\set ON_ERROR_STOP on
SET client_encoding TO 'UTF8';
CREATE SCHEMA IF NOT EXISTS src;
DROP FOREIGN TABLE IF EXISTS src.dbo_codetestresult;
CREATE FOREIGN TABLE src.dbo_codetestresult (
    seq integer,
    code text,
    outcome text
) SERVER mssql_source OPTIONS (query 'SELECT Seq AS [seq], CASE WHEN Code IS NULL THEN NULL ELSE N''~'' + Code END AS [code], CASE WHEN Outcome IS NULL THEN NULL ELSE N''~'' + Outcome END AS [outcome] FROM dbo.CodeTestResult');
TRUNCATE dbo.codetestresult;
INSERT INTO dbo.codetestresult (seq, code, outcome)
SELECT seq, substr(code, 2), substr(outcome, 2)
  FROM src.dbo_codetestresult;
