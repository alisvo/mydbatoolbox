\set ON_ERROR_STOP on
SET client_encoding TO 'UTF8';

CREATE SCHEMA IF NOT EXISTS oracompat AUTHORIZATION exco;
CREATE SCHEMA IF NOT EXISTS pkg_util   AUTHORIZATION exco;
CREATE SCHEMA IF NOT EXISTS pkg_order  AUTHORIZATION exco;
CREATE SCHEMA IF NOT EXISTS pkg_report AUTHORIZATION exco;

SET search_path = exco, public;

CREATE OR REPLACE FUNCTION oracompat.last_day(p_date timestamp)
RETURNS timestamp
LANGUAGE sql IMMUTABLE STRICT PARALLEL SAFE
AS $$
    SELECT (date_trunc('month', p_date) + interval '1 month - 1 day')::date + p_date::time
$$;

CREATE OR REPLACE FUNCTION oracompat.add_months(p_date timestamp, p_months integer)
RETURNS timestamp
LANGUAGE sql IMMUTABLE STRICT PARALLEL SAFE
AS $$
    SELECT CASE
             WHEN p_date::date = oracompat.last_day(p_date)::date
               THEN oracompat.last_day(date_trunc('month', p_date) + make_interval(months => p_months)) :: date + p_date::time
             ELSE p_date + make_interval(months => p_months)
           END
$$;

CREATE OR REPLACE FUNCTION oracompat.months_between(p_date1 timestamp, p_date2 timestamp)
RETURNS numeric
LANGUAGE sql IMMUTABLE STRICT PARALLEL SAFE
AS $$
    SELECT CASE
             WHEN extract(day from p_date1) = extract(day from p_date2)
               OR (p_date1::date = oracompat.last_day(p_date1)::date AND p_date2::date = oracompat.last_day(p_date2)::date)
               THEN ((extract(year from p_date1) - extract(year from p_date2)) * 12
                     + extract(month from p_date1) - extract(month from p_date2))::numeric
             ELSE ((extract(year from p_date1) - extract(year from p_date2)) * 12
                   + extract(month from p_date1) - extract(month from p_date2))::numeric
                  + (extract(epoch from (p_date1 - date_trunc('month', p_date1)))
                     - extract(epoch from (p_date2 - date_trunc('month', p_date2)))) / (31 * 86400)
           END
$$;

CREATE OR REPLACE FUNCTION f_customer_tier(p_balance numeric)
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

CREATE OR REPLACE FUNCTION f_workdays(p_from timestamp, p_to timestamp)
RETURNS numeric
LANGUAGE sql STABLE
AS $$
    SELECT count(*)::numeric
      FROM generate_series(p_from::date, p_to::date, interval '1 day') d
     WHERE extract(isodow from d) < 6
$$;

CREATE OR REPLACE FUNCTION pkg_util.c_app_name()
RETURNS varchar
LANGUAGE sql IMMUTABLE
AS $$ SELECT 'EXCO'::varchar $$;

CREATE OR REPLACE PROCEDURE pkg_util.log_event_local(p_severity varchar, p_source varchar, p_message varchar)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = exco, pg_temp
AS $$
BEGIN
    INSERT INTO event_log (severity, source, message)
    VALUES (p_severity, p_source, substr(pkg_util.c_app_name() || ': ' || p_message, 1, 4000));
END;
$$;

CREATE OR REPLACE PROCEDURE pkg_util.log_event(p_severity varchar, p_source varchar, p_message varchar)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = exco, public, pg_temp
AS $$
BEGIN
    PERFORM public.dblink_exec('exco_loopback',
        format('CALL pkg_util.log_event_local(%L, %L, %L)', p_severity, p_source, p_message));
END;
$$;

CREATE OR REPLACE FUNCTION pkg_util.format_amount(p_amount numeric, p_currency varchar DEFAULT 'TRY')
RETURNS varchar
LANGUAGE sql IMMUTABLE
AS $$
    SELECT CASE WHEN p_amount IS NULL THEN NULL
                ELSE translate(to_char(p_amount, 'FM999,999,999,990.00'), ',.', '.,') || ' ' || p_currency
           END
$$;

CREATE OR REPLACE FUNCTION pkg_util.mask_email(p_email varchar)
RETURNS varchar
LANGUAGE sql IMMUTABLE
AS $$
    SELECT CASE WHEN p_email IS NULL OR strpos(p_email, '@') = 0 THEN p_email
                ELSE substr(p_email, 1, 1) || '***' || substr(p_email, strpos(p_email, '@'))
           END
$$;

CREATE OR REPLACE FUNCTION pkg_util.clob_summary(p_text text, p_len integer DEFAULT 50)
RETURNS varchar
LANGUAGE sql IMMUTABLE
AS $$
    SELECT CASE WHEN p_text IS NULL THEN NULL
                ELSE substr(p_text, 1, p_len) || CASE WHEN length(p_text) > p_len THEN '...' ELSE '' END
           END
$$;

CREATE OR REPLACE FUNCTION pkg_util.month_report(p_date timestamp)
RETURNS varchar
LANGUAGE sql IMMUTABLE
AS $$
    SELECT to_char(date_trunc('month', p_date), 'YYYY-MM')
           || ' | son gün '    || to_char(oracompat.last_day(p_date), 'DD.MM.YYYY')
           || ' | 3 ay sonra ' || to_char(oracompat.add_months(p_date, 3), 'DD.MM.YYYY')
           || ' | 2024-01-31''den bu yana ' || trunc(oracompat.months_between(p_date, timestamp '2024-01-31')) || ' ay'
$$;

CREATE TYPE pkg_order.t_item AS (
    product_id bigint,
    qty        numeric(10,3)
);

CREATE OR REPLACE FUNCTION pkg_order.g_last_order_id()
RETURNS bigint
LANGUAGE sql STABLE
AS $$ SELECT nullif(current_setting('pkg_order.g_last_order_id', true), '')::bigint $$;

CREATE OR REPLACE FUNCTION pkg_order.create_order(p_customer_id bigint,
                                                  p_items       pkg_order.t_item[],
                                                  p_channel     varchar DEFAULT 'WEB')
RETURNS bigint
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = exco, pg_temp
AS $$
DECLARE
    l_cust     customers%ROWTYPE;
    l_order_id orders.order_id%TYPE;
    l_rows     integer;
BEGIN
    SELECT * INTO l_cust FROM customers WHERE customer_id = p_customer_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Müşteri bulunamadı: %', p_customer_id USING ERRCODE = '45011';
    END IF;

    IF l_cust.is_active = 0 THEN
        RAISE EXCEPTION 'Müşteri pasif: %', p_customer_id USING ERRCODE = '45010';
    END IF;
    IF coalesce(cardinality(p_items), 0) = 0 THEN
        RAISE EXCEPTION 'Sipariş satırı yok' USING ERRCODE = '45012';
    END IF;

    INSERT INTO orders (customer_id, order_date, status, channel)
    VALUES (p_customer_id, localtimestamp(0), 'NEW', p_channel)
    RETURNING order_id INTO l_order_id;

    FOR i IN 1 .. cardinality(p_items) LOOP
        INSERT INTO order_items (order_id, line_no, product_id, qty, unit_price, discount_pct)
        SELECT l_order_id, i, p.product_id, p_items[i].qty, p.unit_price,
               CASE WHEN l_cust.segment = 'VIP' THEN 10 ELSE 0 END
          FROM products p
         WHERE p.product_id = p_items[i].product_id;

        GET DIAGNOSTICS l_rows = ROW_COUNT;
        IF l_rows = 0 THEN
            RAISE EXCEPTION 'Ürün yok: %', p_items[i].product_id USING ERRCODE = '45013';
        END IF;
    END LOOP;

    PERFORM set_config('pkg_order.g_last_order_id', l_order_id::text, false);
    CALL pkg_util.log_event('INFO', 'pkg_order.create_order', 'Sipariş ' || l_order_id || ' oluşturuldu');
    RETURN l_order_id;
END;
$$;

CREATE OR REPLACE PROCEDURE pkg_order.pay_order(p_order_id bigint, p_method varchar)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = exco, pg_temp
AS $$
DECLARE
    l_total orders.total_amount%TYPE;
BEGIN
    UPDATE orders SET status = 'PAID'
     WHERE order_id = p_order_id AND status = 'NEW'
    RETURNING total_amount INTO l_total;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Ödenemez: %', p_order_id USING ERRCODE = '45016';
    END IF;

    INSERT INTO payments (order_id, method, amount, paid_at, card_last4)
    VALUES (p_order_id, p_method, l_total, localtimestamp(3), CASE WHEN p_method = 'CARD' THEN '4242' END);
END;
$$;

CREATE OR REPLACE PROCEDURE pkg_order.ship_order(p_order_id bigint, p_warehouse_id smallint)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = exco, pg_temp
AS $$
BEGIN
    UPDATE orders SET status = 'SHIPPED', ship_ts = current_timestamp
     WHERE order_id = p_order_id AND status = 'PAID';

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Sipariş kargolanamaz: %', p_order_id USING ERRCODE = '45014';
    END IF;

    MERGE INTO stock s
    USING (SELECT p_warehouse_id AS warehouse_id, i.product_id, sum(i.qty) AS qty
             FROM order_items i
            WHERE i.order_id = p_order_id
            GROUP BY i.product_id) x
       ON s.warehouse_id = x.warehouse_id AND s.product_id = x.product_id
     WHEN MATCHED THEN UPDATE SET qty_on_hand = s.qty_on_hand - x.qty
     WHEN NOT MATCHED THEN INSERT (warehouse_id, product_id, qty_on_hand) VALUES (x.warehouse_id, x.product_id, -x.qty);
END;
$$;

CREATE OR REPLACE PROCEDURE pkg_order.cancel_order(p_order_id bigint, p_reason varchar)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = exco, pg_temp
AS $$
BEGIN
    UPDATE orders
       SET status = 'CANCELLED',
           note   = substr(concat(note, ' İptal: ', p_reason), 1, 4000)
     WHERE order_id = p_order_id
       AND status IN ('NEW', 'PAID');

    IF NOT FOUND THEN
        CALL pkg_util.log_event('WARN', 'pkg_order.cancel_order', 'İptal edilemedi: ' || p_order_id);
        RAISE EXCEPTION 'İptal edilemez: %', p_order_id USING ERRCODE = '45015';
    END IF;

    UPDATE payments SET status = 'REFUNDED' WHERE order_id = p_order_id;
    CALL pkg_util.log_event('INFO', 'pkg_order.cancel_order', 'İptal edildi: ' || p_order_id || ' (' || p_reason || ')');
END;
$$;

CREATE OR REPLACE FUNCTION pkg_order.order_total(p_order_id bigint)
RETURNS numeric
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = exco, pg_temp
AS $$
    SELECT coalesce(sum(line_total), 0) FROM order_items WHERE order_id = p_order_id
$$;

CREATE OR REPLACE FUNCTION pkg_report.sales_by_month(p_from timestamp, p_to timestamp)
RETURNS TABLE (sales_month timestamp, order_count bigint, revenue numeric)
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = exco, pg_temp
AS $$
    SELECT date_trunc('month', order_date), count(*), sum(total_amount)
      FROM orders
     WHERE order_date >= p_from AND order_date < p_to
       AND status <> 'CANCELLED'
     GROUP BY 1
     ORDER BY 1
$$;

CREATE OR REPLACE FUNCTION pkg_report.top_customers(p_n integer)
RETURNS refcursor
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = exco, pg_temp
AS $$
DECLARE
    l_rc refcursor;
BEGIN
    OPEN l_rc FOR
        SELECT customer_id, name, total, rnk
          FROM (SELECT c.customer_id, c.name, sum(o.total_amount) AS total,
                       rank() OVER (ORDER BY sum(o.total_amount) DESC) AS rnk
                  FROM customers c
                  JOIN orders o ON o.customer_id = c.customer_id
                 WHERE o.status <> 'CANCELLED'
                 GROUP BY c.customer_id, c.name) t
         WHERE rnk <= p_n
         ORDER BY rnk, customer_id;
    RETURN l_rc;
END;
$$;

CREATE OR REPLACE FUNCTION pkg_report.category_path(p_category_id integer)
RETURNS varchar
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = exco, pg_temp
AS $$
    WITH RECURSIVE up AS (
        SELECT category_id, parent_id, name, 1 AS lvl
          FROM categories
         WHERE category_id = p_category_id
        UNION ALL
        SELECT c.category_id, c.parent_id, c.name, up.lvl + 1
          FROM categories c
          JOIN up ON c.category_id = up.parent_id
    )
    SELECT string_agg(name, ' > ' ORDER BY lvl DESC) FROM up
$$;

CREATE OR REPLACE FUNCTION pkg_report.count_by_status(p_table varchar, p_status varchar)
RETURNS bigint
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = exco, pg_temp
AS $$
DECLARE
    l_count bigint;
BEGIN
    EXECUTE format('SELECT count(*) FROM %I WHERE status = $1', lower(p_table))
       INTO l_count
      USING p_status;
    RETURN l_count;
END;
$$;

CREATE OR REPLACE PROCEDURE pkg_report.print_org_chart(p_root integer DEFAULT 1)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = exco, pg_temp
AS $$
DECLARE
    r record;
BEGIN
    FOR r IN
        WITH RECURSIVE tree AS (
            SELECT employee_id, full_name, job_title, 1 AS lvl, ARRAY[employee_id] AS path
              FROM employees
             WHERE employee_id = p_root
            UNION ALL
            SELECT e.employee_id, e.full_name, e.job_title, t.lvl + 1, t.path || e.employee_id
              FROM employees e
              JOIN tree t ON e.manager_id = t.employee_id
             WHERE t.lvl < 3
        )
        SELECT lpad(' ', (lvl - 1) * 2) || full_name || ' (' || job_title || ')' AS line
          FROM tree
         ORDER BY path
    LOOP
        RAISE NOTICE '%', r.line;
    END LOOP;
END;
$$;

CREATE OR REPLACE PROCEDURE p_recalc_balances(p_segment varchar DEFAULT NULL)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = exco, pg_temp
AS $$
DECLARE
    l_count integer;
BEGIN
    UPDATE customers c
       SET balance = (SELECT coalesce(sum(o.total_amount), 0)
                        FROM orders o
                       WHERE o.customer_id = c.customer_id
                         AND o.status IN ('SHIPPED', 'DELIVERED')),
           updated_at = localtimestamp
     WHERE c.segment = coalesce(p_segment, c.segment)
       AND c.is_active = 1;
    GET DIAGNOSTICS l_count = ROW_COUNT;
    CALL pkg_util.log_event('INFO', 'p_recalc_balances', l_count || ' müşteri güncellendi');
END;
$$;

CREATE OR REPLACE PROCEDURE p_purge_old_events(p_days integer DEFAULT 90)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = exco, pg_temp
AS $$
DECLARE
    l_count integer;
BEGIN
    DELETE FROM event_log WHERE event_time < localtimestamp - make_interval(days => p_days);
    GET DIAGNOSTICS l_count = ROW_COUNT;
    RAISE NOTICE '% olay silindi', l_count;
END;
$$;

CREATE OR REPLACE FUNCTION trg_products_bi()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = exco, pg_temp
AS $$
BEGIN
    IF TG_OP = 'INSERT' AND NEW.product_id IS NULL THEN
        NEW.product_id := nextval('product_seq');
    END IF;
    IF TG_OP = 'UPDATE' THEN
        NEW.updated_at := localtimestamp(0);
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_products_bi
BEFORE INSERT OR UPDATE ON products
FOR EACH ROW EXECUTE FUNCTION trg_products_bi();

CREATE OR REPLACE FUNCTION trg_customers_aud()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = exco, pg_temp
AS $$
DECLARE
    l_old text;
    l_new text;
BEGIN
    IF TG_OP <> 'INSERT' THEN
        l_old := json_build_object('segment', OLD.segment, 'balance', OLD.balance,
                                   'credit_limit', OLD.credit_limit, 'is_active', OLD.is_active)::text;
    END IF;
    IF TG_OP <> 'DELETE' THEN
        l_new := json_build_object('segment', NEW.segment, 'balance', NEW.balance,
                                   'credit_limit', NEW.credit_limit, 'is_active', NEW.is_active)::text;
    END IF;

    INSERT INTO audit_log (table_name, action, row_key, old_values, new_values)
    VALUES ('CUSTOMERS', left(TG_OP, 1), coalesce(NEW.customer_id, OLD.customer_id)::text, l_old, l_new);
    RETURN NULL;
END;
$$;

CREATE TRIGGER trg_customers_aud_id
AFTER INSERT OR DELETE ON customers
FOR EACH ROW EXECUTE FUNCTION trg_customers_aud();

CREATE TRIGGER trg_customers_aud_u
AFTER UPDATE OF balance, segment, credit_limit, is_active ON customers
FOR EACH ROW EXECUTE FUNCTION trg_customers_aud();

CREATE OR REPLACE FUNCTION trg_order_items_total()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = exco, pg_temp
AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        UPDATE orders o
           SET total_amount = (SELECT coalesce(round(sum(i.line_total), 2), 0) FROM order_items i WHERE i.order_id = o.order_id)
         WHERE o.order_id IN (SELECT order_id FROM new_rows);
    ELSIF TG_OP = 'DELETE' THEN
        UPDATE orders o
           SET total_amount = (SELECT coalesce(round(sum(i.line_total), 2), 0) FROM order_items i WHERE i.order_id = o.order_id)
         WHERE o.order_id IN (SELECT order_id FROM old_rows);
    ELSE
        UPDATE orders o
           SET total_amount = (SELECT coalesce(round(sum(i.line_total), 2), 0) FROM order_items i WHERE i.order_id = o.order_id)
         WHERE o.order_id IN (SELECT order_id FROM new_rows UNION SELECT order_id FROM old_rows);
    END IF;
    RETURN NULL;
END;
$$;

CREATE TRIGGER trg_order_items_total_i
AFTER INSERT ON order_items
REFERENCING NEW TABLE AS new_rows
FOR EACH STATEMENT EXECUTE FUNCTION trg_order_items_total();

CREATE TRIGGER trg_order_items_total_u
AFTER UPDATE ON order_items
REFERENCING OLD TABLE AS old_rows NEW TABLE AS new_rows
FOR EACH STATEMENT EXECUTE FUNCTION trg_order_items_total();

CREATE TRIGGER trg_order_items_total_d
AFTER DELETE ON order_items
REFERENCING OLD TABLE AS old_rows
FOR EACH STATEMENT EXECUTE FUNCTION trg_order_items_total();

CREATE OR REPLACE FUNCTION trg_orders_delivered()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = exco, pg_temp
AS $$
BEGIN
    IF OLD.status <> 'SHIPPED' THEN
        RAISE EXCEPTION 'Teslim için önce kargolanmalı: %', OLD.order_id USING ERRCODE = '45020';
    END IF;
    NEW.note := substr(concat(OLD.note, ' Teslim: ', to_char(localtimestamp, 'DD.MM.YYYY')), 1, 4000);
    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_orders_delivered
BEFORE UPDATE OF status ON orders
FOR EACH ROW
WHEN (NEW.status = 'DELIVERED' AND OLD.status <> 'DELIVERED')
EXECUTE FUNCTION trg_orders_delivered();

CREATE OR REPLACE FUNCTION trg_payments_stmt()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = exco, pg_temp
AS $$
BEGIN
    CALL pkg_util.log_event('INFO', 'trg_payments_stmt', 'Ödeme kaydı eklendi');
    RETURN NULL;
END;
$$;

CREATE TRIGGER trg_payments_stmt
AFTER INSERT ON payments
FOR EACH STATEMENT EXECUTE FUNCTION trg_payments_stmt();
