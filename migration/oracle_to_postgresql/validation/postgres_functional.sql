\set ON_ERROR_STOP on
\pset tuples_only on
\pset format unaligned
SET search_path = exco, public;
SET client_min_messages = warning;

SELECT 'tier_null|'      || f_customer_tier(NULL);
SELECT 'tier_5000|'      || f_customer_tier(5000);
SELECT 'tier_10000|'     || f_customer_tier(10000);
SELECT 'tier_100000|'    || f_customer_tier(100000);
SELECT 'workdays_dec26|' || f_workdays('2026-12-01', '2026-12-31');
SELECT 'workdays_back|'  || f_workdays('2026-12-31', '2026-12-01');

SELECT 'fmt_big|'      || pkg_util.format_amount(1234567.891);
SELECT 'fmt_zero|'     || pkg_util.format_amount(0, 'EUR');
SELECT 'fmt_negative|' || pkg_util.format_amount(-5.5);
SELECT 'fmt_null|'     || coalesce(pkg_util.format_amount(NULL), '<null>');
SELECT 'mask_ok|'      || pkg_util.mask_email('ali.veli@example.com');
SELECT 'mask_noat|'    || pkg_util.mask_email('noat');
SELECT 'clob_summary|' || pkg_util.clob_summary(rpad('ğ', 60, 'ü'), 50);
SELECT 'clob_len|'     || length(pkg_util.clob_summary(rpad('ğ', 60, 'ü'), 50));

SELECT 'month_2024_02_29|' || pkg_util.month_report('2024-02-29');
SELECT 'month_2024_01_31|' || pkg_util.month_report('2024-01-31');
SELECT 'month_2025_05_31|' || pkg_util.month_report('2025-05-31');
SELECT 'month_2026_12_19|' || pkg_util.month_report('2026-12-19');
SELECT 'add_months_feb29|' || to_char(oracompat.add_months('2024-02-29', 1), 'YYYY-MM-DD');
SELECT 'add_months_jan31|' || to_char(oracompat.add_months('2024-01-31', 1), 'YYYY-MM-DD');
SELECT 'add_months_neg|'   || to_char(oracompat.add_months('2024-03-31', -1), 'YYYY-MM-DD');
SELECT 'mb_last_days|'     || oracompat.months_between('2024-03-31', '2024-02-29');
SELECT 'mb_fraction|'      || round(oracompat.months_between('2024-03-15 00:00:00', '2024-02-10 12:00:00'), 10);
SELECT 'mb_negative|'      || round(oracompat.months_between('2024-01-01', '2024-03-20'), 10);
SELECT 'last_day|'         || to_char(oracompat.last_day('2024-02-10'), 'YYYY-MM-DD');

SELECT 'order_total_1|'    || pkg_order.order_total(1);
SELECT 'order_total_100|'  || pkg_order.order_total(100);
SELECT 'order_total_none|' || pkg_order.order_total(-1);
SELECT 'category_path_100|' || pkg_report.category_path(100);
SELECT 'category_path_5|'   || pkg_report.category_path(5);
SELECT 'count_new|'         || pkg_report.count_by_status('ORDERS', 'NEW');
SELECT 'count_payments_ok|' || pkg_report.count_by_status('PAYMENTS', 'OK');

SELECT 'sales_2025_months|' || count(*) || '|' || sum(order_count) || '|' || sum(revenue)
  FROM pkg_report.sales_by_month('2025-01-01', '2026-01-01');

DO $$
DECLARE
    l_rc  refcursor;
    l_id  bigint;
    l_nm  varchar;
    l_tot numeric;
    l_rnk bigint;
    l_out text := '';
BEGIN
    l_rc := pkg_report.top_customers(5);
    LOOP
        FETCH l_rc INTO l_id, l_nm, l_tot, l_rnk;
        EXIT WHEN NOT FOUND;
        l_out := l_out || l_id || ':' || l_tot || ',';
    END LOOP;
    CLOSE l_rc;
    RAISE WARNING 'top5|%', l_out;
END;
$$;

SELECT 'v_customer_orders|' || count(*) || '|' || sum(total_spent) || '|' || count(CASE WHEN tier = 'GOLD' THEN 1 END)
       || '|' || count(CASE WHEN has_email = 'Yok' THEN 1 END) || '|' || count(CASE WHEN segment_tr = 'Önemli' THEN 1 END)
  FROM v_customer_orders;
SELECT 'v_order_summary|' || count(*) || '|' || sum(running_total) || '|' || sum(days_since_prev) || '|' || count(prev_order_date)
  FROM v_order_summary WHERE customer_id <= 500;
SELECT 'v_recent_orders|' || count(*) || '|' || sum(order_id) FROM v_recent_orders;
SELECT 'v_product_details|' || count(*) || '|' || sum(warranty_months) || '|' || sum(width) || '|' || sum(voltage)
       || '|' || count(CASE WHEN material = 'çelik' THEN 1 END) || '|' || count(color) || '|' || sum(image_bytes)
  FROM v_product_details;
SELECT 'v_category_tree|' || count(*) || '|' || max(depth) || '|' || sum(is_leaf) FROM v_category_tree;
SELECT 'v_category_path_100|' || path FROM v_category_tree WHERE category_id = 100;
SELECT 'v_monthly_sales|' || count(*) || '|' || sum(order_count) || '|' || sum(revenue) FROM v_monthly_sales;
SELECT 'v_contact_phones|' || count(*) || '|' || count(DISTINCT contact_id) FROM v_contact_phones;
SELECT 'mv_daily_sales|' || count(*) || '|' || sum(order_cnt) || '|' || sum(revenue) FROM mv_daily_sales;
SELECT 'cust_synonym|' || count(*) FROM cust;
SELECT 'email_null_or_empty|' || count(*) FROM customers WHERE email IS NULL;

BEGIN;
DO $$
DECLARE
    l_order_id bigint;
    l_audit0 bigint; l_audit1 bigint;
    l_warn0  bigint; l_warn1  bigint;
    l_info0  bigint; l_info1  bigint;
    l_total  numeric;
    l_note   text;
BEGIN
    SELECT count(*) INTO l_audit0 FROM audit_log;
    SELECT count(*) INTO l_info0 FROM event_log WHERE severity = 'INFO';

    l_order_id := pkg_order.create_order(20, ARRAY[(10, 2), (20, 1.5), (30, 3)]::pkg_order.t_item[], 'WEB');
    SELECT total_amount INTO l_total FROM orders WHERE order_id = l_order_id;
    RAISE WARNING 'dml_create_total_vip|%', l_total;
    RAISE WARNING 'dml_last_order_var|%', CASE WHEN pkg_order.g_last_order_id() = l_order_id THEN 'same' ELSE 'different' END;

    CALL pkg_order.pay_order(l_order_id, 'CARD');
    CALL pkg_order.ship_order(l_order_id, 3::smallint);
    UPDATE orders SET status = 'DELIVERED' WHERE order_id = l_order_id;
    SELECT note INTO l_note FROM orders WHERE order_id = l_order_id;
    RAISE WARNING 'dml_delivered_note_starts|%', substr(l_note, 1, 8);

    SELECT qty_on_hand INTO l_total FROM stock WHERE warehouse_id = 3 AND product_id = 10;
    RAISE WARNING 'dml_stock_after_ship|%', l_total;

    BEGIN
        l_order_id := pkg_order.create_order(30, ARRAY[]::pkg_order.t_item[]);
    EXCEPTION WHEN OTHERS THEN
        RAISE WARNING 'dml_inactive_customer|%', -(20000 + substr(SQLSTATE, 3)::int);
    END;

    BEGIN
        l_order_id := pkg_order.create_order(21, ARRAY[(999999, 1)]::pkg_order.t_item[]);
    EXCEPTION WHEN OTHERS THEN
        RAISE WARNING 'dml_missing_product|%', -(20000 + substr(SQLSTATE, 3)::int);
    END;
    SELECT count(*) INTO l_total FROM orders WHERE customer_id = 21 AND order_date >= current_date;
    RAISE WARNING 'dml_order_rows_left_after_error|%', l_total;

    SELECT count(*) INTO l_warn0 FROM event_log WHERE severity = 'WARN';
    BEGIN
        CALL pkg_order.cancel_order(1, 'test');
    EXCEPTION WHEN OTHERS THEN
        RAISE WARNING 'dml_cancel_delivered|%', -(20000 + substr(SQLSTATE, 3)::int);
    END;
    SELECT count(*) INTO l_warn1 FROM event_log WHERE severity = 'WARN';
    RAISE WARNING 'dml_autonomous_warn_rows_added|%', l_warn1 - l_warn0;

    BEGIN
        UPDATE orders SET status = 'DELIVERED' WHERE order_id = (SELECT min(order_id) FROM orders WHERE status = 'PAID');
    EXCEPTION WHEN OTHERS THEN
        RAISE WARNING 'dml_deliver_unshipped|%', -(20000 + substr(SQLSTATE, 3)::int);
    END;

    UPDATE customers SET balance = balance WHERE customer_id BETWEEN 1 AND 10;
    UPDATE customers SET phone = phone WHERE customer_id BETWEEN 1 AND 10;
    SELECT count(*) INTO l_audit1 FROM audit_log;
    RAISE WARNING 'dml_audit_rows_added|%', l_audit1 - l_audit0;
    SELECT count(*) INTO l_info1 FROM event_log WHERE severity = 'INFO';
    RAISE WARNING 'dml_info_rows_added|%', l_info1 - l_info0;

    UPDATE v_customer_contact SET city = 'Kırklareli' WHERE customer_id = 7;
    SELECT city INTO l_note FROM addresses WHERE customer_id = 7 AND address_type = 'BILLING';
    RAISE WARNING 'dml_instead_of|%', l_note;
END;
$$;
ROLLBACK;
