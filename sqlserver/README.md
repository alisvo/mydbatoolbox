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
| [operations/shrink_file_in_steps.sql](operations/shrink_file_in_steps.sql) | Shrinks one file in steps, reports the real size after each step and stops when it makes no progress |
| [operations/index_maintenance_after_shrink.sql](operations/index_maintenance_after_shrink.sql) | Edition-aware index maintenance of the current database: online (resumable) rebuild or reorganize |
| [operations/failoversteps.md](operations/failoversteps.md) | Runbook: planned manual failover of an Always On availability group with T-SQL |

All scripts run in SSMS or Azure Data Studio, or with `sqlcmd -i <file>`. The scripts in `tuning/` only read, apart from creating temporary tables, and they never execute the commands they generate. The two scripts in `operations/` **do** change the database: one shrinks a file, the other rebuilds and reorganizes indexes.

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
- **`shrink_cmd`:** a ready `DBCC SHRINKFILE` command. On SQL Server 2022+ and Managed Instance it includes `WAIT_AT_LOW_PRIORITY (ABORT_AFTER_WAIT = SELF)`: if the shrink cannot get the schema lock it needs to start within a minute, it gives up quietly instead of blocking other sessions while it waits. It does not cover the lock waits during page movement; see [operations/shrink_file_in_steps.sql](#shrink_file_in_stepssql). Older versions do not support that option, so it is left out there.

Shrinking fragments indexes; follow [operations/shrink_rebuild_dbs.md](operations/shrink_rebuild_dbs.md) for the whole procedure.

---

## column_length_check.sql

Set `@SchemaName`, `@TableName` and `@ColumnName` and run it in the table's database. One row: declared type, row counts, maximum and average length in characters, maximum and average size in bytes.

- `LEN` counts characters and **ignores trailing spaces**.
- `DATALENGTH` counts bytes, trailing spaces included. In `nchar` / `nvarchar` a character takes 2 bytes, and in a UTF-8 collation a `varchar` character can take up to 4 bytes.
- The comparison with the declared length shows whether a column is oversized, e.g. `nvarchar(4000)` with a longest value of 40 characters.

---

## shrink_file_in_steps.sql

Shrinks one data or log file of the current database in steps, for the procedure in [operations/shrink_rebuild_dbs.md](operations/shrink_rebuild_dbs.md). Requires SQL Server 2017 or later. Connect to the database and set:

| Variable | Default | Meaning |
|---|---|---|
| `@FileName` | `<DATA_FILE>` | Logical file name. A wrong name stops the script with a list of the database's logical names |
| `@FinalMB` | `8192` | Final size in MB. Below the used space the file cannot shrink; the script warns at the start |
| `@StepMB` | `4096` | MB removed per `DBCC SHRINKFILE` call. Smaller steps mean shorter lock periods and a stop point more often |
| `@UseLowPriority` | `1` | Adds `WAIT_AT_LOW_PRIORITY (ABORT_AFTER_WAIT = SELF)` on SQL Server 2022+, Azure SQL Database and Managed Instance. Turned off by itself on older versions |

After every step it prints the file's real size (`Step 3: 224 MB -> 215 MB (target 204 MB, 0 s)`). When a step does not make the file smaller it stops: either the file cannot get smaller, or the shrink gave up waiting for its starting lock. Run it again later to continue from where it stopped.

**What `WAIT_AT_LOW_PRIORITY` does not do:** it only covers the schema lock a shrink needs to start. While moving pages the shrink waits for row and page locks like any other session; in the test it waited 75 seconds in `LCK_M_BU` behind an open transaction and did not give up after a minute. Watch `blocking_session_id` while it runs (query in the runbook) and stop it if it waits too long. Stopping loses no work.

---

## index_maintenance_after_shrink.sql

Index maintenance for the current database after a shrink (or any time). Rowstore clustered and nonclustered indexes only, largest first, one `TRY/CATCH` per index.

| Variable | Default | Meaning |
|---|---|---|
| `@MinPageCount` | `1000` | Smaller indexes are left alone |
| `@ReorganizePercent` | `5` | Indexes below this fragmentation are left alone |
| `@RebuildPercent` | `30` | From this fragmentation on: rebuild (where online rebuild is possible) |
| `@MaxDop` | `2` | `MAXDOP` of the rebuilds |
| `@UpdateStatistics` | `1` | Update the statistics of reorganized indexes at the end |

What it does per edition:

- **Enterprise, Developer, Evaluation, Azure SQL Database, Managed Instance:** `REBUILD WITH (ONLINE = ON (WAIT_AT_LOW_PRIORITY (MAX_DURATION = 1 MINUTES, ABORT_AFTER_WAIT = SELF)), RESUMABLE = ON, MAXDOP = n)` from `@RebuildPercent`, `REORGANIZE` below it.
  - `RESUMABLE` (SQL Server 2017+) is left out for indexes that cannot use it: a computed or `rowversion` column in the key, also through the clustered key of a nonclustered index. If a rebuild still fails with a resumable-related error, it is retried once without `RESUMABLE`. These rows say `REBUILD (not resumable)`.
  - An index with `ALLOW_PAGE_LOCKS = OFF` cannot be reorganized, so it is rebuilt online whatever its fragmentation.
- **Standard, Web, Express:** `REORGANIZE` only, since rebuilds there are offline. Indexes with `ALLOW_PAGE_LOCKS = OFF` are skipped.

`REORGANIZE` does not update statistics, `REBUILD` does (with a full scan). At the end the script therefore runs `UPDATE STATISTICS` only for the indexes it reorganized, instead of `sp_updatestats` over the whole database.

Messages start with `(n/total)`, not `[n/total]`: `sqlcmd` and SQL Agent job output strip a leading bracketed part of a message, taking it for an ODBC driver prefix.

A stopped resumable rebuild stays paused and holds resources; the runbook shows how to resume or abort it.

---

## Testing

Tested on SQL Server 2019 Developer (CU32) and SQL Server 2022 Standard (CU27) in Docker. The scenario had a fragmented table with a LOB column, foreign keys, constraints, a trigger and statistics, a partitioned table, a columnstore table with deleted rows, a Query Store workload and a nearly empty 1 GB database. Every script ran without errors on both, and the generated REBUILD, REORGANIZE and SHRINKFILE commands were executed successfully.

Changes the tests led to:

- `GREATEST` (SQL Server 2022+) replaced in `all_db_status_usage_check.sql` and `shrink_status_check.sql`. Both failed on 2019 before.
- Standard edition rejects `ONLINE = ON` (`Msg 1712`), so `table_analyzer.sql` falls back to `ONLINE = OFF` there.
- The columnstore section generated the same REORGANIZE command once per rowgroup; it now generates one per index partition.

The two `operations/` scripts were tested on SQL Server 2019, 2022 and 2025 Developer and 2022 Standard in Docker, on a database with indexes fragmented from 2% to 98%, a computed column and a `rowversion` column in index keys, and a primary key with `ALLOW_PAGE_LOCKS = OFF`:

- **Index maintenance:** every path ran: resumable rebuild, rebuild without `RESUMABLE` (found in advance, and through the retry when the advance check was disabled), online rebuild because of disabled page locks, reorganize with statistics update, and the skip on Standard. Fragmentation was 0–2% afterwards. The old script in the runbook failed on the computed-column index on all three versions and left it 90% fragmented.
- **Stepwise shrink:** a target above, at and below the used space, a wrong file name, and SQL Server 2019 without `WAIT_AT_LOW_PRIORITY`. The old loop in the runbook reported "Shrunk to 60 MB" for a file that stayed at 106 MB.
- **`WAIT_AT_LOW_PRIORITY` on `DBCC SHRINKFILE`:** with an open transaction holding locks on the tables being moved, the shrink waited in `LCK_M_BU` until the transaction ended (over a minute), without giving up.
- **Failover runbook:** the queries were run on 2019, 2022 and 2025 without an availability group, to check their syntax. The failover itself needs a Windows cluster and was not tested.
