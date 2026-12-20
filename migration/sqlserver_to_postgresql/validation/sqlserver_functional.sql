SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET XACT_ABORT OFF;

IF OBJECT_ID('tempdb..#r') IS NOT NULL DROP TABLE #r;
CREATE TABLE #r (k varchar(100) PRIMARY KEY, v nvarchar(4000));

DECLARE @id1 bigint, @id2 bigint, @id3 bigint, @id bigint, @n bigint, @c int, @before bigint;
DECLARE @today char(10) = CONVERT(char(10), GETDATE(), 104);
DECLARE @items Sales.OrderItemType;

INSERT #r SELECT 'fn_tier', STRING_AGG(dbo.fnCustomerTier(v), ',') WITHIN GROUP (ORDER BY o)
  FROM (VALUES (1, NULL), (2, 5000), (3, 10000), (4, 99999.99), (5, 100000)) t(o, v);

INSERT #r VALUES ('fn_workdays', CONCAT(dbo.fnWorkdays('20261201', '20261231'), ',', dbo.fnWorkdays('20260201', '20260228'), ',',
                                        dbo.fnWorkdays('20261220', '20261220')));

INSERT #r SELECT 'fn_format', STRING_AGG(dbo.fnFormatAmount(v, c), ';') WITHIN GROUP (ORDER BY o)
  FROM (VALUES (1, 2.345, 'TRY'), (2, 2.355, 'TRY'), (3, -2.345, 'TRY'), (4, 0, 'TRY'), (5, 0.005, 'TRY'),
               (6, 1234567.891, 'USD'), (7, -0.004, 'TRY'), (8, 922337203685477.5807, 'EUR')) t(o, v, c);

INSERT #r SELECT 'fn_mask', STRING_AGG(ISNULL(dbo.fnMaskEmail(v), 'NULL'), ';') WITHIN GROUP (ORDER BY o)
  FROM (VALUES (1, 'ali.veli@example.com'), (2, 'noatsign'), (3, NULL), (4, ''), (5, '@x.com')) t(o, v);

INSERT #r SELECT 'fn_period', STRING_AGG(dbo.fnPeriodReport(v), ' # ') WITHIN GROUP (ORDER BY o)
  FROM (VALUES (1, CAST('2026-01-31T10:00:00' AS datetime)), (2, '2025-12-31T23:59:59'), (3, '2024-02-29T00:00:00'),
               (4, '2026-12-20T00:00:00')) t(o, v);

INSERT #r VALUES ('datediff', CONCAT(DATEDIFF(minute, '2026-12-20T10:59:59', '2026-12-20T11:00:00'), ',',
                                     DATEDIFF(hour, '2026-12-20T10:59:59', '2026-12-20T11:00:00'), ',',
                                     DATEDIFF(second, '2026-12-20T10:59:59.900', '2026-12-20T11:00:00.100'), ',',
                                     DATEDIFF(quarter, '2026-03-31', '2026-04-01'), ',',
                                     DATEDIFF(day, '2026-12-20T23:59:00', '2026-12-21T00:01:00'), ',',
                                     DATEDIFF(year, '2026-01-01', '2025-12-31'), ',',
                                     DATEDIFF(month, '2026-03-31', '2026-02-01')));

INSERT #r SELECT 'fn_customer_orders', CONCAT(COUNT(*), ',', SUM(TotalAmount), ',', SUM(LineCount)) FROM Sales.fnCustomerOrders(42);
INSERT #r SELECT 'fn_sales_by_month', CONCAT(COUNT(*), ',', SUM(OrderCount), ',', SUM(Revenue)) FROM Sales.fnSalesByMonth('20260101', '20260701');

CREATE TABLE #top (CustomerId int, Name nvarchar(200), Total decimal(18, 2));
INSERT #top EXEC Sales.usp_GetTopCustomers @N = 5;
INSERT #r SELECT 'top_customers', CONCAT(COUNT(*), ' ', STRING_AGG(CONCAT(CustomerId, ':', Total), ',') WITHIN GROUP (ORDER BY Total DESC, CustomerId)) FROM #top;

INSERT #r SELECT 'customer_summary', CONCAT(CustomerId, ',', CustomerCode, ',', Name, ',', Segment, ',', Balance, ',', dbo.fnCustomerTier(Balance))
  FROM Sales.Customer WHERE CustomerId = 42;
INSERT #r SELECT 'customer_summary_orders', STRING_AGG(CONCAT(OrderId, ':', Status, ':', TotalAmount), ',') WITHIN GROUP (ORDER BY OrderDate DESC, OrderId DESC)
  FROM (SELECT TOP (5) OrderId, OrderDate, Status, TotalAmount FROM Sales.[Order] WHERE CustomerId = 42 ORDER BY OrderDate DESC, OrderId DESC) x;

EXEC dbo.usp_CountByStatus 'SALES', 'ORDER', 'NEW', @n OUTPUT;
INSERT #r VALUES ('count_by_status_order', CAST(@n AS varchar(20)));
EXEC dbo.usp_CountByStatus 'Sales', 'Payment', 'REFUNDED', @n OUTPUT;
INSERT #r VALUES ('count_by_status_payment', CAST(@n AS varchar(20)));

INSERT @items VALUES (1, 2), (2, 1.5), (3, 3);
EXEC Sales.usp_CreateOrder @CustomerId = 20, @Items = @items, @Channel = 'MOBILE', @OrderId = @id1 OUTPUT;
INSERT #r SELECT 'create_vip', CONCAT(o.OrderId, ',', o.Status, ',', o.Channel, ',', o.TotalAmount, ',',
                                      (SELECT STRING_AGG(CONCAT(l.[LineNo], ':', l.ProductId, ':', l.Qty, ':', l.UnitPrice, ':', l.DiscountPct, ':', l.LineTotal), ';')
                                                 WITHIN GROUP (ORDER BY l.[LineNo]) FROM Sales.OrderLine l WHERE l.OrderId = o.OrderId))
  FROM Sales.[Order] o WHERE o.OrderId = @id1;
INSERT #r SELECT TOP (1) 'create_vip_event', CONCAT(Severity, ',', Source, ',', Message) FROM dbo.EventLog ORDER BY EventId DESC;

DELETE @items;
INSERT @items VALUES (4, 1);
EXEC Sales.usp_CreateOrder @CustomerId = 1, @Items = @items, @OrderId = @id2 OUTPUT;
INSERT #r SELECT 'create_retail', CONCAT(OrderId, ',', Status, ',', Channel, ',', TotalAmount) FROM Sales.[Order] WHERE OrderId = @id2;

BEGIN TRY
    EXEC Sales.usp_CreateOrder @CustomerId = 30, @Items = @items, @OrderId = @id OUTPUT;
    INSERT #r VALUES ('err_inactive', 'no error');
END TRY
BEGIN CATCH
    INSERT #r VALUES ('err_inactive', CONCAT(ERROR_NUMBER(), ',', ERROR_MESSAGE()));
END CATCH;

BEGIN TRY
    EXEC Sales.usp_CreateOrder @CustomerId = 999999, @Items = @items, @OrderId = @id OUTPUT;
    INSERT #r VALUES ('err_missing_customer', 'no error');
END TRY
BEGIN CATCH
    INSERT #r VALUES ('err_missing_customer', CONCAT(ERROR_NUMBER(), ',', ERROR_MESSAGE()));
END CATCH;

DELETE @items;
BEGIN TRY
    EXEC Sales.usp_CreateOrder @CustomerId = 1, @Items = @items, @OrderId = @id OUTPUT;
    INSERT #r VALUES ('err_no_items', 'no error');
END TRY
BEGIN CATCH
    INSERT #r VALUES ('err_no_items', CONCAT(ERROR_NUMBER(), ',', ERROR_MESSAGE()));
END CATCH;

INSERT @items VALUES (1, 1), (99999999, 1);
SELECT @before = COUNT_BIG(*) FROM Sales.[Order];
BEGIN TRY
    EXEC Sales.usp_CreateOrder @CustomerId = 1, @Items = @items, @OrderId = @id OUTPUT;
    INSERT #r VALUES ('err_missing_product', 'no error');
END TRY
BEGIN CATCH
    INSERT #r VALUES ('err_missing_product', CONCAT(ERROR_NUMBER(), ',', ERROR_MESSAGE()));
END CATCH;
INSERT #r SELECT 'err_missing_product_rows', CAST(COUNT_BIG(*) - @before AS varchar(20)) FROM Sales.[Order];

DELETE @items;
INSERT @items VALUES (5, 1);
EXEC Sales.usp_CreateOrder @CustomerId = 1, @Items = @items, @OrderId = @id3 OUTPUT;
INSERT #r VALUES ('create_after_errors', CAST(@id3 AS varchar(20)));

EXEC Sales.usp_PayOrder @id1, 'CARD';
INSERT #r SELECT 'pay', CONCAT(o.Status, ',', p.Method, ',', p.Amount, ',', ISNULL(p.CardLast4, 'NULL'), ',', p.Status)
  FROM Sales.[Order] o JOIN Sales.Payment p ON p.OrderId = o.OrderId WHERE o.OrderId = @id1;
BEGIN TRY
    EXEC Sales.usp_PayOrder @id1, 'CARD';
    INSERT #r VALUES ('pay_again', 'no error');
END TRY
BEGIN CATCH
    INSERT #r VALUES ('pay_again', CONCAT(ERROR_NUMBER(), ',', ERROR_MESSAGE()));
END CATCH;

EXEC Sales.usp_ShipOrder @id1, 1;
INSERT #r SELECT 'ship', CONCAT((SELECT Status FROM Sales.[Order] WHERE OrderId = @id1), ',',
                               STRING_AGG(CONCAT(ProductId, ':', QtyOnHand), ';') WITHIN GROUP (ORDER BY ProductId))
  FROM Inventory.Stock WHERE WarehouseId = 1 AND ProductId IN (1, 2, 3);
BEGIN TRY
    EXEC Sales.usp_ShipOrder @id1, 1;
    INSERT #r VALUES ('ship_again', 'no error');
END TRY
BEGIN CATCH
    INSERT #r VALUES ('ship_again', CONCAT(ERROR_NUMBER(), ',', ERROR_MESSAGE()));
END CATCH;

BEGIN TRY
    UPDATE Sales.[Order] SET Status = 'DELIVERED' WHERE OrderId = @id2;
    INSERT #r VALUES ('deliver_unshipped', 'no error');
END TRY
BEGIN CATCH
    INSERT #r VALUES ('deliver_unshipped', CONCAT(ERROR_NUMBER(), ',', ERROR_MESSAGE()));
END CATCH;
INSERT #r SELECT 'deliver_unshipped_state', Status FROM Sales.[Order] WHERE OrderId = @id2;

UPDATE Sales.[Order] SET Status = 'DELIVERED' WHERE OrderId = @id1;
INSERT #r SELECT 'deliver_null_note', CONCAT(Status, ',', ISNULL(Note, 'NULL')) FROM Sales.[Order] WHERE OrderId = @id1;

EXEC Sales.usp_PayOrder @id3, 'EFT';
EXEC Sales.usp_ShipOrder @id3, 2;
UPDATE Sales.[Order] SET Note = N'Hızlı' WHERE OrderId = @id3;
UPDATE Sales.[Order] SET Status = 'DELIVERED' WHERE OrderId = @id3;
INSERT #r SELECT 'deliver_note', CONCAT(Status, ',', REPLACE(Note, @today, 'TODAY')) FROM Sales.[Order] WHERE OrderId = @id3;

EXEC Sales.usp_CancelOrder @id2, N'Müşteri vazgeçti';
INSERT #r SELECT 'cancel_new', CONCAT(Status, ',', Note) FROM Sales.[Order] WHERE OrderId = @id2;
INSERT #r SELECT TOP (1) 'cancel_new_event', CONCAT(Severity, ',', Message) FROM dbo.EventLog ORDER BY EventId DESC;

EXEC Sales.usp_CancelOrder 5, N'Stok yok';
INSERT #r SELECT 'cancel_paid', CONCAT(o.Status, ',', (SELECT STRING_AGG(Status, ',') FROM Sales.Payment WHERE OrderId = 5))
  FROM Sales.[Order] o WHERE o.OrderId = 5;

SELECT @before = COUNT_BIG(*) FROM dbo.EventLog;
BEGIN TRY
    EXEC Sales.usp_CancelOrder 2, N'Geç kaldı';
    INSERT #r VALUES ('cancel_shipped', 'no error');
END TRY
BEGIN CATCH
    INSERT #r VALUES ('cancel_shipped', CONCAT(ERROR_NUMBER(), ',', ERROR_MESSAGE()));
END CATCH;
INSERT #r SELECT 'cancel_shipped_state', CONCAT(Status, ',', ISNULL(Note, 'NULL')) FROM Sales.[Order] WHERE OrderId = 2;
INSERT #r SELECT 'cancel_shipped_events', CONCAT(COUNT_BIG(*) - @before, ',',
                                                (SELECT TOP (1) CONCAT(Severity, ',', Message) FROM dbo.EventLog ORDER BY EventId DESC))
  FROM dbo.EventLog;

SELECT @before = COUNT_BIG(*) FROM dbo.AuditLog;
EXEC dbo.usp_RecalcBalances 'VIP';
INSERT #r SELECT 'recalc_vip', CONCAT((SELECT TOP (1) Message FROM dbo.EventLog ORDER BY EventId DESC), ',',
                                     (SELECT SUM(Balance) FROM Sales.Customer WHERE Segment = 'VIP'), ',',
                                     COUNT_BIG(*) - @before)
  FROM dbo.AuditLog;

UPDATE Sales.Customer SET CreditLimit = 12345.6789, Segment = 'CORP' WHERE CustomerId = 5;
INSERT #r SELECT TOP (1) 'audit_update', CONCAT(Action, ' ', OldValues, ' ', NewValues) FROM dbo.AuditLog WHERE RowKey = '5' ORDER BY AuditId DESC;
SELECT @before = COUNT_BIG(*) FROM dbo.AuditLog;
UPDATE Sales.Customer SET Phone = '05550000000' WHERE CustomerId = 5;
INSERT #r SELECT 'audit_skip', CAST(COUNT_BIG(*) - @before AS varchar(20)) FROM dbo.AuditLog;

INSERT Sales.Customer (CustomerCode, Name, Segment, CreditLimit) VALUES ('C-FT-0001', N'Fonksiyon Test', 'RETAIL', 0);
SET @c = SCOPE_IDENTITY();
INSERT Sales.Address (CustomerId, AddressType, Line1, City) VALUES (@c, 'BILLING', N'Test Sokak', N'Sinop');
INSERT #r SELECT 'new_ids', CONCAT(@c, ',', SCOPE_IDENTITY());
DELETE Sales.Customer WHERE CustomerId = @c;
INSERT #r SELECT 'delete_cascade', CONCAT((SELECT COUNT(*) FROM Sales.Address WHERE CustomerId = @c), ',',
                                         STRING_AGG(CONCAT(Action, ' ', ISNULL(OldValues, 'NULL'), ' ', ISNULL(NewValues, 'NULL')), ' ; ') WITHIN GROUP (ORDER BY AuditId))
  FROM dbo.AuditLog WHERE RowKey = CAST(@c AS nvarchar(20));

BEGIN TRY
    INSERT Sales.Customer (CustomerCode, Name, Segment, CreditLimit) VALUES ('c0000001', N'Kopya', 'RETAIL', 0);
    INSERT #r VALUES ('collation_code_case', 'inserted');
END TRY
BEGIN CATCH
    INSERT #r VALUES ('collation_code_case', CASE WHEN ERROR_NUMBER() IN (2601, 2627) THEN 'duplicate' ELSE CONCAT(ERROR_NUMBER(), ',', ERROR_MESSAGE()) END);
END CATCH;

INSERT Sales.Customer (CustomerCode, Name, Segment, CreditLimit) VALUES ('C-FT-I', N'Büyük I', 'RETAIL', 0);
BEGIN TRY
    INSERT Sales.Customer (CustomerCode, Name, Segment, CreditLimit) VALUES ('c-ft-i', N'Küçük i', 'RETAIL', 0);
    INSERT #r VALUES ('collation_dotted_i', 'inserted');
END TRY
BEGIN CATCH
    INSERT #r VALUES ('collation_dotted_i', CASE WHEN ERROR_NUMBER() IN (2601, 2627) THEN 'duplicate' ELSE CONCAT(ERROR_NUMBER(), ',', ERROR_MESSAGE()) END);
END CATCH;
BEGIN TRY
    INSERT Sales.Customer (CustomerCode, Name, Segment, CreditLimit) VALUES (N'C-FT-İ', N'Noktalı İ', 'RETAIL', 0);
    INSERT #r VALUES ('collation_capital_dotted_i', 'inserted');
END TRY
BEGIN CATCH
    INSERT #r VALUES ('collation_capital_dotted_i', CASE WHEN ERROR_NUMBER() IN (2601, 2627) THEN 'duplicate' ELSE CONCAT(ERROR_NUMBER(), ',', ERROR_MESSAGE()) END);
END CATCH;

INSERT #r SELECT 'email_upper_ascii', CAST(COUNT(*) AS varchar(10)) FROM Sales.Customer WHERE Email = 'CAGRI.YILMAZ1@EXAMPLE.COM';
INSERT #r SELECT 'email_upper_tr', CAST(COUNT(*) AS varchar(10)) FROM Sales.Customer WHERE Email = N'CAGRİ.YİLMAZ1@EXAMPLE.COM';

INSERT HR.Employee (EmployeeId, FullName, HireDate, Salary, Email) VALUES (9001, N'Test Bir', '20260101', 1000, NULL);
BEGIN TRY
    INSERT HR.Employee (EmployeeId, FullName, HireDate, Salary, Email) VALUES (9002, N'Test İki', '20260101', 1000, NULL);
    INSERT #r VALUES ('employee_second_null_email', 'inserted');
END TRY
BEGIN CATCH
    INSERT #r VALUES ('employee_second_null_email', CASE WHEN ERROR_NUMBER() IN (2601, 2627) THEN 'duplicate' ELSE CONCAT(ERROR_NUMBER(), ',', ERROR_MESSAGE()) END);
END CATCH;

UPDATE Sales.vCustomerContact SET Email = 'yeni.adres1@example.com', City = N'Sinop' WHERE CustomerId = 1;
INSERT #r SELECT 'instead_of_update', CONCAT(c.Email, ',', a.City)
  FROM Sales.Customer c JOIN Sales.Address a ON a.CustomerId = c.CustomerId AND a.AddressType = 'BILLING' WHERE c.CustomerId = 1;

UPDATE Inventory.ProductPrice SET Price = 90.1234 WHERE ProductId = 1;
INSERT #r SELECT 'temporal_update', CONCAT((SELECT Price FROM Inventory.ProductPrice WHERE ProductId = 1), ',', COUNT(*), ',',
                                          (SELECT TOP (1) Price FROM Inventory.ProductPriceHistory WHERE ProductId = 1 ORDER BY ValidTo DESC))
  FROM Inventory.ProductPriceHistory WHERE ProductId = 1;
DELETE Inventory.ProductPrice WHERE ProductId = 2;
INSERT #r SELECT 'temporal_delete', CONCAT((SELECT COUNT(*) FROM Inventory.ProductPrice WHERE ProductId = 2), ',', COUNT(*), ',',
                                          (SELECT TOP (1) Price FROM Inventory.ProductPriceHistory WHERE ProductId = 2 ORDER BY ValidTo DESC))
  FROM Inventory.ProductPriceHistory WHERE ProductId = 2;

SELECT @before = COUNT_BIG(*) FROM dbo.EventLog;
EXEC dbo.usp_PurgeEvents 90;
INSERT #r SELECT 'purge', CAST(@before - COUNT_BIG(*) AS varchar(20)) FROM dbo.EventLog;

INSERT #r SELECT 'rows_after', CONCAT((SELECT COUNT_BIG(*) FROM Sales.[Order]), ',', (SELECT COUNT_BIG(*) FROM Sales.OrderLine), ',',
                                     (SELECT COUNT_BIG(*) FROM Sales.Payment), ',', (SELECT COUNT_BIG(*) FROM Sales.Customer), ',',
                                     (SELECT COUNT_BIG(*) FROM dbo.AuditLog), ',', (SELECT COUNT_BIG(*) FROM dbo.EventLog));

SELECT CAST(k + '|' + v AS nvarchar(4000)) FROM #r ORDER BY k;
