set lines 230 pages 100 verify off feedback off trimspool on
alter session set container=&1;
column table_name format a45
column partition_key_candidates format a45
column primary_key format a30
column referenced_by format a45
select s.owner || '.' || s.segment_name                                       as table_name,
       round(s.bytes / 1048576)                                               as size_mb,
       t.num_rows,
       m.inserts,
       m.deletes,
       (select listagg(c.column_name || ' ' || regexp_replace(c.data_type, '\(.*\)'), ', ') within group (order by c.column_id)
        from dba_tab_columns c
        where c.owner = t.owner and c.table_name = t.table_name
          and (c.data_type = 'DATE' or c.data_type like 'TIMESTAMP%'))        as partition_key_candidates,
       (select listagg(cc.column_name, ', ') within group (order by cc.position)
        from dba_constraints k
        join dba_cons_columns cc on cc.owner = k.owner and cc.constraint_name = k.constraint_name
        where k.owner = t.owner and k.table_name = t.table_name and k.constraint_type = 'P') as primary_key,
       (select listagg(distinct f.owner || '.' || f.table_name, ', ') within group (order by f.owner || '.' || f.table_name)
        from dba_constraints k
        join dba_constraints f on f.r_owner = k.owner and f.r_constraint_name = k.constraint_name
        where k.owner = t.owner and k.table_name = t.table_name
          and k.constraint_type in ('P', 'U') and f.constraint_type = 'R')    as referenced_by
from dba_segments s
join dba_tables t on t.owner = s.owner and t.table_name = s.segment_name
left join (select table_owner, table_name, sum(inserts) as inserts, sum(deletes) as deletes
           from dba_tab_modifications
           where partition_name is null
           group by table_owner, table_name) m
       on m.table_owner = t.owner and m.table_name = t.table_name
where s.segment_type = 'TABLE'
  and t.partitioned = 'NO'
  and s.bytes >= &2 * 1048576
  and s.owner not in (select username from dba_users where oracle_maintained = 'Y')
order by s.bytes desc
fetch first 50 rows only;
