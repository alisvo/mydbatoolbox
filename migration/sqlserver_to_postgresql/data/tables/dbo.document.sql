\set ON_ERROR_STOP on
SET client_encoding TO 'UTF8';
CREATE SCHEMA IF NOT EXISTS src;
DROP FOREIGN TABLE IF EXISTS src.dbo_document;
CREATE FOREIGN TABLE src.dbo_document (
    documentid integer,
    customerid integer,
    title text,
    body text,
    content bytea,
    checksum bytea,
    mimetype text,
    createdat text
) SERVER mssql_source OPTIONS (query 'SELECT DocumentId AS [documentid], CustomerId AS [customerid], CASE WHEN Title IS NULL THEN NULL ELSE N''~'' + Title END AS [title], CASE WHEN Body IS NULL THEN NULL ELSE N''~'' + Body END AS [body], CASE WHEN CAST(Content AS varbinary(max)) IS NULL THEN NULL ELSE 0x00 + CAST(Content AS varbinary(max)) END AS [content], Checksum AS [checksum], CASE WHEN MimeType IS NULL THEN NULL ELSE N''~'' + MimeType END AS [mimetype], CONVERT(varchar(26), CAST(CreatedAt AS datetime2(7)), 126) + DATENAME(tzoffset, CreatedAt) AS [createdat] FROM dbo.Document');
TRUNCATE dbo.document;
INSERT INTO dbo.document (documentid, customerid, title, body, content, checksum, mimetype, createdat)
SELECT documentid, customerid, substr(title, 2), substr(body, 2), substr(content, 2), checksum, substr(mimetype, 2), createdat::timestamptz
  FROM src.dbo_document;
