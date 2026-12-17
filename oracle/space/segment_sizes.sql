set lines 220 pages 100 verify off feedback off
col segment_type for a13
col segment_name for a30
col table_name for a28
col column_name for a20
col tablespace_name for a16
col mb for 999,999,990.9
alter session set container=&1;
select s.segment_type,
       s.segment_name,
       coalesce(l.table_name, li.table_name, i.table_name, s.segment_name) table_name,
       coalesce(l.column_name, li.column_name) column_name,
       s.tablespace_name,
       sum(s.bytes)/1048576 mb
from dba_segments s
left join dba_lobs l on l.owner = s.owner and l.segment_name = s.segment_name
left join dba_lobs li on li.owner = s.owner and li.index_name = s.segment_name
left join dba_indexes i on i.owner = s.owner and i.index_name = s.segment_name
where s.owner = upper('&2')
group by s.segment_type, s.segment_name, coalesce(l.table_name, li.table_name, i.table_name, s.segment_name), coalesce(l.column_name, li.column_name), s.tablespace_name
order by mb desc
fetch first 30 rows only;
exit
