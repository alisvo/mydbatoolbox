# 🔍 Oracle DB Health Monitoring

A lightweight Oracle Database health monitoring solution. It runs SQL checks every 30 minutes against every running database instance on the host and sends an **HTML alert email** only when something needs attention. No monitoring software is required.

---

## 📋 Table of Contents

- [Overview](#overview)
- [What It Monitors](#what-it-monitors)
- [How It Works](#how-it-works)
- [Directory Structure](#directory-structure)
- [Prerequisites](#prerequisites)
- [Installation on RHEL](#installation-on-rhel)
- [Crontab Setup](#crontab-setup)
- [Configuration Reference](#configuration-reference)
- [Email Alert Logic](#email-alert-logic)
- [Log Files](#log-files)
- [Versioning](#versioning)

---

## Overview

| File | Type | Role |
|---|---|---|
| `monitoring.sh` | Bash script | Finds the instances, runs the report for each, sends alert emails |
| `monitoring.sql` | SQL\*Plus script | Runs all health checks and writes an HTML report; holds the release version and the thresholds |
| `CHANGELOG.txt` | Text | Release history (documentation only, not read at run time) |

Nothing database specific has to be configured. Without an argument, `monitoring.sh` finds every running database instance on the host from its `ora_pmon_<SID>` process and works out that instance's `ORACLE_HOME`. One crontab line covers the whole host, including several databases running from different Oracle Homes. An `ORACLE_SID` can still be passed to check only that instance.

**How the `ORACLE_HOME` is found** (first match wins):

1. The binary the instance's pmon process runs: `/proc/<pid>/exe` → `$ORACLE_HOME/bin/oracle`. This works when the instance runs as the same OS user as the script.
2. `/etc/oratab`, by SID, then by the SID without its trailing RAC instance number (`PRODDB1` → `PRODDB`).

If neither works, an alert email is sent for that instance instead of skipping it silently.

> **Note:** In auto-discovery mode an instance that is **down** has no pmon process, so it is not checked and no alert is sent for it. Pass the SID explicitly (`monitoring.sh PRODDB1`) for databases that must alert when they are down.

ASM (`asm_pmon_`), MGMTDB (`mdb_pmon_`) and APX instances are not database instances and are left out.

---

## What It Monitors

| Check | Alerts when | Scope |
|---|---|---|
| 🗄️ Tablespace usage | A permanent tablespace is above **90%** of its maximum size (autoextend included). In a CDB every open PDB is covered and the report names the container | Database · primary / non-DG only (a physical standby has the same datafiles and is skipped with a note) |
| 💽 ASM disk groups | `DATA` or `FRA` usable space is below **10%** | Database · ASM hosts |
| 📼 Recovery area (FRA) | Non-reclaimable usage is above **90%** of the limit | Database |
| 🔄 RMAN backups | A backup job failed in the last hour (by end time); no DB backup (`DB FULL` / `DB INCR`) in **24 hours**; no archivelog backup in **5 hours** | Database · missing backups: only on the role in `backup_on_role` (PRIMARY by default) |
| 🔒 Blocking sessions | A session has waited more than **300 seconds** on a blocker; the report lists the blocked sessions, the object and a ready `ALTER SYSTEM KILL SESSION` command | Database (all RAC instances) |
| 🧠 PGA usage | ≥ 90% of `pga_aggregate_limit`, or ≥ 95% of `memory_target` minus SGA (AMM), or above `pga_aggregate_target`; the top PGA session is reported | Instance |
| ⚙️ Parameter limits | `sessions` or `processes` utilization above **90%** | Instance |
| 📦 Archiver | Archiver `FAILED` or database status not `ACTIVE` | Instance |
| 🛡️ Data Guard | See below | Database · Data Guard configurations only |

### RAC: one mail per issue

The script runs on every RAC node, but each issue is mailed once:

- **Database-wide checks** run on one *reporting instance* only. On a standby that is the instance running redo apply (MRP); otherwise it is the lowest `inst_id` that is up. On the other instances these sections print `Skipped: database-wide check, reported by instance N` or stay empty.
- **Instance checks** run on every instance, and each instance reports only itself.

Every report header shows which instance runs the database-wide checks. On a single-instance database that is always the instance itself, so every check runs.

> Install the crontab line on **every** RAC node. If the reporting instance's node does not run the script, the database-wide checks are not run at all.

Blocking sessions whose blocker is a scheduler job (`(J%)` program) are shown as `DONT_MAIL`: visible in the report, but they do not trigger an email on their own.

### Data Guard checks

All Data Guard checks return nothing on a database that is not part of a Data Guard configuration.

| Check | Alerts when | Runs on |
|---|---|---|
| Redo apply | No MRP process on any instance, or MRP in a state where apply does not progress | Physical standby |
| Redo transport | No RFS process on any instance (redo is not arriving) | Physical standby |
| Lag | Transport lag > `dg_transport_lag_min` or apply lag > `dg_apply_lag_min` | Physical standby |
| Archive gap | `v$archive_gap` has rows, or more than `dg_seq_gap` logs received but not applied | Physical standby |
| Stale statistics | `v$dataguard_stats` not refreshed for `dg_stat_stale_min` minutes | Physical standby |
| Protection level | Protection level differs from protection mode | Primary |
| Transport destinations | A standby destination is not `VALID` or reports a gap, on any instance | Primary |
| Standby redo logs missing · Force logging off | Configuration findings, reported **once a day** (`dg_daily_from` – `dg_daily_to`) | Standby · Primary |
| Data Guard messages | Informational only: recent `v$dataguard_status` messages are added to a mail that another check raised | All DG databases |

---

## How It Works

```
cron (every 30 min)
    │
    └─► monitoring.sh [ORACLE_SID]
            │
            ├─► Lock (flock): skip if the previous run is still active
            │
            ├─► Find running instances (ora_pmon_<SID>) and each ORACLE_HOME
            │
            ├─► For each instance:
            │     ├─► timeout SQLPLUS_TIMEOUT_SEC sqlplus -s / as sysdba @monitoring.sql
            │     │       ├─► HTML report → log/db_result_<SID>.html
            │     │       └─► Killed by timeout? → note in the report, mail it
            │     └─► send_alert()
            │           ├─► SEND_MAIL / ^ERROR / ^SP2- found, or sqlplus failed?
            │           │     └─► Build .eml (MIME + HTML) → curl → SMTP → DBA team
            │           └─► Nothing found → delete the report silently
            │
            └─► Housekeeping: delete archived reports older than LOG_RETENTION_DAYS
```

---

## Directory Structure

```
/home/oracle/scripts/monitoring/
├── monitoring.sh
├── monitoring.sql
├── CHANGELOG.txt
└── log/
    ├── .monitoring_<SID|ALL>.lock        # Run lock, one per crontab target
    ├── db_result_<SID>.html              # Report of the current run (deleted if healthy)
    └── db_result_<SID>.html_<TIMESTAMP>  # Reports kept after an alert email
```

---

## Prerequisites

- Oracle Database 19c+ (RAC and Data Guard aware; queries use `gv$` views)
- Each database's `ORACLE_HOME` discoverable from its pmon process or listed in `/etc/oratab` (see [Overview](#overview))
- `curl` installed with access to the SMTP relay
- `timeout` (coreutils) and `flock` (util-linux), standard on RHEL. Without them the script still runs, but with no time limit or run lock
- OS user `oracle` with SYSDBA privilege (for the `/ as sysdba` connection)
- RHEL 7 / 8 / 9 (or compatible: OEL, CentOS Stream, Rocky Linux)

---

## Installation on RHEL

### 1. Copy the files to the server

```bash
mkdir -p /home/oracle/scripts/monitoring/log
cp monitoring.sh monitoring.sql CHANGELOG.txt /home/oracle/scripts/monitoring/
```

> If the files were copied from a Windows checkout, convert them first with `dos2unix monitoring.sh monitoring.sql`. Otherwise the script fails with `/bin/bash^M: bad interpreter`.

### 2. Set permissions

```bash
chmod 750 /home/oracle/scripts/monitoring/monitoring.sh
chmod 640 /home/oracle/scripts/monitoring/monitoring.sql
chown -R oracle:oinstall /home/oracle/scripts/monitoring/
```

### 3. Check curl and SMTP connectivity

```bash
curl --version

curl --url "smtp://mailsender.mycomp.com:25" \
     --mail-from "oraclealerting@mycomp.com" \
     --mail-rcpt "databaseteam@mycomp.com" \
     -T /dev/null
```

### 4. Set the email settings in `monitoring.sh`

```bash
EMAIL_TO="databaseteam@mycomp.com"
EMAIL_FROM="oraclealerting@mycomp.com"
SMTP_URL="smtp://mailsender.mycomp.com:25"
```

### 5. Test manually

```bash
su - oracle
cd /home/oracle/scripts/monitoring
./monitoring.sh            # All running instances on this host
./monitoring.sh PRODDB1    # Only PRODDB1
```

Each instance prints a `[INFO] Checking <SID> (ORACLE_HOME=...)` line, followed by either `System Healthy` or the alert result.

---

## Crontab Setup

```bash
su - oracle
crontab -e
```

```cron
# Oracle DB Health Monitoring - every 30 minutes, all running instances
*/30 * * * * /home/oracle/scripts/monitoring/monitoring.sh >> /home/oracle/scripts/monitoring/log/cron.log 2>&1
```

> **Alert when a database is down:** Auto-discovery only sees running instances. To get an alert when a specific database is down, give it its own line with the SID instead:
> ```cron
> */30 * * * * /home/oracle/scripts/monitoring/monitoring.sh PRODDB1 >> /home/oracle/scripts/monitoring/log/cron_PRODDB1.log 2>&1
> ```
> Don't combine both styles for the same instance, or it is checked twice.

---

## Configuration Reference

### `monitoring.sh`

| Variable | Default | Description |
|---|---|---|
| `$1` (argument) | *(empty)* | Optional SID; empty = all running instances |
| `ORACLE_BASE` | `/home/oracle/scripts/monitoring` | Script directory |
| `LOG_DIR` | `${ORACLE_BASE}/log` | Reports and archived alerts |
| `SQL_SCRIPT` | `monitoring.sql` | Report script, relative to `ORACLE_BASE` |
| `ORATAB` | `/etc/oratab` | Fallback for finding an instance's `ORACLE_HOME` |
| `SQLPLUS_TIMEOUT_SEC` | `600` | sqlplus is killed after this many seconds and a mail says so; `0` disables |
| `LOG_RETENTION_DAYS` | `30` | Archived reports older than this are deleted; `0` keeps everything |
| `MAX_MAIL_KB` | `512` | Mail body is cut beyond this size; `0` disables |
| `EMAIL_TO` / `EMAIL_FROM` / `SMTP_URL` | | Mail settings |

### `monitoring.sql` thresholds

Set with `DEFINE` lines at the top of the script. Never put an inline comment on a `DEFINE` line: SQL\*Plus takes everything after `=` as the value.

| Define | Default | Meaning |
|---|---|---|
| `dg_transport_lag_min` | `15` | Transport lag alert threshold (minutes) |
| `dg_apply_lag_min` | `30` | Apply lag alert threshold (minutes) |
| `dg_seq_gap` | `3` | Received-but-not-applied logs before alerting |
| `dg_stat_stale_min` | `30` | `v$dataguard_stats` age before alerting (minutes) |
| `dg_msg_window_min` | `120` | How far back Data Guard messages are shown (minutes) |
| `dg_msg_severity` | `'Error','Fatal'` | Data Guard message severities shown |
| `dg_msg_max_rows` | `20` | Maximum Data Guard messages printed |
| `block_max_blockers` | `20` | Maximum blocking sessions printed |
| `block_max_blocked` | `10` | Maximum blocked sessions printed per blocker |
| `dg_daily_from` / `dg_daily_to` | `'0800'` / `'0829'` | Daily window for configuration findings (DB server time) |
| `backup_on_role` | `PRIMARY` | Role on which RMAN backups are taken; "no recent backup" is checked only there. Set to `PHYSICAL STANDBY` when backups run on the standby, because their records exist only in the standby's controlfile |

---

## Email Alert Logic

An email is sent for an instance **only when** one of these is true:

| Trigger | Meaning |
|---|---|
| `SEND_MAIL` in the report | A check found an issue |
| A line starting with `ERROR` | SQL\*Plus reported a failed statement or logon |
| A line starting with `SP2-` | SQL\*Plus level failure, e.g. a missing script |
| sqlplus exit code ≠ 0 | sqlplus could not run, or was killed by the timeout |

If sqlplus fails before the report starts, for example when the logon is denied, the mail shows sqlplus' own output instead of an empty body.

The match is case sensitive and anchored on purpose. Words such as "error" inside reported data, like a Data Guard message with severity `Error`, do not trigger a mail. If nothing matches, the report is deleted and **no email is sent**.

The subject is `[Warning] DB Health Alert: <SID> @ <host>`.

---

## Log Files

| File | Description |
|---|---|
| `db_result_<SID>.html` | Report of the current run; deleted automatically if healthy |
| `db_result_<SID>.html_<TIMESTAMP>` | Report kept after an alert email; deleted after `LOG_RETENTION_DAYS` |
| `cron.log` / `cron_<SID>.log` | Script output from cron (if redirected) |

---

## Versioning

The release version is defined once, in `monitoring.sql` (`DEFINE mon_version`). `monitoring.sh` reads it from there and every report shows it. On every change: bump the version, describe the change in the header block of `monitoring.sql`, and move the previous block to the top of `CHANGELOG.txt`.
