SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
GO
USE ExcoShop;
GO

DECLARE @i int = 1, @ok int = 0, @inactive int = 0, @OrderId bigint, @Customer int;
WHILE @i <= 300
BEGIN
    DECLARE @Items Sales.OrderItemType;
    DELETE @Items;
    INSERT @Items (ProductId, Qty) VALUES (1 + (@i * 37) % 20000, 1 + @i % 3);
    IF (1 + (@i * 53) % 20000) <> (1 + (@i * 37) % 20000)
        INSERT @Items (ProductId, Qty) VALUES (1 + (@i * 53) % 20000, 0.5 + @i % 4);
    SET @Customer = 1 + (@i * 101) % 200000;
    BEGIN TRY
        EXEC Sales.usp_CreateOrder @CustomerId = @Customer, @Items = @Items, @Channel = 'MOBILE', @OrderId = @OrderId OUTPUT;
        SET @ok += 1;
        IF @i % 2 = 0 EXEC Sales.usp_PayOrder @OrderId, 'CARD';
        IF @i % 4 = 0
        BEGIN
            DECLARE @wh smallint = 1 + @i % 8;
            EXEC Sales.usp_ShipOrder @OrderId, @wh;
            UPDATE Sales.[Order] SET Status = 'DELIVERED' WHERE OrderId = @OrderId;
        END;
    END TRY
    BEGIN CATCH
        IF ERROR_NUMBER() = 50010 SET @inactive += 1;
        ELSE THROW;
    END CATCH;
    SET @i += 1;
END;
PRINT 'orders created: ' + CAST(@ok AS varchar(10)) + ', inactive refused: ' + CAST(@inactive AS varchar(10));
GO

BEGIN TRY
    UPDATE Sales.[Order] SET Status = 'DELIVERED'
     WHERE OrderId = (SELECT MIN(OrderId) FROM Sales.[Order] WHERE Status = 'PAID');
END TRY
BEGIN CATCH
    PRINT 'expected error: ' + CAST(ERROR_NUMBER() AS varchar(10)) + ' ' + ERROR_MESSAGE();
END CATCH;
GO

DECLARE @Before int = (SELECT COUNT(*) FROM dbo.EventLog WHERE Severity = 'WARN');
DECLARE @Delivered bigint = (SELECT MIN(OrderId) FROM Sales.[Order] WHERE Status = 'DELIVERED');
BEGIN TRY
    EXEC Sales.usp_CancelOrder @Delivered, N'deneme';
END TRY
BEGIN CATCH
    PRINT 'expected error: ' + CAST(ERROR_NUMBER() AS varchar(10)) + ' ' + ERROR_MESSAGE();
END CATCH;
DECLARE @After int = (SELECT COUNT(*) FROM dbo.EventLog WHERE Severity = 'WARN');
PRINT 'WARN rows before/after: ' + CAST(@Before AS varchar(10)) + '/' + CAST(@After AS varchar(10));

DECLARE @New bigint = (SELECT MIN(OrderId) FROM Sales.[Order] WHERE Status = 'NEW' AND Channel = 'MOBILE');
EXEC Sales.usp_CancelOrder @New, N'müşteri vazgeçti';
GO

EXEC dbo.usp_RecalcBalances @Segment = 'VIP';
GO

UPDATE Sales.vCustomerContact SET City = N'Çankırı', Line1 = N'Yeni adres 1' WHERE CustomerId = 5;
UPDATE Inventory.ProductPrice SET Price = Price * 1.02 WHERE ProductId BETWEEN 1 AND 50;

INSERT Sales.Customer (CustomerCode, Name, Segment, CreditLimit) VALUES ('C-DELETE-ME', N'Silinecek Müşteri', 'RETAIL', 0);
INSERT Sales.Address (CustomerId, AddressType, Line1, City)
SELECT CustomerId, 'BILLING', N'Geçici', N'Sinop' FROM Sales.Customer WHERE CustomerCode = 'C-DELETE-ME';
DELETE Sales.Customer WHERE CustomerCode = 'C-DELETE-ME';
GO

UPDATE STATISTICS Sales.Customer;
UPDATE STATISTICS Sales.[Order];
GO
