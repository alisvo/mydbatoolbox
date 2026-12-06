# SQL Server scripts

The scripts carry no comments; this file explains what they do, how to run them and why they are written the way they are.

| File | Purpose |
|---|---|
| [tuning/table_analyzer.sql](tuning/table_analyzer.sql) | Everything about one table: size, columns, indexes, constraints, statistics, fragmentation with generated maintenance commands, index usage |
| [tuning/querystore_analyzer.sql](tuning/querystore_analyzer.sql) | Query Store analysis of one database: top queries, plans, hourly trend, top consumers per interval, waits, plan XML |
| [tuning/all_db_status_usage_check.sql](tuning/all_db_status_usage_check.sql) | All user databases: state, recovery model, activity since restart, data and log size and usage |
| [tuning/shrink_status_check.sql](tuning/shrink_status_check.sql) | Data and log files with at least 500 MB to gain from a shrink, with risk, effort and a ready shrink command |
| [tuning/column_length_check.sql](tuning/column_length_check.sql) | Real maximum and average length of the data in one column, against its declared type |
| [tuning/query_store.md](tuning/query_store.md) | Query Store guide: setup, settings, cleanup, the READ_ONLY problem, useful queries, a case note |
| [operations/shrink_rebuild_dbs.md](operations/shrink_rebuild_dbs.md) | Runbook: online shrink followed by index maintenance (SQL Server 2022) |
| [operations/failoversteps.md](operations/failoversteps.md) | Runbook: planned manual failover of an Always On availability group with T-SQL |

All scripts run in SSMS or Azure Data Studio, or with `sqlcmd -i <file>`. They only read, apart from creating temporary tables, and they never execute the commands they generate.

---

## table_analyzer.sql

Requires SQL Server 2017 or later (`STRING_AGG`), or Azure SQL Database / Managed Instance. Set the target at the top and run the whole script from any database:

| Variable | Default | Meaning |
|---|---|---|
| `@DatabaseName`, `@SchemaName`, `@TableName` | `YourDatabase`, `dbo`, `YourTable` | The table to inspect |
| `@FragmentationMode` | `LIMITED` | Scan mode of `sys.dm_db_index_physical_stats`. `LIMITED` is the fastest and safest for a daily check. `SAMPLED` is more accurate on large indexes and heavier. `DETAILED` is the most accurate and the heaviest; avoid it on large busy tables |
| `@MinPageCountForFragmentation` | `1000` (about 8 MB) | Smaller indexes get no maintenance hint: fragmentation on them does not matter |
| `@ReorganizeFragmentationPercent` / `@RebuildFragmentationPercent` | `5` / `30` | Fragmentation from 5% to under 30% means REORGANIZE; 30% or more means REBUILD |
| `@UseOnlineRebuild` | `1` | Generated REBUILD commands use `ONLINE = ON`. On editions without online index operations (Standard, Express, Web) the script switches to `ONLINE = OFF` by itself and says so in `CommandNote` |
| `@UseSortInTempdb` | `1` | Adds `SORT_IN_TEMPDB = ON` to REBUILD commands |
| `@UseLobCompactionForReorganize` | `1` | Adds `LOB_COMPACTION = ON` to REORGANIZE commands |
| `@GeneratePartitionLevelCommands` | `1` | On partitioned indexes, one command per partition that needs it (`... PARTITION = n`) instead of the whole index |
| `@ColumnstoreDeletedRowsPercentThreshold` | `20` | Columnstore rowgroups with this share of deleted rows get a REORGANIZE hint |

Result sets, each preceded by a `=== n. ... ===` line in the Messages tab:

1. Table overview: rows, partitions, temporal / memory-optimized flags, lock escalation
2. Table and index size summary (MB)
3. Size per index
4. Columns: type, length, identity, computed and default definitions, collation
5. Index definitions with key and included columns
6. Primary key and unique constraints
7. Outgoing foreign keys: this table references others
8. Incoming foreign keys: other tables reference this one
9. Check constraints
10. Default constraints
11. Triggers
12. Statistics with last update and modification counter
13. Rowstore fragmentation, with `MaintenanceHint`, `RecommendedCommand` and `CommandNote`
14. Columnstore rowgroup health, with one REORGANIZE command per index partition that needs it
15. Index usage since the last service restart or database attach

`MaintenanceHint` values in section 13:

| Value | Meaning |
|---|---|
| `OK` | Below the reorganize threshold |
| `CONSIDER_REORGANIZE` / `CONSIDER_REBUILD` | A command is generated |
| `IGNORE_SMALL_INDEX` | Below `@MinPageCountForFragmentation` |
| `HEAP_CONSIDER_REBUILD_OR_CLUSTERED_INDEX` | A heap with 10% or more forwarded records, or fragmented; `ALTER TABLE ... REBUILD` is generated, but a clustered index is often the better long-term fix |
| `COLUMNSTORE_SEE_SECTION_14` | Columnstore indexes are handled in section 14 |
| `NOT_EVALUATED_LOB_OR_ROW_OVERFLOW` | The row is a LOB or row-overflow allocation unit. Fragmentation is evaluated on the in-row data only; LOB pages are compacted by `REORGANIZE WITH (LOB_COMPACTION = ON)` or by a REBUILD |

Notes:

- The inspection runs as a dynamic batch after `USE [database]`, so the catalog views and `OBJECT_ID()` resolve in the target database.
- Some sections need `VIEW DATABASE STATE` or `VIEW SERVER STATE`.
- Online rebuilds can still block briefly at the start and the end, and some index types cannot be rebuilt online.
- Index usage (section 15) is reset by a service restart, a database detach/attach or offline/online, so "never used" only means "not used since then".

---

## querystore_analyzer.sql

Requires SQL Server 2017 or later, or Azure SQL Database / Managed Instance, with Query Store enabled. Query Store is per database: run the script **in the target database**.

| Variable | Default | Meaning |
|---|---|---|
| `@start_time`, `@end_time` | last 24 hours | Analysis window |
| `@display_offset` | `+03:00` | Query Store stores UTC; times are shown in this offset |
| `@top_n` | `50` | Number of queries in the ranking |
| `@top_per_interval` | `5` | Number of queries per interval in result set 4 |
| `@order_by` | `duration` | Ranking measure: `duration`, `cpu`, `logical_reads`, `physical_reads` or `executions` |
| `@vcores` | `NULL` | CPU count for the CPU % estimate; `NULL` takes `cpu_count` from `sys.dm_os_sys_info` |
| `@query_ids` | empty | To analyze specific queries, add a line such as `INSERT @query_ids (query_id) VALUES (12823839), (10708083);` after its declaration; empty means Top N by `@order_by` |
| `@show_plans_summary`, `@show_trend`, `@show_per_interval`, `@show_waits`, `@show_plan_xml` | `1` | Switch result sets 2 to 6 on or off |

Result sets:

0. **Query Store status**, always first: actual and desired state, read-only reason, storage use in %, and until when data was recorded. `query_store_status` warns when Query Store is not READ_WRITE, when nothing was recorded in the last 2 hours, or when storage is over 80% full. This follows the lesson of the case note in [query_store.md](tuning/query_store.md): do not assume Query Store is recording, check it.
1. Query ranking: totals, averages, share of all CPU and duration in the window, object name and query text
2. Plan breakdown per query
3. Per-interval trend per query, with an approximate CPU % of the instance and average concurrency
4. Top consumers per interval across all queries ("who used the CPU in which hour")
5. Wait categories per plan; needs `WAIT_STATS_CAPTURE_MODE = ON`
6. Plan details: forcing status and failures, compile times, plan XML

CPU % is `total CPU / (vcores × interval length)`. It is approximate and counts only work recorded in Query Store. On Azure SQL Database, `cpu_count` may not match the vCores of the service objective; set `@vcores` explicitly there.

---

## all_db_status_usage_check.sql

One row per user database: state, recovery model, creation date, reads and writes since the last restart (from `sys.dm_db_index_usage_stats`), last read and write, data and log file size and used space, and data use in %. Sorted by activity, least active first, to spot unused databases.

Requires SQL Server 2017 or later or Managed Instance. It switches to every database with `USE`, which Azure SQL Database does not allow.

---

## shrink_status_check.sql

Lists data and log files that would shrink by at least 500 MB. Same requirements as `all_db_status_usage_check.sql`.

- **Target size:** used space × 1.3 + 64 MB, rounded up to a multiple of 64 MB.
- **`risk`:** based on user activity since the last restart and on the file's disk writes:
  - `OLU - istedigin zaman`: no queries and almost no writes, shrink any time
  - `SORGU YOK - ama disk yazmis`: no queries, but the file was written to
  - `SAKIN - 7+ gundur bos`: quiet, nothing for more than 7 days
  - `AKTIF - mesai disi yap`: active, shrink outside business hours
- **`effort`:** based on used space: `KOLAY` (under 250 MB, seconds), `ORTA` (under 2 GB, minutes), `AGIR` (larger; plan a rebuild afterwards).
- **`shrink_cmd`:** a ready `DBCC SHRINKFILE` command. On SQL Server 2022+ and Managed Instance it includes `WAIT_AT_LOW_PRIORITY (ABORT_AFTER_WAIT = SELF)`, so the shrink steps aside instead of blocking other sessions. Older versions do not support that option, so it is left out there.

Shrinking fragments indexes; follow [operations/shrink_rebuild_dbs.md](operations/shrink_rebuild_dbs.md) for the whole procedure.

---

## column_length_check.sql

Set `@SchemaName`, `@TableName` and `@ColumnName` and run it in the table's database. One row: declared type, row counts, maximum and average length in characters, maximum and average size in bytes.

- `LEN` counts characters and **ignores trailing spaces**.
- `DATALENGTH` counts bytes, trailing spaces included. In `nchar` / `nvarchar` a character takes 2 bytes, and in a UTF-8 collation a `varchar` character can take up to 4 bytes.
- The comparison with the declared length shows whether a column is oversized, e.g. `nvarchar(4000)` with a longest value of 40 characters.

---

## Testing

Tested on SQL Server 2019 Developer (CU32) and SQL Server 2022 Standard (CU27) in Docker. The scenario had a fragmented table with a LOB column, foreign keys, constraints, a trigger and statistics, a partitioned table, a columnstore table with deleted rows, a Query Store workload and a nearly empty 1 GB database. Every script ran without errors on both, and the generated REBUILD, REORGANIZE and SHRINKFILE commands were executed successfully.

Changes the tests led to:

- `GREATEST` (SQL Server 2022+) replaced in `all_db_status_usage_check.sql` and `shrink_status_check.sql`. Both failed on 2019 before.
- Standard edition rejects `ONLINE = ON` (`Msg 1712`), so `table_analyzer.sql` falls back to `ONLINE = OFF` there.
- The columnstore section generated the same REORGANIZE command once per rowgroup; it now generates one per index partition.
