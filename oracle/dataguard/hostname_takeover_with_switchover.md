# Server migration with Data Guard: switchover and hostname takeover (runbook with example values)

Manual steps for moving an Oracle database to a new server with a Data Guard switchover, then giving the new server the old server's hostname and IP. Covers the database side only.

> **All server names, IPs, database names and service names in this version are examples.** Before running any command, replace the values in the "Variables" table with those of your own environment.

## Scope and assumptions

- Oracle 19c, Data Guard Broker in use, physical standby.
- Single instance; no Grid Infrastructure / Oracle Restart. With RAC or Oracle Restart, the service, listener and startup/shutdown steps must be done with `srvctl`, and this runbook does not apply as written.
- `ORACLE_SID` and the Oracle home patch level are the same on both servers.
- At the end of the migration the old server is shut down and Data Guard is removed completely.
- The application's connection definition cannot be changed; that is why the new server takes the old server's name and IP.

## Variables

The table below shows the example values used in the commands. Before you start, update the "Example value" column for your environment and change the matching values in the commands.

| Placeholder | Meaning | Example value |
|---|---|---|
| `<OLD_DB>` | `db_unique_name` on the old server (current primary) | `ORCLPRD1` |
| `<NEW_DB>` | `db_unique_name` on the new server (current standby) | `ORCLPRD2` |
| `<SID>` | `ORACLE_SID` | `ORCLPRD` |
| `<PERMANENT_HOST>` | FQDN of the old server; the new server takes this name at the end of the migration | `dbprod01.example.com` |
| `<TEMP_HOST>` | Current FQDN of the new server | `dbprod02.example.com` |
| `<PERMANENT_IP>` | IP of the old server; assigned to the new server at the end of the migration | `10.10.20.15` |
| `<PORT>` | Listener port | `1521` |
| `<TNS_OLD>` | Alias in the new server's `tnsnames.ora` that points to the old primary | `ORCLPRD1` |
| `<APP_SERVICE>` | Service name the application connects to | `ERPPRD` |
| `<N>` | Number of the `log_archive_dest_n` that ships redo to the standby (usually 2) | `2` |
| `<BACKUP_DIR>` | Directory where backup files are placed | `/u01/backup/migration` |
| `<PDB_NAME>` | CDB environments only: the PDB that holds the application service | `ERPPDB` |

All commands are run as the oracle user. The "old server" is the machine hosting the current primary (`dbprod01`); the "new server" is the machine hosting the current standby (`dbprod02`).

## Step summary

| # | Step | Server |
|---|---|---|
| 0 | Environment discovery | Both |
| 1 | Pre-check | New |
| 2 | Switchover | New |
| 3 | Removing Data Guard (no way back) | New |
| 4 | Shutting down the old database | Old |
| 5 | Backup and shutdown | New |
| – | System team: shut down the old server, change the new server's hostname and IP | – |
| 6 | Startup with the new hostname | New |
| 7 | Final check | New |

---

## 0. Environment discovery (before the migration, read-only)

This step is for filling in the variables and spotting environment-specific differences ahead of time.

### 0.1 Does the service used by the application exist on the new server?

On both servers:

```bash
lsnrctl status | grep 'Service "'
```

Services that appear on the old server but not on the new one cause ORA-12514 after the migration, even if the hostname is the same. Because the default service name is the `db_unique_name`, this difference is common. The missing service is added in 3.2.

This example assumes the old server shows the services `ERPPRD` and `ORCLPRD1`, while the new server shows only `ORCLPRD2`; that is, `ERPPRD` is missing and will be added in 3.2.

If the application connects with `SID` instead of `SERVICE_NAME`, this problem does not occur.

### 0.2 Parameters on the new server

```sql
sqlplus / as sysdba
set lines 200
col name for a28
col value for a100
select name, value from v$parameter
 where name in ('db_unique_name','service_names','local_listener','dg_broker_start',
                'log_archive_config','fal_server','compatible','spfile')
    or (name like 'log_archive_dest_%' and name not like '%state%' and value is not null)
 order by 1;
select count(*) pdb_count from v$pdbs;
exit
```

Things to watch for:

- **`local_listener`:** If it is a TNS alias, it is fixed once `tnsnames.ora` is updated. If it contains a hostname directly, the parameter must also be changed in step 6.
- **`spfile`:** If empty, the database was started with a pfile; commands that use `scope=both` will not work, and the pfile must be edited by hand.
- **PDB count:** If greater than 0, the environment is a CDB. Application services are defined inside the PDB with `DBMS_SERVICE`; the `service_names` parameter is not used for PDB services (see 3.2).

### 0.3 Network files

On the new server:

```bash
grep -i -n HOST $ORACLE_HOME/network/admin/listener.ora $ORACLE_HOME/network/admin/tnsnames.ora
ls $ORACLE_HOME/network/admin
```

If the `TNS_ADMIN` variable is set, the files are in that directory. If there is a `sqlnet.ora` or a wallet, review those as well.

### 0.4 RMAN settings

```
rman target /
SHOW ARCHIVELOG DELETION POLICY;
exit
```

### 0.5 Things outside the database that need to be moved

Data Guard moves only the database. Check the following on the old server and confirm that each has an equivalent on the new server:

- `crontab -l` output, backup and maintenance scripts
- Operating system directories that directory objects point to (`select directory_name, directory_path from dba_directories;`)
- NFS or additional disk mounts
- Wallet, `sqlnet.ora`, agents (monitoring, backup)

---

## 1. Pre-check (new server)

```
dgmgrl sys@ORCLPRD1
SHOW CONFIGURATION;
VALIDATE DATABASE ORCLPRD1;
VALIDATE DATABASE ORCLPRD2;
VALIDATE STATIC CONNECT IDENTIFIER FOR ALL;
VALIDATE NETWORK CONFIGURATION FOR ALL;
exit
```

Expected:

- Configuration status `SUCCESS`
- `Ready for Switchover: Yes` for both databases
- Transport lag and apply lag 0, no gap
- Static connect and network checks `Succeeded`

Connecting with a password matters: with `dgmgrl /` the static connect test returns ORA-01017, and during the switchover the broker cannot restart the old primary.

---

## 2. Switchover (new server)

**Stop the application first.** All sessions on the primary will be disconnected. Make sure no RMAN backup or long-running job is in progress.

```
dgmgrl sys@ORCLPRD1
SWITCHOVER TO ORCLPRD2;
SHOW CONFIGURATION;
exit
```

Check:

```sql
sqlplus / as sysdba
select db_unique_name, database_role, open_mode, current_scn from v$database;
exit
```

Expected: `ORCLPRD2`, `PRIMARY`, `READ WRITE`. Note the `current_scn` value and the time; they serve as a reference for a rollback.

At this point you can still go back with `SWITCHOVER TO ORCLPRD1;`.

---

## 3. Removing Data Guard (new server)

**After this step there is no going back by switchover.**

### 3.1 Remove the broker configuration

```
dgmgrl /
REMOVE CONFIGURATION;
exit
```

### 3.2 Clean up the parameters, add the application service

```sql
sqlplus / as sysdba
alter system set dg_broker_start=false scope=both;
alter system set log_archive_dest_2='' scope=both;
alter system set fal_server='' scope=both;
alter system set log_archive_config='' scope=both;
alter system set service_names='ERPPRD','ORCLPRD2' scope=both;
alter system register;
alter system archive log current;

select dest_name, status, error from v$archive_dest where status <> 'INACTIVE';
exit
```

The last query should show only the local archive destination as `VALID`, with no error.

Notes:

- Order matters: `log_archive_config` is cleared after the redo-shipping destination has been cleared.
- If 0.1 found no missing service, skip the `service_names` line.
- **In a CDB environment**, define the service in the relevant PDB instead of using `service_names`:
  ```sql
  alter session set container=ERPPDB;
  exec dbms_service.create_service('ERPPRD','ERPPRD');
  exec dbms_service.start_service('ERPPRD');
  alter pluggable database ERPPDB save state;
  ```

### 3.3 RMAN archivelog deletion policy

If the policy is `APPLIED ON ALL STANDBY` or `SHIPPED TO ALL STANDBY`, archives are not deleted once there is no standby, and the FRA fills up.

```
rman target /
CONFIGURE ARCHIVELOG DELETION POLICY TO NONE;
exit
```

You can set the value that fits your own backup policy (for example `BACKED UP 1 TIMES TO DISK`) afterwards.

### 3.4 Remove the broker files, check the listener

The location of the broker files is given by the `dg_broker_config_file1` and `dg_broker_config_file2` parameters; the default is under `$ORACLE_HOME/dbs`.

```bash
mkdir -p /u01/backup/migration
mv $ORACLE_HOME/dbs/dr1ORCLPRD2.dat $ORACLE_HOME/dbs/dr2ORCLPRD2.dat /u01/backup/migration/
lsnrctl status | grep 'Service "'
```

You should see the `ERPPRD` service in the listener output.

---

## 4. Shutting down the old database (old server)

```sql
sqlplus / as sysdba
alter database recover managed standby database cancel;
shutdown immediate;
exit
```

```bash
lsnrctl stop
```

The first command returns ORA-16136 if apply has already stopped; this can be ignored.

After this, the old server can be handed over to the system team.

---

## 5. Backup and shutdown (new server)

```bash
cp -p $ORACLE_HOME/network/admin/listener.ora /u01/backup/migration/
cp -p $ORACLE_HOME/network/admin/tnsnames.ora /u01/backup/migration/
```

```sql
sqlplus / as sysdba
create pfile='/u01/backup/migration/initORCLPRD.ora' from spfile;
alter database backup controlfile to trace as '/u01/backup/migration/controlfile.trc';
shutdown immediate;
exit
```

```bash
lsnrctl stop
```

**At this point the system team shuts down the old server and changes the new server's hostname to `dbprod01.example.com` and its IP to `10.10.20.15`.**

In cloud environments, a server's primary private IP often cannot be changed afterwards; the address may have to be assigned as a secondary IP or on a separate network interface. In that case, verify separately in step 6 that the listener is listening on that address.

---

## 6. Startup with the new hostname (new server)

### 6.1 Verify the hostname and IP

```bash
hostname -f
getent hosts dbprod01.example.com
```

Expected: `dbprod01.example.com` and `10.10.20.15`. If not, do not continue.

### 6.2 Update listener.ora and tnsnames.ora

Change the HOST lines that contain `dbprod02.example.com` to `dbprod01.example.com`. You can edit by hand or use `sed` (the dots in the hostname being searched for are written as `\.`):

```bash
cd $ORACLE_HOME/network/admin
sed -i 's/dbprod02\.example\.com/dbprod01.example.com/Ig' listener.ora tnsnames.ora
grep -i -n HOST listener.ora tnsnames.ora
```

The temporary hostname (`dbprod02`) should no longer appear in the `grep` output. If the files use a short name or an IP instead of the FQDN, change those in the same way.

If the `local_listener` parameter contains a hostname directly (see 0.2), update it as well once the database is open:

```sql
alter system set local_listener='(ADDRESS=(PROTOCOL=TCP)(HOST=dbprod01.example.com)(PORT=1521))' scope=both;
```

### 6.3 Start the listener and the database

```bash
lsnrctl start
```

```sql
sqlplus / as sysdba
startup;
alter system register;
exit
```

In a CDB environment, also check that the PDBs are open (`show pdbs`).

---

## 7. Final check (new server)

```sql
sqlplus / as sysdba
select d.db_unique_name, d.database_role, d.open_mode, i.host_name
  from v$database d, v$instance i;
alter system archive log current;
select dest_name, status, error from v$archive_dest where status <> 'INACTIVE';
select name from v$active_services order by 1;
exit
```

```bash
lsnrctl status | grep -i -E 'HOST|Service "'
tnsping "(DESCRIPTION=(ADDRESS=(PROTOCOL=TCP)(HOST=dbprod01.example.com)(PORT=1521))(CONNECT_DATA=(SERVICE_NAME=ERPPRD)))"
```

Expected:

- `PRIMARY`, `READ WRITE`, `host_name` is the permanent hostname (`dbprod01.example.com`)
- Archive destination without errors
- The `ERPPRD` service in the listener, with the permanent hostname on the HOST line

Finally, test a connection as the application user from another machine, then start the application.

---

## Things to remember after the migration

- **`db_unique_name` has not changed:** The database keeps running as `ORCLPRD2`. The alert log and trace directory are under `$ORACLE_BASE/diag/rdbms/orclprd2/ORCLPRD/trace/`; if monitoring and log scripts look for the old path (`.../orclprd1/ORCLPRD/trace/`), update them.
- **Scheduled jobs:** Cron jobs and backup scripts on the old server must be moved.
- **SSH host key:** Scripts that ssh/scp to the server will hit a host key warning.
- **Agents:** Monitoring and backup agents tied to the hostname may need to be re-registered.
- **While the rollback window is open:** Do not raise the `COMPATIBLE` parameter and do not patch the Oracle home.

## Rollback

Which path to use depends on how far the migration has progressed and how the old server's backup was taken.

| Situation | Rollback path | Data loss |
|---|---|---|
| After step 2, before step 3 | `SWITCHOVER TO ORCLPRD1;` | None |
| After step 3, old server backup taken while it was a standby (after the switchover) | Restore the backup, apply the archives from the new server, activate the standby | None (if the archives are complete) |
| After step 3, old server backup taken while it was the primary (before the switchover) | Restore the backup and open it | Changes made after the backup |

Rules that apply in every case:

- **First shut down the new server or give its name back.** The two servers must not be up at the same time with the same hostname and IP.
- **Keep the archives.** If no data loss is acceptable, all archives from the moment the old server's backup started must remain on the new server. Backup jobs that use `DELETE INPUT` can delete them.
- **Rolling back without data loss from a backup taken as primary** is also possible: the restored database is mounted without being opened, converted to a standby with `ALTER DATABASE CONVERT TO PHYSICAL STANDBY`, the new server's archives are applied, and it is then activated. This path must be tested in advance.
- **On the restored old server**, the old Data Guard settings are still in place. Once it is open, the cleanup in step 3 must be done there too.
- **A server backup taken while running** is consistent only if all disks were snapshotted at the same moment.
