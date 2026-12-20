\set ON_ERROR_STOP on
SET client_encoding TO 'UTF8';
CREATE SCHEMA IF NOT EXISTS src;
DROP FOREIGN TABLE IF EXISTS src.dbo_eventlog;
CREATE FOREIGN TABLE src.dbo_eventlog (
    eventid bigint,
    eventtime text,
    severity text,
    source text,
    message text
) SERVER mssql_source OPTIONS (query 'SELECT EventId AS [eventid], CONVERT(varchar(26), EventTime, 126) AS [eventtime], CASE WHEN Severity IS NULL THEN NULL ELSE N''~'' + Severity END AS [severity], CASE WHEN Source IS NULL THEN NULL ELSE N''~'' + Source END AS [source], CASE WHEN Message IS NULL THEN NULL ELSE N''~'' + Message END AS [message] FROM dbo.EventLog');
TRUNCATE dbo.eventlog;
INSERT INTO dbo.eventlog (eventid, eventtime, severity, source, message)
SELECT eventid, eventtime::timestamp(6), substr(severity, 2), substr(source, 2), substr(message, 2)
  FROM src.dbo_eventlog;
