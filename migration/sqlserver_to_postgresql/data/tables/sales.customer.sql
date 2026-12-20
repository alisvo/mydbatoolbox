\set ON_ERROR_STOP on
SET client_encoding TO 'UTF8';
CREATE SCHEMA IF NOT EXISTS src;
DROP FOREIGN TABLE IF EXISTS src.sales_customer;
CREATE FOREIGN TABLE src.sales_customer (
    customerid integer,
    customercode text,
    name text,
    taxno text,
    email text,
    phone text,
    segment text,
    creditlimit numeric,
    balance numeric,
    riskscore text,
    discountrate text,
    countrycode text,
    citycode smallint,
    birthdate text,
    createdat text,
    updatedat text,
    lastlogin text,
    isactive smallint,
    notes text
) SERVER mssql_source OPTIONS (query 'SELECT CustomerId AS [customerid], CASE WHEN CustomerCode IS NULL THEN NULL ELSE N''~'' + CustomerCode END AS [customercode], CASE WHEN Name IS NULL THEN NULL ELSE N''~'' + Name END AS [name], TaxNo AS [taxno], CASE WHEN Email IS NULL THEN NULL ELSE N''~'' + Email END AS [email], CASE WHEN Phone IS NULL THEN NULL ELSE N''~'' + Phone END AS [phone], CASE WHEN Segment IS NULL THEN NULL ELSE N''~'' + Segment END AS [segment], CAST(CreditLimit AS decimal(19, 4)) AS [creditlimit], Balance AS [balance], CONVERT(varchar(30), RiskScore, 3) AS [riskscore], CONVERT(varchar(30), DiscountRate, 3) AS [discountrate], CountryCode AS [countrycode], CityCode AS [citycode], CONVERT(char(10), BirthDate, 23) AS [birthdate], CONVERT(varchar(23), CreatedAt, 126) AS [createdat], CONVERT(varchar(26), UpdatedAt, 126) AS [updatedat], CONVERT(varchar(26), CAST(LastLogin AS datetime2(7)), 126) + DATENAME(tzoffset, LastLogin) AS [lastlogin], CAST(IsActive AS tinyint) AS [isactive], CASE WHEN Notes IS NULL THEN NULL ELSE N''~'' + Notes END AS [notes] FROM Sales.Customer');
TRUNCATE sales.customer;
INSERT INTO sales.customer (customerid, customercode, name, taxno, email, phone, segment, creditlimit, balance, riskscore, discountrate, countrycode, citycode, birthdate, createdat, updatedat, lastlogin, isactive, notes)
SELECT customerid, substr(customercode, 2), substr(name, 2), taxno, substr(email, 2), substr(phone, 2), substr(segment, 2), creditlimit, balance, riskscore::double precision, discountrate::real, countrycode, citycode, birthdate::date, createdat::timestamp(3), updatedat::timestamp(6), lastlogin::timestamptz, isactive <> 0, substr(notes, 2)
  FROM src.sales_customer;
