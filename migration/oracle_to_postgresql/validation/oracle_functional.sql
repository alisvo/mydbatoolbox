set echo off verify off feedback off heading off pages 0 lines 4000 trimspool on serveroutput on size unlimited
alter session set nls_date_format = 'YYYY-MM-DD HH24:MI:SS';

select 'tier_null|'      || f_customer_tier(null)   from dual;
select 'tier_5000|'      || f_customer_tier(5000)   from dual;
select 'tier_10000|'     || f_customer_tier(10000)  from dual;
select 'tier_100000|'    || f_customer_tier(100000) from dual;
select 'workdays_dec26|' || f_workdays(date '2026-12-01', date '2026-12-31') from dual;
select 'workdays_back|'  || f_workdays(date '2026-12-31', date '2026-12-01') from dual;

select 'fmt_big|'      || pkg_util.format_amount(1234567.891) from dual;
select 'fmt_zero|'     || pkg_util.format_amount(0, 'EUR')    from dual;
select 'fmt_negative|' || pkg_util.format_amount(-5.5)        from dual;
select 'fmt_null|'     || nvl(pkg_util.format_amount(null), '<null>') from dual;
select 'mask_ok|'      || pkg_util.mask_email('ali.veli@example.com') from dual;
select 'mask_noat|'    || pkg_util.mask_email('noat') from dual;
select 'clob_summary|' || pkg_util.clob_summary(to_clob(rpad('ğ', 60, 'ü')), 50) from dual;
select 'clob_len|'     || length(pkg_util.clob_summary(to_clob(rpad('ğ', 60, 'ü')), 50)) from dual;

select 'month_2024_02_29|' || pkg_util.month_report(date '2024-02-29') from dual;
select 'month_2024_01_31|' || pkg_util.month_report(date '2024-01-31') from dual;
select 'month_2025_05_31|' || pkg_util.month_report(date '2025-05-31') from dual;
select 'month_2026_12_19|' || pkg_util.month_report(date '2026-12-19') from dual;
select 'add_months_feb29|' || to_char(add_months(date '2024-02-29', 1), 'YYYY-MM-DD') from dual;
select 'add_months_jan31|' || to_char(add_months(date '2024-01-31', 1), 'YYYY-MM-DD') from dual;
select 'add_months_neg|'   || to_char(add_months(date '2024-03-31', -1), 'YYYY-MM-DD') from dual;
select 'mb_last_days|'     || months_between(date '2024-03-31', date '2024-02-29') from dual;
select 'mb_fraction|'      || round(months_between(timestamp '2024-03-15 00:00:00', timestamp '2024-02-10 12:00:00'), 10) from dual;
select 'mb_negative|'      || round(months_between(date '2024-01-01', date '2024-03-20'), 10) from dual;
select 'last_day|'         || to_char(last_day(date '2024-02-10'), 'YYYY-MM-DD') from dual;

select 'order_total_1|'   || pkg_order.order_total(1)   from dual;
select 'order_total_100|' || pkg_order.order_total(100) from dual;
select 'order_total_none|'|| pkg_order.order_total(-1)  from dual;
select 'category_path_100|' || pkg_report.category_path(100) from dual;
select 'category_path_5|'   || pkg_report.category_path(5)   from dual;
select 'count_new|'         || pkg_report.count_by_status('ORDERS', 'NEW') from dual;
select 'count_payments_ok|' || pkg_report.count_by_status('PAYMENTS', 'OK') from dual;

select 'sales_2025_months|' || count(*) || '|' || sum(order_count) || '|' || sum(revenue)
  from table(pkg_report.sales_by_month(date '2025-01-01', date '2026-01-01'));

declare
  l_rc  sys_refcursor;
  l_id  number;
  l_nm  nvarchar2(200);
  l_tot number;
  l_rnk number;
  l_out varchar2(4000);
begin
  l_rc := pkg_report.top_customers(5);
  loop
    fetch l_rc into l_id, l_nm, l_tot, l_rnk;
    exit when l_rc%notfound;
    l_out := l_out || l_id || ':' || l_tot || ',';
  end loop;
  close l_rc;
  dbms_output.put_line('top5|' || l_out);
end;
/

select 'v_customer_orders|' || count(*) || '|' || sum(total_spent) || '|' || count(case when tier = 'GOLD' then 1 end)
       || '|' || count(case when has_email = 'Yok' then 1 end) || '|' || count(case when segment_tr = 'Önemli' then 1 end)
  from v_customer_orders;
select 'v_order_summary|' || count(*) || '|' || sum(running_total) || '|' || sum(days_since_prev) || '|' || count(prev_order_date)
  from v_order_summary where customer_id <= 500;
select 'v_recent_orders|' || count(*) || '|' || sum(order_id) from v_recent_orders;
select 'v_product_details|' || count(*) || '|' || sum(warranty_months) || '|' || sum(width) || '|' || sum(voltage)
       || '|' || count(case when material = 'çelik' then 1 end) || '|' || count(color) || '|' || sum(image_bytes)
  from v_product_details;
select 'v_category_tree|' || count(*) || '|' || max(depth) || '|' || sum(is_leaf) from v_category_tree;
select 'v_category_path_100|' || path from v_category_tree where category_id = 100;
select 'v_monthly_sales|' || count(*) || '|' || sum(order_count) || '|' || sum(revenue) from v_monthly_sales;
select 'v_contact_phones|' || count(*) || '|' || count(distinct contact_id) from v_contact_phones;
select 'mv_daily_sales|' || count(*) || '|' || sum(order_cnt) || '|' || sum(revenue) from mv_daily_sales;
select 'cust_synonym|' || count(*) from cust;
select 'email_null_or_empty|' || count(*) from customers where email is null;

declare
  l_items    pkg_order.t_item_tab;
  l_order_id orders.order_id%type;
  l_audit0   number;
  l_audit1   number;
  l_warn0    number;
  l_warn1    number;
  l_info0    number;
  l_info1    number;
  l_total    number;
  l_note     varchar2(4000);
begin
  select count(*) into l_audit0 from audit_log;
  select count(*) into l_info0 from event_log where severity = 'INFO';

  l_items(1).product_id := 10;  l_items(1).qty := 2;
  l_items(2).product_id := 20;  l_items(2).qty := 1.5;
  l_items(3).product_id := 30;  l_items(3).qty := 3;
  l_order_id := pkg_order.create_order(20, l_items, 'WEB');
  select total_amount into l_total from orders where order_id = l_order_id;
  dbms_output.put_line('dml_create_total_vip|' || l_total);
  dbms_output.put_line('dml_last_order_var|' || case when pkg_order.g_last_order_id = l_order_id then 'same' else 'different' end);

  pkg_order.pay_order(l_order_id, 'CARD');
  pkg_order.ship_order(l_order_id, 3);
  update orders set status = 'DELIVERED' where order_id = l_order_id;
  select note into l_note from orders where order_id = l_order_id;
  dbms_output.put_line('dml_delivered_note_starts|' || substr(l_note, 1, 8));

  select qty_on_hand into l_total from stock where warehouse_id = 3 and product_id = 10;
  dbms_output.put_line('dml_stock_after_ship|' || l_total);

  begin
    l_items.delete;
    l_order_id := pkg_order.create_order(30, l_items);
  exception when others then
    dbms_output.put_line('dml_inactive_customer|' || sqlcode);
  end;

  begin
    l_items(1).product_id := 999999; l_items(1).qty := 1;
    l_order_id := pkg_order.create_order(21, l_items);
  exception when others then
    dbms_output.put_line('dml_missing_product|' || sqlcode);
  end;
  select count(*) into l_total from orders where customer_id = 21 and order_date >= trunc(sysdate);
  dbms_output.put_line('dml_order_rows_left_after_error|' || l_total);

  select count(*) into l_warn0 from event_log where severity = 'WARN';
  savepoint before_cancel;
  begin
    pkg_order.cancel_order(1, 'test');
  exception when others then
    dbms_output.put_line('dml_cancel_delivered|' || sqlcode);
    rollback to before_cancel;
  end;
  select count(*) into l_warn1 from event_log where severity = 'WARN';
  dbms_output.put_line('dml_autonomous_warn_rows_added|' || (l_warn1 - l_warn0));

  begin
    update orders set status = 'DELIVERED' where order_id = (select min(order_id) from orders where status = 'PAID');
  exception when others then
    dbms_output.put_line('dml_deliver_unshipped|' || sqlcode);
  end;

  update customers set balance = balance where customer_id between 1 and 10;
  update customers set phone = phone where customer_id between 1 and 10;
  select count(*) into l_audit1 from audit_log;
  dbms_output.put_line('dml_audit_rows_added|' || (l_audit1 - l_audit0));
  select count(*) into l_info1 from event_log where severity = 'INFO';
  dbms_output.put_line('dml_info_rows_added|' || (l_info1 - l_info0));

  update v_customer_contact set city = 'Kırklareli' where customer_id = 7;
  select city into l_note from addresses where customer_id = 7 and address_type = 'BILLING';
  dbms_output.put_line('dml_instead_of|' || l_note);

  rollback;
end;
/

exit
