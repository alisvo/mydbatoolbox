# Oracle tablespace growth analysis: query set

Read-only queries for finding out why a tablespace is growing fast. Tablespace, schema, table, column and directory names are anonymised; put your own values in the `define` lines below.

## Usage

On the server, once the Oracle environment is set (`. oraenv`):

```bash
sqlplus / as sysdba
```

Define the variables at the start of the session:

```sql
set lines 200 pages 200
define TS      = 'TABLESPACE_NAME'    -- tablespace under investigation
define OWNER   = 'SCHEMA_NAME'        -- schema that owns the tables
define TABLE1  = 'TABLE_1'            -- fastest-growing table from step 5
define TABLE2  = 'TABLE_2'            -- second table from step 5
define DATECOL = 'DATE_COLUMN'        -- row creation date column
define TEXTCOL = 'TEXT_COLUMN'        -- error/description text column
define BLOCK   = 8192                 -- tablespace block size
```

If you do not know the block size:

```sql
select block_size from dba_tablespaces where tablespace_name = '&TS';
```

`TABLE1`, `TABLE2`, `DATECOL` and `TEXTCOL` are not known up front; pick them from the output of steps 4, 5 and 7.

## Notes

- The `dba_hist_*` views in steps 3, 5 and 6 require a **Diagnostics Pack licence**.
- Steps 8 and 9 use `sample block (1)`, a 1% sample; the counts are estimates (`count(*)*100`). On tables of tens of GB each can take several minutes. A full scan takes far longer and puts I/O load on production.
- If AWR retention is short (the default is 8 days), use the datafile creation dates in step 2 and the monthly distribution in step 8 for the longer-term picture.
- These are the queries that were actually run, with names turned into variables; they have not been tested separately in this parameterised form.

---

## 1. Tablespace usage

Usage against the maximum size including autoextend. Use it to find the tablespace over your threshold.

```sql
col tablespace_name for a30
select tablespace_name,
       round(used_space*&BLOCK/1024/1024/1024,1)      used_gb,
       round(tablespace_size*&BLOCK/1024/1024/1024,1) max_gb,
       round(used_percent,2)                          pct
from dba_tablespace_usage_metrics
order by 4 desc;
```

If tablespaces have different block sizes, the GB columns are correct only for those matching `&BLOCK`; `pct` is correct in every case.

Usage against the current datafile size only (autoextend excluded):

```sql
select d.tablespace_name,
       round(d.gb,1) alloc_gb,
       round((d.gb-nvl(f.gb,0))/d.gb*100,2) alloc_pct
from (select tablespace_name, sum(bytes)/1073741824 gb
        from dba_data_files group by tablespace_name) d
left join (select tablespace_name, sum(bytes)/1073741824 gb
             from dba_free_space group by tablespace_name) f
  on d.tablespace_name = f.tablespace_name
order by 3 desc;
```

## 2. Datafiles and their creation dates

Shows whether the files have hit their autoextend limit and whether the interval between new files is shrinking.

```sql
col file_name for a70
select file_name,
       round(bytes/1073741824,1)    gb,
       autoextensible               aut,
       round(maxbytes/1073741824,1) max_gb,
       online_status
from dba_data_files
where tablespace_name = '&TS'
order by file_id;

col name for a60
select name,
       to_char(creation_time,'YYYY-MM-DD HH24:MI') created,
       round(bytes/1073741824,1) gb
from v$datafile
where ts# = (select ts# from v$tablespace where name = '&TS')
order by creation_time;
```

## 3. AWR coverage

Checks how many days of history are available.

```sql
select retention, snap_interval from dba_hist_wr_control;

select min(begin_interval_time) first_snap,
       max(begin_interval_time) last_snap,
       count(*) snap_count
from dba_hist_snapshot;
```

Tablespace-level usage history (empty in some environments; if so, go to steps 5 and 6):

```sql
select trunc(s.begin_interval_time) day,
       round(max(u.tablespace_usedsize)*&BLOCK/1073741824,2) used_gb
from dba_hist_tbspc_space_usage u
join dba_hist_snapshot s on s.snap_id = u.snap_id and s.dbid = u.dbid
where u.tablespace_id = (select ts# from v$tablespace where name = '&TS')
group by trunc(s.begin_interval_time)
order by 1;
```

## 4. Largest segments

```sql
col owner for a15
col segment_name for a35
col segment_type for a15
select owner, segment_name, segment_type,
       round(sum(bytes)/1073741824,1) gb,
       count(*) parts
from dba_segments
where tablespace_name = '&TS'
group by owner, segment_name, segment_type
order by 4 desc
fetch first 15 rows only;
```

## 5. AWR: growth by segment

Shows which objects grew within the AWR window. The most decisive query of the analysis.

```sql
col object_name for a50
col object_type for a12
select o.object_name, o.object_type,
       round(sum(s.space_allocated_delta)/1048576) alloc_mb,
       round(sum(s.space_used_delta)/1048576)      used_mb,
       sum(s.db_block_changes_delta)               blk_chg
from dba_hist_seg_stat s
join dba_hist_seg_stat_obj o
  on o.dbid = s.dbid and o.ts# = s.ts#
 and o.obj# = s.obj# and o.dataobj# = s.dataobj#
where s.ts# = (select ts# from v$tablespace where name = '&TS')
group by o.object_name, o.object_type
order by 3 desc nulls last
fetch first 14 rows only;
```

## 6. AWR: daily growth

For working out the daily growth rate and how many days the remaining space will last.

```sql
select trunc(n.begin_interval_time) day,
       round(sum(s.space_allocated_delta)/1048576) alloc_mb,
       round(sum(s.space_used_delta)/1048576)      used_mb
from dba_hist_seg_stat s
join dba_hist_snapshot n on n.snap_id = s.snap_id and n.dbid = s.dbid
where s.ts# = (select ts# from v$tablespace where name = '&TS')
group by trunc(n.begin_interval_time)
order by 1;
```

Days remaining ≈ (max_gb − used_gb) / average daily growth.

## 7. Statistics and columns of the growing tables

For row counts, average row length, and the names of the date and text columns.

```sql
col table_name for a32
select table_name, num_rows, avg_row_len,
       to_char(last_analyzed,'YYYY-MM-DD') analyzed
from dba_tables
where owner = '&OWNER'
  and table_name in ('&TABLE1','&TABLE2');

col column_name for a30
col data_type for a20
select table_name, column_name, data_type, data_length
from dba_tab_columns
where owner = '&OWNER'
  and table_name in ('&TABLE1','&TABLE2')
order by table_name, column_id;
```

## 8. Monthly row distribution (1% sample)

Shows in which month the growth started. Repeat for `&TABLE2`.

```sql
select to_char(&DATECOL,'YYYY-MM') month,
       count(*)*100 est_rows
from &OWNER..&TABLE1 sample block (1)
group by to_char(&DATECOL,'YYYY-MM')
order by 1 desc
fetch first 8 rows only;
```

## 9. Most frequent texts in the last 30 days (1% sample)

For finding the dominant error message in an error/log table.

```sql
col d for a90
select substr(&TEXTCOL,1,90) d,
       count(*)*100 est_rows
from &OWNER..&TABLE1 sample block (1)
where &DATECOL > sysdate-30
group by substr(&TEXTCOL,1,90)
order by 2 desc
fetch first 6 rows only;
```

---

## Appendix: checks before adding a datafile

Part of preparing to add space, not of the growth analysis.

Disk usage (operating system):

```bash
df -hP | grep -v tmpfs
```

OMF and FRA destinations:

```sql
col name for a35
col value for a50
select name, value
from v$parameter
where name like 'db_create%' or name = 'db_recovery_file_dest';
```

Is there a standby (if so, adding a datafile affects the standby side too):

```sql
select name, value
from v$parameter
where name in ('standby_file_management','log_archive_dest_2',
               'log_archive_config','db_file_name_convert','db_block_size');

select name, cdb, database_role, log_mode, open_mode from v$database;
```

Adding a datafile (this makes a change; adjust path and sizes to your environment):

```sql
-- To the OMF destination:
ALTER TABLESPACE &TS ADD DATAFILE SIZE 1G AUTOEXTEND ON NEXT 1G MAXSIZE 32767M;

-- With an explicit path:
ALTER TABLESPACE &TS ADD DATAFILE '/<mount>/<DB_NAME>/datafile/<file_name>.dbf'
  SIZE 1G AUTOEXTEND ON NEXT 1G MAXSIZE 32767M;
```
