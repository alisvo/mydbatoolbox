\set ON_ERROR_STOP on
\pset tuples_only on
\pset format unaligned
SET client_min_messages = warning;

CREATE TEMP TABLE r (k text PRIMARY KEY, v text);
CREATE TEMP TABLE ids (k text PRIMARY KEY, v bigint);

DO $$
DECLARE
    l_id1 bigint;
    l_id2 bigint;
    l_id3 bigint;
    l_id  bigint;
    l_n   bigint;
    l_before bigint;
    l_today text := to_char(localtimestamp, 'DD.MM.YYYY');
    l_items sales.orderitemtype[];
    l_rec record;
    l_cur refcursor;
    l_txt text;
BEGIN
    INSERT INTO r SELECT 'fn_tier', string_agg(dbo.fncustomertier(v), ',' ORDER BY o)
      FROM (VALUES (1, NULL::numeric), (2, 5000), (3, 10000), (4, 99999.99), (5, 100000)) t(o, v);

    INSERT INTO r VALUES ('fn_workdays', concat(dbo.fnworkdays('2026-12-01', '2026-12-31'), ',', dbo.fnworkdays('2026-02-01', '2026-02-28'), ',',
                                                dbo.fnworkdays('2026-12-20', '2026-12-20')));

    INSERT INTO r SELECT 'fn_format', string_agg(dbo.fnformatamount(v, c), ';' ORDER BY o)
      FROM (VALUES (1, 2.345, 'TRY'), (2, 2.355, 'TRY'), (3, -2.345, 'TRY'), (4, 0, 'TRY'), (5, 0.005, 'TRY'),
                   (6, 1234567.891, 'USD'), (7, -0.004, 'TRY'), (8, 922337203685477.5807, 'EUR')) t(o, v, c);

    INSERT INTO r SELECT 'fn_mask', string_agg(coalesce(dbo.fnmaskemail(v), 'NULL'), ';' ORDER BY o)
      FROM (VALUES (1, 'ali.veli@example.com'), (2, 'noatsign'), (3, NULL), (4, ''), (5, '@x.com')) t(o, v);

    INSERT INTO r SELECT 'fn_period', string_agg(dbo.fnperiodreport(v), ' # ' ORDER BY o)
      FROM (VALUES (1, timestamp '2026-01-31 10:00:00'), (2, '2025-12-31 23:59:59'), (3, '2024-02-29 00:00:00'),
                   (4, '2026-12-20 00:00:00')) t(o, v);

    INSERT INTO r VALUES ('datediff', concat(tsql.datediff('MINUTE', '2026-12-20 10:59:59', '2026-12-20 11:00:00'), ',',
                                             tsql.datediff('hour', '2026-12-20 10:59:59', '2026-12-20 11:00:00'), ',',
                                             tsql.datediff('second', '2026-12-20 10:59:59.900', '2026-12-20 11:00:00.100'), ',',
                                             tsql.datediff('quarter', '2026-03-31', '2026-04-01'), ',',
                                             tsql.datediff('day', '2026-12-20 23:59:00', '2026-12-21 00:01:00'), ',',
                                             tsql.datediff('year', '2026-01-01', '2025-12-31'), ',',
                                             tsql.datediff('month', '2026-03-31', '2026-02-01')));

    INSERT INTO r SELECT 'fn_customer_orders', concat(count(*), ',', sum(totalamount), ',', sum(linecount)) FROM sales.fncustomerorders(42);
    INSERT INTO r SELECT 'fn_sales_by_month', concat(count(*), ',', sum(ordercount), ',', sum(revenue)) FROM sales.fnsalesbymonth('2026-01-01', '2026-07-01');

    INSERT INTO r SELECT 'top_customers', concat(count(*), ' ', string_agg(concat(customerid, ':', total), ',' ORDER BY total DESC, customerid))
      FROM sales.usp_gettopcustomers(5);

    PERFORM sales.usp_customersummary(42);
    l_cur := 'customer';
    FETCH l_cur INTO l_rec;
    INSERT INTO r VALUES ('customer_summary', concat(l_rec.customerid, ',', l_rec.customercode, ',', l_rec.name, ',', l_rec.segment, ',', l_rec.balance, ',', l_rec.tier));
    CLOSE l_cur;
    l_cur := 'orders';
    l_txt := NULL;
    LOOP
        FETCH l_cur INTO l_rec;
        EXIT WHEN NOT FOUND;
        l_txt := concat_ws(',', l_txt, concat(l_rec.orderid, ':', l_rec.status, ':', l_rec.totalamount));
    END LOOP;
    CLOSE l_cur;
    INSERT INTO r VALUES ('customer_summary_orders', l_txt);

    CALL dbo.usp_countbystatus('SALES', 'ORDER', 'NEW', l_n);
    INSERT INTO r VALUES ('count_by_status_order', l_n::text);
    CALL dbo.usp_countbystatus('Sales', 'Payment', 'REFUNDED', l_n);
    INSERT INTO r VALUES ('count_by_status_payment', l_n::text);

    l_items := ARRAY[(1, 2), (2, 1.5), (3, 3)]::sales.orderitemtype[];
    CALL sales.usp_createorder(20, l_items, 'MOBILE', l_id1);
    INSERT INTO r SELECT 'create_vip', concat(o.orderid, ',', o.status, ',', o.channel, ',', o.totalamount, ',',
                                              (SELECT string_agg(concat(l.lineno, ':', l.productid, ':', l.qty, ':', l.unitprice, ':', l.discountpct, ':', l.linetotal), ';' ORDER BY l.lineno)
                                                 FROM sales.orderline l WHERE l.orderid = o.orderid))
      FROM sales."order" o WHERE o.orderid = l_id1;
    INSERT INTO r SELECT 'create_vip_event', concat(severity, ',', source, ',', message) FROM dbo.eventlog ORDER BY eventid DESC LIMIT 1;

    l_items := ARRAY[(4, 1)]::sales.orderitemtype[];
    CALL sales.usp_createorder(1, l_items, p_orderid => l_id2);
    INSERT INTO r SELECT 'create_retail', concat(orderid, ',', status, ',', channel, ',', totalamount) FROM sales."order" WHERE orderid = l_id2;

    BEGIN
        CALL sales.usp_createorder(30, l_items, p_orderid => l_id);
        INSERT INTO r VALUES ('err_inactive', 'no error');
    EXCEPTION WHEN OTHERS THEN
        INSERT INTO r VALUES ('err_inactive', concat(SQLSTATE, ',', SQLERRM));
    END;

    BEGIN
        CALL sales.usp_createorder(999999, l_items, p_orderid => l_id);
        INSERT INTO r VALUES ('err_missing_customer', 'no error');
    EXCEPTION WHEN OTHERS THEN
        INSERT INTO r VALUES ('err_missing_customer', concat(SQLSTATE, ',', SQLERRM));
    END;

    BEGIN
        CALL sales.usp_createorder(1, ARRAY[]::sales.orderitemtype[], p_orderid => l_id);
        INSERT INTO r VALUES ('err_no_items', 'no error');
    EXCEPTION WHEN OTHERS THEN
        INSERT INTO r VALUES ('err_no_items', concat(SQLSTATE, ',', SQLERRM));
    END;

    SELECT count(*) INTO l_before FROM sales."order";
    BEGIN
        CALL sales.usp_createorder(1, ARRAY[(1, 1), (99999999, 1)]::sales.orderitemtype[], p_orderid => l_id);
        INSERT INTO r VALUES ('err_missing_product', 'no error');
    EXCEPTION WHEN OTHERS THEN
        INSERT INTO r VALUES ('err_missing_product', concat(SQLSTATE, ',', SQLERRM));
    END;
    INSERT INTO r SELECT 'err_missing_product_rows', (count(*) - l_before)::text FROM sales."order";

    CALL sales.usp_createorder(1, ARRAY[(5, 1)]::sales.orderitemtype[], p_orderid => l_id3);
    INSERT INTO r VALUES ('create_after_errors', l_id3::text);

    CALL sales.usp_payorder(l_id1, 'CARD');
    INSERT INTO r SELECT 'pay', concat(o.status, ',', p.method, ',', p.amount, ',', coalesce(p.cardlast4, 'NULL'), ',', p.status)
      FROM sales."order" o JOIN sales.payment p ON p.orderid = o.orderid WHERE o.orderid = l_id1;
    BEGIN
        CALL sales.usp_payorder(l_id1, 'CARD');
        INSERT INTO r VALUES ('pay_again', 'no error');
    EXCEPTION WHEN OTHERS THEN
        INSERT INTO r VALUES ('pay_again', concat(SQLSTATE, ',', SQLERRM));
    END;

    CALL sales.usp_shiporder(l_id1, 1::smallint);
    INSERT INTO r SELECT 'ship', concat((SELECT status FROM sales."order" WHERE orderid = l_id1), ',',
                                        string_agg(concat(productid, ':', qtyonhand), ';' ORDER BY productid))
      FROM inventory.stock WHERE warehouseid = 1 AND productid IN (1, 2, 3);
    BEGIN
        CALL sales.usp_shiporder(l_id1, 1::smallint);
        INSERT INTO r VALUES ('ship_again', 'no error');
    EXCEPTION WHEN OTHERS THEN
        INSERT INTO r VALUES ('ship_again', concat(SQLSTATE, ',', SQLERRM));
    END;

    BEGIN
        UPDATE sales."order" SET status = 'DELIVERED' WHERE orderid = l_id2;
        INSERT INTO r VALUES ('deliver_unshipped', 'no error');
    EXCEPTION WHEN OTHERS THEN
        INSERT INTO r VALUES ('deliver_unshipped', concat(SQLSTATE, ',', SQLERRM));
    END;
    INSERT INTO r SELECT 'deliver_unshipped_state', status FROM sales."order" WHERE orderid = l_id2;

    UPDATE sales."order" SET status = 'DELIVERED' WHERE orderid = l_id1;
    INSERT INTO r SELECT 'deliver_null_note', concat(status, ',', coalesce(note, 'NULL')) FROM sales."order" WHERE orderid = l_id1;

    CALL sales.usp_payorder(l_id3, 'EFT');
    CALL sales.usp_shiporder(l_id3, 2::smallint);
    UPDATE sales."order" SET note = 'Hızlı' WHERE orderid = l_id3;
    UPDATE sales."order" SET status = 'DELIVERED' WHERE orderid = l_id3;
    INSERT INTO r SELECT 'deliver_note', concat(status, ',', replace(note, l_today, 'TODAY')) FROM sales."order" WHERE orderid = l_id3;

    INSERT INTO ids VALUES ('id2', l_id2);
END;
$$;

SELECT v AS id2 FROM ids WHERE k = 'id2' \gset

CALL sales.usp_cancelorder(:id2, 'Müşteri vazgeçti');
INSERT INTO r SELECT 'cancel_new', concat(status, ',', note) FROM sales."order" WHERE orderid = :id2;
INSERT INTO r SELECT 'cancel_new_event', concat(severity, ',', message) FROM (SELECT * FROM dbo.eventlog ORDER BY eventid DESC LIMIT 1) e;

CALL sales.usp_cancelorder(5, 'Stok yok');
INSERT INTO r SELECT 'cancel_paid', concat(o.status, ',', (SELECT string_agg(status, ',') FROM sales.payment WHERE orderid = 5))
  FROM sales."order" o WHERE o.orderid = 5;

SELECT count(*) AS events_before FROM dbo.eventlog \gset
\set ON_ERROR_STOP off
CALL sales.usp_cancelorder(2, 'Geç kaldı');
\set ON_ERROR_STOP on
INSERT INTO r VALUES ('cancel_shipped', :'LAST_ERROR_SQLSTATE' || ',' || :'LAST_ERROR_MESSAGE');
INSERT INTO r SELECT 'cancel_shipped_state', concat(status, ',', coalesce(note, 'NULL')) FROM sales."order" WHERE orderid = 2;
INSERT INTO r SELECT 'cancel_shipped_events', concat(count(*) - :events_before, ',',
                                                     (SELECT concat(severity, ',', message) FROM dbo.eventlog ORDER BY eventid DESC LIMIT 1))
  FROM dbo.eventlog;

DO $$
DECLARE
    l_before bigint;
    l_c integer;
    l_a integer;
BEGIN
    SELECT count(*) INTO l_before FROM dbo.auditlog;
    CALL dbo.usp_recalcbalances('VIP');
    INSERT INTO r SELECT 'recalc_vip', concat((SELECT message FROM dbo.eventlog ORDER BY eventid DESC LIMIT 1), ',',
                                              (SELECT sum(balance) FROM sales.customer WHERE segment = 'VIP'), ',',
                                              count(*) - l_before)
      FROM dbo.auditlog;

    UPDATE sales.customer SET creditlimit = 12345.6789, segment = 'CORP' WHERE customerid = 5;
    INSERT INTO r SELECT 'audit_update', concat(action, ' ', oldvalues, ' ', newvalues) FROM dbo.auditlog WHERE rowkey = '5' ORDER BY auditid DESC LIMIT 1;
    SELECT count(*) INTO l_before FROM dbo.auditlog;
    UPDATE sales.customer SET phone = '05550000000' WHERE customerid = 5;
    INSERT INTO r SELECT 'audit_skip', (count(*) - l_before)::text FROM dbo.auditlog;

    INSERT INTO sales.customer (customercode, name, segment, creditlimit) VALUES ('C-FT-0001', 'Fonksiyon Test', 'RETAIL', 0)
    RETURNING customerid INTO l_c;
    INSERT INTO sales.address (customerid, addresstype, line1, city) VALUES (l_c, 'BILLING', 'Test Sokak', 'Sinop')
    RETURNING addressid INTO l_a;
    INSERT INTO r VALUES ('new_ids', concat(l_c, ',', l_a));
    DELETE FROM sales.customer WHERE customerid = l_c;
    INSERT INTO r SELECT 'delete_cascade', concat((SELECT count(*) FROM sales.address WHERE customerid = l_c), ',',
                                                  string_agg(concat(action, ' ', coalesce(oldvalues, 'NULL'), ' ', coalesce(newvalues, 'NULL')), ' ; ' ORDER BY auditid))
      FROM dbo.auditlog WHERE rowkey = l_c::text;

    BEGIN
        INSERT INTO sales.customer (customercode, name, segment, creditlimit) VALUES ('c0000001', 'Kopya', 'RETAIL', 0);
        INSERT INTO r VALUES ('collation_code_case', 'inserted');
    EXCEPTION WHEN OTHERS THEN
        INSERT INTO r VALUES ('collation_code_case', CASE WHEN SQLSTATE = '23505' THEN 'duplicate' ELSE concat(SQLSTATE, ',', SQLERRM) END);
    END;

    INSERT INTO sales.customer (customercode, name, segment, creditlimit) VALUES ('C-FT-I', 'Büyük I', 'RETAIL', 0);
    BEGIN
        INSERT INTO sales.customer (customercode, name, segment, creditlimit) VALUES ('c-ft-i', 'Küçük i', 'RETAIL', 0);
        INSERT INTO r VALUES ('collation_dotted_i', 'inserted');
    EXCEPTION WHEN OTHERS THEN
        INSERT INTO r VALUES ('collation_dotted_i', CASE WHEN SQLSTATE = '23505' THEN 'duplicate' ELSE concat(SQLSTATE, ',', SQLERRM) END);
    END;
    BEGIN
        INSERT INTO sales.customer (customercode, name, segment, creditlimit) VALUES ('C-FT-İ', 'Noktalı İ', 'RETAIL', 0);
        INSERT INTO r VALUES ('collation_capital_dotted_i', 'inserted');
    EXCEPTION WHEN OTHERS THEN
        INSERT INTO r VALUES ('collation_capital_dotted_i', CASE WHEN SQLSTATE = '23505' THEN 'duplicate' ELSE concat(SQLSTATE, ',', SQLERRM) END);
    END;

    INSERT INTO r SELECT 'email_upper_ascii', count(*)::text FROM sales.customer WHERE email = 'CAGRI.YILMAZ1@EXAMPLE.COM';
    INSERT INTO r SELECT 'email_upper_tr', count(*)::text FROM sales.customer WHERE email = 'CAGRİ.YİLMAZ1@EXAMPLE.COM';

    INSERT INTO hr.employee (employeeid, fullname, hiredate, salary, email) VALUES (9001, 'Test Bir', '2026-01-01', 1000, NULL);
    BEGIN
        INSERT INTO hr.employee (employeeid, fullname, hiredate, salary, email) VALUES (9002, 'Test İki', '2026-01-01', 1000, NULL);
        INSERT INTO r VALUES ('employee_second_null_email', 'inserted');
    EXCEPTION WHEN OTHERS THEN
        INSERT INTO r VALUES ('employee_second_null_email', CASE WHEN SQLSTATE = '23505' THEN 'duplicate' ELSE concat(SQLSTATE, ',', SQLERRM) END);
    END;

    UPDATE sales.vcustomercontact SET email = 'yeni.adres1@example.com', city = 'Sinop' WHERE customerid = 1;
    INSERT INTO r SELECT 'instead_of_update', concat(c.email, ',', a.city)
      FROM sales.customer c JOIN sales.address a ON a.customerid = c.customerid AND a.addresstype = 'BILLING' WHERE c.customerid = 1;

    UPDATE inventory.productprice SET price = 90.1234 WHERE productid = 1;
    INSERT INTO r SELECT 'temporal_update', concat((SELECT price FROM inventory.productprice WHERE productid = 1), ',', count(*), ',',
                                                   (SELECT price FROM inventory.productpricehistory WHERE productid = 1 ORDER BY validto DESC LIMIT 1))
      FROM inventory.productpricehistory WHERE productid = 1;
    DELETE FROM inventory.productprice WHERE productid = 2;
    INSERT INTO r SELECT 'temporal_delete', concat((SELECT count(*) FROM inventory.productprice WHERE productid = 2), ',', count(*), ',',
                                                   (SELECT price FROM inventory.productpricehistory WHERE productid = 2 ORDER BY validto DESC LIMIT 1))
      FROM inventory.productpricehistory WHERE productid = 2;
END;
$$;

SELECT count(*) AS events_before FROM dbo.eventlog \gset
CALL dbo.usp_purgeevents(90);
INSERT INTO r SELECT 'purge', (:events_before - count(*))::text FROM dbo.eventlog;

INSERT INTO r SELECT 'rows_after', concat((SELECT count(*) FROM sales."order"), ',', (SELECT count(*) FROM sales.orderline), ',',
                                          (SELECT count(*) FROM sales.payment), ',', (SELECT count(*) FROM sales.customer), ',',
                                          (SELECT count(*) FROM dbo.auditlog), ',', (SELECT count(*) FROM dbo.eventlog));

SELECT k || '|' || v FROM r ORDER BY k;
