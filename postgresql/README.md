# PostgreSQL scripts

The scripts carry no comments; this file explains what they do, how to run them and why they are written the way they are.

| Script | Purpose |
|---|---|
| [misc/general_dbcheck.sql](misc/general_dbcheck.sql) | One-shot health report of a server and the current database |
| [operations/grant_default_privileges.sql](operations/grant_default_privileges.sql) | Creates a read/write role for an application, including privileges on tables created later |
| [operations/create_read_only_azure_pg_flexible.sql](operations/create_read_only_azure_pg_flexible.sql) | Creates a login that can read every table in every database of the server |
| [misc/check_all_privs_of_user.sql](misc/check_all_privs_of_user.sql) | Lists every privilege a role has, directly or through other roles |
| [tuning/querystore_top_queries.sql](tuning/querystore_top_queries.sql) | Most expensive queries of a time window from Azure Query Store, with a cost profile |
| [tuning/last_7_days_performance.sql](tuning/last_7_days_performance.sql) | Daily workload summary from Azure Query Store |
| [tuning/compare_between_two_timeline_with_query_ids.sql](tuning/compare_between_two_timeline_with_query_ids.sql) | Before/after comparison of specific queries against the rest of the workload, from Azure Query Store |
| [tuning/vacuum_needed_tables.sql](tuning/vacuum_needed_tables.sql) | Tables that need VACUUM and/or ANALYZE, with the reason and a ready command |
| [tuning/finding_non_analyze_tables.sql](tuning/finding_non_analyze_tables.sql) | Tables with missing, partial or stale planner statistics |
| [tuning/xid_wraparound_check.sql](tuning/xid_wraparound_check.sql) | Transaction ID and multixact age per database, and the tables that hold it back |
| [tuning/table_statistics_query.sql](tuning/table_statistics_query.sql) | Full statistics profile of the tables you name |
| [tuning/table_sizes.sql](tuning/table_sizes.sql) | Largest tables with table, index and TOAST sizes, row estimates and dead rows |
| [tuning/unused_indexes.sql](tuning/unused_indexes.sql) | Indexes that are never scanned, with a drop command; can also list every index with its usage |
| [tuning/finding_duplicate_indexes.sql](tuning/finding_duplicate_indexes.sql) | Exact duplicate indexes, which copy to keep and a drop command for the rest |
| [tuning/index_building_process_query.sql](tuning/index_building_process_query.sql) | Progress of running `CREATE INDEX` / `REINDEX` commands and what they wait on |
| [tuning/pg_stat_statements_top.sql](tuning/pg_stat_statements_top.sql) | Most expensive queries since the last `pg_stat_statements` reset, with a cost profile |
| [streaming_replication/replica_check.sql](streaming_replication/replica_check.sql) | Health of every replication connection and replication slot, with a status per row |
| [streaming_replication/failover_status_check.sql](streaming_replication/failover_status_check.sql) | A node's role, timeline and promote time, and whether replication in the new direction is ready after a switchover |
| [space/bloat_reclaim_runbook.md](space/bloat_reclaim_runbook.md) | Runbook (in Turkish): finding bloat and reclaiming space with VACUUM, VACUUM FULL, pg_repack and REINDEX, with measured time, WAL, disk and locking |
| [space/table_bloat_estimate.sql](space/table_bloat_estimate.sql) | Table bloat estimated from planner statistics, without reading the data or any extension |
| [space/index_bloat_estimate.sql](space/index_bloat_estimate.sql) | B-tree index bloat estimated from planner statistics, deduplication included |
| [space/bloat_measure.sql](space/bloat_measure.sql) | Free and dead space of one table, its TOAST table and its indexes, measured with `pgstattuple` |
| [space/vacuum_horizon_blockers.sql](space/vacuum_horizon_blockers.sql) | Sessions, prepared transactions, replication slots and standbys that stop VACUUM from removing dead rows |
| [space/reclaim_leftovers.sql](space/reclaim_leftovers.sql) | Invalid indexes and pg_repack objects left by interrupted operations, with the command that cleans each up |
| [backup/backup_restore_runbook.md](backup/backup_restore_runbook.md) | Runbook (in Turkish): `pg_dump` and `pg_basebackup` backups, restoring one table, point-in-time recovery and restore drills, with measured times |
| [backup/pg_dump_backup.sh](backup/pg_dump_backup.sh) | Dumps every database and the roles, checks each dump and removes old backups only after a fully successful run |
| [backup/archive_status.sql](backup/archive_status.sql) | Whether WAL archiving works, how many WAL files wait to be archived and the size of `pg_wal` |
| [backup/recovery_status.sql](backup/recovery_status.sql) | During a point-in-time recovery or on a standby: replay position, recovery target, pause state and the next step |
| [problems/pg_errors_quick_guide.md](problems/pg_errors_quick_guide.md) | Quick guide (in Turkish) to common PostgreSQL errors: the exact message, what the server log adds, where to look and the fix |
| [partitioning/partitioning_runbook.md](partitioning/partitioning_runbook.md) | Runbook (in Turkish): what partitioning is, when it helps, converting a large table offline and online, and daily maintenance, with measured time, WAL, disk and locking |
| [partitioning/partition_candidates.sql](partitioning/partition_candidates.sql) | Large regular tables with what matters for partitioning them: date columns, primary key, incoming foreign keys |
| [partitioning/partition_overview.sql](partitioning/partition_overview.sql) | Partitioned tables with key, partition count, size and first and last bound |
| [partitioning/partition_problems.sql](partitioning/partition_problems.sql) | Partitions running out, rows in the default partition, interrupted detaches, invalid parent indexes, missing parent statistics |
| [partitioning/create_future_partitions.sql](partitioning/create_future_partitions.sql) | Generates the commands that add the next partitions to a date-partitioned table |
| [upgrades/pg_upgrade_example.md](upgrades/pg_upgrade_example.md) | Guide (in Turkish): major version upgrade with `pg_upgrade` on RHEL-based systems, with 15 to 18 as the example |

---

## general_dbcheck.sql

Run it in the database you want to look at:

```bash
psql -d <database> -f misc/general_dbcheck.sql
```

Requires PostgreSQL 13 or later. It works on a primary and on a standby. To see other users' query text in sections 5 and 6, the user needs `pg_read_all_stats` (or `pg_monitor`). Without it those queries show `<insufficient privilege>`.

| # | Section | Scope | What it shows |
|---|---|---|---|
| 1 | Overview | Server, current DB | Database size, server version, primary or standby, start time and uptime |
| 2 | Connections | Server, current DB | Client connections against `max_connections` (all databases), then this database's connections by state |
| 3 | Largest tables | Current DB | Top 5 tables by total size: table, indexes and TOAST together. A partitioned table is shown once, with the sum of its partitions |
| 4 | Cache | Current DB | Buffer cache hit ratio since the last statistics reset |
| 5 | Long running | Server | Top 5 by duration: queries running for more than 5 minutes, and transactions open for more than 5 minutes, measured from the transaction start. This includes `idle in transaction` sessions and sessions that keep running short queries inside one old transaction; those are marked `open transaction, current query hh:mm:ss`. Long open transactions stop vacuum from cleaning up |
| 6 | Blocked sessions | Server | Top 5 sessions waiting on a lock, with the pids that block them |
| 7 | Dead tuples | Current DB | Top 5 tables by dead tuples, with the dead percentage and the last (auto)vacuum |
| 8 | Wraparound | Server | Top 3 databases by transaction ID age and multixact age, as a percentage of the 2^31 hard limit. With default settings autovacuum starts an anti-wraparound vacuum at 200 million (`autovacuum_freeze_max_age`, about 9% of the limit), so values well above that mean vacuum is falling behind |
| 9 | Replication | Server | On a standby: time since the last replayed transaction. Connected replicas or WAL receivers with their replay lag in bytes and time |
| 10 | Replication slots | Server | Every slot, inactive ones first, with the WAL it keeps. An inactive slot holds WAL forever and can fill the disk |

Empty sections print `None` instead of disappearing.

---

## grant_default_privileges.sql

Creates (if needed) a `NOLOGIN` read/write role for an application schema and gives it:

- `CONNECT` on the database and `USAGE` on the schema,
- `SELECT, INSERT, UPDATE, DELETE` on all existing tables, views and foreign tables, and `USAGE, SELECT` on all existing sequences,
- the same privileges on tables and sequences that the creator roles create **from now on** (`ALTER DEFAULT PRIVILEGES`),
- membership of the role to the application's login users.

It is a `DO` block, so it runs in any client (psql, DBeaver, pgAdmin). Set the variables at the top, connect to the target database, and run it. Running it again is safe.

| Variable | Meaning |
|---|---|
| `v_database` | Target database. The script stops if you are connected to a different one |
| `v_schema` | Application schema |
| `v_creators` | Roles that create the application's tables, e.g. the owner and the migration user |
| `v_rw_role` | Name of the read/write role |
| `v_members` | Login users that get the role |

### The default privileges trap

`ALTER DEFAULT PRIVILEGES FOR ROLE x` only applies to objects that **x** creates. If a table is created by any other role, the application gets `permission denied` on it, even though the script ran without errors. This is the most common reason "the grants stopped working". Therefore:

- List in `v_creators` every role that creates tables: the schema owner, the migration tool's user, a DBA account.
- The script warns when the schema already contains objects owned by roles that are not in `v_creators`.
- To see whose objects a role's default privileges cover, run `check_all_privs_of_user.sql`. The Default_ACL rows say "objects created by ...".

### Running as a non-superuser (e.g. Azure Database for PostgreSQL)

The Azure admin is not a superuser, so some steps need extra privileges. The script stops or warns with the exact command to run:

| Message | Cause | Fix |
|---|---|---|
| `must be a member of <creator> to set default privileges for it` (PostgreSQL 14 and 15) | `ALTER DEFAULT PRIVILEGES FOR ROLE x` requires membership of x | `GRANT <creator> TO <admin>;` |
| `must be a member of <creator> and inherit its privileges to set default privileges for it` (PostgreSQL 16+) | Since 16, membership alone is not enough: the admin must also inherit the privileges of x. A `NOINHERIT` admin, or a membership granted `WITH INHERIT FALSE`, does not | `GRANT <creator> TO <admin> WITH INHERIT TRUE;` |
| `Not granted on N existing object(s) owned by roles that <admin> cannot act as` | Privileges on an object can only be granted by its owner (or a member of the owner role) | Run the script as that owner, or grant the admin membership of the owner role. The other objects are still granted |
| `may not grant role <rw_role> to <user>` | Only the creator of a role, or a role with `ADMIN OPTION` on it, may grant it (PostgreSQL 16+) | Run as the role's creator, or `GRANT <rw_role> TO <admin> WITH ADMIN OPTION;` |
| `no privileges were granted for "<database>"` / `"<schema>"` | The admin does not own the database or schema | Run as the database or schema owner. On Azure the admin usually owns the databases it created |

The creator roles also need `CREATE` on the schema to create tables. Since PostgreSQL 15, `PUBLIC` no longer has `CREATE` on the `public` schema; only the database owner does. The script does not grant `CREATE`.

### Why existing objects are granted one by one

`GRANT ... ON ALL TABLES IN SCHEMA` fails as a whole as soon as the schema holds one table the current user cannot grant on. A non-superuser admin would then get nothing at all. The script grants each object separately and lists the ones it skipped.

---

## create_read_only_azure_pg_flexible.sql

Creates a server-wide read-only login, for reporting tools or support staff. Set the role name in the first line (`v_role`, default `newuser23`) and run it in pgAdmin's Query Tool, connected to any database. Requires PostgreSQL 14 or later. Running it again is safe.

| Step | What it does |
|---|---|
| Role | Creates the role with `LOGIN` and **no password** if it does not exist yet |
| `pg_read_all_data` | Grants it: `SELECT` on every table, view and sequence and `USAGE` on every schema, in every database, including objects created later. No per-table grants or default privileges are needed |
| `CONNECT` | Grants `CONNECT` on every database that accepts connections, except `azure_maintenance` and `azure_sys`. This matters only where `CONNECT` was revoked from `PUBLIC`; databases created later need another run |
| Read-only default | `ALTER ROLE ... SET default_transaction_read_only = on`, so sessions start read-only and DDL or writes fail even where some privilege would allow them. The user can switch it off with `SET`, so it is a safety net, not a security boundary |
| PostgreSQL 14 | Warns that `PUBLIC` can still create objects in schema `public` on 14, so the user could create tables there; `REVOKE CREATE ON SCHEMA public FROM PUBLIC;` in each database closes that (default since 15) |

### Setting the password

The script deliberately does not set a password. After it runs, open **pgAdmin > Tools > PSQL Tool** (or right-click the server > PSQL Tool) and run:

```
\password newuser23
```

psql asks for the password twice, turns it into a SCRAM-SHA-256 hash on the client and sends only the hash. `CREATE ROLE ... PASSWORD 'plain text'`, by contrast, sends the password as text: it ends up in the server log when statements are logged, can appear in `pg_stat_statements`, and stays in the query history and in any script file kept in git. With `log_statement = all` the test showed exactly that: `\password` logged only the hash, `CREATE ROLE ... PASSWORD` logged the password itself.

PSQL Tool needs psql's location set in pgAdmin (**Preferences > Paths > Binary paths**). Desktop pgAdmin normally has it. A central web pgAdmin may have PSQL Tool disabled by its administrator.

### Scope and caveats

- `pg_read_all_data` reads **everything**, in all databases. For a user that may only read one database or schema, grant `SELECT` per schema instead, with default privileges as in `grant_default_privileges.sql`.
- It does not bypass row-level security. On tables with RLS policies the user sees only the rows the policies allow.
- Granting `pg_read_all_data` needs a superuser or a role that holds it `WITH ADMIN OPTION`. Otherwise the script stops with that message, and nothing is created: the `DO` block is one transaction. Whether the Azure admin may grant it was not tested here.
- A non-owner admin gets `no privileges were granted for "<database>"` warnings for databases it does not own; run as the database owner for those.

---

## check_all_privs_of_user.sql

Set the role name in the first line (`'test_user'`) and run it in the database whose objects you want to check:

```bash
psql -d <database> -f misc/check_all_privs_of_user.sql
```

| Level | Rows |
|---|---|
| Cluster | Role attributes (LOGIN, SUPERUSER, CREATEROLE, CREATEDB, REPLICATION, BYPASSRLS, NOINHERIT), role memberships, predefined roles and what they grant implicitly |
| Database | Database ownership and `CONNECT` / `CREATE` / `TEMPORARY` on every database |
| Schema | Schema ownership and `USAGE` / `CREATE` |
| Object | Tables, views, materialized views, partitioned and foreign tables, sequences, functions and procedures (with argument types) |
| Column | Column-level privileges (`GRANT SELECT (col) ...`) |
| Default_ACL | Default privileges, with the schema and the role whose new objects they apply to |

How to read the `via_role` column:

- **The role itself, or a role it inherits from:** the privilege is usable directly.
- **`<role> (only after SET ROLE)`:** the privilege comes through a role that is not inherited. The cause is either a `NOINHERIT` target role or a membership granted `WITH INHERIT FALSE` (PostgreSQL 16+). The user has to run `SET ROLE <role>` first. The membership row says the same.
- **Role attributes:** SUPERUSER, CREATEDB and the like are **never** inherited. When they come from a granted role, the row says so.
- **`PUBLIC`:** the privilege is given to everyone. Functions are executable by `PUBLIC` by default, so every function shows a `PUBLIC` `EXECUTE` row unless it was revoked.

Cluster and database rows cover the whole server. Schema, object, column and default privilege rows cover only the database you are connected to; run the script in each database. Privileges that come from predefined roles such as `pg_read_all_data` do not appear per object. They are listed once under `predefined_role`.

The owner of a database is automatically a member of `pg_database_owner` in that database, although no `GRANT` shows it. The report lists this as `MEMBER (implicit: owner of this database)`, together with the privileges that come with it. Since PostgreSQL 15 this role owns schema `public`, so the database owner can create objects there.

---

## Tables: size, vacuum, analyze and wraparound

`general_dbcheck.sql` shows the top 5 tables by dead tuples and the top 3 databases by age, enough to notice a problem. The scripts below are the drill-down: why, which table, and what to run. All of them work on the database you are connected to, except the database-level part of `xid_wraparound_check.sql`, which covers the whole server.

### vacuum_needed_tables.sql

Lists the tables that autovacuum should have processed, or that need attention, with a `maintenance_suggestion`, the `reason` and a `suggested_command`.

- Thresholds are computed the way autovacuum computes them: `threshold + scale_factor × reltuples`, using the table's own `autovacuum_*` settings when it has them. On PostgreSQL 18 the vacuum threshold is also capped by `autovacuum_vacuum_max_threshold` (default 100 million, `-1` turns the cap off).
- A table is flagged when its dead tuples or changed rows exceed those thresholds, when it has 10% or more dead tuples and at least 10,000 of them, or when it has never been analyzed. "Never analyzed" means no analyze time and no statistics (`reltuples <= 0`), so a table whose timestamps were lost in a restart is not reported.
- `CHECK_AUTOVACUUM_DISABLED` comes first: tables with `autovacuum_enabled = false` are never vacuumed or analyzed automatically.
- Being over a threshold means autovacuum should already be working on the table. A table that stays in the list is a sign that autovacuum is falling behind or blocked.
- Temporary tables are left out: autovacuum cannot process them, and neither can another session.

### finding_non_analyze_tables.sql

Looks at planner statistics, which `vacuum_needed_tables.sql` covers only partly. One row per table with a problem, ordered by the `durum` label, then by size, with an `ANALYZE` command:

| `durum` | Meaning |
|---|---|
| `1-partitioned: ...` | A partitioned table without statistics of its own. Autovacuum analyzes the partitions but **never the partitioned table itself**, so queries over the whole table can be planned badly. Run `ANALYZE` on it manually, e.g. after large loads |
| `2-hiç analiz edilmemiş (veri var)` | Has rows, has never been analyzed |
| `3-satır var ama kolon istatistiği yok` | Has a row count, but no column statistics |
| `4-bazı kolonların istatistiği eksik` | Some columns have no statistics. Columns with statistics turned off (`SET STATISTICS 0`) and virtual generated columns (PostgreSQL 18), which never have statistics, do not count |
| `5-eskimiş (autovacuum analyze eşiği aşıldı)` | Rows changed since the last analyze exceed autovacuum's analyze threshold (`threshold + scale_factor × reltuples`, with per-table settings) |
| `6-hiç analiz edilmemiş (boş tablo, önemsiz)` | Never analyzed, but empty |
| `7-zaman bilgisi yok ama istatistik mevcut ...` | Statistics exist, but the analyze timestamps are gone, usually after a restart or a statistics reset |

Notes:

- Requires PostgreSQL 14 or later. Before 14, a never-analyzed table has `reltuples = 0` instead of `-1`, so label 2 never appears.
- `pg_stats` only shows columns the current user may read, so run the script as the table owner or a superuser. Otherwise columns look as if they had no statistics.

### xid_wraparound_check.sql

Two result sets.

**Per database:** transaction ID age and multixact age, each as a percentage of two limits:

- **`autovacuum_freeze_max_age` / `autovacuum_multixact_freeze_max_age`** (default 200 million / 400 million). At 100%, autovacuum starts an aggressive anti-wraparound vacuum, even where autovacuum is disabled. Values well above 100% mean that vacuum cannot keep up or is blocked.
- **The wraparound limit of 2^31.** Near it, PostgreSQL stops accepting new transactions until the database is vacuumed.

Every database is listed, also those that do not accept connections, such as `template0` (`allows_connections` = `f`). They age like the others and count towards the server's limit. Autovacuum normally freezes them.

**Per table:** the 50 oldest tables and materialized views across all schemas, system catalogs included. Each row shows:

- **Ages:** the table's own age and its TOAST table's age, the larger of the two as `effective_xid_age`, the multixact age, the size and the last vacuum.
- **TOAST:** TOAST tables are shown next to their parent table instead of as separate `pg_toast_NNN` rows. A vacuum of the parent also vacuums its TOAST table.
- **Temporary tables** are included and marked `temporary`. Neither autovacuum nor `VACUUM` from another session can freeze them. A temporary table of a long-lived or forgotten session can therefore keep the database's age growing; in the test it stayed the oldest table after everything else was frozen. The fix is to end that session.

Per-table overrides of `autovacuum_freeze_max_age` are not taken into account in the percentages.

### table_statistics_query.sql

Everything `pg_stat_user_tables` and the size functions say about specific tables, for a closer look at tables found by the scripts above:

- sizes of the table, indexes and TOAST, and the index count,
- live and dead tuples, and bytes per row,
- sequential and index scans with their last time,
- inserts, updates, deletes and the HOT update ratio,
- rows changed since the last analyze, vacuum and analyze times and counts,
- the table's own settings (`reloptions`).

Replace `'table_a', 'table_b'` in the `WHERE` clause with the table names. Requires PostgreSQL 16 or later (`last_seq_scan`, `last_idx_scan`). The filter matches the table name in every schema.

### table_sizes.sql

The largest tables of the current database, for a quick look at where the space goes. Settings: `schema_name` (`NULL` for all) and `top_n` (`50`).

- **Partitioned tables** are shown once, with the sum of their partitions and the partition count. Partitions are not listed separately.
- **Materialized views** are included; temporary tables and system schemas are not.
- **Sizes:** `table_size` (data, free space map and visibility map) + `index_size` + `toast_size` = `total_size`.
- **`est_rows`** is the planner's estimate (`reltuples`), updated by `ANALYZE` and `VACUUM`. It survives a statistics reset. `NULL` means the table, or one of its partitions, has never been analyzed or vacuumed.
- **`dead_rows`, `dead_pct`** come from the statistics counters, which a statistics reset sets back to zero. For what to do about dead rows, use `vacuum_needed_tables.sql`.
- **`last_analyzed`** is the later of the manual and the automatic analyze. For a partitioned table it is the oldest partition's.

---

## Indexes

### unused_indexes.sql

Indexes the planner has not used since the statistics were last reset. Every index slows down writes and takes space, so an index that is never read is pure cost. Settings:

| Setting | Default | Meaning |
|---|---|---|
| `max_scans` | `0` | List indexes with at most this many scans. `NULL` lists every index, which turns the script into a usage report and an index map with definitions |
| `only_droppable` | `true` | Hide indexes that must not simply be dropped (see `protected_by`). Set to `false` to see them too |
| `schema_name` | `NULL` (all) | Limit to one schema |

| Column | Meaning |
|---|---|
| `scans`, `last_scan` | Index scans since the last statistics reset. `last_scan` needs PostgreSQL 16 or later and is empty before that |
| `index_size`, `partitions` | For an index on a partitioned table: the sum over all partitions, and the number of partitions |
| `table_writes` | Rows inserted, updated and deleted in the table over the same period: the cost the index adds |
| `status` | `INVALID`: a `CREATE INDEX CONCURRENTLY` or `REINDEX CONCURRENTLY` that failed. It is never used for reads but is still updated on every write. Drop it and build it again if it is needed.<br>`INVALID, may still be building`: a `CREATE INDEX`, `REINDEX` or `VACUUM` is running on the table right now, so the index may simply not be finished. No drop is suggested; run the script again when the command ends |
| `protected_by` | `primary key`, `constraint` (UNIQUE, EXCLUDE, or the target of a foreign key), `replica identity` or `unique`. These enforce rules or are needed for logical replication even when no query reads them, so no drop is suggested |
| `suggested_drop` | `DROP INDEX CONCURRENTLY`, or plain `DROP INDEX` for an index on a partitioned table, which takes a lock |
| `stats_reset`, `server_started` | How long the counters have been collecting. Empty `stats_reset` means never reset |

Before you drop anything:

- **Is the counting period long enough?** If the statistics were reset last week, an index used by a month-end report will look unused. Counters survive a normal restart but are lost after a crash or an immediate shutdown.
- **Read replicas:** counters are per server. An index unused on the primary can be the one a read replica depends on; check there too.
- **Partitioned tables:** the scans of all partitions are added up to judge the parent index. A partition index attached to a parent index cannot be dropped on its own, so it is never listed separately.

### finding_duplicate_indexes.sql

Finds indexes that are exact copies of another index on the same table, run in the current database. Two indexes count as duplicates only when all of these match: access method, columns in order, `INCLUDE` columns, operator classes, collations, sort options (`DESC`, `NULLS FIRST`), index expressions and the partial-index predicate. An index on `(a)` and one on `(a, b)` are not duplicates here, even though the second can often serve the first's queries; judge those by hand.

For every group of copies one index is kept. The keeper is chosen in this order:

1. primary key,
2. an index used by a constraint (UNIQUE, EXCLUDE) or referenced by a foreign key,
3. a partition index attached to an index on the partitioned parent,
4. the replica identity index,
5. a unique index,
6. the most scanned (`idx_scan`), then the largest, then the oldest.

Every other copy is listed with a `suggested_drop` command, except in these cases:

- **Never listed:** primary keys, the replica identity index and partition indexes attached to a parent index. Dropping those either fails or changes behavior.
- **Unique copies:** listed only when the keeper is also unique, with the same `DEFERRABLE` setting and the same `NULLS NOT DISTINCT` setting. A plain index next to a unique one is always listed.
- **`MANUAL`:** the copy belongs to a constraint (for example two `UNIQUE` constraints on the same column). Drop the constraint with `ALTER TABLE ... DROP CONSTRAINT` instead.
- **Index on a partitioned table:** suggested as `DROP INDEX` without `CONCURRENTLY`, which PostgreSQL does not support there. It takes a lock on the table and all partitions.

Before you drop anything:

- `idx_scan` counts scans on this server only, since the last statistics reset. Copies with zero scans here may still be used on a read replica; check there too.
- Temporary tables are skipped.
- `NULLS NOT DISTINCT` (PostgreSQL 15+) is read in a way that also works on older versions, so the same script runs on 14 and on 17.

### index_building_process_query.sql

Progress of running `CREATE INDEX` and `REINDEX` commands, from `pg_stat_progress_create_index`. One row per command, for all databases of the server. Names can only be looked up in the database you are connected to; for a command in another database `table_name` and `index_name` show `oid N in database X`.

| Column | Meaning |
|---|---|
| `phase` | Current step. `CONCURRENTLY` builds go through several waits and two table scans |
| `phase_pct` | Progress of the current phase, not of the whole command. Based on blocks when the phase counts blocks, otherwise on tuples |
| `blocks_*`, `tuples_*` | The raw counters behind `phase_pct` |
| `partitions` | `done/total` when building on a partitioned table |
| `elapsed` | Time since the command started |
| `wait_event_type`, `wait_event` | What the build is waiting on right now |
| `lockers_*`, `current_locker_pid` | During the "waiting for ..." phases: how many transactions must finish, and which one it is waiting on now |
| `locker_state`, `locker_xact_age`, `locker_query` | That transaction's state, age and last query. A long `idle in transaction` session here holds the whole build |

The "sorting live tuples" phase has no counter, so `phase_pct` stays at 0 until sorting ends.

---

## pg_stat_statements_top.sql

The most expensive queries since `pg_stat_statements` was last reset, one row per database, user and query. It uses the same columns and profile rules as [querystore_top_queries.sql](#querystore_top_queriessql), so results from a self-hosted server and from Azure read the same way.

Requirements:

- PostgreSQL 14 or later.
- `pg_stat_statements` in `shared_preload_libraries`, and `CREATE EXTENSION pg_stat_statements` in the database you run the script in. The view shows the queries of all databases, wherever the extension is created.
- `track_io_timing = on`; without it `io_pct` stays 0 and queries that read blocks get the `no I/O timing` profile.
- `pg_read_all_stats` (or `pg_monitor`) to see other users' query text.

Settings: `database_name` (`NULL` for all) and `top_n` (`50`).

Differences from the Query Store version:

- **There is no time window.** The counters add up from `counting_since` (the last full reset of `pg_stat_statements`) until now, and the per-hour columns use that period. To measure a specific period, run `SELECT pg_stat_statements_reset();` at its start and the script at its end.
- **`evicted_entries` > 0** means `pg_stat_statements.max` was reached and less-used queries were dropped. Totals and percentages are then incomplete; raise `pg_stat_statements.max` if this keeps growing.
- **Extra columns:** `stddev_ms` (a high value next to a low average means the query is usually fast but sometimes very slow), `avg_plan_ms` (filled only with `pg_stat_statements.track_planning = on`), `hit_pct` (share of blocks found in shared buffers) and `wal_mb` (WAL written by the query).
- **I/O time** is read from `blk_read_time` / `blk_write_time`, which PostgreSQL 17 renamed to `shared_blk_read_time` / `shared_blk_write_time`. The script reads whichever exists, so the same file works on every version from 14 on.

---

## Streaming replication

`general_dbcheck.sql` shows replication lag and slots in two short sections. The two scripts below go further. Both run on a primary or on a standby.

### replica_check.sql

One row per connection in `pg_stat_replication`, plus one row per inactive replication slot, sorted with the worst status first. Run it on the primary, or on a standby that has cascaded standbys.

| Column | Meaning |
|---|---|
| `connection_type` | `synchronous standby`, `standby (potential sync)`, `asynchronous standby`, `logical replication`, `base backup`, `WAL receiver (no replay)`, or `inactive physical/logical slot` |
| `sent_behind` | WAL this server has and has not sent yet |
| `replay_behind` | WAL the standby has not applied yet: the most reliable lag figure |
| `retained_wal` | WAL kept on this server for the connection's slot |
| `write_lag`, `flush_lag`, `replay_lag` | Time lag. Empty while there is no write traffic; that is normal |
| `last_reply_age` | Time since the standby last reported back |
| `status` | `OK`, `WARNING`, `CRITICAL` or `UNKNOWN`, with the reason |

**WAL receivers (no replay)** stream WAL but never apply it: `pg_receivewal`, and on Azure Flexible Server an internal Azure connection that is not a replica. They are recognized by a missing `replay_lsn` and judged only by `sent_behind`.

Settings in `params`:

| Setting | Default | Status when exceeded |
|---|---|---|
| `max_reply_age` | 60 seconds | `CRITICAL`: the standby stopped reporting (`wal_receiver_status_interval` is 10 seconds by default) |
| `max_replay_lag` | 5 minutes | `WARNING` |
| `max_behind_bytes` | 1 GB | `WARNING` |

Other statuses:

- **`UNKNOWN`:** the user lacks `pg_read_all_stats`, so PostgreSQL hides every detail. Without this check such rows would look healthy.
- **`WARNING: startup / catchup`:** the standby is connected but has not caught up yet.
- **Inactive slots:** a standby that went away leaves its slot behind. The row shows how much WAL the slot keeps on disk. That WAL is never removed until the standby comes back or the slot is dropped, so it can fill the disk. `CRITICAL` when the slot has lost WAL (the standby must be rebuilt) or is about to.
- **A standby that is gone and used no slot leaves no row at all.** Compare the number of rows with the number of standbys you expect.

### failover_status_check.sql

After a switchover, failover or replica promote: what role this node has now, when it was promoted, and whether replication in the new direction is ready. Run it on both nodes and compare. The result is a two-column list (check, value), easy to read in pgAdmin.

Requirements:

- PostgreSQL 13 or later.
- `pg_monitor` membership (`GRANT pg_monitor TO <user>;`). `pg_read_all_stats` alone is **not** enough: the timeline history file is read with `pg_ls_waldir()`, which needs `pg_monitor`, and the whole query fails without it.

Settings: `display_tz` (time zone of the times shown, default `Europe/Istanbul`) and `ready_lag_bytes` (16 MB, the lag below which the standby counts as ready to switch back).

| Row | Meaning |
|---|---|
| Role | `PRIMARY` (read-write) or `STANDBY / REPLICA` (read-only), from `pg_is_in_recovery()` |
| Timeline | Goes up by one at every promote. Read from the current WAL file name on a primary, and from the WAL receiver on a standby: a standby's `pg_control_checkpoint()` shows the previous timeline until its next restartpoint |
| Promoted at | **Primary only.** Creation time of the current timeline's `.history` file, which is written at promote. Timeline 1 means the node was never promoted. A server restored from a backup also gets a new timeline, so the time can be a restore time too |
| Timeline history received | **Standby only.** When the history file reached this node, not when the primary was promoted |
| Server started | Last start of PostgreSQL. Azure may restart a node after promoting it; a plain promote does not restart, so this is not the promote time |
| Last checkpoint / restartpoint | For information |
| Privilege: pg_read_all_stats | `NO` means the replication rows below show no details |
| Connected standbys | Standbys that apply WAL. `0` on a new primary: replication in the new direction is not set up yet |
| Standby n | One row per standby: address, state and sync mode, connect time, bytes not replayed yet, time lag |
| WAL receivers without replay | `pg_receivewal` or Azure's internal connection. Not standbys; listed so that they are not mistaken for one |
| WAL receiver | Standby only: `streaming`, the primary it receives from, the timeline, and the time of the last message. A last message close to "Now" means the connection is alive |
| Received but not replayed | Standby only: WAL received and not applied yet |
| Since last replayed transaction | Standby only. Grows on its own while the primary has no writes; not a problem by itself |
| Replication slots | Every slot, whether it is active, and the WAL it keeps |

`>> STATUS`:

| Value | Meaning |
|---|---|
| `STANDBY: receiving WAL from the primary` | The standby is healthy |
| `STANDBY: WAL receiver is not streaming` | The standby gets no WAL. Check its log; a common cause after a switchover is `primary_slot_name` pointing to a slot that does not exist on the new primary |
| `PRIMARY: connections exist but their details are hidden` | Grant `pg_read_all_stats` (or `pg_monitor`) |
| `PRIMARY: no standby connected` | Replication in the new direction is not set up yet; on Azure it may still be being built |
| `PRIMARY: standby streaming and less than 16 MB behind` | Ready to switch back |
| `PRIMARY: standby connected but not caught up yet` | Wait and run again |

A switchover timeline from the two nodes:

| Source | Event |
|---|---|
| New primary, *Promoted at* | Promote, start of the new timeline |
| New primary, *Server started* | Azure's restart after the promote, if there was one |
| New standby, *Server started* | The old primary came back as a standby |
| New primary, *Standby n*, connect time | Replication in the new direction connected |
| New primary, *Standby n*, replay behind near 0 | Ready to switch back |

The moment the switchover was started is in Azure Portal, under **Activity log**. The moment replication fully caught up is not stored in PostgreSQL. Look in the server log (on Azure, Log Analytics `PostgreSQLLogs`) for `started streaming`, `is now a synchronous standby` and `selected new timeline ID`, or at the Azure Monitor metrics `Max Physical Replication Lag` and `Read Replica Lag` (1-minute granularity).

### Measuring lag

- **From the primary** (`replay_behind`, `replay_lag`) is the most reliable. A standby only knows what it received and what it applied, not what the primary has that it never received.
- **From a standby,** `now() - pg_last_xact_replay_timestamp()` grows while the primary is idle, and "received equals replayed" can look like zero lag while the standby is cut off from the primary. Check the WAL receiver's last message time as well.
- **Heartbeat,** for an exact figure that does not depend on traffic. On the primary, create a one-row table and update it regularly, for example every 10 seconds with `pg_cron`:

  ```sql
  CREATE TABLE replication_heartbeat (id int PRIMARY KEY, ts timestamptz NOT NULL);
  INSERT INTO replication_heartbeat VALUES (1, now());
  UPDATE replication_heartbeat SET ts = now() WHERE id = 1;
  ```

  On the standby, the lag is `SELECT now() - ts FROM replication_heartbeat WHERE id = 1;`. The two servers' clocks must be in sync.

### Azure Database for PostgreSQL Flexible Server notes

- **The HA standby accepts no connections.** Watch it from the primary (`sync_state = 'sync'` in `replica_check.sql`) and in the Portal's HA health status. If it does not show up in `pg_stat_replication`, ask Azure:

  ```bash
  az postgres flexible-server show -g <resource-group> -n <server> --query "highAvailability.state" -o tsv
  ```

  `CreatingStandby` or `ReplicatingData` means it is still being built; `Healthy` means it is ready.
- **A read replica is a separate server** with its own FQDN and asynchronous streaming replication. Run standby-side checks by connecting to it. A slot named `azure_geoasyncreplica_...` with `sync_state = async` is such a replica, not an HA standby. Switch back to it with a **planned** switchover; a forced switchover does not wait for the lag and can lose data.
- **`inet_server_addr()`** returns the VM's internal IP. It can differ from what DNS resolves to and changes after a failover.
- **"Promote to primary server" (switchover)** needs virtual endpoints. The error `VirtualEndpointsRequiredForReplicaSiteSwap` means the primary has no read-write virtual endpoint, or the reader endpoint does not point to the replica being promoted. Create the endpoint under Primary, Replication, Create endpoint (reader target: that replica), then promote again.
- **"Promote to independent server"** needs no virtual endpoint, but cannot be undone: the replica leaves replication for good.
- **Promote to primary** expects the replica to have the same compute and storage configuration as the primary.
- **Applications that connect through the virtual endpoint host names** need no connection string change after a switchover.

  ```bash
  az postgres flexible-server virtual-endpoint list -g <resource-group> --server-name <primary>
  ```

References:

- [High availability – Azure Database for PostgreSQL Flexible Server](https://learn.microsoft.com/en-us/azure/postgresql/flexible-server/concepts-high-availability)
- [Virtual endpoints for read replicas](https://learn.microsoft.com/en-us/azure/postgresql/flexible-server/concepts-read-replicas-virtual-endpoints)
- [Switch over read replica to primary](https://docs.azure.cn/en-us/postgresql/read-replica/how-to-switch-over-replica-to-primary)

---

## Azure Query Store

Three scripts read Query Store on Azure Database for PostgreSQL Flexible Server:

| Script | Question it answers |
|---|---|
| `querystore_top_queries.sql` | Which queries cost the most in a time window, and why? |
| `last_7_days_performance.sql` | How did the whole workload develop day by day? |
| `compare_between_two_timeline_with_query_ids.sql` | Did a change (new index, rewritten query) help, and how much? |

All three must run in the **`azure_sys`** database; `query_store.qs_view` does not exist anywhere else. In Query Store, `total_time` is the **elapsed execution time**, including lock and I/O waits. It is not CPU time. Where the scripts show a CPU estimate, it is `total_time − I/O time`, which still includes lock waits.

### Prerequisites

Query Store (and the portal's Query Performance Insight) needs these server parameters:

| Parameter | Value |
|---|---|
| `pg_qs.query_capture_mode` | `top` or `all` |
| `pgms_wait_sampling.query_capture_mode` | `all` |
| `track_io_timing` | `on` (needed for the `blk_read_time` columns) |

```bash
az postgres flexible-server parameter set -g <resource-group> -s <server> -n pg_qs.query_capture_mode --value top
az postgres flexible-server parameter set -g <resource-group> -s <server> -n pgms_wait_sampling.query_capture_mode --value all
az postgres flexible-server parameter set -g <resource-group> -s <server> -n track_io_timing --value on
```

Query Store keeps its data in the **`azure_sys`** database, by default for 7 days (`pg_qs.retention_period_in_days`).

```bash
psql "host=<server>.postgres.database.azure.com dbname=azure_sys user=<admin>" -f tuning/<script>.sql
```

### querystore_top_queries.sql

The most expensive queries of a time window, one row per database, user and query. Settings in the `params` block at the top:

| Setting | Default | Meaning |
|---|---|---|
| `from_ts`, `to_ts` | last 24 hours | Window; a Query Store interval counts when it **starts** inside it. For a fixed range write e.g. `timestamptz '2026-07-24 09:00+03'` |
| `display_tz` | `Europe/Istanbul` | Time zone of `first_seen` / `last_seen`; Query Store stores UTC |
| `database_name` | `NULL` (all) | Limit to one database; the workload share is then computed within that database |
| `top_n` | `50` | Number of rows |

Columns:

| Column | Meaning |
|---|---|
| `profile` | What dominates the query's cost; see below |
| `calls`, `calls_per_hour` | Executions, total and per hour of the window |
| `total_sec`, `sec_per_hour`, `pct_of_workload` | Elapsed time, total, per hour, and as a share of all non-system queries in the window |
| `avg_ms`, `max_ms` | Average and worst single execution |
| `io_pct`, `est_cpu_sec` | Share of block I/O time, and elapsed time minus I/O time |
| `rows_per_call`, `buffer_kb_per_call`, `disk_read_kb_per_call`, `temp_mb_per_call` | Work per execution: rows returned, buffers touched, blocks read from outside shared buffers, temporary files |
| `plan_count`, `plan_ids` | More than one plan means the plan changed in the window |
| `first_seen`, `last_seen`, `query_text` | When the query ran in the window, and its text |

`profile` is decided in this order:

| Profile | Rule | Usually means |
|---|---|---|
| `no I/O timing (track_io_timing off?)` | Blocks were read, but no I/O time was recorded | Turn `track_io_timing` on; until then the other profiles cannot be trusted |
| `I/O-bound` | More than 50% of the time is block I/O | Missing index or too little cache |
| `chatty (many short calls, N+1?)` | 5,000+ calls per hour, under 20 ms each | An application loop that should be one query |
| `heavy single run` | Over 1 second per call | Reports and batch jobs; look at the plan |
| `CPU-bound` | Everything else | Computation, sorting, functions, or lock waits |

Calls and time per hour come from the real length of the window, so changing the window needs no other edit.

### last_7_days_performance.sql

One row per day for the last 7 days, system queries excluded:

| Column group | Meaning |
|---|---|
| `distinct_query_count`, `executions`, `total_rows` | Workload volume |
| `total_query_time_minutes`, `avg_ms_per_execution`, `avg_ms_per_row`, `avg_ms_per_1000_rows` | Execution time, total and normalized |
| `physical_read_gb`, `avg_physical_read_kb_per_execution` | Blocks read from outside shared buffers (OS cache or disk) |
| `buffer_access_gb`, `avg_buffer_access_kb_per_execution` | All buffer accesses (hit + read) |
| `temp_*` | Temporary file usage (sorts and hashes that did not fit in `work_mem`) |
| `shared_cache_hit_pct` | Share of buffer accesses served from shared buffers |
| `total_blk_read_time_sec`, `avg_blk_read_time_ms_per_execution` | Time spent reading blocks; only meaningful with `track_io_timing = on` |

Notes:

- All databases of the server are summed together; the view's `db_id` column holds the database oid if you need to split them.
- With the default 7-day retention, the oldest day is partial.

### compare_between_two_timeline_with_query_ids.sql

Measures the effect of a change on specific queries, against the rest of the workload. It has two statements:

1. **Find the `query_id`s.** Put a keyword of the query (a table name, say) into the `ILIKE` pattern. Every `query_id` and `plan_id` with the query's first and last appearance is listed. A query you **rewrote** gets a new `query_id`, so take the old and the new one. An index or a setting change keeps the `query_id` and usually shows up as a new `plan_id`.
2. **Compare.** In `params`, set:
   - `cutoff`: the moment of the change,
   - `target_ids`: the `query_id`s from step 1,
   - `include_system_queries`: whether background queries count in "rest" (default `true`).

   P1 runs from the oldest Query Store data to `cutoff`, P2 from `cutoff` to the newest. Two kinds of metrics:
   - **Rate metrics** (per hour) make the two periods comparable even when they differ in length. The target's share of the server total shows how much room it takes.
   - **Per-call metrics** do not depend on how busy the system was. A drop in the target's per-call time while "rest" stays flat is the cleanest evidence that the change worked.

### Notes on all three

- `last_7_days_performance.sql` sums all databases; filter on `db_id` (a database oid) if you need to split them. `querystore_top_queries.sql` has the `database_name` setting for that.
- With the default 7-day retention, the oldest day is partial.
- The queries were checked against a table with the same columns as `qs_view`, not against a real Azure server. PostgreSQL 17 renamed `blk_read_time` to `shared_blk_read_time` in `pg_stat_statements`. If `qs_view` follows that on PostgreSQL 17, the `blk_*_time` columns must be renamed in the queries.

---

## Bloat and space reclaim

The scripts in `space/` find where deleted and updated rows have left unused space, and what stops VACUUM from cleaning them. Which method to use, and what each one locks and costs, is in the runbook [space/bloat_reclaim_runbook.md](space/bloat_reclaim_runbook.md) (in Turkish). All scripts run in the current database.

### table_bloat_estimate.sql and index_bloat_estimate.sql

These scripts estimate how much space each table or B-tree index would need if it were written from scratch, and compare that with its size on disk. They read only the catalogs (`pg_class`, `pg_stats`), not the data, and need no extension. Settings: `schema_name` (`NULL` for all), `min_size_mb` (`10`) and `top_n` (`50`).

- **`est_needed_mb`:** the size after `VACUUM FULL` or `REINDEX`. The estimate is built from the row count, each column's average width and null fraction, alignment and the `fillfactor` (100 for tables and 90 for B-tree indexes when not set).
- **`est_bloat_mb`, `est_bloat_pct`:** the difference between the size on disk and `est_needed_mb`. It is never shown below zero.
- **Indexes and deduplication:** B-tree indexes store repeated values once (PostgreSQL 13+). The script estimates the number of distinct keys from `n_distinct`. For an index on several columns it multiplies the columns' counts, which overestimates when the columns are related; such rows are marked in `note`. Unique indexes, indexes with `INCLUDE` columns and indexes on `numeric`, `jsonb`, float, array, composite or range columns are treated as not deduplicated.
- **Empty estimate:** the estimate columns are `NULL` when the table has never been analyzed or a column has no statistics; `note` says which.
- **Fresh statistics needed:** right after a large `DELETE`, before `ANALYZE` or autovacuum runs, the estimate still counts the deleted rows. In testing, a table with 75% of its rows deleted showed no bloat until it was analyzed. Run `ANALYZE` first.
- **Virtual generated columns** (PostgreSQL 18) take no space on disk and are left out of the calculation.
- **Not covered:** TOAST tables (only their size is shown) and indexes other than B-tree.

### bloat_measure.sql

This script measures one table, its TOAST table and its indexes with the `pgstattuple` extension. Settings: `table_name` (a `regclass`, e.g. `'public.orders'`) and `exact`.

- **`exact = false` (default):** the table and its TOAST table are measured with `pgstattuple_approx`. It skips pages that the visibility map marks all-visible and takes their free space from the free space map. `note` shows the share of pages actually read.
- **`exact = true`:** the table and its TOAST table are read in full with `pgstattuple`.
- **B-tree indexes** are always read in full with `pgstatindex`. Other index types are listed with their size only.
- **`est_reclaim_mb`:** for a table, the free space plus the dead rows minus the space the `fillfactor` keeps free. For an index, the share of the leaf pages that a rebuild at the index's fillfactor would no longer need.
- **Privileges:** `CREATE EXTENSION pgstattuple` needs a superuser. To run the functions, a superuser or a member of `pg_stat_scan_tables` is enough, without `SELECT` on the table.

Full reads cause heavy I/O on large tables. Run them outside busy hours.

### vacuum_horizon_blockers.sql

This script lists everything that keeps the oldest visible transaction ID back, the oldest first. While any of these is held, VACUUM reports `dead but not yet removable` and the space cannot be reused.

| `source` | What it is |
|---|---|
| `session` | A backend with a transaction ID or a snapshot: a write in an open transaction, or a `REPEATABLE READ` transaction. A `READ COMMITTED` transaction that only read and sits idle has neither and is not listed. WAL senders and autovacuum workers are left out |
| `prepared transaction` | A `PREPARE TRANSACTION` that was never committed or rolled back |
| `replication slot (physical)` | A slot's `xmin`, sent by a standby with `hot_standby_feedback = on`. It stays after the standby disconnects |
| `replication slot (logical)` | A slot's `catalog_xmin`, which holds back cleanup of system catalogs only |
| `standby feedback` | A standby with `hot_standby_feedback = on` connected without a slot |

`xmin_age` is in transactions. `held_for` is the age of the session's transaction or of the prepared transaction.

### reclaim_leftovers.sql

This script lists what interrupted operations leave behind, with the command that removes each:

- **Invalid indexes** named `_ccnew` come from an interrupted `REINDEX CONCURRENTLY`, including copies of TOAST indexes in `pg_toast`. Others come from a failed `CREATE INDEX CONCURRENTLY`. `still updated by every write` means the index is maintained on every write although no query uses it.
- **Still running, not a leftover:** an index that is being built is invalid until the build ends. When a `CREATE INDEX`, `REINDEX` or `VACUUM` is running on the table, `cause` says `not a leftover yet` with the pid, and the advice is to wait and run the script again. Do not drop such an index.
- **Indexes on partitioned tables:** the parent index stays invalid until every partition has a valid, attached index. Attach the missing ones (`partition_problems.sql` lists the partitions) or drop the parent index. An index that is already attached to a parent cannot be dropped on its own, so only `REINDEX` is suggested for it.
- **`repack_trigger` and tables in the `repack` schema** are left when pg_repack is interrupted. Every write to the table is copied to the log table until they are removed, and pg_repack refuses to process the table again. The fix, `DROP EXTENSION pg_repack CASCADE; CREATE EXTENSION pg_repack;`, removes all pg_repack objects in the database. Do not run it while another pg_repack is working there.

pg_repack itself skips a table that has an invalid index, prints only a warning and exits with code 0, so clean these up before repacking.

---

## Backup and restore

The files in `backup/` take and check backups and follow a recovery. When to use which backup, how to restore one table and how to recover to a point in time are in the runbook [backup/backup_restore_runbook.md](backup/backup_restore_runbook.md) (in Turkish).

### pg_dump_backup.sh

This script dumps the roles and every database that accepts connections. Each run writes to a new directory `BACKUP_ROOT/YYYYMMDD_HHMMSS/`:

- `globals.sql` from `pg_dumpall --globals-only`. If the user cannot read role passwords, the script retries with `--no-role-passwords` and logs a warning. The file contains password hashes; protect it like the data.
- One directory-format dump per database (`pg_dump -Fd -j JOBS --compress=COMPRESS`). Each dump is checked with `pg_restore --list`.
- `backup.log`, and an empty `BACKUP_OK` file when every step succeeded.

Settings are environment variables with defaults:

| Variable | Default | |
|---|---|---|
| `BACKUP_ROOT` | `/backup/pg_dump` | Where the run directories go |
| `RETENTION_DAYS` | `7` | Run directories older than this are removed, but only after a run with no errors. Only directories named `YYYYMMDD_HHMMSS` that contain a `backup.log` are removed; anything else in `BACKUP_ROOT` is left alone |
| `JOBS` | `4` | Parallel jobs per database |
| `COMPRESS` | `zstd` | Passed to `--compress`. `pg_dump` before 16 accepts only `0`..`9`; the script stops if it gets anything else there, because `pg_dump` 14 silently wrote an uncompressed dump for `zstd` |
| `PGHOST`, `PGPORT`, `PGUSER`, `PGDATABASE` | local socket, `5432`, `postgres`, `postgres` | Standard libpq variables |

Exit codes: `0` all good; `1` at least one database or the roles failed, and old backups were kept; `2` the script could not start (no connection, bad `COMPRESS`, run directory already exists). Passwords come from `~/.pgpass`, never from the script.

Only the user who runs the script can read the backups: directories are created with mode `700` and files with `600`. If another user copies them elsewhere, for example a backup agent, give that user access yourself. Backups made by an earlier version of the script keep their old permissions.

A user that is not a superuser needs `pg_read_all_data` and, for every large object, `GRANT SELECT ON LARGE OBJECT`. Without the latter the dump of a database with large objects fails with `permission denied for large object`. `pg_read_all_data` also lets the user read the password hashes in `pg_authid`.

### archive_status.sql

This script returns one row about WAL archiving on the current server.

| Column | Meaning |
|---|---|
| `status` | `OK`; `FAILING` when the last failure is newer than the last success; `BEHIND` when more than 10 files wait; `ARCHIVING OFF`; `STANDBY, NOT ARCHIVING` on a standby without `archive_mode = always` |
| `last_archived_wal`, `since_last_archived` | The last WAL file archived and how long ago |
| `last_failed_wal`, `last_failed_time` | The last failure. `failed_count` never goes down, so an old failure here is harmless when `status` is `OK` |
| `waiting_to_archive`, `oldest_waiting_for` | WAL files with a `.ready` status file, and the age of the oldest |
| `current_wal`, `wal_files`, `pg_wal_size` | The WAL file being written and the size of `pg_wal`, to compare with `max_wal_size` |

After an archiving failure is fixed, the archiver may wait about a minute before it retries; in testing it caught up 55 seconds after the fix. Needs a superuser or `pg_monitor`. Works on PostgreSQL 14 and later (`archive_library` is read when it exists).

### recovery_status.sql

This script returns one row about recovery on the current server.

| Column | Meaning |
|---|---|
| `mode` | `primary (not in recovery)`, `standby` (`primary_conninfo` set) or `archive recovery` (point-in-time recovery from the archive) |
| `replay` | `not paused`, `pause requested` or `paused` |
| `timeline` | Goes up by one each time a recovery ends or a standby is promoted |
| `replayed_lsn`, `last_replayed_commit`, `behind_now_by` | How far replay has got, and how old the last replayed commit is |
| `recovery_target`, `target_action`, `target_inclusive` | The `recovery_target_*` settings, when one is set |
| `next_step` | What to do now, e.g. `paused at the target: check the data, then SELECT pg_wal_replay_resume(); to end recovery` |

After the recovery ends the `recovery_target_*` settings are still in the configuration. Without `recovery.signal` they were ignored at the next restart; the script reminds you to remove them.

---

## Partitioning

The scripts in `partitioning/` find tables worth partitioning and watch the ones that already are. How to convert an existing table, offline or online, and how to maintain it is in the runbook [partitioning/partitioning_runbook.md](partitioning/partitioning_runbook.md) (in Turkish). All scripts are read-only and run in the current database.

### partition_candidates.sql

Lists regular tables of at least `min_size_mb` (`1024`), largest first. Size alone is not a reason to partition; the other columns help decide.

- **`time_columns`:** date and timestamp columns with their `correlation`. A value near 1 means rows arrive in date order, typical of log and transaction tables.
- **`inserts`, `deletes`:** counted since the last statistics reset. Regular bulk deletes of old rows are the strongest reason to partition.
- **`primary_key`, `other_unique_indexes`:** all of them must include the partition key after the conversion.
- **`referenced_by`:** tables with a foreign key to this one. They need the partition key column too.

### partition_overview.sql

One row per partitioned table; sub-partitioned tables get their own row. `first_from` and `last_to` are filled only for `RANGE` partitioning on a single column, such as a date or a number. `MINVALUE` and `MAXVALUE` mean the range is open at that end. `est_rows` comes from the last `ANALYZE` or `VACUUM` of each partition; partitions never analyzed count as zero.

### partition_problems.sql

Returns no rows when all is well, so it suits a daily check. Settings: `min_ahead` (`45 days`) and `max_analyze_age` (`30 days`).

| Problem | Meaning |
|---|---|
| `partitions run out` | The last partition ends within `min_ahead`. Checked for `RANGE` on a single date or timestamp column |
| `default partition holds data` | Rows fell outside every range. They block adding a partition for that range |
| `interrupted DETACH CONCURRENTLY` | The partition's rows are no longer visible through the parent until the detach is finalized |
| `invalid index on parent` | The index is missing on the listed partitions |
| `parent statistics missing or old` | Autovacuum does not analyze the parent. Based on `last_analyze`, which is also empty after a statistics reset |

### create_future_partitions.sql

Prints the commands and changes nothing. Review the output, then run it. It continues from the last existing bound. Settings: `table_name`, `step` (`1 month`), `ahead` (`6 months`) and `time_zone`.

- **`step`** must match the existing partitions. The names follow it: `_pYYYY`, `_pYYYYMM`, `_pYYYYMMDD`.
- **`time_zone`** matters for `timestamptz` keys. Use the zone in which the existing bounds fall on midnight.
- Partitions are created as separate tables and then attached, because `CREATE TABLE ... PARTITION OF` blocks reads and writes on the parent while it waits for its lock.
- With a default partition, `ATTACH` locks and scans it, and fails if it holds rows of the new range.
- Only `RANGE` partitioning on a single `date`, `timestamp` or `timestamptz` column is supported. For other tables the output is empty. It is also empty when the last partition ends at `MAXVALUE`, because nothing can be added after it.

## Testing

`general_dbcheck.sql`, `grant_default_privileges.sql` and `check_all_privs_of_user.sql` were tested on PostgreSQL 16.16 and 17.12 in Docker, on scenarios built to make every section return rows. Later changes to them were tested on 14, 15, 17 and 18 (the health check on 14, 17 and 18):

- **Health check:** short queries inside a transaction older than 5 minutes, next to short single queries that must not be listed. Also large and partitioned tables, dead tuples, long open transactions, a blocked session and an inactive replication slot. Also WAL receivers connected over the Unix socket, and a standby built with `pg_basebackup` that has a cascaded receiver.
- **Privilege report:** inherited memberships, `WITH INHERIT FALSE` and `NOINHERIT` roles, column grants, foreign tables, sequences, default privileges and predefined roles. Also a database owner and a member of the owner role.
- **Grant template:** run as a superuser and as a non-superuser, Azure-like admin. Without membership of the creator role, the suggested `GRANT` was run and the script then succeeded; the application user could write to a table created afterwards. A `NOINHERIT` admin is stopped on 17 and 18 and works on 14 and 15.
- **Read-only login:** run as a superuser and as a non-superuser admin, run twice, password set with `\password`. Login checked over a password-authenticated (`scram-sha-256`) connection, with the right and a wrong password. Reads, writes and DDL tried, and the server log compared for both password methods.
- **Vacuum, analyze and wraparound scripts:** tables with autovacuum disabled, a never-analyzed table, a partitioned table whose partitions alone were analyzed, a column with `SET STATISTICS 0`, and tables changed past the default and a per-table analyze threshold. Also a TOAST table and a temporary table held open by another session. The old and new versions were compared on the same data. On PostgreSQL 18 also the maximum vacuum threshold, set on the server, on a table and turned off, and virtual generated columns.
- **Duplicate indexes:** on PostgreSQL 14.x and 17.x, copies of plain, primary key, unique, expression, partial, partitioned and replica identity indexes, unique constraints, a foreign key target and a deferrable constraint. Also indexes that differ only in operator class, sort order, `INCLUDE` columns, access method or `NULLS NOT DISTINCT`. Every suggested `DROP` was run, and afterwards only the `MANUAL` row was left. A newer copy with more scans was kept over an older unused one.
- **Unused indexes, table sizes, pg_stat_statements:** on PostgreSQL 14.x and 17.x, with unused plain and partitioned indexes, a used unique index, a replica identity index, an invalid index left by a failed `CREATE UNIQUE INDEX CONCURRENTLY`, a materialized view, and a statistics reset. Every suggested `DROP` was run. `pg_stat_statements_top.sql` got one query per profile, including a disk-reading sort (I/O-bound on both versions, which checks the PostgreSQL 17 column rename) and a query run with `track_io_timing` off.
- **Streaming replication:** on PostgreSQL 17.x with a primary, a standby on a slot, `pg_receivewal` on the primary and a cascaded one on the standby, and an unused slot. Both scripts also ran on 14.x. Checked as a superuser, a `pg_monitor` member, a `pg_read_all_stats` member, a `NOINHERIT` member and a user with no privileges. Scenarios: replay paused with 61 MB of WAL waiting, the standby stopped, a synchronous standby, a promote, a new standby built from the promoted node (first with a missing slot, then fixed), and the old primary left alone.
- **Index build progress:** sampled every second while a `CREATE INDEX CONCURRENTLY` on 6 million rows first waited on an open writing transaction and then ran through its build and validation phases. Also watched from another database.
- **Bloat and space reclaim:** on PostgreSQL 17.12 with pg_repack 1.5.3, and all five scripts also on 14.x.
  - **Estimates:** checked against the real size after `VACUUM FULL` on tables with scattered and random deletes, fixed-width columns, nulls, `numeric` and `jsonb` columns, fillfactor 80, updated rows and a TOAST-heavy table. Indexes covered: primary keys, deduplicated single- and multi-column indexes, an expression index and an index with `INCLUDE` columns. Also a table never analyzed and one analyzed before a large `DELETE`.
  - **`bloat_measure.sql`:** both modes, before and after VACUUM, on a table with a GIN index. Run as a superuser, a `pg_stat_scan_tables` member and a user with neither.
  - **`vacuum_horizon_blockers.sql`:** idle and active sessions in `READ COMMITTED` and `REPEATABLE READ`, a prepared transaction, a logical slot and a physical slot with a stopped standby. Also standbys with `hot_standby_feedback` on a slot and without one. Each holder was also checked with `VACUUM (VERBOSE)` to see whether it really kept dead rows.
  - **`reclaim_leftovers.sql`:** an interrupted `REINDEX TABLE CONCURRENTLY`, a failed `CREATE UNIQUE INDEX CONCURRENTLY` and a `pg_repack` killed with `kill -9`. Every suggested fix was run, and the script then returned no rows. On 14, 17 and 18, `reclaim_leftovers.sql` and `unused_indexes.sql` were also run while `CREATE INDEX CONCURRENTLY` and `REINDEX TABLE CONCURRENTLY` were working, and on a partitioned table whose parent index was incomplete.
- **Backup and restore:** on PostgreSQL 17.12, and the three scripts also on 14.x.
  - **`pg_dump_backup.sh`:** a normal run including a database name with a space, retention with backups 10 days old, a stopped server, a `pg_read_all_data` user with and without large object grants, `COMPRESS=zstd` and `COMPRESS=6` with `pg_dump` 14, two runs in the same second, retention next to directories that are not backups, and reading the files as another operating system user (the last two on 14, 17 and 18). Each dump was restored and its row counts, sequence values, large objects and owners compared.
  - **`archive_status.sql`:** healthy archiving, an archive directory that could not be written while 2 million rows were inserted, and the recovery after the fix. Run as a superuser, a `pg_monitor` member and a user with neither.
  - **`recovery_status.sql`:** on a primary, during replay, paused at a recovery target, after `pg_wal_replay_resume()`, after a restart with the targets still set, and on a streaming standby with replay running and paused.
- **Error guide:** every message in [problems/pg_errors_quick_guide.md](problems/pg_errors_quick_guide.md) was produced on PostgreSQL 17.12 in Docker, including a full tablespace disk, a full `pg_wal` disk with a server crash, a lost replication slot with its standby, standby query conflicts and a backend killed with `kill -9`. Each fix in the guide was applied and checked.
- **Partitioning:** measured on PostgreSQL 17.12; every SQL block of the runbook was extracted from the file and run, as were the four scripts, also on 14.x, 16.x and 18.x. pg_partman was tested on 17.12 only.
  - **Conversions:** a 10-million-row table under a steady `pgbench` load of reads, inserts, updates and deletes. After the trigger-based conversion, row counts and hashes of both tables matched before the switch, and again afterwards with the reverse trigger. The rollback steps were run too.
  - **`partition_problems.sql`:** a database with every problem present at once, including quoted names, daily, integer, hash, list, expression and sub-partitioned tables.
  - **`create_future_partitions.sql`:** monthly, daily and yearly steps on `timestamptz` and `date` keys, in UTC and `Europe/Istanbul`. The generated commands were run. Also a table whose last partition ends at `MAXVALUE`.
  - **`partition_overview.sql`:** date, timestamp, integer, negative, `numeric`, text, list and two-column keys, open-ended ranges and a table without partitions, on 14, 15, 17 and 18.
- **Upgrade guide:** carried out from 15.20 to 18.7 on Rocky Linux 9 in a container. The `systemctl` steps and `postgresql-18-setup` were not tested, because the container has no systemd.

The Query Store scripts were run against a table that mimics `qs_view`, not on Azure. `querystore_top_queries.sql` and `compare_between_two_timeline_with_query_ids.sql` were checked on 24 hours of mock data with one query per profile, a system query and a second database. Every total, rate and percentage matched the values computed by hand. The totals also matched the three scripts it replaces: `approx_cpu_calc.sql`, `cpu_disk_check.sql` and `cpu_check_with_tsi.sql`.
