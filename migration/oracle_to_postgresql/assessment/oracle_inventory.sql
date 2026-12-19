set echo off verify off feedback off pages 500 lines 220 trimspool on
col owner        for a12
col object_type  for a24
col data_type    for a34
col feature      for a44
col detail       for a90
col table_name   for a26
col name         for a30
col type         for a14

define schema = "&1"

prompt
prompt == Objects by type
select object_type, count(*) objects, sum(case when status <> 'VALID' then 1 else 0 end) invalid
  from dba_objects
 where owner = upper('&schema')
   and object_name not like 'BIN$%'
   and object_name not like 'MLOG$%'
   and object_name not like 'RUPD$%'
   and object_type not like '%PARTITION'
   and not (object_type = 'TABLE' and object_name in (select mview_name from dba_mviews where owner = upper('&schema')))
 group by object_type
 order by 2 desc;

prompt
prompt == Column data types
select case
         when data_type like 'TIMESTAMP%' then regexp_replace(data_type, '\(\d\)', '(n)')
         when data_type like 'INTERVAL%'  then regexp_replace(data_type, '\(\d\)', '(n)', 1, 0)
         when data_type = 'NUMBER' and data_precision is null and data_scale is null then 'NUMBER (no precision)'
         when data_type = 'NUMBER' and nvl(data_scale, 0) = 0 then 'NUMBER(p) integer'
         when data_type = 'NUMBER' and data_scale < 0 then 'NUMBER(p,-s) negative scale'
         when data_type = 'NUMBER' then 'NUMBER(p,s)'
         when data_type_owner is not null and data_type_owner not in ('SYS', 'PUBLIC') then 'USER TYPE ' || data_type
         else data_type
       end data_type,
       count(*) columns,
       count(distinct table_name) tables
  from dba_tab_cols
 where owner = upper('&schema')
   and hidden_column = 'NO'
   and table_name not like 'BIN$%'
   and table_name not in (select view_name from dba_views where owner = upper('&schema'))
 group by case
         when data_type like 'TIMESTAMP%' then regexp_replace(data_type, '\(\d\)', '(n)')
         when data_type like 'INTERVAL%'  then regexp_replace(data_type, '\(\d\)', '(n)', 1, 0)
         when data_type = 'NUMBER' and data_precision is null and data_scale is null then 'NUMBER (no precision)'
         when data_type = 'NUMBER' and nvl(data_scale, 0) = 0 then 'NUMBER(p) integer'
         when data_type = 'NUMBER' and data_scale < 0 then 'NUMBER(p,-s) negative scale'
         when data_type = 'NUMBER' then 'NUMBER(p,s)'
         when data_type_owner is not null and data_type_owner not in ('SYS', 'PUBLIC') then 'USER TYPE ' || data_type
         else data_type
       end
 order by 2 desc;

prompt
prompt == Features that need attention in PostgreSQL
with
  function default_text(p_owner varchar2, p_table varchar2, p_column varchar2) return varchar2 is
    l_text long;
  begin
    select data_default into l_text
      from dba_tab_cols
     where owner = p_owner and table_name = p_table and column_name = p_column;
    return substr(l_text, 1, 4000);
  end;
select feature, count(*) items, listagg(name, ', ') within group (order by name) detail
  from (
        select 'Partitioned table: ' || partitioning_type ||
               case when subpartitioning_type <> 'NONE' then '-' || subpartitioning_type end ||
               case when interval is not null then ' (interval)' end feature,
               table_name name
          from dba_part_tables where owner = upper('&schema')
        union all
        select 'Index-organized table', table_name from dba_tables where owner = upper('&schema') and iot_type = 'IOT'
        union all
        select 'Global temporary table', table_name from dba_tables
         where owner = upper('&schema') and temporary = 'Y' and table_name not like 'RUPD$%'
        union all
        select 'Nested table storage', table_name from dba_nested_tables where owner = upper('&schema')
        union all
        select 'Virtual column', table_name || '.' || column_name from dba_tab_cols
         where owner = upper('&schema') and virtual_column = 'YES' and hidden_column = 'NO'
           and data_type <> 'XMLTYPE' and (data_type_owner is null or data_type_owner = 'SYS')
        union all
        select 'Invisible column', table_name || '.' || column_name from dba_tab_cols
         where owner = upper('&schema') and hidden_column = 'YES' and user_generated = 'YES'
        union all
        select 'Identity column (' || generation_type || ')', table_name || '.' || column_name from dba_tab_identity_cols
         where owner = upper('&schema')
        union all
        select 'Column default from sequence', table_name || '.' || column_name from dba_tab_cols
         where owner = upper('&schema') and data_default is not null and identity_column = 'NO'
           and upper(default_text(owner, table_name, column_name)) like '%NEXTVAL%'
        union all
        select 'LONG / LONG RAW column', table_name || '.' || column_name from dba_tab_cols
         where owner = upper('&schema') and data_type in ('LONG', 'LONG RAW')
        union all
        select 'ROWID / UROWID column', table_name || '.' || column_name from dba_tab_cols
         where owner = upper('&schema') and data_type in ('ROWID', 'UROWID')
        union all
        select 'Object type / collection', type_name || ' (' || typecode || ')' from dba_types where owner = upper('&schema')
        union all
        select 'IS JSON check constraint', table_name || '.' || constraint_name from dba_constraints
         where owner = upper('&schema') and constraint_type = 'C' and upper(search_condition_vc) like '%IS JSON%'
        union all
        select 'Deferrable constraint', table_name || '.' || constraint_name from dba_constraints
         where owner = upper('&schema') and deferrable = 'DEFERRABLE'
        union all
        select 'Bitmap index', index_name from dba_indexes where owner = upper('&schema') and index_type like 'BITMAP%'
        union all
        select 'Reverse key index', index_name from dba_indexes where owner = upper('&schema') and index_type like '%/REV'
        union all
        select 'Function-based or DESC index', index_name from dba_indexes
         where owner = upper('&schema') and index_type like 'FUNCTION-BASED%' and index_name not like 'I_SNAP$%'
        union all
        select 'Compressed index', index_name from dba_indexes where owner = upper('&schema') and compression = 'ENABLED'
        union all
        select 'Materialized view (' || refresh_method || ')', mview_name from dba_mviews where owner = upper('&schema')
        union all
        select 'Materialized view log', master from dba_mview_logs where log_owner = upper('&schema')
        union all
        select 'Synonym (' || decode(owner, 'PUBLIC', 'public', 'private in ' || owner) || ')', synonym_name || ' -> ' || table_name
          from dba_synonyms where table_owner = upper('&schema')
        union all
        select 'Database link', db_link from dba_db_links where owner = upper('&schema')
        union all
        select 'Scheduler job', job_name from dba_scheduler_jobs where owner = upper('&schema')
        union all
        select 'Trigger: ' || lower(trigger_type), trigger_name from dba_triggers where owner = upper('&schema')
        union all
        select 'Pipelined function', object_name || nvl2(procedure_name, '.' || procedure_name, null) from dba_procedures
         where owner = upper('&schema') and pipelined = 'YES'
        union all
        select 'Autonomous transaction', name from dba_source
         where owner = upper('&schema') and upper(text) like '%PRAGMA%AUTONOMOUS_TRANSACTION%'
        union all
        select 'Uses ' || pkg, name
          from (select distinct name, regexp_substr(upper(text), 'DBMS_[A-Z_]+|UTL_[A-Z_]+') pkg
                  from dba_source
                 where owner = upper('&schema') and regexp_like(upper(text), 'DBMS_[A-Z_]+|UTL_[A-Z_]+'))
       )
 group by feature
 order by feature
/

prompt
prompt == PL/SQL size
select type, count(distinct name) objects, count(*) lines
  from dba_source
 where owner = upper('&schema')
 group by type
 order by 3 desc;

prompt
prompt == Largest tables (rows from statistics, size includes LOB and index segments)
select t.table_name, t.num_rows, t.last_analyzed,
       round((select sum(s.bytes) from dba_segments s
               where s.owner = t.owner
                 and (s.segment_name = t.table_name
                      or s.segment_name in (select l.segment_name from dba_lobs l where l.owner = t.owner and l.table_name = t.table_name)
                      or s.segment_name in (select i.index_name from dba_indexes i where i.owner = t.owner and i.table_name = t.table_name))
             ) / 1048576) total_mb
  from dba_tables t
 where t.owner = upper('&schema')
   and t.nested = 'NO'
   and t.table_name not like 'MLOG$%'
   and t.table_name not like 'RUPD$%'
   and t.table_name not in (select mview_name from dba_mviews where owner = t.owner)
 order by total_mb desc nulls last;

exit
