# Oracle Data Guard Broker — Activation Guide

> **Environment:** Oracle Database 19c EE on Oracle Enterprise Linux 8
> **Tested on:** 19.28.0.0.0 and 19.29.0.0.0
> **Downtime:** None. Every step up to and including Phase 7 is online. Only the switchover in Phase 8 interrupts sessions.

## Environment Reference

| Role | Hostname | SID (instance) | DB_UNIQUE_NAME |
|---|---|---|---|
| Primary | oracle1 | PRIDB | PRIDB |
| Standby | oracle2 | PRIDBSTBY | PRIDBSTBY |

> **SID vs DB_UNIQUE_NAME:** The broker identifies databases by `DB_UNIQUE_NAME`, not by SID. In many environments the SID is the same on both nodes and only `DB_UNIQUE_NAME` differs. Wherever this guide uses a database name in DGMGRL, in `GLOBAL_DBNAME`, or in a TNS service name, use the `DB_UNIQUE_NAME`. Use the SID only for `SID_NAME` in `listener.ora`.
>
> Check on each node:
> ```sql
> SELECT instance_name FROM v$instance;
> SHOW PARAMETER db_unique_name;
> SHOW PARAMETER db_domain;
> ```

---

## Phase 0 — Backup and Baseline (Both Nodes)

```bash
cd $ORACLE_HOME/network/admin
cp listener.ora listener.ora.bak_$(date +%Y%m%d)
```

```sql
CREATE PFILE='/home/oracle/init_before_broker.ora' FROM SPFILE;

-- Record the current transport settings; they are needed for rollback
SELECT name, value FROM v$parameter
WHERE name LIKE 'log_archive_dest_%' AND value LIKE '%SERVICE=%';
SELECT name, value FROM v$parameter
WHERE name IN ('log_archive_config','fal_server','fal_client');
```

Confirm Data Guard is healthy before starting (run on the standby):

```sql
SELECT name, value FROM v$dataguard_stats WHERE name LIKE '%lag';
SELECT process, status, sequence# FROM v$managed_standby WHERE process LIKE 'MRP%';
```

Confirm no leftover broker files exist from an earlier attempt:

```bash
ls -l $ORACLE_HOME/dbs/dr[12]*.dat
```

---

## Phase 1 — Prerequisites

### Step 1 — Configure Static Listener Entries (Both Nodes)

The broker needs a static listener entry on each node so it can restart an instance during switchover or failover.

Check whether the file already has a `SID_LIST_LISTENER` block (`create_dataguard_nobroker.md` adds one on the standby):

```bash
grep -n -i SID_LIST_ $ORACLE_HOME/network/admin/listener.ora
```

- **No block:** append the block below to the existing `listener.ora`. Do not change the existing `LISTENER` definition.
- **Block exists:** add only the `SID_DESC` part inside its `SID_LIST`. Do **not** add a second `SID_LIST_LISTENER` block: the listener uses the last one and drops the first without any error.

**oracle1 — add to `listener.ora`:**

```
SID_LIST_LISTENER =
  (SID_LIST =
    (SID_DESC =
      (GLOBAL_DBNAME = PRIDB_DGMGRL)
      (ORACLE_HOME   = /u01/app/oracle/product/19.0.0/dbhome_1)
      (SID_NAME      = PRIDB)
    )
  )
```

**oracle2 — add to `listener.ora`:**

```
SID_LIST_LISTENER =
  (SID_LIST =
    (SID_DESC =
      (GLOBAL_DBNAME = PRIDBSTBY_DGMGRL)
      (ORACLE_HOME   = /u01/app/oracle/product/19.0.0/dbhome_1)
      (SID_NAME      = PRIDBSTBY)
    )
  )
```

> **Notes:**
> - `GLOBAL_DBNAME` must be `<DB_UNIQUE_NAME>_DGMGRL`. If `db_domain` is set, append it: `<DB_UNIQUE_NAME>_DGMGRL.<db_domain>`.
> - `SID_NAME` is the instance SID on that node (it may be the same on both nodes).
> - `ORACLE_HOME` must be the real path on that node (`echo $ORACLE_HOME`).
> - If the listener is not named `LISTENER`, the block must be named `SID_LIST_<listener_name>`.

### Step 2 — Configure TNS Entries (Both Nodes)

Both databases must be resolvable from **both** nodes in `$ORACLE_HOME/network/admin/tnsnames.ora`. If redo transport already works, these aliases usually exist; verify rather than duplicate.

```
PRIDB =
  (DESCRIPTION =
    (ADDRESS = (PROTOCOL = TCP)(HOST = oracle1)(PORT = 1521))
    (CONNECT_DATA =
      (SERVER = DEDICATED)
      (SERVICE_NAME = PRIDB)
    )
  )

PRIDBSTBY =
  (DESCRIPTION =
    (ADDRESS = (PROTOCOL = TCP)(HOST = oracle2)(PORT = 1521))
    (CONNECT_DATA =
      (SERVER = DEDICATED)
      (SERVICE_NAME = PRIDBSTBY)
    )
  )
```

```bash
tnsping PRIDB
tnsping PRIDBSTBY
```

### Step 3 — Reload Listeners (Both Nodes)

```bash
lsnrctl reload
lsnrctl status | grep -A1 DGMGRL
```

`reload` does not drop existing connections. The static entry appears with status `UNKNOWN`; this is expected and correct.

Right after a reload the dynamically registered services disappear from the listener until the instance re-registers (up to 60 seconds). To avoid waiting:

```sql
ALTER SYSTEM REGISTER;
```

Then run `lsnrctl status` again and confirm that both the dynamic services (`READY`) and the `_DGMGRL` entry (`UNKNOWN`) are listed. Do this before Phase 4, because redo transport connects through the dynamic service.

### Step 4 — Verify SYS Password Authentication (From Either Node)

The broker connects between the databases with the SYS password, so the password file must be valid on both sides.

```bash
sqlplus sys@PRIDB as sysdba
sqlplus sys@PRIDBSTBY as sysdba
```

Both must connect. If the standby connection fails with `ORA-01017`, copy the password file from the primary to the standby (`$ORACLE_HOME/dbs/orapw<SID>`) before continuing.

---

## Phase 2 — Enable Broker on Primary (oracle1)

```bash
sqlplus / as sysdba
```

```sql
-- Verify current value
SHOW PARAMETER dg_broker_start;

-- Enable the broker (dynamic, no restart)
ALTER SYSTEM SET dg_broker_start = TRUE SCOPE=BOTH SID='*';

-- Confirm DMON is actually running
SELECT name FROM v$bgprocess WHERE name = 'DMON' AND paddr <> '00';

-- Check broker config file locations
SHOW PARAMETER dg_broker_config_file;
```

> `v$bgprocess` lists every possible background process, so always filter with `paddr <> '00'`. Alternatively: `ps -ef | grep ora_dmon | grep -v grep`. The `NSA` transport process does not exist yet at this point; it starts after the configuration is enabled.

Default config file paths:
```
dg_broker_config_file1 = $ORACLE_HOME/dbs/dr1<DB_UNIQUE_NAME>.dat
dg_broker_config_file2 = $ORACLE_HOME/dbs/dr2<DB_UNIQUE_NAME>.dat
```
(With a read-only Oracle home the default is `$ORACLE_BASE/dbs`.)

---

## Phase 3 — Enable Broker on Standby (oracle2)

```bash
sqlplus / as sysdba
```

```sql
ALTER SYSTEM SET dg_broker_start = TRUE SCOPE=BOTH SID='*';

-- Verify DMON is running
SELECT name FROM v$bgprocess WHERE name = 'DMON' AND paddr <> '00';

-- Check broker config file locations
SHOW PARAMETER dg_broker_config_file;
```

---

## Phase 4 — Clear Conflicting Archive Destinations

Before creating the broker configuration, no `LOG_ARCHIVE_DEST_n` parameter on **either node** may contain a `SERVICE=` attribute. The broker manages redo transport itself and refuses to add a standby if a manual destination exists (`ORA-16698`).

> **Timing:** Clearing the destination stops redo shipping until the configuration is enabled in Phase 5. Applications are not affected in MaxPerformance mode, and the gap resolves automatically once the broker takes over. Do this immediately before Phase 5 and keep the window short.
>
> Make sure the values were recorded in Phase 0; they are needed for rollback.

**Check on both nodes:**

```sql
SELECT name, value FROM v$parameter
WHERE name LIKE 'log_archive_dest_%' AND value LIKE '%SERVICE=%';
```

Clear it on the **standby first**, then on the **primary**:

```sql
-- Replace 2 with whichever dest number contains SERVICE=
ALTER SYSTEM SET log_archive_dest_2 = '' SCOPE=BOTH;
```

---

## Phase 5 — Create the Broker Configuration

Always run from the **primary node**, connected with a password.

```bash
dgmgrl sys@PRIDB
```

```
-- Create the configuration
CREATE CONFIGURATION dg_PRIDB
    AS PRIMARY DATABASE IS 'PRIDB'
    CONNECT IDENTIFIER IS PRIDB;

-- Add the standby
ADD DATABASE 'PRIDBSTBY'
    AS CONNECT IDENTIFIER IS PRIDBSTBY
    MAINTAINED AS PHYSICAL;

-- Enable the configuration (broker takes over management)
ENABLE CONFIGURATION;
```

> The database names must match each database's `DB_UNIQUE_NAME`. The connect identifiers are the TNS aliases from Phase 1, Step 2.
>
> Only add members that are reachable and are part of the current Data Guard setup. A decommissioned standby that still has a TNS alias must not be added.

---

## Phase 6 — Verify the Configuration

```
SHOW CONFIGURATION;
```

Expected output:
```
Configuration - dg_pridb

  Protection Mode: MaxPerformance
  Members:
  PRIDB     - Primary database
    PRIDBSTBY - Physical standby database

Fast-Start Failover:  Disabled

Configuration Status:
SUCCESS   (status updated X seconds ago)
```

> A `WARNING` status in the first one to two minutes after `ENABLE CONFIGURATION` is normal while transport restarts and the gap from Phase 4 closes.

```
SHOW DATABASE VERBOSE 'PRIDB';
SHOW DATABASE VERBOSE 'PRIDBSTBY';
```

Both should report `Database Status: SUCCESS`. On the standby, confirm:
```
Intended State:  APPLY-ON
Transport Lag:   0 seconds
Apply Lag:       0 seconds
LogXptMode     = 'ASYNC'      (or the mode you had before)
```

Cross-check on the standby in SQL*Plus:

```sql
SELECT name, value FROM v$dataguard_stats WHERE name LIKE '%lag';
SELECT process, status, sequence# FROM v$managed_standby WHERE process LIKE 'MRP%';
```

If something is wrong, check the broker log on the affected node:
`$ORACLE_BASE/diag/rdbms/<db_unique_name>/<SID>/trace/drc<SID>.log`

---

## Phase 7 — Validate the Configuration

> **Important:** Always connect DGMGRL with a password, not OS auth (`dgmgrl /`), when running VALIDATE. OS auth causes `ORA-01017` during static identifier validation and can produce misleading warnings.

```bash
dgmgrl sys@PRIDB
```

```
VALIDATE DATABASE 'PRIDB';
VALIDATE DATABASE 'PRIDBSTBY';
VALIDATE STATIC CONNECT IDENTIFIER FOR ALL;
VALIDATE NETWORK CONFIGURATION FOR ALL;
```

Expected output for the standby:
```
Ready for Switchover:  Yes
Ready for Failover:    Yes (Primary Running)
The static connect identifier allows for a connection to database "..."
```

Expected output for the primary (there is no "Ready for Failover" line for a primary):
```
Ready for Switchover:  Yes
The static connect identifier allows for a connection to database "..."
```

### Standby Redo Log (SRL) Findings

`VALIDATE DATABASE` may report:

```
Future Log File Groups Configuration:
  Thread #  Online Redo Log Groups  Standby Redo Log Groups Status
            (PRIDBSTBY)             (PRIDB)
  1         4                       2                       Insufficient SRLs
```

This means the database that will become the standby after a switchover does not have enough SRLs **assigned to that thread**. The required number is **online redo log groups + 1** per thread, and SRLs must be the same size as the online redo logs.

The usual cause is SRLs created without a `THREAD` clause: they show `THREAD# = 0`, and the broker does not count them for thread 1. It does not block switchover, but fix it so the validation output is clean.

Check on both nodes:

```sql
SELECT l.group#, l.thread#, l.status, l.bytes/1024/1024 AS size_mb, f.member
FROM v$standby_log l JOIN v$logfile f ON f.group# = l.group#
ORDER BY l.group#;

SELECT group#, thread#, bytes/1024/1024 AS size_mb FROM v$log ORDER BY group#;
```

**Fix on the primary** (online; SRLs are not in use on a primary). Repeat for each group with `THREAD# = 0`:

```sql
ALTER DATABASE DROP STANDBY LOGFILE GROUP 3;
ALTER DATABASE ADD STANDBY LOGFILE THREAD 1 GROUP 3
  ('/path/from/v$logfile/standby_redo03.log') SIZE 500M REUSE;
```

- With an explicit file name, `DROP` does not delete the file on disk; `REUSE` overwrites it.
- With OMF-managed SRLs, omit the file name: `ADD STANDBY LOGFILE THREAD 1 GROUP 3 SIZE 500M;`

**Fix on the standby** (only for groups still at `THREAD# = 0`; groups that have been used get assigned automatically). Apply must be stopped for a few seconds, and the group must be `UNASSIGNED`:

```
DGMGRL> EDIT DATABASE 'PRIDBSTBY' SET STATE='APPLY-OFF';
```
```sql
ALTER DATABASE DROP STANDBY LOGFILE GROUP 8;
ALTER DATABASE ADD STANDBY LOGFILE THREAD 1 GROUP 8
  ('/path/from/v$logfile/standby_redo04.log') SIZE 500M REUSE;
```
```
DGMGRL> EDIT DATABASE 'PRIDBSTBY' SET STATE='APPLY-ON';
```

Re-run `VALIDATE DATABASE` for both databases; the SRL section should no longer appear.

---

## Phase 8 — Switchover (Planned Role Reversal)

> This is the only step with an application interruption. Plan a window.

Pre-check (replaces the manual `ALTER DATABASE SWITCHOVER TO ... VERIFY`):

```
SHOW CONFIGURATION;
VALIDATE DATABASE 'PRIDBSTBY';
```

Proceed only with `SUCCESS` and `Ready for Switchover: Yes`.

```
SWITCHOVER TO 'PRIDBSTBY';
```

The broker will:
1. Flush all redo from the primary
2. Switch the primary to standby role
3. Open the new primary read write
4. Restart the old primary as a standby (through the static listener entry)
5. Reverse redo transport and start apply on the new standby

No manual `STARTUP MOUNT`, `ALTER DATABASE OPEN`, `RECOVER MANAGED STANDBY`, or `LOG_ARCHIVE_DEST_n` change is needed.

After switchover verify:

```
SHOW CONFIGURATION;
```

Expected — roles are now flipped:
```
Members:
PRIDBSTBY - Primary database
  PRIDB     - Physical standby database
```

> A `WARNING` status with `ORA-16854: apply lag could not be determined` immediately after switchover is normal. Wait 30–60 seconds and re-run `SHOW CONFIGURATION`; it settles to `SUCCESS`.

### Post-Switchover Checks

1. **Open mode of the new standby.** If you use Active Data Guard (read-only standby), check whether the broker left the new standby mounted or opened it:
   ```sql
   SELECT open_mode FROM v$database;
   ```
   If it shows `MOUNTED` and you need it read only, run `ALTER DATABASE OPEN;` — the broker keeps apply running.
2. **Role-based services.** If services are started by `AFTER STARTUP` / `AFTER DB_ROLE_CHANGE` triggers, confirm with `lsnrctl status` on both nodes that the read-write service is on the new primary and the read-only service is on the new standby.
3. **Lag.** `SHOW DATABASE 'PRIDB';` should show transport and apply lag of 0 seconds.

### If the Broker Cannot Restart the Old Primary

The switchover output then ends with a message asking you to start the instance manually. On that node:

```sql
STARTUP MOUNT;
```

The broker completes the rest by itself. This normally only happens when the static `_DGMGRL` listener entry is missing or wrong.

---

## Rollback — Remove the Broker

```
DGMGRL> DISABLE CONFIGURATION;
DGMGRL> REMOVE CONFIGURATION;
```

On both nodes:

```sql
ALTER SYSTEM SET dg_broker_start = FALSE SCOPE=BOTH SID='*';
```

Restore the transport destinations recorded in Phase 0, for example:

```sql
-- Primary
ALTER SYSTEM SET log_archive_dest_2 =
  'SERVICE=PRIDBSTBY ASYNC VALID_FOR=(ONLINE_LOGFILES,PRIMARY_ROLE) DB_UNIQUE_NAME=PRIDBSTBY' SCOPE=BOTH;
-- Standby
ALTER SYSTEM SET log_archive_dest_2 =
  'SERVICE=PRIDB ASYNC VALID_FOR=(ONLINE_LOGFILES,PRIMARY_ROLE) DB_UNIQUE_NAME=PRIDB' SCOPE=BOTH;
```

Verify `fal_server` and `log_archive_config` against the Phase 0 values, then on both nodes:

```bash
rm $ORACLE_HOME/dbs/dr[12]*.dat
```

Optionally restore `listener.ora` from the backup and run `lsnrctl reload`. The static entry is harmless if left in place.

---

## Troubleshooting Reference

| Error | Cause | Fix |
|---|---|---|
| `ORA-16698: member has a LOG_ARCHIVE_DEST_n parameter with SERVICE attribute set` | Manual `LOG_ARCHIVE_DEST_n` with `SERVICE=` exists on primary or standby | Clear the conflicting dest on **both** nodes before running `ADD DATABASE` |
| `ORA-01017` during VALIDATE | Connected to DGMGRL via OS auth (`dgmgrl /`), or password files differ | Use `dgmgrl sys@PRIDB` with password; if it still fails, copy the password file from primary to standby |
| `ORA-16525: the Oracle Data Guard broker is not yet available` | DMON not started, or still starting | Verify `dg_broker_start=TRUE` on that node and retry after a few seconds |
| `ORA-12514` / `ORA-12154` while the broker restarts an instance | Static `_DGMGRL` listener entry missing or wrong, or TNS alias missing | Fix `listener.ora` / `tnsnames.ora`, `lsnrctl reload`, re-run `VALIDATE STATIC CONNECT IDENTIFIER FOR ALL` |
| `ORA-16047: DGID mismatch` | `DB_UNIQUE_NAME` or `LOG_ARCHIVE_CONFIG` mismatch | Check `db_unique_name` and `log_archive_config` on both nodes |
| `Insufficient SRLs` in `VALIDATE DATABASE` | SRLs with `THREAD# = 0`, or fewer than online groups + 1 | Re-create SRLs with an explicit `THREAD` clause (see Phase 7) |
| `WARNING` after switchover with ORA-16854 | Broker lag monitoring hasn't initialised yet | Wait 60 seconds and re-check |
| Dynamic services missing right after `lsnrctl reload` | Instance has not re-registered yet | `ALTER SYSTEM REGISTER;` or wait up to 60 seconds |

---

## Day-to-Day DGMGRL Reference

```
-- Health check
SHOW CONFIGURATION;
SHOW DATABASE VERBOSE 'PRIDB';
SHOW DATABASE VERBOSE 'PRIDBSTBY';

-- Deep validation
VALIDATE DATABASE 'PRIDB';
VALIDATE DATABASE 'PRIDBSTBY';

-- Stop / start apply on the standby
EDIT DATABASE 'PRIDBSTBY' SET STATE='APPLY-OFF';
EDIT DATABASE 'PRIDBSTBY' SET STATE='APPLY-ON';

-- Stop / start redo transport from the primary
EDIT DATABASE 'PRIDB' SET STATE='TRANSPORT-OFF';
EDIT DATABASE 'PRIDB' SET STATE='TRANSPORT-ON';

-- Planned switchover (no data loss)
SWITCHOVER TO 'PRIDBSTBY';

-- Emergency failover (potential data loss)
FAILOVER TO 'PRIDBSTBY';

-- Reinstate old primary after failover (requires Flashback Database, see below)
REINSTATE DATABASE 'PRIDB';

-- Suspend broker management temporarily (the broker itself keeps running)
DISABLE CONFIGURATION;
ENABLE CONFIGURATION;
```

---

## Key Rules — Once Broker Is Active

- Always use `DGMGRL` for Data Guard operations. Do not mix it with manual `ALTER SYSTEM` commands for transport or apply settings (`LOG_ARCHIVE_DEST_n`, `FAL_SERVER`, `LOG_ARCHIVE_CONFIG`, `RECOVER MANAGED STANDBY ...`).
- Always connect DGMGRL with `sys@<db>` and password, not OS auth.
- Do not manually set `LOG_ARCHIVE_DEST_n` with `SERVICE=`; the broker owns redo transport.
- `REINSTATE` after a failover only works if **Flashback Database** was enabled on the old primary before the failover. Without it the old primary must be rebuilt as a standby. Fast-Start Failover can be enabled without Flashback, but then the old primary is not reinstated automatically.
- After adding or resizing online redo logs, re-check the SRL count and size on both nodes (online groups + 1, same size).
- Protection mode and log transport mode changes must go through the broker:

```
EDIT DATABASE 'PRIDBSTBY' SET PROPERTY LogXptMode='SYNC';
EDIT DATABASE 'PRIDB'     SET PROPERTY LogXptMode='SYNC';
EDIT CONFIGURATION SET PROTECTION MODE AS MaxAvailability;
```
