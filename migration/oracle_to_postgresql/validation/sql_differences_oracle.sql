set echo off verify off feedback off heading off pages 0 lines 400 trimspool on serveroutput on
whenever sqlerror continue

select 'empty_string_is_null|' || case when '' is null then 'null' else 'not null' end from dual;
select 'concat_with_null|' || nvl('a' || null, '<null>') from dual;
select 'length_of_empty|' || nvl(to_char(length('')), '<null>') from dual;
select 'integer_division|' || to_char(5 / 2) from dual;
select 'greatest_with_null|' || nvl(to_char(greatest(1, null, 3)), '<null>') from dual;
select 'decode_null_match|' || decode(null, null, 'eq', 'ne') from dual;
select 'substr_negative|' || substr('abcdef', -3) from dual;
select 'round_half_number|' || round(2.5) || ',' || round(-2.5) || ',' || round(2.345, 2) from dual;
select 'round_half_double|' || to_char(round(2.5d)) || ',' || to_char(round(3.5d)) from dual;
select 'upper_turkish|' || upper('istanbul ılık') from dual;
select 'lower_turkish|' || lower('İSTANBUL IŞIK') from dual;
select 'sort_turkish|' || listagg(column_value, ',') within group (order by column_value)
  from table(sys.odcivarchar2list('Zeynep', 'Çiğdem', 'Can', 'Şebnem', 'Selin', 'İsmail', 'Ilgın', 'Ömer', 'Oya', 'ali'));
select 'implicit_number_compare|' || count(*) from exco.addresses where postal_code = 34001;
select 'date_plus_one|' || to_char(order_date + 1, 'YYYY-MM-DD HH24:MI:SS') from exco.orders where order_id = 1;
select 'date_minus_date|' || to_char(round(max(order_date) - min(order_date), 4)) from exco.orders where order_id in (1, 2);
select 'nulls_in_desc_order|' || listagg(nvl(to_char(n), 'N'), ',') within group (order by n desc)
  from (select 1 n from dual union all select null from dual union all select 2 from dual);

create table tx_test (id number primary key);
insert into tx_test values (1);
insert into tx_test values (1);
insert into tx_test values (2);
commit;
select 'rows_after_error_in_tx|' || count(*) from tx_test;
drop table tx_test purge;

exit
