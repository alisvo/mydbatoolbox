\set ON_ERROR_STOP on
SET client_encoding TO 'UTF8';
CREATE SCHEMA IF NOT EXISTS src;
DROP FOREIGN TABLE IF EXISTS src.dbo_auditlog;
CREATE FOREIGN TABLE src.dbo_auditlog (
    auditid bigint,
    tablename text,
    action text,
    rowkey text,
    changedby text,
    changedat text,
    oldvalues text,
    newvalues text
) SERVER mssql_source OPTIONS (query 'SELECT AuditId AS [auditid], CASE WHEN TableName IS NULL THEN NULL ELSE N''~'' + TableName END AS [tablename], Action AS [action], CASE WHEN RowKey IS NULL THEN NULL ELSE N''~'' + RowKey END AS [rowkey], CASE WHEN ChangedBy IS NULL THEN NULL ELSE N''~'' + ChangedBy END AS [changedby], CONVERT(varchar(26), ChangedAt, 126) AS [changedat], CASE WHEN OldValues IS NULL THEN NULL ELSE N''~'' + OldValues END AS [oldvalues], CASE WHEN NewValues IS NULL THEN NULL ELSE N''~'' + NewValues END AS [newvalues] FROM dbo.AuditLog');
TRUNCATE dbo.auditlog;
INSERT INTO dbo.auditlog (auditid, tablename, action, rowkey, changedby, changedat, oldvalues, newvalues)
SELECT auditid, substr(tablename, 2), action, substr(rowkey, 2), substr(changedby, 2), changedat::timestamp(6), substr(oldvalues, 2), substr(newvalues, 2)
  FROM src.dbo_auditlog;
