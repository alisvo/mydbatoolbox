\set ON_ERROR_STOP on
SET client_encoding TO 'UTF8';
CREATE SCHEMA IF NOT EXISTS src;
DROP FOREIGN TABLE IF EXISTS src.dbo_edgevalue;
CREATE FOREIGN TABLE src.dbo_edgevalue (
    id smallint,
    label text,
    ndecimal numeric,
    nfloat text,
    nreal text,
    nmoney numeric,
    nsmallmoney numeric,
    ntiny smallint,
    nbit smallint,
    ddate text,
    ddatetime text,
    dsmall text,
    ddatetime2 text,
    doffset text,
    ttime text,
    svarchar text,
    snvarchar text,
    schar text,
    bvarbinary bytea,
    gguid text
) SERVER mssql_source OPTIONS (query 'SELECT Id AS [id], CASE WHEN Label IS NULL THEN NULL ELSE N''~'' + Label END AS [label], NDecimal AS [ndecimal], CONVERT(varchar(30), NFloat, 3) AS [nfloat], CONVERT(varchar(30), NReal, 3) AS [nreal], CAST(NMoney AS decimal(19, 4)) AS [nmoney], CAST(NSmallMoney AS decimal(10, 4)) AS [nsmallmoney], NTiny AS [ntiny], CAST(NBit AS tinyint) AS [nbit], CONVERT(char(10), DDate, 23) AS [ddate], CONVERT(varchar(23), DDatetime, 126) AS [ddatetime], CONVERT(varchar(19), DSmall, 126) AS [dsmall], CONVERT(varchar(26), DDatetime2, 126) AS [ddatetime2], CONVERT(varchar(26), CAST(DOffset AS datetime2(7)), 126) + DATENAME(tzoffset, DOffset) AS [doffset], CONVERT(varchar(15), TTime) AS [ttime], CASE WHEN SVarchar IS NULL THEN NULL ELSE N''~'' + SVarchar END AS [svarchar], CASE WHEN SNVarchar IS NULL THEN NULL ELSE N''~'' + SNVarchar END AS [snvarchar], SChar AS [schar], CASE WHEN CAST(BVarbinary AS varbinary(max)) IS NULL THEN NULL ELSE 0x00 + CAST(BVarbinary AS varbinary(max)) END AS [bvarbinary], CONVERT(char(36), GGuid) AS [gguid] FROM dbo.EdgeValue');
TRUNCATE dbo.edgevalue;
INSERT INTO dbo.edgevalue (id, label, ndecimal, nfloat, nreal, nmoney, nsmallmoney, ntiny, nbit, ddate, ddatetime, dsmall, ddatetime2, doffset, ttime, svarchar, snvarchar, schar, bvarbinary, gguid)
SELECT id, substr(label, 2), ndecimal, nfloat::double precision, nreal::real, nmoney, nsmallmoney, ntiny, nbit <> 0, ddate::date, ddatetime::timestamp(3), dsmall::timestamp(0), ddatetime2::timestamp(6), doffset::timestamptz, ttime::time(6), substr(svarchar, 2), substr(snvarchar, 2), schar, substr(bvarbinary, 2), gguid::uuid
  FROM src.dbo_edgevalue;
