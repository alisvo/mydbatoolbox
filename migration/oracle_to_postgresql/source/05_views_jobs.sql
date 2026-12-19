whenever sqlerror exit failure rollback
set echo off feedback on

create or replace view v_customer_orders as
select c.customer_id,
       c.customer_code,
       c.name,
       decode(c.segment, 'VIP', 'Önemli', 'CORP', 'Kurumsal', 'Bireysel') segment_tr,
       nvl(o.order_cnt, 0)  order_cnt,
       nvl(o.total, 0)      total_spent,
       nvl2(c.email, 'Var', 'Yok') has_email,
       f_customer_tier(c.balance) tier
  from customers c,
       (select customer_id, count(*) order_cnt, sum(total_amount) total
          from orders
         where status <> 'CANCELLED'
         group by customer_id) o
 where o.customer_id (+) = c.customer_id;

create or replace view v_order_summary as
select order_id,
       customer_id,
       order_date,
       total_amount,
       sum(total_amount) over (partition by customer_id order by order_date, order_id rows unbounded preceding) running_total,
       row_number() over (partition by customer_id order by order_date desc, order_id desc) recency_rank,
       lag(order_date) over (partition by customer_id order by order_date, order_id) prev_order_date,
       round(order_date - lag(order_date) over (partition by customer_id order by order_date, order_id), 2) days_since_prev
  from orders
 where status <> 'CANCELLED';

create or replace view v_recent_orders as
select *
  from (select order_id, customer_id, order_date, total_amount
          from orders
         order by order_date desc, order_id desc)
 where rownum <= 100;

create or replace view v_customer_contact as
select c.customer_id, c.name, c.email, c.phone, a.address_id, a.line1, a.city
  from customers c
  join addresses a on a.customer_id = c.customer_id and a.address_type = 'BILLING';

create or replace view v_product_details as
select p.product_id,
       p.sku,
       p.name,
       json_value(p.attributes, '$.color')                               color,
       json_value(p.attributes, '$.warranty_months' returning number)    warranty_months,
       json_value(p.attributes, '$.dims.w' returning number)             width,
       xmlcast(xmlquery('/spec/material/text()' passing p.spec_xml returning content) as varchar2(30)) material,
       to_number(xmlcast(xmlquery('/spec/voltage/text()' passing p.spec_xml returning content) as varchar2(10))) voltage,
       dbms_lob.getlength(p.image) image_bytes
  from products p;

create or replace view v_category_tree as
select category_id,
       parent_id,
       name,
       level                          depth,
       sys_connect_by_path(name, '/') path,
       connect_by_isleaf              is_leaf
  from categories
 start with parent_id is null
connect by prior category_id = parent_id;

create or replace view v_monthly_sales as
select sales_month, order_count, revenue
  from table(pkg_report.sales_by_month(date '2024-01-01', date '2027-01-01'));

create or replace view v_contact_phones as
select c.contact_id, c.full_name, p.column_value phone
  from contacts c, table(c.phones) p;

create or replace trigger trg_v_customer_contact_iou
instead of update on v_customer_contact
for each row
begin
  update customers
     set email = :new.email,
         phone = :new.phone
   where customer_id = :old.customer_id;
  update addresses
     set line1 = :new.line1,
         city  = :new.city
   where address_id = :old.address_id;
end;
/

create materialized view mv_daily_sales
build immediate
refresh complete on demand
as
select trunc(order_date) sales_day,
       channel,
       count(*)          order_cnt,
       sum(total_amount) revenue
  from orders
 where status <> 'CANCELLED'
 group by trunc(order_date), channel;

create index mv_daily_sales_day_ix on mv_daily_sales (sales_day);

create materialized view log on products with primary key;

create materialized view mv_product_prices
build immediate
refresh fast on demand
as
select product_id, sku, unit_price from products;

create synonym cust for customers;

begin
  dbms_scheduler.create_job(
    job_name        => 'JOB_REFRESH_DAILY_SALES',
    job_type        => 'PLSQL_BLOCK',
    job_action      => 'begin dbms_mview.refresh(''MV_DAILY_SALES'', ''C''); end;',
    repeat_interval => 'FREQ=DAILY;BYHOUR=2;BYMINUTE=0',
    enabled         => true,
    comments        => 'Günlük satış özetini yeniler');
  dbms_scheduler.create_job(
    job_name        => 'JOB_PURGE_EVENTS',
    job_type        => 'STORED_PROCEDURE',
    job_action      => 'P_PURGE_OLD_EVENTS',
    repeat_interval => 'FREQ=WEEKLY;BYDAY=SUN;BYHOUR=3',
    enabled         => true,
    comments        => 'Eski olay kayıtlarını siler');
end;
/

grant select on customers         to exco_read;
grant select on orders            to exco_read;
grant select on order_items       to exco_read;
grant select on products          to exco_read;
grant select on v_customer_orders to exco_read;
grant select on mv_daily_sales    to exco_read;
grant execute on pkg_report       to exco_read;
grant select, insert, update, delete on orders      to exco_write;
grant select, insert, update, delete on order_items to exco_write;
grant select, insert, update        on payments     to exco_write;
grant execute on pkg_order        to exco_write;

exit
