set lines 230 pages 0 verify off feedback off trimspool on
alter session set container=&1;
set serveroutput on size unlimited
declare
  v_owner  varchar2(128) := upper('&2');
  v_table  varchar2(128) := upper('&3');
  v_step   varchar2(10)  := upper('&4');
  v_ahead  number        := &5;
  v_type   varchar2(30);
  v_keys   number;
  v_int    varchar2(1000);
  v_dtype  varchar2(128);
  v_last   date;
  v_max    varchar2(128);
  v_next   date;
  v_until  date;
  v_name   varchar2(128);
  v_bound  varchar2(200);
  v_full   varchar2(300) := '"' || v_owner || '"."' || v_table || '"';
begin
  if v_step not in ('DAY', 'MONTH', 'YEAR') then
    raise_application_error(-20001, 'Step must be DAY, MONTH or YEAR');
  end if;
  begin
    select p.partitioning_type, p.partitioning_key_count, p.interval, c.data_type
    into v_type, v_keys, v_int, v_dtype
    from dba_part_tables p
    join dba_part_key_columns k on k.owner = p.owner and k.name = p.table_name and trim(k.object_type) = 'TABLE' and k.column_position = 1
    join dba_tab_columns c on c.owner = p.owner and c.table_name = p.table_name and c.column_name = k.column_name
    where p.owner = v_owner and p.table_name = v_table;
  exception
    when no_data_found then raise_application_error(-20002, 'The table does not exist or is not partitioned');
  end;
  if v_int is not null then
    dbms_output.put_line('Interval partitioned (' || v_int || '): Oracle creates new partitions itself.');
    return;
  end if;
  if v_type <> 'RANGE' or v_keys <> 1 or not (v_dtype = 'DATE' or v_dtype like 'TIMESTAMP%') then
    raise_application_error(-20003, 'Only RANGE partitioning on a single DATE or TIMESTAMP column is supported');
  end if;
  for p in (select partition_name, high_value from dba_tab_partitions
            where table_owner = v_owner and table_name = v_table order by partition_position) loop
    if p.high_value = 'MAXVALUE' then
      v_max := p.partition_name;
    else
      v_last := to_date(regexp_substr(p.high_value, '\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}'), 'yyyy-mm-dd hh24:mi:ss');
    end if;
  end loop;
  if v_last is null then
    raise_application_error(-20004, 'No dated partition to continue from');
  end if;
  v_until := case v_step when 'DAY' then sysdate + v_ahead when 'MONTH' then add_months(sysdate, v_ahead) else add_months(sysdate, 12 * v_ahead) end;
  v_next := v_last;
  if v_next < v_until then
    dbms_output.put_line('ALTER SESSION SET DDL_LOCK_TIMEOUT = 5;');
  end if;
  while v_next < v_until loop
    v_name := 'P' || to_char(v_next, case v_step when 'DAY' then 'YYYYMMDD' when 'MONTH' then 'YYYYMM' else 'YYYY' end);
    v_next := case v_step when 'DAY' then v_next + 1 when 'MONTH' then add_months(v_next, 1) else add_months(v_next, 12) end;
    v_bound := 'TO_DATE(''' || to_char(v_next, 'yyyy-mm-dd hh24:mi:ss') || ''', ''YYYY-MM-DD HH24:MI:SS'')';
    if v_max is null then
      dbms_output.put_line('ALTER TABLE ' || v_full || ' ADD PARTITION ' || v_name || ' VALUES LESS THAN (' || v_bound || ');');
    else
      dbms_output.put_line('ALTER TABLE ' || v_full || ' SPLIT PARTITION "' || v_max || '" AT (' || v_bound || ') INTO (PARTITION ' ||
                           v_name || ', PARTITION "' || v_max || '") ONLINE;');
    end if;
  end loop;
end;
/
