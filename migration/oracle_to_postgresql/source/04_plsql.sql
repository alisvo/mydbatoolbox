whenever sqlerror exit failure rollback
set echo off feedback on

create or replace function f_customer_tier(p_balance in number) return varchar2 deterministic is
begin
  return case
           when p_balance is null    then 'UNKNOWN'
           when p_balance >= 100000  then 'GOLD'
           when p_balance >= 10000   then 'SILVER'
           else 'BRONZE'
         end;
end f_customer_tier;
/

create or replace function f_workdays(p_from in date, p_to in date) return number is
  l_days number := 0;
  l_day  date   := trunc(p_from);
begin
  while l_day <= trunc(p_to) loop
    if to_char(l_day, 'DY', 'NLS_DATE_LANGUAGE=ENGLISH') not in ('SAT', 'SUN') then
      l_days := l_days + 1;
    end if;
    l_day := l_day + 1;
  end loop;
  return l_days;
end f_workdays;
/

create or replace package pkg_util as
  c_app_name constant varchar2(20) := 'EXCO';

  procedure log_event(p_severity in varchar2, p_source in varchar2, p_message in varchar2);
  function format_amount(p_amount in number, p_currency in varchar2 default 'TRY') return varchar2;
  function mask_email(p_email in varchar2) return varchar2;
  function clob_summary(p_text in clob, p_len in pls_integer default 50) return varchar2;
  function month_report(p_date in date) return varchar2;
end pkg_util;
/

create or replace package body pkg_util as

  procedure log_event(p_severity in varchar2, p_source in varchar2, p_message in varchar2) is
    pragma autonomous_transaction;
  begin
    insert into event_log (severity, source, message)
    values (p_severity, p_source, substr(c_app_name || ': ' || p_message, 1, 4000));
    commit;
  end log_event;

  function format_amount(p_amount in number, p_currency in varchar2 default 'TRY') return varchar2 is
  begin
    if p_amount is null then
      return null;
    end if;
    return to_char(p_amount, 'FM999G999G999G990D00', 'NLS_NUMERIC_CHARACTERS='',.''') || ' ' || p_currency;
  end format_amount;

  function mask_email(p_email in varchar2) return varchar2 is
  begin
    if p_email is null or instr(p_email, '@') = 0 then
      return p_email;
    end if;
    return substr(p_email, 1, 1) || '***' || substr(p_email, instr(p_email, '@'));
  end mask_email;

  function clob_summary(p_text in clob, p_len in pls_integer default 50) return varchar2 is
  begin
    if p_text is null then
      return null;
    end if;
    return dbms_lob.substr(p_text, p_len, 1) || case when dbms_lob.getlength(p_text) > p_len then '...' end;
  end clob_summary;

  function month_report(p_date in date) return varchar2 is
  begin
    return to_char(trunc(p_date, 'MM'), 'YYYY-MM') || ' | son gün ' || to_char(last_day(p_date), 'DD.MM.YYYY') ||
           ' | 3 ay sonra ' || to_char(add_months(p_date, 3), 'DD.MM.YYYY') ||
           ' | 2024-01-31''den bu yana ' || trunc(months_between(p_date, date '2024-01-31')) || ' ay';
  end month_report;

end pkg_util;
/

create or replace package pkg_order as
  type t_item_rec is record (
    product_id products.product_id%type,
    qty        order_items.qty%type
  );
  type t_item_tab is table of t_item_rec index by pls_integer;

  e_customer_inactive exception;
  pragma exception_init(e_customer_inactive, -20010);

  g_last_order_id orders.order_id%type;

  function create_order(p_customer_id in customers.customer_id%type,
                        p_items       in t_item_tab,
                        p_channel     in varchar2 default 'WEB') return orders.order_id%type;
  procedure pay_order(p_order_id in orders.order_id%type, p_method in varchar2);
  procedure ship_order(p_order_id in orders.order_id%type, p_warehouse_id in warehouses.warehouse_id%type);
  procedure cancel_order(p_order_id in orders.order_id%type, p_reason in varchar2);
  function order_total(p_order_id in orders.order_id%type) return number;
end pkg_order;
/

create or replace package body pkg_order as

  function create_order(p_customer_id in customers.customer_id%type,
                        p_items       in t_item_tab,
                        p_channel     in varchar2 default 'WEB') return orders.order_id%type is
    l_cust     customers%rowtype;
    l_order_id orders.order_id%type;
  begin
    select * into l_cust from customers where customer_id = p_customer_id;

    if l_cust.is_active = 0 then
      raise_application_error(-20010, 'Müşteri pasif: ' || p_customer_id);
    end if;
    if p_items.count = 0 then
      raise_application_error(-20012, 'Sipariş satırı yok');
    end if;

    insert into orders (customer_id, order_date, status, channel)
    values (p_customer_id, sysdate, 'NEW', p_channel)
    returning order_id into l_order_id;

    for i in p_items.first .. p_items.last loop
      insert into order_items (order_id, line_no, product_id, qty, unit_price, discount_pct)
      select l_order_id, i, p.product_id, p_items(i).qty, p.unit_price,
             case when l_cust.segment = 'VIP' then 10 else 0 end
      from products p
      where p.product_id = p_items(i).product_id;

      if sql%rowcount = 0 then
        raise_application_error(-20013, 'Ürün yok: ' || p_items(i).product_id);
      end if;
    end loop;

    g_last_order_id := l_order_id;
    pkg_util.log_event('INFO', 'pkg_order.create_order', 'Sipariş ' || l_order_id || ' oluşturuldu');
    return l_order_id;
  exception
    when no_data_found then
      raise_application_error(-20011, 'Müşteri bulunamadı: ' || p_customer_id);
  end create_order;

  procedure pay_order(p_order_id in orders.order_id%type, p_method in varchar2) is
    l_total orders.total_amount%type;
  begin
    update orders set status = 'PAID'
     where order_id = p_order_id and status = 'NEW'
    returning total_amount into l_total;

    if sql%rowcount = 0 then
      raise_application_error(-20016, 'Ödenemez: ' || p_order_id);
    end if;

    insert into payments (order_id, method, amount, paid_at, card_last4)
    values (p_order_id, p_method, l_total, systimestamp, case when p_method = 'CARD' then '4242' end);
  end pay_order;

  procedure ship_order(p_order_id in orders.order_id%type, p_warehouse_id in warehouses.warehouse_id%type) is
    type t_num_tab is table of number index by pls_integer;
    l_products t_num_tab;
    l_qty      t_num_tab;
  begin
    update orders set status = 'SHIPPED', ship_ts = systimestamp
     where order_id = p_order_id and status = 'PAID';

    if sql%rowcount = 0 then
      raise_application_error(-20014, 'Sipariş kargolanamaz: ' || p_order_id);
    end if;

    select product_id, qty
      bulk collect into l_products, l_qty
      from order_items
     where order_id = p_order_id
     order by line_no;

    forall i in 1 .. l_products.count
      merge into stock s
      using (select p_warehouse_id warehouse_id, l_products(i) product_id, l_qty(i) qty from dual) x
         on (s.warehouse_id = x.warehouse_id and s.product_id = x.product_id)
       when matched then update set s.qty_on_hand = s.qty_on_hand - x.qty
       when not matched then insert (warehouse_id, product_id, qty_on_hand) values (x.warehouse_id, x.product_id, -x.qty);
  end ship_order;

  procedure cancel_order(p_order_id in orders.order_id%type, p_reason in varchar2) is
  begin
    update orders
       set status = 'CANCELLED',
           note   = substr(note || ' İptal: ' || p_reason, 1, 4000)
     where order_id = p_order_id
       and status in ('NEW', 'PAID');

    if sql%rowcount = 0 then
      pkg_util.log_event('WARN', 'pkg_order.cancel_order', 'İptal edilemedi: ' || p_order_id);
      raise_application_error(-20015, 'İptal edilemez: ' || p_order_id);
    end if;

    update payments set status = 'REFUNDED' where order_id = p_order_id;
    pkg_util.log_event('INFO', 'pkg_order.cancel_order', 'İptal edildi: ' || p_order_id || ' (' || p_reason || ')');
  end cancel_order;

  function order_total(p_order_id in orders.order_id%type) return number is
    l_total number;
  begin
    select nvl(sum(line_total), 0) into l_total from order_items where order_id = p_order_id;
    return l_total;
  end order_total;

end pkg_order;
/

create or replace package pkg_report as
  function sales_by_month(p_from in date, p_to in date) return t_sales_tab pipelined;
  function top_customers(p_n in pls_integer) return sys_refcursor;
  function category_path(p_category_id in number) return varchar2;
  function count_by_status(p_table in varchar2, p_status in varchar2) return number;
  procedure print_org_chart(p_root in number default 1);
end pkg_report;
/

create or replace package body pkg_report as

  function sales_by_month(p_from in date, p_to in date) return t_sales_tab pipelined is
  begin
    for r in (select trunc(order_date, 'MM') m, count(*) c, sum(total_amount) s
                from orders
               where order_date >= p_from and order_date < p_to
                 and status <> 'CANCELLED'
               group by trunc(order_date, 'MM')
               order by 1) loop
      pipe row (t_sales_row(r.m, r.c, r.s));
    end loop;
    return;
  end sales_by_month;

  function top_customers(p_n in pls_integer) return sys_refcursor is
    l_rc sys_refcursor;
  begin
    open l_rc for
      select customer_id, name, total, rnk
        from (select c.customer_id, c.name, sum(o.total_amount) total,
                     rank() over (order by sum(o.total_amount) desc) rnk
                from customers c
                join orders o on o.customer_id = c.customer_id
               where o.status <> 'CANCELLED'
               group by c.customer_id, c.name)
       where rnk <= p_n
       order by rnk, customer_id;
    return l_rc;
  end top_customers;

  function category_path(p_category_id in number) return varchar2 is
    l_path varchar2(4000);
  begin
    select listagg(name, ' > ') within group (order by lvl desc)
      into l_path
      from (select name, level lvl
              from categories
             start with category_id = p_category_id
           connect by prior parent_id = category_id);
    return l_path;
  end category_path;

  function count_by_status(p_table in varchar2, p_status in varchar2) return number is
    l_count number;
  begin
    execute immediate 'select count(*) from ' || dbms_assert.simple_sql_name(p_table) || ' where status = :s'
      into l_count using p_status;
    return l_count;
  end count_by_status;

  procedure print_org_chart(p_root in number default 1) is
  begin
    for r in (select lpad(' ', (level - 1) * 2) || full_name || ' (' || job_title || ')' line
                from employees
               where level <= 3
               start with employee_id = p_root
             connect by prior employee_id = manager_id
               order siblings by employee_id) loop
      dbms_output.put_line(r.line);
    end loop;
  end print_org_chart;

end pkg_report;
/

create or replace procedure p_recalc_balances(p_segment in varchar2 default null) is
  cursor c_customers is
    select customer_id
      from customers
     where segment = nvl(p_segment, segment)
       and is_active = 1;
  l_count pls_integer := 0;
begin
  for r in c_customers loop
    update customers c
       set balance = (select nvl(sum(o.total_amount), 0)
                        from orders o
                       where o.customer_id = r.customer_id
                         and o.status in ('SHIPPED', 'DELIVERED')),
           updated_at = systimestamp
     where c.customer_id = r.customer_id;
    l_count := l_count + 1;
  end loop;
  pkg_util.log_event('INFO', 'p_recalc_balances', l_count || ' müşteri güncellendi');
end p_recalc_balances;
/

create or replace procedure p_purge_old_events(p_days in number default 90) is
begin
  delete from event_log where event_time < systimestamp - numtodsinterval(p_days, 'DAY');
  dbms_output.put_line(sql%rowcount || ' olay silindi');
end p_purge_old_events;
/

create or replace trigger trg_products_bi
before insert or update on products
for each row
begin
  if inserting and :new.product_id is null then
    :new.product_id := product_seq.nextval;
  end if;
  if updating then
    :new.updated_at := sysdate;
  end if;
end;
/

create or replace trigger trg_customers_aud
after insert or update or delete on customers
for each row
declare
  l_action char(1);
  l_old    clob;
  l_new    clob;
begin
  if updating and not (updating('BALANCE') or updating('SEGMENT') or updating('CREDIT_LIMIT') or updating('IS_ACTIVE')) then
    return;
  end if;

  l_action := case when inserting then 'I' when updating then 'U' else 'D' end;

  if not inserting then
    select json_object('segment' value :old.segment, 'balance' value :old.balance,
                       'credit_limit' value :old.credit_limit, 'is_active' value :old.is_active)
      into l_old from dual;
  end if;
  if not deleting then
    select json_object('segment' value :new.segment, 'balance' value :new.balance,
                       'credit_limit' value :new.credit_limit, 'is_active' value :new.is_active)
      into l_new from dual;
  end if;

  insert into audit_log (table_name, action, row_key, old_values, new_values)
  values ('CUSTOMERS', l_action, to_char(coalesce(:new.customer_id, :old.customer_id)), l_old, l_new);
end;
/

create or replace trigger trg_order_items_total
for insert or update or delete on order_items
compound trigger
  type t_id_set is table of boolean index by varchar2(20);
  g_ids t_id_set;

  after each row is
  begin
    g_ids(to_char(coalesce(:new.order_id, :old.order_id))) := true;
  end after each row;

  after statement is
    l_id varchar2(20);
  begin
    l_id := g_ids.first;
    while l_id is not null loop
      update orders o
         set o.total_amount = (select nvl(round(sum(i.line_total), 2), 0)
                                 from order_items i
                                where i.order_id = to_number(l_id))
       where o.order_id = to_number(l_id);
      l_id := g_ids.next(l_id);
    end loop;
    g_ids.delete;
  end after statement;
end trg_order_items_total;
/

create or replace trigger trg_orders_delivered
before update of status on orders
for each row
when (new.status = 'DELIVERED' and old.status <> 'DELIVERED')
begin
  if :old.status <> 'SHIPPED' then
    raise_application_error(-20020, 'Teslim için önce kargolanmalı: ' || :old.order_id);
  end if;
  :new.note := substr(:old.note || ' Teslim: ' || to_char(sysdate, 'DD.MM.YYYY'), 1, 4000);
end;
/

create or replace trigger trg_payments_stmt
after insert on payments
begin
  pkg_util.log_event('INFO', 'trg_payments_stmt', 'Ödeme kaydı eklendi');
end;
/

exit
