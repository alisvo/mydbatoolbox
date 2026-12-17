set lines 220 pages 100 verify off feedback off
col owner for a15
col table_name for a28
col column_name for a20
col securefile for a10
col compression for a11
col deduplication for a13
col in_row for a6
col mb for 999,999,990.9
alter session set container=&1;
select l.owner, l.table_name, l.column_name, l.securefile, l.compression, l.deduplication, l.in_row,
       (select sum(s.bytes) from dba_segments s where s.owner = l.owner and s.segment_name = l.segment_name)/1048576 mb
from dba_lobs l
where l.owner like upper('&2')
  and l.owner not in (select username from dba_users where oracle_maintained = 'Y')
order by mb desc nulls last;
exit
