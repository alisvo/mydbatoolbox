# PostgreSQL scripts

The scripts carry no comments; this file explains what they do, how to run them and why they are written the way they are.

| Script | Purpose |
|---|---|
| [misc/general_dbcheck.sql](misc/general_dbcheck.sql) | One-shot health report of a server and the current database |
| [operations/grant_default_privileges.sql](operations/grant_default_privileges.sql) | Creates a read/write role for an application, including privileges on tables created later |
| [operations/create_read_only_azure_pg_flexible.sql](operations/create_read_only_azure_pg_flexible.sql) | Creates a login that can read every table in every database of the server |
| [misc/check_all_privs_of_user.sql](misc/check_all_privs_of_user.sql) | Lists every privilege a role has, directly or through other roles |
| [tuning/last_7_days_performance.sql](tuning/last_7_days_performance.sql) | Daily workload summary from Azure Query Store |

The other files in this folder are not documented here yet.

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
| 5 | Long running | Server | Top 5 by duration: queries running for more than 5 minutes, and transactions open for more than 5 minutes (`idle in transaction`, measured from the transaction start). Long open transactions stop vacuum from cleaning up |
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
| `must be a member of <creator> to set default privileges for it` | `ALTER DEFAULT PRIVILEGES FOR ROLE x` requires membership of x | `GRANT <creator> TO <admin>;` |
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

---

## Azure Query Store: last_7_days_performance.sql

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

### Running it

Connect to `azure_sys`. `query_store.qs_view` does not exist in any other database.

```bash
psql "host=<server>.postgres.database.azure.com dbname=azure_sys user=<admin>" -f tuning/last_7_days_performance.sql
```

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
- The query was checked against a table with the same columns, not against a real Azure server. PostgreSQL 17 renamed `blk_read_time` to `shared_blk_read_time` in `pg_stat_statements`. If `qs_view` follows that on PostgreSQL 17, the two `blk_*_time` columns must be renamed in the query.

---

## Testing

`general_dbcheck.sql`, `grant_default_privileges.sql` and `check_all_privs_of_user.sql` were tested on PostgreSQL 16.16 and 17.12 in Docker, on scenarios built to make every section return rows:

- **Health check:** large and partitioned tables, dead tuples, long open transactions, a blocked session and an inactive replication slot. Also WAL receivers connected over the Unix socket, and a standby built with `pg_basebackup` that has a cascaded receiver.
- **Privilege report:** inherited memberships, `WITH INHERIT FALSE` and `NOINHERIT` roles, column grants, foreign tables, sequences, default privileges and predefined roles.
- **Grant template:** run as a superuser and as a non-superuser, Azure-like admin.
- **Read-only login:** run as a superuser and as a non-superuser admin, run twice, password set with `\password`. Login checked over a password-authenticated (`scram-sha-256`) connection, with the right and a wrong password. Reads, writes and DDL tried, and the server log compared for both password methods.

`last_7_days_performance.sql` was only run against a table that mimics `qs_view`.
