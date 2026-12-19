whenever sqlerror exit failure rollback
set echo off feedback on serveroutput on

declare
  l_items    pkg_order.t_item_tab;
  l_order_id orders.order_id%type;
  l_ok       pls_integer := 0;
  l_inactive pls_integer := 0;
begin
  for i in 1 .. 300 loop
    l_items.delete;
    l_items(1).product_id := 1 + mod(i * 37, 20000);
    l_items(1).qty        := 1 + mod(i, 3);
    l_items(2).product_id := 1 + mod(i * 53, 20000);
    l_items(2).qty        := 0.5 + mod(i, 4);
    begin
      l_order_id := pkg_order.create_order(1 + mod(i * 101, 200000), l_items, 'MOBILE');
      l_ok := l_ok + 1;
      if mod(i, 2) = 0 then
        pkg_order.pay_order(l_order_id, case when mod(i, 4) = 0 then 'CARD' else 'EFT' end);
      end if;
      if mod(i, 4) = 0 then
        pkg_order.ship_order(l_order_id, 1 + mod(i, 8));
      end if;
    exception
      when pkg_order.e_customer_inactive then
        l_inactive := l_inactive + 1;
        pkg_util.log_event('WARN', 'workload', sqlerrm);
    end;
  end loop;
  commit;
  dbms_output.put_line('orders created: ' || l_ok || ', inactive customers refused: ' || l_inactive);
end;
/

declare
  l_done pls_integer := 0;
begin
  for r in (select order_id from orders where status = 'SHIPPED' and channel = 'MOBILE' and order_date > sysdate - 1) loop
    update orders set status = 'DELIVERED' where order_id = r.order_id;
    l_done := l_done + 1;
  end loop;
  commit;
  dbms_output.put_line('delivered: ' || l_done);
end;
/

declare
  l_order_id orders.order_id%type;
begin
  select min(order_id) into l_order_id from orders where status = 'PAID';
  update orders set status = 'DELIVERED' where order_id = l_order_id;
  dbms_output.put_line('unexpected: delivered a PAID order');
exception
  when others then
    dbms_output.put_line('expected error: ' || sqlerrm);
    rollback;
end;
/

declare
  l_order_id orders.order_id%type;
  l_before   pls_integer;
  l_after    pls_integer;
begin
  select count(*) into l_before from event_log where severity = 'WARN';
  select min(order_id) into l_order_id from orders where status = 'DELIVERED';
  savepoint before_cancel;
  begin
    pkg_order.cancel_order(l_order_id, 'deneme');
  exception
    when others then
      dbms_output.put_line('expected error: ' || sqlerrm);
      rollback to before_cancel;
  end;
  select count(*) into l_after from event_log where severity = 'WARN';
  dbms_output.put_line('WARN rows before/after failed cancel: ' || l_before || '/' || l_after);

  select min(order_id) into l_order_id from orders where status = 'NEW' and channel = 'MOBILE';
  pkg_order.cancel_order(l_order_id, 'müşteri vazgeçti');
  commit;
end;
/

exec p_recalc_balances('VIP')
commit;

update v_customer_contact set city = 'Çankırı', line1 = 'Yeni adres 1' where customer_id = 5;
commit;

update products set unit_price = unit_price * 1.1 where product_id between 1 and 50;
commit;
exec dbms_mview.refresh('MV_PRODUCT_PRICES', 'F')

insert into customers (customer_code, name, segment, credit_limit) values ('C-DELETE-ME', 'Silinecek Müşteri', 'RETAIL', 0);
insert into addresses (customer_id, address_type, line1, city)
select customer_id, 'BILLING', 'Geçici', 'Sinop' from customers where customer_code = 'C-DELETE-ME';
delete from customers where customer_code = 'C-DELETE-ME';
commit;

exec dbms_mview.refresh('MV_DAILY_SALES', 'C')

begin
  dbms_stats.gather_schema_stats(user, degree => 2);
end;
/

select table_name, num_rows from user_tables where nested = 'NO' and temporary = 'N' order by table_name;

exit
