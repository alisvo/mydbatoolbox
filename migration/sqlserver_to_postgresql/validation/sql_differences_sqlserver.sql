SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET XACT_ABORT OFF;

IF OBJECT_ID('tempdb..#d') IS NOT NULL DROP TABLE #d;
CREATE TABLE #d (k varchar(100) PRIMARY KEY, v nvarchar(4000));
GO

CREATE OR ALTER PROCEDURE #probe @k varchar(100), @sql nvarchar(max)
AS
BEGIN
    DECLARE @v nvarchar(4000);
    BEGIN TRY
        EXEC sp_executesql @sql, N'@v nvarchar(4000) OUTPUT', @v OUTPUT;
        INSERT #d VALUES (@k, ISNULL(@v, '<null>'));
    END TRY
    BEGIN CATCH
        INSERT #d VALUES (@k, 'ERROR: ' + ERROR_MESSAGE());
    END CATCH;
END;
GO

EXEC #probe 'len_trailing_spaces',        N'SELECT @v = CONCAT(LEN(''abc   ''), '','', DATALENGTH(''abc   ''))';
EXEC #probe 'trailing_space_equal',       N'SELECT @v = CASE WHEN ''abc'' = ''abc   '' THEN ''eq'' ELSE ''ne'' END';
EXEC #probe 'plus_with_null',             N'SELECT @v = CASE WHEN ''a'' + NULL IS NULL THEN ''<null>'' ELSE ''not null'' END';
EXEC #probe 'concat_with_null',           N'SELECT @v = CONCAT(''a'', NULL, ''b'')';
EXEC #probe 'isnull_truncates',           N'DECLARE @s varchar(2) = NULL; SELECT @v = ISNULL(@s, ''abcdef'')';
EXEC #probe 'varchar_plus_int',           N'DECLARE @s varchar(10) = ''1''; SELECT @v = CAST(@s + 1 AS nvarchar(10))';
EXEC #probe 'empty_string_to_int',        N'SELECT @v = CAST(CAST('''' AS int) AS nvarchar(10))';
EXEC #probe 'empty_string_to_datetime',   N'SELECT @v = CONVERT(varchar(23), CAST('''' AS datetime), 121)';
EXEC #probe 'implicit_number_compare',    N'SELECT @v = COUNT(*) FROM Sales.Address WHERE PostalCode = 42861';
EXEC #probe 'bit_equals_one',             N'SELECT @v = COUNT(*) FROM Sales.Customer WHERE IsActive = 1';
EXEC #probe 'ci_equal_on_name',           N'SELECT @v = COUNT(*) FROM Inventory.Product WHERE Name = N''ürün 1''';
EXEC #probe 'ci_like_on_name',            N'SELECT @v = COUNT(*) FROM Inventory.Product WHERE Name LIKE N''ürün 1%''';
EXEC #probe 'like_on_ci_column',          N'SELECT @v = COUNT(*) FROM Sales.Customer WHERE Email LIKE ''ayse.ozturk20@%''';
EXEC #probe 'distinct_case',              N'SELECT @v = COUNT(DISTINCT x) FROM (VALUES (N''Ankara''), (N''ANKARA''), (N''ankara'')) t(x)';
EXEC #probe 'group_by_case',              N'SELECT @v = COUNT(*) FROM (SELECT x FROM (VALUES (N''İzmir''), (N''izmir''), (N''IZMIR'')) t(x) GROUP BY x) g';
EXEC #probe 'lower_identifier',           N'SELECT @v = LOWER(''Inventory'')';
EXEC #probe 'upper_turkish',              N'SELECT @v = UPPER(N''istanbul ılık'')';
EXEC #probe 'nulls_order_asc',            N'SELECT @v = STRING_AGG(ISNULL(CAST(n AS varchar(5)), ''N''), '','') WITHIN GROUP (ORDER BY n) FROM (VALUES (2), (NULL), (1)) t(n)';
EXEC #probe 'round_float_half',           N'SELECT @v = CONCAT(ROUND(2.5e0, 0), '','', ROUND(3.5e0, 0), '','', ROUND(-2.5e0, 0))';
EXEC #probe 'round_decimal_half',         N'SELECT @v = CONCAT(ROUND(2.5, 0), '','', ROUND(-2.5, 0), '','', ROUND(2.345, 2))';
EXEC #probe 'money_to_string',            N'SELECT @v = CAST(CAST(12.3456 AS money) AS varchar(30))';
EXEC #probe 'float_to_string',            N'SELECT @v = CAST(1234567.89e0 AS varchar(30))';
EXEC #probe 'datetime_999_rounds',        N'SELECT @v = CONVERT(varchar(23), CAST(''2026-12-20T23:59:59.999'' AS datetime), 121)';
EXEC #probe 'datetime_plus_int',          N'SELECT @v = CONVERT(varchar(23), OrderDate + 1, 121) FROM Sales.[Order] WHERE OrderId = 1';
EXEC #probe 'datediff_year_boundary',     N'SELECT @v = DATEDIFF(year, ''2025-12-31'', ''2026-01-01'')';
EXEC #probe 'quoted_mixed_case_column',   N'SELECT @v = COUNT("CustomerId") FROM Sales.Customer';
EXEC #probe 'bracketed_table_name',       N'SELECT @v = COUNT(*) FROM Sales.[Order] WHERE OrderId = 1';
EXEC #probe 'string_to_date_dmy',         N'SELECT @v = CONVERT(char(10), CONVERT(date, ''20/12/2026'', 103), 23)';
GO

CREATE TABLE #tx (id int PRIMARY KEY);
BEGIN TRANSACTION;
INSERT #tx VALUES (1);
BEGIN TRY
    INSERT #tx VALUES (1);
END TRY
BEGIN CATCH
END CATCH;
INSERT #tx VALUES (2);
COMMIT;
INSERT #d SELECT 'rows_after_error_in_tx', CAST(COUNT(*) AS varchar(10)) FROM #tx;
GO

DECLARE @t1 datetime2(3), @t2 datetime2(3);
BEGIN TRANSACTION;
SET @t1 = SYSDATETIME();
WAITFOR DELAY '00:00:01.100';
SET @t2 = SYSDATETIME();
COMMIT;
INSERT #d VALUES ('clock_inside_tx', CASE WHEN @t1 = @t2 THEN 'same' ELSE 'advances' END);
GO

SELECT CAST(k + '|' + v AS nvarchar(4000)) FROM #d ORDER BY k;
