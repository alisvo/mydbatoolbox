# Data Guard Broker + Fast-Start Failover + Observer — Phase 7: Failover Test and Reinstatement

This phase proves that Fast-Start Failover (FSFO) really works: the primary is lost on purpose, the observer fails over to the standby, and the old primary comes back as a standby by itself.

Complete [Phases 2–6 — Setup](setup.md) first.

> **Impact:** the primary goes down and applications are disconnected until the standby takes over. With ASYNC transport, transactions that had not reached the standby are **lost**. Run this in a test environment, or in production only in an agreed maintenance window.

Names are the same as in the setup document: primary `ORCL_DG1` on `ol9dg1`, standby `ORCL_DG2` on `ol9dg2`, observer on `ol9obs`.

---

## 7.1 Pre-checks

**Where:** any database host · DGMGRL (`dgmgrl sys@ORCL_DG1`)

```
SHOW CONFIGURATION;
SHOW FAST_START FAILOVER;
SHOW OBSERVER;
```

Continue only if all of these are true:

- `Configuration Status: SUCCESS`
- `Fast-Start Failover: Enabled in ... Mode`, `Active Target` is the standby and shown as `valid`
- The observer's last ping to **both** databases is a few seconds old

**Where:** primary **and** standby · SQL

```sql
select db_unique_name, database_role, flashback_on from v$database;
```

`FLASHBACK_ON` must be `YES` on both. Without it the old primary cannot be reinstated.

**Where:** primary · SQL

```sql
select fs_failover_status, fs_failover_observer_present from v$database;
```

**Expected:** `TARGET UNDER LAG LIMIT` and `YES` (with ASYNC transport).

> Do not rely on `SUCCESS` alone. After the primary has been down or restarted, the status stays `TARGET OVER LAG LIMIT` for a minute or more, even though `SHOW CONFIGURATION` already says `SUCCESS`. If the primary is lost in that window, **no failover happens**: the observer log repeats `Fast-Start Failover is not possible.`

## 7.2 Write a marker row

**Where:** primary · SQL

```sql
create table system.fsfo_test (id number primary key, note varchar2(30), created date default sysdate);
insert into system.fsfo_test (id, note) values (1, 'before failover');
commit;
```

After the failover this row shows whether the last commits reached the standby.

## 7.3 Follow the observer log

**Where:** observer host · Shell (keep this window open)

```bash
tail -f /u01/app/oracle/observer/observer.log
```

## 7.4 Lose the primary

**Where:** primary · SQL

```sql
shutdown abort
```

> `shutdown immediate` does **not** trigger a failover: a clean shutdown is treated as a deliberate action.

**Expected** in the observer log, with a threshold of 30 seconds (shortened):

```
[W000 02:56:16] Primary database cannot be reached.
[W000 02:56:16] Fast-Start Failover threshold has not exceeded. Retry for the next 30 seconds
[W000 02:56:46] Fast-Start Failover threshold has expired.
[W000 02:56:46] Check if the standby is ready for failover.
Initiating Fast-Start Failover to database "ORCL_DG2"...
Failover succeeded, new primary is "ORCL_DG2"
[W000 02:56:48] The standby ORCL_DG1 needs to be reinstated
```

## 7.5 Check the new primary

**Where:** new primary · DGMGRL (`dgmgrl sys@ORCL_DG2`)

```
SHOW CONFIGURATION;
```

**Expected:** `ORCL_DG2` is the primary, and `ORCL_DG1` is shown with `ORA-16661: the standby database needs to be reinstated`.

**Where:** new primary · SQL

```sql
select db_unique_name, database_role, open_mode from v$database;
select id, note, created from system.fsfo_test;
insert into system.fsfo_test (id, note) values (2, 'after failover');
commit;
```

**Expected:** `PRIMARY`, `READ WRITE`, and row 1 is there.

Check the application as well: its services must be active on the new primary, and it must reconnect without a configuration change.

## 7.6 Bring the old primary back

**Where:** old primary · SQL

```sql
startup mount
```

Do **not** open it by hand. With `FastStartFailoverAutoReinstate = TRUE` the observer sees the database and reinstates it: it is flashed back to the failover point and converted to a standby.

**Expected** in the observer log (shortened):

```
[W000 02:57:48] New primary is now ready to reinstate.
[W000 02:57:49] Issuing REINSTATE command.
Reinstating database "ORCL_DG1", please wait...
Reinstatement of database "ORCL_DG1" succeeded
[W000 02:58:15] The standby ORCL_DG1 is ready to be a FSFO target
```

In this test it took about one minute from `startup mount` to the reinstatement.

If nothing happens within a few minutes, reinstate it by hand from the **new primary**:

```
REINSTATE DATABASE ORCL_DG1;
```

## 7.7 Verify

**Where:** new primary · DGMGRL

```
SHOW CONFIGURATION;
SHOW DATABASE ORCL_DG1;
```

**Expected:** `SUCCESS`, `ORCL_DG1` is a physical standby and the FSFO target, `APPLY-ON`, lag close to zero. The configuration status can stay on `WARNING` (`ORA-16829`, `ORA-16809`) for two to three minutes after the reinstatement, while `SHOW DATABASE` already reports `SUCCESS` for both.

## 7.8 Return to the original roles

Wait for `SUCCESS` first. A switchover attempted too early fails with `ORA-16824` and changes nothing.

```
VALIDATE DATABASE ORCL_DG1;
SWITCHOVER TO ORCL_DG1;
SHOW CONFIGURATION;
```

Then remove the test table on the primary:

```sql
select id, note, created from system.fsfo_test order by id;
drop table system.fsfo_test purge;
```

**Expected:** both rows are there before the drop.

---

## Summary checklist

| # | Check | Result |
|---|---|---|
| 1 | Configuration `SUCCESS`, target `valid`, observer pinging both databases | ☐ |
| 2 | Failover started after the threshold without manual action | ☐ |
| 3 | Marker row present on the new primary | ☐ |
| 4 | Application reconnected to the new primary | ☐ |
| 5 | Old primary reinstated automatically as a standby | ☐ |
| 6 | Switched back, configuration `SUCCESS` | ☐ |

---

*Previous: [Phases 2–6 — Setup](setup.md)*
