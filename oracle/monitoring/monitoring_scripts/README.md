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
- [Implementation Notes](#implementation-notes)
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
2. `/etc/oratab`, by SID, then by the SID without its trailing instance number (`PRODDB1` → `PRODDB` for RAC, `PRODDB_1` → `PRODDB` for RAC One Node).

If neither works, an alert email is sent for that instance instead of skipping it silently.

ASM (`asm_pmon_`), MGMTDB (`mdb_pmon_`) and APX instances are not database instances and are left out.

**Host checks** (only without an argument, once per run):

- **Instance down:** every `/etc/oratab` entry flagged `:Y` must have a running instance. Otherwise an alert email is sent for it. RAC and RAC One Node instance names (`PRODDB1`, `PRODDB_1` for the oratab entry `PRODDB`) count as running, unless that instance name is itself an oratab entry of its own. `+ASM`, `-MGMTDB` and `*` entries are ignored. To silence a database that is down on purpose, set it to `:N`.
- **Listener:** at least one `tnslsnr` process must run on the host, from any Oracle Home or the Grid home. Checked only when the host has a running instance or a `:Y` oratab entry. The alert email comes with the subject `DB Health Alert: LISTENER @ <host>`.

---

## What It Monitors

| Check | Alerts when | Scope |
|---|---|---|
| 🗄️ Tablespace usage | A permanent tablespace is above **90%** of its maximum size (autoextend included). In a CDB every open PDB is covered and the report names the container | Database · primary / non-DG only (a physical standby has the same datafiles and is skipped with a note) |
| 💽 ASM disk groups | Any disk group is more than **90%** full (`asm_used_pct`), see [ASM check](#asm-check) | Database · ASM hosts |
| 📼 Recovery area (FRA) | Non-reclaimable usage is above **90%** of the limit | Database |
| 🔄 RMAN backups | A backup job failed in the last hour (by end time); no DB backup (`DB FULL` / `DB INCR`) in **24 hours**; no archivelog backup in **5 hours** | Database · missing backups: only on the role in `backup_on_role` (PRIMARY by default) |
| 🔒 Blocking sessions | A session has waited more than **300 seconds** on a blocker; the report lists the blocked sessions, the object and a ready `ALTER SYSTEM KILL SESSION` command | Database (all RAC instances) |
| 🧠 PGA usage | ≥ 90% of `pga_aggregate_limit`, or ≥ 95% of `memory_target` minus SGA (AMM), or above `pga_aggregate_target`; the top PGA session is reported | Instance |
| ⚙️ Parameter limits | `sessions` or `processes` utilization above **90%** | Instance |
| 📦 Archiver | Archiver `FAILED` or database status not `ACTIVE` | Instance |
| 📜 Alert log | A critical message in the last 30 minutes, see [Alert log check](#alert-log-check) | Instance (each instance reads its own log) |
| 🔌 Instance down | An `/etc/oratab` entry flagged `:Y` has no running instance | Host · without an argument only |
| 🎧 Listener | No `tnslsnr` process on the host | Host · without an argument only |
| 🛡️ Data Guard | See below | Database · Data Guard configurations only |

### RAC: one mail per issue

The script runs on every RAC node, but each issue is mailed once:

- **Database-wide checks** run on one *reporting instance* only. On a standby that is the instance running redo apply (MRP); otherwise it is the lowest `inst_id` that is up. On the other instances these sections print `Skipped: database-wide check, reported by instance N` or stay empty.
- **Instance checks** run on every instance, and each instance reports only itself.

Every report header shows which instance runs the database-wide checks. On a single-instance database that is always the instance itself, so every check runs.

> Install the crontab line on **every** RAC node. If the reporting instance's node does not run the script, the database-wide checks are not run at all.

Blocking sessions whose blocker is a scheduler job (`(J%)` program) are shown as `DONT_MAIL`: visible in the report, but they do not trigger an email on their own.

### ASM check

Every disk group is checked, whatever its name is. The used percentage leaves out the space ASM must keep free to repair itself after a disk failure:

```
used % = (TOTAL_MB - FREE_MB) / (TOTAL_MB - REQUIRED_MIRROR_FREE_MB) * 100
```

With this formula, external, normal and high redundancy groups can be compared directly. 100% means `USABLE_FILE_MB` is 0: files may still grow, but ASM can no longer restore full mirroring if a disk fails. The value can therefore be above 100%.

A disk group that is not mounted on the node has no size and is not reported here. To leave out a group that is nearly full on purpose, add its name to `asm_ignore_groups`, for example `"MGMT"` or `"MGMT,OLD_FRA"`.

### Alert log check

The alert log of the last `alert_window_min` minutes (default 30, the cron interval) is read from `X$DBGALERTEXT`, so the check also works on a mounted standby. Matching uses every ORA code in a message, written with or without leading zeros (`ORA-01652` and `ORA-1652`). Rows are grouped by code and container, with a count, the first and last time and the newest message, so 500 identical messages become one row.

| Class | Messages | Effect |
|---|---|---|
| Critical, every role | ORA-600 / 7445 / 700 (internal), 4031 / 4030 (memory), 1578 / 353 (corruption), 210 / 221 / 227 (control file), 27072 / 27041 / 27063 (I/O), 257 / 16038 / 19809 / 19804 (archiver stuck), 1652 / 1653 / 1654 / 1688 / 1691 (unable to extend), 20 / 18 (process / session limit), 445 / 27300-27302 (process start, OS); `terminating the instance due to (ORA) error` | Mails |
| Critical, primary only | ORA-312 / 313 / 321 / 27037 (redo member, file status); messages Oracle flags as critical (`message_level` 1, e.g. "Checker run found N new persistent data failures") | Mails on a primary. Informational on a standby, where they are routine after startup and role changes |
| Informational | ORA-60 (deadlock), ORA-1555 (snapshot too old), `Checkpoint not complete`, `cannot allocate new log`, instance start / shutdown, plain `terminating the instance` (shutdown abort, broker restart during a switchover) | Shown in a mail that another check raised, never a mail on its own |
| Not shown | Everything else: TNS and ORA-3136 timeouts, Data Guard ORA-16xxx (covered by the Data Guard section), companion codes that only name a file (ORA-1110, ORA-202) | — |

All lists are `DEFINE`s at the top of `monitoring.sql`. They were checked against three weeks of real alert log history in a Data Guard lab covering the build, an FSFO failover, a reinstate and several switchovers. The only real critical event in it was the FSFO isolation shutdown (ORA-16830).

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
            ├─► Host checks (no argument only):
            │     ├─► oratab :Y entry without a running instance? → mail
            │     └─► no tnslsnr process? → mail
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

This one line also alerts when a database flagged `:Y` in `/etc/oratab` is down, or when no listener runs on the host.

> **Single SID mode:** `monitoring.sh PRODDB1` checks only that instance and mails if it is not running. It skips the host checks (instance down, listener). Don't combine it with the line above for the same instance, or it is checked twice.

---

## Configuration Reference

### `monitoring.sh`

| Variable | Default | Description |
|---|---|---|
| `$1` (argument) | *(empty)* | Optional SID; empty = all running instances |
| `ORACLE_BASE` | `/home/oracle/scripts/monitoring` | Script directory |
| `LOG_DIR` | `${ORACLE_BASE}/log` | Reports and archived alerts |
| `SQL_SCRIPT` | `monitoring.sql` | Report script, relative to `ORACLE_BASE` |
| `ORATAB` | `/etc/oratab` | Databases that must be running (`:Y` entries) and fallback for finding an instance's `ORACLE_HOME` |
| `SQLPLUS_TIMEOUT_SEC` | `600` | sqlplus is killed after this many seconds and a mail says so; `0` disables |
| `LOG_RETENTION_DAYS` | `30` | Archived reports older than this are deleted; `0` keeps everything |
| `MAX_MAIL_KB` | `512` | Last line of defence on mail size: the body is cut beyond this size and the mail says where the full report was kept. `monitoring.sql` already caps its unbounded sections, so this should not fire; an oversized mail could be rejected by the SMTP server. `0` disables |
| `EMAIL_TO` / `EMAIL_FROM` / `SMTP_URL` | | Mail settings |

### `monitoring.sql` thresholds

Set with `DEFINE` lines at the top of the script. Never put a comment on a `DEFINE` line: SQL\*Plus takes everything after `=` as the value.

| Define | Default | Meaning |
|---|---|---|
| `mon_version` | current release | Release number, shown in every report and read by `monitoring.sh`. See [Versioning](#versioning) |
| `dg_transport_lag_min` | `15` | Transport lag alert threshold (minutes) |
| `dg_apply_lag_min` | `30` | Apply lag alert threshold (minutes) |
| `dg_seq_gap` | `3` | Received-but-not-applied logs before alerting |
| `dg_stat_stale_min` | `30` | `v$dataguard_stats` age before alerting (minutes) |
| `dg_msg_window_min` | `120` | How far back Data Guard messages are shown (minutes). They are informational and never mail on their own, so the window is not tied to the cron interval |
| `dg_msg_severity` | `'Error','Fatal'` | Data Guard message severities shown. Adding `'Warning'` gives more context at no mail cost |
| `dg_msg_max_rows` | `20` | Maximum Data Guard messages printed. During a transport storm the view can hold hundreds of entries; a note above the table says how many were left out |
| `block_max_blockers` | `20` | Maximum blocking sessions printed |
| `block_max_blocked` | `10` | Maximum blocked sessions printed per blocker |
| `dg_daily_from` / `dg_daily_to` | `'0800'` / `'0829'` | Window (DB server time) in which configuration findings are reported: standby redo logs missing, force logging off. They stay true until a DBA fixes them, so without this window they would mail 48 times a day. 30 minutes wide = exactly one cron run |
| `alert_window_min` | `30` | How far back the alert log is read; keep it equal to the cron interval |
| `alert_max_rows` | `20` | Maximum grouped rows per alert log section |
| `alert_crit_codes` | see [Alert log check](#alert-log-check) | ORA codes that mail on every role (numbers without leading zeros, separated by `\|`) |
| `alert_crit_codes_primary` | `312\|313\|321\|27037` | ORA codes that mail on a primary only |
| `alert_crit_text` | `terminating the instance due to (ORA )?error` | Regular expression on the message text that mails |
| `alert_info_codes` / `alert_info_text` | `60\|1555` / see above | Informational codes and text |
| `asm_used_pct` | `90` | ASM disk group usage limit in percent |
| `asm_ignore_groups` | `"NONE"` | Disk groups left out of the ASM check, comma separated |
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

## Implementation Notes

The scripts carry no comments. This section records the rules they rely on, so a change does not quietly break them.

### Writing `monitoring.sql`

- **`DEFINE` lines:** never put a comment on a `DEFINE` line. SQL\*Plus takes everything after `=` as the value, so the comment would end up inside the queries.
- **Ampersand:** never write `&` in a `PROMPT` line or in SQL text. SQL\*Plus treats it as a substitution variable and stops to ask for a value, which hangs under cron. In SQL use `CHR(38)`; this is how the alert log section HTML-escapes message text.
- **Substitution values:** every `COLUMN ... NEW_VALUE` variable must always get a value. An empty one also makes SQL\*Plus stop and ask.
- **What triggers a mail:** `monitoring.sh` mails when the report contains `SEND_MAIL`, or a line starting with `ERROR` or `SP2-`. In SQL\*Plus HTML output every table cell value sits on a line of its own. A cell value that starts with `ERROR` would therefore mail even from an informational section. This is why alert log messages are wrapped in `<code>`. Never start a `PROMPT` line with `ERROR`.
- **Mounted databases:** the same script must run on a mounted standby, where only fixed tables and `V$`/`GV$`/`X$` views can be read. Three things were confirmed in the lab:
  - Dictionary views (`DBA_*`, `CDB_*`) are only queried through dynamic SQL, after checking that the database is open. A static reference fails at parse time with ORA-01219.
  - `WITH` clauses are not used. On a mounted database any `WITH` query raises ORA-01219, even a trivial one. Use inline views.
  - The alert log is read from `X$DBGALERTEXT`, not `V$DIAG_ALERT_EXT`. In 19c the latter is a dictionary view and fails the same way.

### Oracle behaviour the checks rely on

| Area | Behaviour | Handling |
|---|---|---|
| RAC | The script runs on every node | Database-wide checks only on the reporting instance (`report_inst`, `is_report_inst`); instance checks filter on `SYS_CONTEXT('USERENV','INSTANCE')` |
| Data Guard on RAC | MRP and RFS can run on different instances; each primary instance ships its own redo thread | `GV$MANAGED_STANDBY`, `GV$ARCHIVE_DEST(_STATUS)` |
| CDB | Object ids are unique only within a container | Blocking object looked up in `CDB_OBJECTS` with the session's `con_id` |
| Active Data Guard | `*_TABLESPACE_USAGE_METRICS` is empty on the standby | Tablespace check skipped on a physical standby |
| Mounted database | `GV$PGASTAT` reads 0 | PGA uses the larger of `GV$PGASTAT` and the `GV$PROCESS` total |
| `GV$RESOURCE_LIMIT` | `LIMIT_VALUE` is text and reads `' UNLIMITED'` for most resources; Oracle may divide before filtering (ORA-01722 on a mounted standby) | `TO_NUMBER(... DEFAULT NULL ON CONVERSION ERROR)` |
| RMAN | Job types are `DB FULL` / `DB INCR`, not `DATABASE FULL`; backup records live only in the controlfile of the database that took them | `object_type IN ('DB FULL','DB INCR')`; `backup_on_role` |
| `V$RMAN_STATUS` | A long job that fails has an old start time | Failed jobs matched on end time |
| `V$DATAGUARD_STATS` | `TIME_COMPUTED` is text in a fixed `MM/DD/YYYY HH24:MI:SS` format; `VALUE` is an interval string | Explicit format mask with `VALIDATE_CONVERSION`; regex check before `TO_DSINTERVAL` |
| `V$ARCHIVE_DEST_STATUS` | Has no `TARGET` column | Standby destinations selected by `dest_id` from `V$ARCHIVE_DEST` |
| `V$DATAGUARD_STATUS` | An event log: transport errors usually heal by themselves | Informational only, no `mail_check` column |
| Missing backups | An aggregate over no rows returns NULL | `NVL(last_backup, DATE '1900-01-01')` and the role test in the outer query, so "never backed up" alerts instead of staying silent |

### `monitoring.sh`

- `sqlplus` reads stdin from `/dev/null`. Otherwise it could consume the instance list that feeds the loop.
- `sqlplus` runs with the lock file descriptor closed (`9>&-`). A leftover server process must not keep holding the lock and silently block later runs.
- When `sqlplus` fails before printing the report (logon denied, killed by the timeout), there is no `<html>` line. The raw output is then wrapped in HTML, otherwise `send_alert`, which keeps only what follows `<html>`, would send an empty mail.
- The mail payload file name includes the SID. Several instances can alert in the same second and must not overwrite each other's payload.
- `HOST_SHORT` is resolved after `PATH` is set, because cron starts with a minimal `PATH`.
- Instance down: a running instance counts for an oratab entry when the names are equal, or when it is the entry name plus an instance number (`_?[0-9]+`) and the instance name is not an oratab entry itself. Without that last rule, a separate database `ORCL2` would hide a stopped `ORCL`.
- Listener: only processes whose program (first word of the command line) is `tnslsnr` count, so a `tail` of the listener log does not.

---

## Versioning

The release number is defined once, in `monitoring.sql` (`DEFINE mon_version`). `monitoring.sh` reads it from there and every report shows it. On every change, bump the version and describe the change at the top of `CHANGELOG.txt`.
