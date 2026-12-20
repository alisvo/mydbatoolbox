\set ON_ERROR_STOP on
SET client_encoding TO 'UTF8';
CREATE SCHEMA IF NOT EXISTS src;
DROP FOREIGN TABLE IF EXISTS src.sales_address;
CREATE FOREIGN TABLE src.sales_address (
    addressid integer,
    customerid integer,
    addresstype text,
    line1 text,
    line2 text,
    city text,
    district text,
    postalcode text,
    isdefault smallint
) SERVER mssql_source OPTIONS (query 'SELECT AddressId AS [addressid], CustomerId AS [customerid], CASE WHEN AddressType IS NULL THEN NULL ELSE N''~'' + AddressType END AS [addresstype], CASE WHEN Line1 IS NULL THEN NULL ELSE N''~'' + Line1 END AS [line1], CASE WHEN Line2 IS NULL THEN NULL ELSE N''~'' + Line2 END AS [line2], CASE WHEN City IS NULL THEN NULL ELSE N''~'' + City END AS [city], CASE WHEN District IS NULL THEN NULL ELSE N''~'' + District END AS [district], CASE WHEN PostalCode IS NULL THEN NULL ELSE N''~'' + PostalCode END AS [postalcode], CAST(IsDefault AS tinyint) AS [isdefault] FROM Sales.Address');
TRUNCATE sales.address;
INSERT INTO sales.address (addressid, customerid, addresstype, line1, line2, city, district, postalcode, isdefault)
SELECT addressid, customerid, substr(addresstype, 2), substr(line1, 2), substr(line2, 2), substr(city, 2), substr(district, 2), substr(postalcode, 2), isdefault <> 0
  FROM src.sales_address;
