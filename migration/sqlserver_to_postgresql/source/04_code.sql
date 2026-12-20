SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
USE ExcoShop;
GO

CREATE OR ALTER FUNCTION dbo.fnCustomerTier (@Balance decimal(18, 4))
RETURNS varchar(10)
WITH SCHEMABINDING
AS
BEGIN
    RETURN CASE
               WHEN @Balance IS NULL    THEN 'UNKNOWN'
               WHEN @Balance >= 100000  THEN 'GOLD'
               WHEN @Balance >= 10000   THEN 'SILVER'
               ELSE 'BRONZE'
           END;
END;
GO

CREATE OR ALTER FUNCTION dbo.fnWorkdays (@From date, @To date)
RETURNS int
AS
BEGIN
    DECLARE @Days int = 0, @Day date = @From;
    WHILE @Day <= @To
    BEGIN
        IF DATEDIFF(day, '19000101', @Day) % 7 < 5
            SET @Days += 1;
        SET @Day = DATEADD(day, 1, @Day);
    END;
    RETURN @Days;
END;
GO

CREATE OR ALTER FUNCTION dbo.fnFormatAmount (@Amount money, @Currency char(3) = 'TRY')
RETURNS nvarchar(40)
AS
BEGIN
    RETURN FORMAT(@Amount, 'N2', 'tr-TR') + N' ' + @Currency;
END;
GO

CREATE OR ALTER FUNCTION dbo.fnMaskEmail (@Email varchar(320))
RETURNS varchar(320)
AS
BEGIN
    IF @Email IS NULL OR CHARINDEX('@', @Email) = 0
        RETURN @Email;
    RETURN LEFT(@Email, 1) + '***' + SUBSTRING(@Email, CHARINDEX('@', @Email), 320);
END;
GO

CREATE OR ALTER FUNCTION dbo.fnPeriodReport (@d datetime)
RETURNS nvarchar(200)
AS
BEGIN
    RETURN CONVERT(char(7), @d, 120)
         + N' | ay sonu ' + CONVERT(char(10), EOMONTH(@d), 104)
         + N' | 1 ay sonra ' + CONVERT(char(10), DATEADD(month, 1, @d), 104)
         + N' | yıl farkı ' + CAST(DATEDIFF(year, '2025-12-31T23:59:59', @d) AS nvarchar(5))
         + N' | ay farkı ' + CAST(DATEDIFF(month, '2025-01-31', @d) AS nvarchar(5))
         + N' | hafta günü ' + CAST(DATEPART(weekday, @d) AS nvarchar(2));
END;
GO

CREATE OR ALTER FUNCTION Sales.fnCustomerOrders (@CustomerId int)
RETURNS TABLE
AS
RETURN
    SELECT o.OrderId, o.OrderDate, o.Status, o.TotalAmount,
           (SELECT COUNT(*) FROM Sales.OrderLine l WHERE l.OrderId = o.OrderId) AS LineCount
      FROM Sales.[Order] o
     WHERE o.CustomerId = @CustomerId;
GO

CREATE OR ALTER FUNCTION Sales.fnSalesByMonth (@From datetime, @To datetime)
RETURNS @Result TABLE (SalesMonth date PRIMARY KEY, OrderCount int, Revenue decimal(18, 2))
AS
BEGIN
    INSERT @Result (SalesMonth, OrderCount, Revenue)
    SELECT DATEFROMPARTS(YEAR(OrderDate), MONTH(OrderDate), 1), COUNT(*), SUM(TotalAmount)
      FROM Sales.[Order]
     WHERE OrderDate >= @From AND OrderDate < @To AND Status <> 'CANCELLED'
     GROUP BY DATEFROMPARTS(YEAR(OrderDate), MONTH(OrderDate), 1);
    RETURN;
END;
GO

CREATE OR ALTER PROCEDURE dbo.usp_LogEvent
    @Severity varchar(5),
    @Source   nvarchar(60),
    @Message  nvarchar(4000)
AS
BEGIN
    SET NOCOUNT ON;
    INSERT dbo.EventLog (Severity, Source, Message) VALUES (@Severity, @Source, LEFT(N'EXCO: ' + @Message, 4000));
END;
GO

CREATE OR ALTER PROCEDURE Sales.usp_CreateOrder
    @CustomerId int,
    @Items      Sales.OrderItemType READONLY,
    @Channel    varchar(10) = 'WEB',
    @OrderId    bigint OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @IsActive bit, @Segment varchar(10);
    SELECT @IsActive = IsActive, @Segment = Segment FROM Sales.Customer WHERE CustomerId = @CustomerId;

    IF @@ROWCOUNT = 0
        THROW 50011, N'Müşteri bulunamadı', 1;
    IF @IsActive = 0
        THROW 50010, N'Müşteri pasif', 1;
    IF NOT EXISTS (SELECT 1 FROM @Items)
        THROW 50012, N'Sipariş satırı yok', 1;

    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @New TABLE (OrderId bigint);
        INSERT Sales.[Order] (CustomerId, OrderDate, Status, Channel)
        OUTPUT inserted.OrderId INTO @New
        VALUES (@CustomerId, GETDATE(), 'NEW', @Channel);
        SELECT @OrderId = OrderId FROM @New;

        INSERT Sales.OrderLine (OrderId, [LineNo], ProductId, Qty, UnitPrice, DiscountPct)
        SELECT @OrderId, ROW_NUMBER() OVER (ORDER BY i.ProductId), p.ProductId, i.Qty, p.UnitPrice,
               CASE WHEN @Segment = 'VIP' THEN 10 ELSE 0 END
          FROM @Items i
          JOIN Inventory.Product p ON p.ProductId = i.ProductId;

        IF @@ROWCOUNT <> (SELECT COUNT(*) FROM @Items)
            THROW 50013, N'Ürün yok', 1;

        COMMIT;
        EXEC dbo.usp_LogEvent 'INFO', N'Sales.usp_CreateOrder', N'Sipariş oluşturuldu';
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK;
        THROW;
    END CATCH;
END;
GO

CREATE OR ALTER PROCEDURE Sales.usp_PayOrder
    @OrderId bigint,
    @Method  varchar(10)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Paid TABLE (Amount decimal(14, 2));

    UPDATE Sales.[Order] SET Status = 'PAID'
    OUTPUT inserted.TotalAmount INTO @Paid
    WHERE OrderId = @OrderId AND Status = 'NEW';

    IF NOT EXISTS (SELECT 1 FROM @Paid)
        THROW 50016, N'Ödenemez', 1;

    INSERT Sales.Payment (OrderId, Method, Amount, PaidAt, CardLast4)
    SELECT @OrderId, @Method, Amount, SYSDATETIME(), CASE WHEN @Method = 'CARD' THEN '4242' END FROM @Paid;
END;
GO

CREATE OR ALTER PROCEDURE Sales.usp_ShipOrder
    @OrderId     bigint,
    @WarehouseId smallint
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRANSACTION;

    UPDATE Sales.[Order] SET Status = 'SHIPPED', ShipTs = SYSDATETIMEOFFSET()
     WHERE OrderId = @OrderId AND Status = 'PAID';

    IF @@ROWCOUNT = 0
    BEGIN
        ROLLBACK;
        THROW 50014, N'Sipariş kargolanamaz', 1;
    END;

    MERGE Inventory.Stock AS s
    USING (SELECT @WarehouseId AS WarehouseId, ProductId, SUM(Qty) AS Qty
             FROM Sales.OrderLine WHERE OrderId = @OrderId GROUP BY ProductId) AS x
       ON s.WarehouseId = x.WarehouseId AND s.ProductId = x.ProductId
     WHEN MATCHED THEN UPDATE SET QtyOnHand = s.QtyOnHand - x.Qty
     WHEN NOT MATCHED THEN INSERT (WarehouseId, ProductId, QtyOnHand) VALUES (x.WarehouseId, x.ProductId, -x.Qty);

    COMMIT;
END;
GO

CREATE OR ALTER PROCEDURE Sales.usp_CancelOrder
    @OrderId bigint,
    @Reason  nvarchar(200)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Log TABLE (Severity varchar(5), Message nvarchar(4000));

    BEGIN TRY
        BEGIN TRANSACTION;

        UPDATE Sales.[Order]
           SET Status = 'CANCELLED',
               Note   = LEFT(ISNULL(Note, N'') + N' İptal: ' + @Reason, 4000)
         WHERE OrderId = @OrderId AND Status IN ('NEW', 'PAID');

        IF @@ROWCOUNT = 0
        BEGIN
            INSERT @Log VALUES ('WARN', N'İptal edilemedi: ' + CAST(@OrderId AS nvarchar(20)));
            RAISERROR (N'İptal edilemez: %I64d', 16, 1, @OrderId);
        END;

        UPDATE Sales.Payment SET Status = 'REFUNDED' WHERE OrderId = @OrderId;
        INSERT @Log VALUES ('INFO', N'İptal edildi: ' + CAST(@OrderId AS nvarchar(20)) + N' (' + @Reason + N')');
        COMMIT;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK;
        INSERT dbo.EventLog (Severity, Source, Message)
        SELECT Severity, N'Sales.usp_CancelOrder', N'EXCO: ' + Message FROM @Log;
        THROW;
    END CATCH;

    INSERT dbo.EventLog (Severity, Source, Message)
    SELECT Severity, N'Sales.usp_CancelOrder', N'EXCO: ' + Message FROM @Log;
END;
GO

CREATE OR ALTER PROCEDURE Sales.usp_GetTopCustomers
    @N int = 10
AS
BEGIN
    SET NOCOUNT ON;
    SELECT TOP (@N) WITH TIES c.CustomerId, c.Name, SUM(o.TotalAmount) AS Total
      FROM Sales.Customer c
      JOIN Sales.[Order] o ON o.CustomerId = c.CustomerId
     WHERE o.Status <> 'CANCELLED'
     GROUP BY c.CustomerId, c.Name
     ORDER BY Total DESC;
END;
GO

CREATE OR ALTER PROCEDURE Sales.usp_CustomerSummary
    @CustomerId int
AS
BEGIN
    SET NOCOUNT ON;
    SELECT CustomerId, CustomerCode, Name, Segment, Balance, dbo.fnCustomerTier(Balance) AS Tier
      FROM Sales.Customer WHERE CustomerId = @CustomerId;

    SELECT TOP (5) OrderId, OrderDate, Status, TotalAmount
      FROM Sales.[Order] WHERE CustomerId = @CustomerId
     ORDER BY OrderDate DESC, OrderId DESC;
END;
GO

CREATE OR ALTER PROCEDURE dbo.usp_CountByStatus
    @Schema sysname,
    @Table  sysname,
    @Status varchar(12),
    @Count  bigint OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @sql nvarchar(400) = N'SELECT @c = COUNT_BIG(*) FROM ' + QUOTENAME(@Schema) + N'.' + QUOTENAME(@Table) + N' WHERE Status = @s';
    EXEC sys.sp_executesql @sql, N'@s varchar(12), @c bigint OUTPUT', @s = @Status, @c = @Count OUTPUT;
END;
GO

CREATE OR ALTER PROCEDURE dbo.usp_RecalcBalances
    @Segment varchar(10) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @CustomerId int, @Count int = 0;
    DECLARE c CURSOR LOCAL FAST_FORWARD FOR
        SELECT CustomerId FROM Sales.Customer
         WHERE Segment = ISNULL(@Segment, Segment) AND IsActive = 1;
    OPEN c;
    FETCH NEXT FROM c INTO @CustomerId;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        UPDATE Sales.Customer
           SET Balance = (SELECT ISNULL(SUM(TotalAmount), 0) FROM Sales.[Order]
                           WHERE CustomerId = @CustomerId AND Status IN ('SHIPPED', 'DELIVERED')),
               UpdatedAt = SYSDATETIME()
         WHERE CustomerId = @CustomerId;
        SET @Count += 1;
        FETCH NEXT FROM c INTO @CustomerId;
    END;
    CLOSE c;
    DEALLOCATE c;
    DECLARE @msg nvarchar(100) = CAST(@Count AS nvarchar(10)) + N' müşteri güncellendi';
    EXEC dbo.usp_LogEvent 'INFO', N'dbo.usp_RecalcBalances', @msg;
END;
GO

CREATE OR ALTER PROCEDURE dbo.usp_PurgeEvents
    @Days int = 90
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Deleted int = 1, @Total int = 0;
    WHILE @Deleted > 0
    BEGIN
        DELETE TOP (1000) FROM dbo.EventLog WHERE EventTime < DATEADD(day, -@Days, SYSUTCDATETIME());
        SET @Deleted = @@ROWCOUNT;
        SET @Total += @Deleted;
    END;
    PRINT CAST(@Total AS varchar(10)) + ' olay silindi';
END;
GO

CREATE OR ALTER TRIGGER Sales.trgCustomerAudit
ON Sales.Customer
AFTER INSERT, UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM inserted) AND NOT EXISTS (SELECT 1 FROM deleted)
        RETURN;
    IF EXISTS (SELECT 1 FROM inserted) AND EXISTS (SELECT 1 FROM deleted)
       AND NOT (UPDATE(Balance) OR UPDATE(Segment) OR UPDATE(CreditLimit) OR UPDATE(IsActive))
        RETURN;

    INSERT dbo.AuditLog (TableName, Action, RowKey, OldValues, NewValues)
    SELECT 'Sales.Customer',
           CASE WHEN i.CustomerId IS NOT NULL AND d.CustomerId IS NOT NULL THEN 'U' WHEN i.CustomerId IS NOT NULL THEN 'I' ELSE 'D' END,
           CAST(COALESCE(i.CustomerId, d.CustomerId) AS nvarchar(20)),
           CASE WHEN d.CustomerId IS NOT NULL THEN
                (SELECT d.Segment AS segment, d.Balance AS balance, d.CreditLimit AS credit_limit, d.IsActive AS is_active
                 FOR JSON PATH, WITHOUT_ARRAY_WRAPPER) END,
           CASE WHEN i.CustomerId IS NOT NULL THEN
                (SELECT i.Segment AS segment, i.Balance AS balance, i.CreditLimit AS credit_limit, i.IsActive AS is_active
                 FOR JSON PATH, WITHOUT_ARRAY_WRAPPER) END
      FROM inserted i
      FULL JOIN deleted d ON d.CustomerId = i.CustomerId;
END;
GO

CREATE OR ALTER TRIGGER Sales.trgOrderLineTotal
ON Sales.OrderLine
AFTER INSERT, UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE o
       SET TotalAmount = ISNULL((SELECT ROUND(SUM(l.LineTotal), 2) FROM Sales.OrderLine l WHERE l.OrderId = o.OrderId), 0)
      FROM Sales.[Order] o
     WHERE o.OrderId IN (SELECT OrderId FROM inserted UNION SELECT OrderId FROM deleted);
END;
GO

CREATE OR ALTER TRIGGER Sales.trgOrderDelivered
ON Sales.[Order]
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT UPDATE(Status)
        RETURN;
    IF EXISTS (SELECT 1 FROM inserted i JOIN deleted d ON d.OrderId = i.OrderId
                WHERE i.Status = 'DELIVERED' AND d.Status NOT IN ('SHIPPED', 'DELIVERED'))
        THROW 50020, N'Teslim için önce kargolanmalı', 1;

    UPDATE o
       SET Note = LEFT(o.Note + N' Teslim: ' + CONVERT(char(10), GETDATE(), 104), 4000)
      FROM Sales.[Order] o
      JOIN inserted i ON i.OrderId = o.OrderId
      JOIN deleted d ON d.OrderId = o.OrderId
     WHERE i.Status = 'DELIVERED' AND d.Status <> 'DELIVERED';
END;
GO
