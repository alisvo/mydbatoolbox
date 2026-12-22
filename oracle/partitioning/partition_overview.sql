set lines 230 pages 200 verify off feedback off trimspool on
alter session set container=&1;
set serveroutput on size unlimited
column table_name format a45
column partition_key format a30
column strategy format a22
column interval_def format a34
select p.owner || '.' || p.table_name                                         as table_name,
       p.partitioning_type || case when p.subpartitioning_type <> 'NONE' then ' / ' || p.subpartitioning_type end as strategy,
       (select listagg(k.column_name, ', ') within group (order by k.column_position)
        from dba_part_key_columns k
        where k.owner = p.owner and k.name = p.table_name and trim(k.object_type) = 'TABLE') as partition_key,
       p.interval                                                             as interval_def,
       (select count(*) from dba_tab_partitions tp
        where tp.table_owner = p.owner and tp.table_name = p.table_name)      as partitions,
       (select round(sum(s.bytes) / 1048576) from dba_segments s
        where s.owner = p.owner and s.segment_name = p.table_name)            as size_mb,
       t.num_rows,
       (select count(*) from dba_indexes i
        where i.table_owner = p.owner and i.table_name = p.table_name and i.partitioned = 'NO'
          and i.index_type <> 'LOB')                                          as global_indexes
from dba_part_tables p
join dba_tables t on t.owner = p.owner and t.table_name = p.table_name
where p.owner like upper('&2')
  and p.table_name like upper('&3')
  and p.owner not in (select username from dba_users where oracle_maintained = 'Y')
order by size_mb desc nulls last;
prompt
declare
  v_owner varchar2(128) := upper('&2');
  v_table varchar2(128) := upper('&3');
  v_mb    number;
begin
  if instr(v_owner || v_table, '%') > 0 then
    dbms_output.put_line('Give an exact owner and table name to list the partitions.');
    return;
  end if;
  dbms_output.put_line(rpad('POS', 6) || rpad('PARTITION', 32) || rpad('INTERVAL', 10) || lpad('NUM_ROWS', 14) || lpad('SIZE_MB', 10) ||
                       '  ' || rpad('COMPRESS', 10) || rpad('LAST_ANALYZED', 18) || 'HIGH_VALUE');
  for p in (select partition_position, partition_name, interval, num_rows, compression, last_analyzed, high_value
            from dba_tab_partitions
            where table_owner = v_owner and table_name = v_table
            order by partition_position) loop
    select round(sum(bytes) / 1048576, 1) into v_mb
    from dba_segments
    where owner = v_owner and segment_name = v_table
      and (partition_name = p.partition_name
           or partition_name in (select subpartition_name from dba_tab_subpartitions
                                 where table_owner = v_owner and table_name = v_table and partition_name = p.partition_name));
    dbms_output.put_line(rpad(p.partition_position, 6) || rpad(p.partition_name, 32) || rpad(p.interval, 10) ||
                         lpad(nvl(to_char(p.num_rows), '-'), 14) || lpad(nvl(to_char(v_mb, 'fm999999990.0'), '-'), 10) || '  ' ||
                         rpad(nvl(p.compression, '-'), 10) || rpad(nvl(to_char(p.last_analyzed, 'yyyy-mm-dd hh24:mi'), '-'), 18) ||
                         nvl(regexp_substr(p.high_value, '\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}'), substr(p.high_value, 1, 60)));
  end loop;
end;
/
