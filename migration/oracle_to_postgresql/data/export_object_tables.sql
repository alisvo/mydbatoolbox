set echo off feedback off heading on pages 0 lines 32767 trimspool on termout off verify off
set markup csv on quote on

define out_dir = "&1"

spool &out_dir/contacts.csv
select c.contact_id,
       c.customer_id,
       c.full_name,
       case when c.address is null then null
            else '(' || case when c.address.street      is null then '' else '"' || replace(replace(c.address.street,      '\', '\\'), '"', '\"') || '"' end
              || ',' || case when c.address.city        is null then '' else '"' || replace(replace(c.address.city,        '\', '\\'), '"', '\"') || '"' end
              || ',' || case when c.address.postal_code is null then '' else '"' || replace(replace(c.address.postal_code, '\', '\\'), '"', '\"') || '"' end
              || ',' || case when c.address.country     is null then '' else '"' || replace(replace(c.address.country,     '\', '\\'), '"', '\"') || '"' end
              || ')'
       end address,
       case when c.phones is null then null
            else '{' || (select listagg('"' || replace(replace(t.column_value, '\', '\\'), '"', '\"') || '"', ',') within group (order by rownum)
                           from table(c.phones) t) || '}'
       end phones,
       case when c.tags is null then null
            else '{' || (select listagg('"' || replace(replace(t.column_value, '\', '\\'), '"', '\"') || '"', ',') within group (order by rownum)
                           from table(c.tags) t) || '}'
       end tags
  from exco.contacts c
 order by c.contact_id;
spool off

spool &out_dir/warehouses.csv
select w.warehouse_id,
       w.code,
       w.city,
       case when w.address is null then null
            else '(' || case when w.address.street      is null then '' else '"' || replace(replace(w.address.street,      '\', '\\'), '"', '\"') || '"' end
              || ',' || case when w.address.city        is null then '' else '"' || replace(replace(w.address.city,        '\', '\\'), '"', '\"') || '"' end
              || ',' || case when w.address.postal_code is null then '' else '"' || replace(replace(w.address.postal_code, '\', '\\'), '"', '\"') || '"' end
              || ',' || case when w.address.country     is null then '' else '"' || replace(replace(w.address.country,     '\', '\\'), '"', '\"') || '"' end
              || ')'
       end address
  from exco.warehouses w
 order by w.warehouse_id;
spool off

exit
