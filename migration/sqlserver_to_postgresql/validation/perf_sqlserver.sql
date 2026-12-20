SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;

DECLARE @q TABLE (k varchar(50) PRIMARY KEY, q nvarchar(max));
INSERT @q VALUES
('q1_top_customers',    N'SELECT @v = CONCAT(COUNT(*), '''') FROM (SELECT CustomerId, RANK() OVER (ORDER BY SUM(TotalAmount) DESC) r FROM Sales.[Order] WHERE Status <> ''CANCELLED'' GROUP BY CustomerId) t WHERE r <= 100'),
('q2_category_revenue', N'SELECT @v = CONCAT(COUNT(*), '','', SUM(rev)) FROM (SELECT p.CategoryId, SUM(l.Qty * l.UnitPrice) rev FROM Sales.OrderLine l JOIN Inventory.Product p ON p.ProductId = l.ProductId GROUP BY p.CategoryId) t'),
('q3_customer_orders',  N'SELECT @v = CONCAT(COUNT(*), '','', SUM(l.LineTotal)) FROM Sales.[Order] o JOIN Sales.OrderLine l ON l.OrderId = o.OrderId WHERE o.CustomerId = 12345'),
('q4_email_lookup',     N'SELECT @v = CONCAT(COUNT(*), '''') FROM Sales.Customer WHERE Email = ''AYSE.OZTURK20@EXAMPLE.COM'''),
('q5_sales_by_month',   N'SELECT @v = CONCAT(COUNT(*), '','', SUM(Revenue)) FROM Sales.fnSalesByMonth(''20260101'', ''20270101'')'),
('q6_category_tree',    N'SELECT @v = CONCAT(COUNT(*), '','', MAX(Depth)) FROM Inventory.vCategoryTree');

DECLARE @r TABLE (k varchar(50), ms int, v nvarchar(400));
DECLARE @k varchar(50), @sql nvarchar(max), @v nvarchar(400), @t datetime2(7), @i int;
DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT k, q FROM @q ORDER BY k;
OPEN c;
FETCH NEXT FROM c INTO @k, @sql;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @i = 1;
    WHILE @i <= 2
    BEGIN
        SET @t = SYSDATETIME();
        EXEC sp_executesql @sql, N'@v nvarchar(400) OUTPUT', @v OUTPUT;
        IF @i = 2
            INSERT @r VALUES (@k, DATEDIFF(millisecond, @t, SYSDATETIME()), @v);
        SET @i += 1;
    END;
    FETCH NEXT FROM c INTO @k, @sql;
END;
CLOSE c;
DEALLOCATE c;

SELECT CAST(k + '|' + CAST(ms AS varchar(10)) + ' ms|' + v AS nvarchar(400)) FROM @r ORDER BY k;
