\set ON_ERROR_STOP on
SET client_encoding TO 'UTF8';
CREATE SCHEMA IF NOT EXISTS src;
DROP FOREIGN TABLE IF EXISTS src.dbo_legacynote;
CREATE FOREIGN TABLE src.dbo_legacynote (
    noteid integer,
    customerid integer,
    notetext text,
    notentext text,
    picture bytea,
    extra text,
    extra_basetype text,
    flag smallint,
    notedat text
) SERVER mssql_source OPTIONS (query 'SELECT NoteId AS [noteid], CustomerId AS [customerid], CASE WHEN CAST(NoteText AS nvarchar(max)) IS NULL THEN NULL ELSE N''~'' + CAST(NoteText AS nvarchar(max)) END AS [notetext], CASE WHEN CAST(NoteNText AS nvarchar(max)) IS NULL THEN NULL ELSE N''~'' + CAST(NoteNText AS nvarchar(max)) END AS [notentext], CASE WHEN CAST(Picture AS varbinary(max)) IS NULL THEN NULL ELSE 0x00 + CAST(Picture AS varbinary(max)) END AS [picture], CASE WHEN CASE WHEN SQL_VARIANT_PROPERTY(Extra, ''BaseType'') IN (''datetime'', ''datetime2'', ''smalldatetime'') THEN CONVERT(nvarchar(26), CAST(Extra AS datetime2(7)), 126) ELSE CAST(Extra AS nvarchar(4000)) END IS NULL THEN NULL ELSE N''~'' + CASE WHEN SQL_VARIANT_PROPERTY(Extra, ''BaseType'') IN (''datetime'', ''datetime2'', ''smalldatetime'') THEN CONVERT(nvarchar(26), CAST(Extra AS datetime2(7)), 126) ELSE CAST(Extra AS nvarchar(4000)) END END AS [extra], CAST(SQL_VARIANT_PROPERTY(Extra, ''BaseType'') AS varchar(30)) AS [extra_basetype], Flag AS [flag], CONVERT(varchar(19), NotedAt, 126) AS [notedat] FROM dbo.LegacyNote');
TRUNCATE dbo.legacynote;
INSERT INTO dbo.legacynote (noteid, customerid, notetext, notentext, picture, extra, extra_basetype, flag, notedat)
SELECT noteid, customerid, substr(notetext, 2), substr(notentext, 2), substr(picture, 2), substr(extra, 2), extra_basetype, flag, notedat::timestamp(0)
  FROM src.dbo_legacynote;
