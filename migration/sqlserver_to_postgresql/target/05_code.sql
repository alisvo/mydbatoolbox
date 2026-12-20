\set ON_ERROR_STOP on
SET client_encoding TO 'UTF8';

CREATE SCHEMA IF NOT EXISTS tsql;

CREATE OR REPLACE FUNCTION tsql.datediff(p_part text, p_start timestamp, p_end timestamp)
RETURNS bigint
LANGUAGE sql IMMUTABLE STRICT PARALLEL SAFE
AS $$
    SELECT CASE lower(p_part COLLATE "C")
             WHEN 'year'    THEN (extract(year FROM p_end) - extract(year FROM p_start))::bigint
             WHEN 'quarter' THEN ((extract(year FROM p_end) * 4 + extract(quarter FROM p_end))
                                - (extract(year FROM p_start) * 4 + extract(quarter FROM p_start)))::bigint
             WHEN 'month'   THEN ((extract(year FROM p_end) * 12 + extract(month FROM p_end))
                                - (extract(year FROM p_start) * 12 + extract(month FROM p_start)))::bigint
             WHEN 'day'     THEN (p_end::date - p_start::date)::bigint
             WHEN 'hour'    THEN ((extract(epoch FROM date_trunc('hour', p_end)) - extract(epoch FROM date_trunc('hour', p_start))) / 3600)::bigint
             WHEN 'minute'  THEN ((extract(epoch FROM date_trunc('minute', p_end)) - extract(epoch FROM date_trunc('minute', p_start))) / 60)::bigint
             WHEN 'second'  THEN (extract(epoch FROM date_trunc('second', p_end)) - extract(epoch FROM date_trunc('second', p_start)))::bigint
           END
$$;

CREATE OR REPLACE FUNCTION tsql.eomonth(p_date timestamp)
RETURNS date
LANGUAGE sql IMMUTABLE STRICT PARALLEL SAFE
AS $$ SELECT (date_trunc('month', p_date) + interval '1 month - 1 day')::date $$;

CREATE OR REPLACE FUNCTION tsql.weekday(p_date timestamp)
RETURNS integer
LANGUAGE sql IMMUTABLE STRICT PARALLEL SAFE
AS $$ SELECT extract(dow FROM p_date)::integer + 1 $$;

CREATE OR REPLACE FUNCTION dbo.fncustomertier(p_balance numeric)
RETURNS varchar
LANGUAGE sql IMMUTABLE PARALLEL SAFE
AS $$
    SELECT CASE
             WHEN p_balance IS NULL    THEN 'UNKNOWN'
             WHEN p_balance >= 100000  THEN 'GOLD'
             WHEN p_balance >= 10000   THEN 'SILVER'
             ELSE 'BRONZE'
           END
$$;

CREATE OR REPLACE FUNCTION dbo.fnworkdays(p_from date, p_to date)
RETURNS integer
LANGUAGE sql STABLE
AS $$
    SELECT count(*)::integer
      FROM generate_series(p_from, p_to, interval '1 day') d
     WHERE extract(isodow FROM d) < 6
$$;

CREATE OR REPLACE FUNCTION dbo.fnformatamount(p_amount numeric, p_currency char(3) DEFAULT 'TRY')
RETURNS varchar
LANGUAGE sql IMMUTABLE
AS $$
    SELECT translate(to_char(round(p_amount, 2), 'FM999,999,999,999,990.00'), ',.', '.,') || ' ' || p_currency
$$;

CREATE OR REPLACE FUNCTION dbo.fnmaskemail(p_email varchar)
RETURNS varchar
LANGUAGE sql IMMUTABLE
AS $$
    SELECT CASE WHEN p_email IS NULL OR strpos(p_email, '@') = 0 THEN p_email
                ELSE left(p_email, 1) || '***' || substr(p_email, strpos(p_email, '@'))
           END
$$;

CREATE OR REPLACE FUNCTION dbo.fnperiodreport(p_d timestamp)
RETURNS varchar
LANGUAGE sql IMMUTABLE
AS $$
    SELECT to_char(p_d, 'YYYY-MM')
           || ' | ay sonu '    || to_char(tsql.eomonth(p_d), 'DD.MM.YYYY')
           || ' | 1 ay sonra ' || to_char(p_d + interval '1 month', 'DD.MM.YYYY')
           || ' | yıl farkı '  || tsql.datediff('year', '2025-12-31 23:59:59', p_d)
           || ' | ay farkı '   || tsql.datediff('month', '2025-01-31', p_d)
           || ' | hafta günü ' || tsql.weekday(p_d)
$$;

CREATE OR REPLACE FUNCTION sales.fncustomerorders(p_customerid integer)
RETURNS TABLE (orderid bigint, orderdate timestamp(3), status varchar, totalamount numeric, linecount bigint)
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = sales, pg_temp
AS $$
    SELECT o.orderid, o.orderdate, o.status, o.totalamount,
           (SELECT count(*) FROM sales.orderline l WHERE l.orderid = o.orderid)
      FROM sales."order" o
     WHERE o.customerid = p_customerid
$$;

CREATE OR REPLACE FUNCTION sales.fnsalesbymonth(p_from timestamp, p_to timestamp)
RETURNS TABLE (salesmonth date, ordercount integer, revenue numeric(18, 2))
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = sales, pg_temp
AS $$
    SELECT date_trunc('month', orderdate)::date, count(*)::integer, sum(totalamount)::numeric(18, 2)
      FROM sales."order"
     WHERE orderdate >= p_from AND orderdate < p_to AND status <> 'CANCELLED'
     GROUP BY 1
$$;

CREATE OR REPLACE PROCEDURE dbo.usp_logevent(p_severity varchar, p_source varchar, p_message varchar)
LANGUAGE plpgsql
AS $$
BEGIN
    INSERT INTO dbo.eventlog (severity, source, message) VALUES (p_severity, p_source, left('EXCO: ' || p_message, 4000));
END;
$$;

CREATE OR REPLACE PROCEDURE sales.usp_createorder(p_customerid integer,
                                                  p_items      sales.orderitemtype[],
                                                  p_channel    varchar DEFAULT 'WEB',
                                                  INOUT p_orderid bigint DEFAULT NULL)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = sales, pg_temp
AS $$
DECLARE
    l_isactive boolean;
    l_segment  varchar(10);
    l_rows     integer;
BEGIN
    SELECT isactive, segment INTO l_isactive, l_segment FROM sales.customer WHERE customerid = p_customerid;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Müşteri bulunamadı' USING ERRCODE = '50011';
    END IF;
    IF NOT l_isactive THEN
        RAISE EXCEPTION 'Müşteri pasif' USING ERRCODE = '50010';
    END IF;
    IF coalesce(cardinality(p_items), 0) = 0 THEN
        RAISE EXCEPTION 'Sipariş satırı yok' USING ERRCODE = '50012';
    END IF;

    INSERT INTO sales."order" (customerid, orderdate, status, channel)
    VALUES (p_customerid, localtimestamp(3), 'NEW', p_channel)
    RETURNING orderid INTO p_orderid;

    INSERT INTO sales.orderline (orderid, lineno, productid, qty, unitprice, discountpct)
    SELECT p_orderid, row_number() OVER (ORDER BY i.productid), p.productid, i.qty, p.unitprice,
           CASE WHEN l_segment = 'VIP' THEN 10 ELSE 0 END
      FROM unnest(p_items) i
      JOIN inventory.product p ON p.productid = i.productid;
    GET DIAGNOSTICS l_rows = ROW_COUNT;

    IF l_rows <> cardinality(p_items) THEN
        RAISE EXCEPTION 'Ürün yok' USING ERRCODE = '50013';
    END IF;

    CALL dbo.usp_logevent('INFO', 'Sales.usp_CreateOrder', 'Sipariş oluşturuldu');
END;
$$;

CREATE OR REPLACE PROCEDURE sales.usp_payorder(p_orderid bigint, p_method varchar)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = sales, pg_temp
AS $$
DECLARE
    l_amount numeric(14, 2);
BEGIN
    UPDATE sales."order" SET status = 'PAID'
     WHERE orderid = p_orderid AND status = 'NEW'
    RETURNING totalamount INTO l_amount;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Ödenemez' USING ERRCODE = '50016';
    END IF;

    INSERT INTO sales.payment (orderid, method, amount, paidat, cardlast4)
    VALUES (p_orderid, p_method, l_amount, localtimestamp(3), CASE WHEN p_method = 'CARD' THEN '4242' END);
END;
$$;

CREATE OR REPLACE PROCEDURE sales.usp_shiporder(p_orderid bigint, p_warehouseid smallint)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = sales, pg_temp
AS $$
BEGIN
    UPDATE sales."order" SET status = 'SHIPPED', shipts = current_timestamp
     WHERE orderid = p_orderid AND status = 'PAID';

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Sipariş kargolanamaz' USING ERRCODE = '50014';
    END IF;

    MERGE INTO inventory.stock s
    USING (SELECT p_warehouseid AS warehouseid, productid, sum(qty) AS qty
             FROM sales.orderline WHERE orderid = p_orderid GROUP BY productid) x
       ON s.warehouseid = x.warehouseid AND s.productid = x.productid
     WHEN MATCHED THEN UPDATE SET qtyonhand = s.qtyonhand - x.qty
     WHEN NOT MATCHED THEN INSERT (warehouseid, productid, qtyonhand) VALUES (x.warehouseid, x.productid, -x.qty);
END;
$$;

CREATE OR REPLACE PROCEDURE sales.usp_cancelorder(p_orderid bigint, p_reason varchar)
LANGUAGE plpgsql
AS $$
BEGIN
    UPDATE sales."order"
       SET status = 'CANCELLED',
           note   = left(coalesce(note, '') || ' İptal: ' || p_reason, 4000)
     WHERE orderid = p_orderid AND status IN ('NEW', 'PAID');

    IF NOT FOUND THEN
        ROLLBACK;
        INSERT INTO dbo.eventlog (severity, source, message)
        VALUES ('WARN', 'Sales.usp_CancelOrder', 'EXCO: İptal edilemedi: ' || p_orderid);
        COMMIT;
        RAISE EXCEPTION 'İptal edilemez: %', p_orderid USING ERRCODE = '50000';
    END IF;

    UPDATE sales.payment SET status = 'REFUNDED' WHERE orderid = p_orderid;
    INSERT INTO dbo.eventlog (severity, source, message)
    VALUES ('INFO', 'Sales.usp_CancelOrder', 'EXCO: İptal edildi: ' || p_orderid || ' (' || p_reason || ')');
END;
$$;

CREATE OR REPLACE FUNCTION sales.usp_gettopcustomers(p_n integer DEFAULT 10)
RETURNS TABLE (customerid integer, name varchar, total numeric)
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = sales, pg_temp
AS $$
    SELECT c.customerid, c.name, sum(o.totalamount) AS total
      FROM sales.customer c
      JOIN sales."order" o ON o.customerid = c.customerid
     WHERE o.status <> 'CANCELLED'
     GROUP BY c.customerid, c.name
     ORDER BY total DESC
     FETCH FIRST p_n ROWS WITH TIES
$$;

CREATE OR REPLACE FUNCTION sales.usp_customersummary(p_customerid integer)
RETURNS SETOF refcursor
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = sales, pg_temp
AS $$
DECLARE
    c_customer refcursor := 'customer';
    c_orders   refcursor := 'orders';
BEGIN
    OPEN c_customer FOR
        SELECT customerid, customercode, name, segment, balance, dbo.fncustomertier(balance) AS tier
          FROM sales.customer WHERE customerid = p_customerid;
    RETURN NEXT c_customer;
    OPEN c_orders FOR
        SELECT orderid, orderdate, status, totalamount
          FROM sales."order" WHERE customerid = p_customerid
         ORDER BY orderdate DESC, orderid DESC
         LIMIT 5;
    RETURN NEXT c_orders;
END;
$$;

CREATE OR REPLACE PROCEDURE dbo.usp_countbystatus(p_schema varchar, p_table varchar, p_status varchar, INOUT p_count bigint DEFAULT NULL)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = dbo, pg_temp
AS $$
BEGIN
    EXECUTE format('SELECT count(*) FROM %I.%I WHERE status = $1', lower(p_schema COLLATE "C"), lower(p_table COLLATE "C"))
       INTO p_count
      USING p_status;
END;
$$;

CREATE OR REPLACE PROCEDURE dbo.usp_recalcbalances(p_segment varchar DEFAULT NULL)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = dbo, pg_temp
AS $$
DECLARE
    l_count integer;
BEGIN
    UPDATE sales.customer c
       SET balance = (SELECT coalesce(sum(o.totalamount), 0) FROM sales."order" o
                       WHERE o.customerid = c.customerid AND o.status IN ('SHIPPED', 'DELIVERED')),
           updatedat = localtimestamp
     WHERE c.segment = coalesce(p_segment, c.segment) AND c.isactive;
    GET DIAGNOSTICS l_count = ROW_COUNT;
    CALL dbo.usp_logevent('INFO', 'dbo.usp_RecalcBalances', l_count || ' müşteri güncellendi');
END;
$$;

CREATE OR REPLACE PROCEDURE dbo.usp_purgeevents(p_days integer DEFAULT 90)
LANGUAGE plpgsql
AS $$
DECLARE
    l_deleted integer;
    l_total   integer := 0;
BEGIN
    LOOP
        DELETE FROM dbo.eventlog
         WHERE ctid IN (SELECT ctid FROM dbo.eventlog
                         WHERE eventtime < (now() AT TIME ZONE 'UTC') - make_interval(days => p_days)
                         LIMIT 1000);
        GET DIAGNOSTICS l_deleted = ROW_COUNT;
        EXIT WHEN l_deleted = 0;
        l_total := l_total + l_deleted;
        COMMIT;
    END LOOP;
    RAISE NOTICE '% olay silindi', l_total;
END;
$$;

CREATE OR REPLACE FUNCTION sales.trg_customer_audit()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = sales, pg_temp
AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        INSERT INTO dbo.auditlog (tablename, action, rowkey, oldvalues, newvalues)
        SELECT 'Sales.Customer', 'I', n.customerid::text, NULL,
               json_strip_nulls(json_build_object('segment', n.segment, 'balance', n.balance, 'credit_limit', n.creditlimit, 'is_active', n.isactive))::text
          FROM new_rows n;
    ELSIF TG_OP = 'DELETE' THEN
        INSERT INTO dbo.auditlog (tablename, action, rowkey, oldvalues, newvalues)
        SELECT 'Sales.Customer', 'D', o.customerid::text,
               json_strip_nulls(json_build_object('segment', o.segment, 'balance', o.balance, 'credit_limit', o.creditlimit, 'is_active', o.isactive))::text, NULL
          FROM old_rows o;
    ELSE
        INSERT INTO dbo.auditlog (tablename, action, rowkey, oldvalues, newvalues)
        SELECT 'Sales.Customer', 'U', n.customerid::text,
               json_strip_nulls(json_build_object('segment', o.segment, 'balance', o.balance, 'credit_limit', o.creditlimit, 'is_active', o.isactive))::text,
               json_strip_nulls(json_build_object('segment', n.segment, 'balance', n.balance, 'credit_limit', n.creditlimit, 'is_active', n.isactive))::text
          FROM new_rows n
          JOIN old_rows o ON o.customerid = n.customerid;
    END IF;
    RETURN NULL;
END;
$$;

CREATE TRIGGER trg_customer_audit_i AFTER INSERT ON sales.customer
REFERENCING NEW TABLE AS new_rows FOR EACH STATEMENT EXECUTE FUNCTION sales.trg_customer_audit();
CREATE TRIGGER trg_customer_audit_d AFTER DELETE ON sales.customer
REFERENCING OLD TABLE AS old_rows FOR EACH STATEMENT EXECUTE FUNCTION sales.trg_customer_audit();

CREATE OR REPLACE FUNCTION sales.trg_customer_audit_u()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = sales, pg_temp
AS $$
BEGIN
    INSERT INTO dbo.auditlog (tablename, action, rowkey, oldvalues, newvalues)
    VALUES ('Sales.Customer', 'U', NEW.customerid::text,
            json_strip_nulls(json_build_object('segment', OLD.segment, 'balance', OLD.balance, 'credit_limit', OLD.creditlimit, 'is_active', OLD.isactive))::text,
            json_strip_nulls(json_build_object('segment', NEW.segment, 'balance', NEW.balance, 'credit_limit', NEW.creditlimit, 'is_active', NEW.isactive))::text);
    RETURN NULL;
END;
$$;

CREATE TRIGGER trg_customer_audit_u AFTER UPDATE OF balance, segment, creditlimit, isactive ON sales.customer
FOR EACH ROW EXECUTE FUNCTION sales.trg_customer_audit_u();

CREATE OR REPLACE FUNCTION sales.trg_orderline_total()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = sales, pg_temp
AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        UPDATE sales."order" o
           SET totalamount = coalesce((SELECT round(sum(l.linetotal), 2) FROM sales.orderline l WHERE l.orderid = o.orderid), 0)
         WHERE o.orderid IN (SELECT orderid FROM new_rows);
    ELSIF TG_OP = 'DELETE' THEN
        UPDATE sales."order" o
           SET totalamount = coalesce((SELECT round(sum(l.linetotal), 2) FROM sales.orderline l WHERE l.orderid = o.orderid), 0)
         WHERE o.orderid IN (SELECT orderid FROM old_rows);
    ELSE
        UPDATE sales."order" o
           SET totalamount = coalesce((SELECT round(sum(l.linetotal), 2) FROM sales.orderline l WHERE l.orderid = o.orderid), 0)
         WHERE o.orderid IN (SELECT orderid FROM new_rows UNION SELECT orderid FROM old_rows);
    END IF;
    RETURN NULL;
END;
$$;

CREATE TRIGGER trg_orderline_total_i AFTER INSERT ON sales.orderline
REFERENCING NEW TABLE AS new_rows FOR EACH STATEMENT EXECUTE FUNCTION sales.trg_orderline_total();
CREATE TRIGGER trg_orderline_total_u AFTER UPDATE ON sales.orderline
REFERENCING OLD TABLE AS old_rows NEW TABLE AS new_rows FOR EACH STATEMENT EXECUTE FUNCTION sales.trg_orderline_total();
CREATE TRIGGER trg_orderline_total_d AFTER DELETE ON sales.orderline
REFERENCING OLD TABLE AS old_rows FOR EACH STATEMENT EXECUTE FUNCTION sales.trg_orderline_total();

CREATE OR REPLACE FUNCTION sales.trg_order_delivered()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = sales, pg_temp
AS $$
BEGIN
    IF OLD.status NOT IN ('SHIPPED', 'DELIVERED') THEN
        RAISE EXCEPTION 'Teslim için önce kargolanmalı' USING ERRCODE = '50020';
    END IF;
    NEW.note := left(NEW.note || ' Teslim: ' || to_char(localtimestamp, 'DD.MM.YYYY'), 4000);
    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_order_delivered BEFORE UPDATE OF status ON sales."order"
FOR EACH ROW WHEN (NEW.status = 'DELIVERED' AND OLD.status <> 'DELIVERED')
EXECUTE FUNCTION sales.trg_order_delivered();

CREATE OR REPLACE FUNCTION inventory.trg_productprice_history()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = inventory, pg_temp
AS $$
DECLARE
    l_now timestamp(3) := now() AT TIME ZONE 'UTC';
BEGIN
    INSERT INTO inventory.productpricehistory (productid, price, validfrom, validto)
    VALUES (OLD.productid, OLD.price, OLD.validfrom, l_now);
    IF TG_OP = 'UPDATE' THEN
        NEW.validfrom := l_now;
        NEW.validto   := '9999-12-31 23:59:59.999';
        RETURN NEW;
    END IF;
    RETURN OLD;
END;
$$;

CREATE TRIGGER trg_productprice_history BEFORE UPDATE OR DELETE ON inventory.productprice
FOR EACH ROW EXECUTE FUNCTION inventory.trg_productprice_history();
