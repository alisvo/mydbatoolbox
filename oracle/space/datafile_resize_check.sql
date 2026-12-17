set lines 250 pages 100 verify off feedback off
col tablespace_name for a16
col file_name for a100
col size_mb for 999,999,990
col hwm_mb for 999,999,990
col savable_mb for 999,999,990
col cmd for a150
col objects for 999,990
col recyclebin_mb for 999,999,990
alter session set container=&1;
with hwm as (
  select file_id, max(block_id + blocks - 1) hwm_block from dba_extents group by file_id
)
select f.tablespace_name,
       f.file_name,
       ceil(f.bytes/1048576) size_mb,
       ceil(nvl(h.hwm_block, 1) * t.block_size/1048576) hwm_mb,
       ceil(f.bytes/1048576) - ceil(nvl(h.hwm_block, 1) * t.block_size/1048576) savable_mb
from dba_data_files f
join dba_tablespaces t on t.tablespace_name = f.tablespace_name
left join hwm h on h.file_id = f.file_id
where f.tablespace_name like upper('&2')
order by savable_mb desc;
with hwm as (
  select file_id, max(block_id + blocks - 1) hwm_block from dba_extents group by file_id
)
select 'alter database datafile ''' || f.file_name || ''' resize ' || ceil(nvl(h.hwm_block, 1) * t.block_size/1048576) || 'm;' cmd
from dba_data_files f
join dba_tablespaces t on t.tablespace_name = f.tablespace_name
left join hwm h on h.file_id = f.file_id
where f.tablespace_name like upper('&2')
  and ceil(f.bytes/1048576) - ceil(nvl(h.hwm_block, 1) * t.block_size/1048576) > 0
order by f.bytes - nvl(h.hwm_block, 1) * t.block_size desc;
select r.ts_name tablespace_name, count(*) objects, round(sum(r.space * t.block_size)/1048576) recyclebin_mb
from dba_recyclebin r
join dba_tablespaces t on t.tablespace_name = r.ts_name
where r.ts_name like upper('&2')
group by r.ts_name
order by recyclebin_mb desc;
exit
