# MongoDB scripts

The scripts carry no comments; this file explains what they do, how to run them and why they are written the way they are.

| File | Purpose |
|---|---|
| [monitoring/health_check.js](monitoring/health_check.js) | Read-only health check of one server and its replica set, with a list of findings at the top |
| [replication/replica_set_runbook.md](replication/replica_set_runbook.md) | Runbook (in Turkish): installing a three-member replica set, planned maintenance, primary crash and rollback, adding and removing members, stale members, oplog size, loss of majority, application settings |
| [performance/what_is_running.js](performance/what_is_running.js) | Watches the running operations for ten seconds and says what the server is busy with or waiting for |
| [performance/slow_or_hung_runbook.md](performance/slow_or_hung_runbook.md) | Runbook (in Turkish): first response when MongoDB is slow or hung: lock chains, forgotten `fsyncLock`, waiting for secondaries, collection scans, index builds that never finish, write conflicts, connection limit, ending operations safely |
| [performance/index_review.js](performance/index_review.js) | Collections that are read from start to end, indexes that are not used or that a longer index can replace |
| [performance/index_guide.md](performance/index_guide.md) | Guide (in Turkish): finding slow queries, reading `explain`, choosing the order of the fields, why an index does not help, creating and removing indexes safely |
| [backup/mongodump_backup.sh](backup/mongodump_backup.sh) | Full backup with `mongodump`, checks the archive and removes old backups only after a successful run |
| [backup/oplog_backup.sh](backup/oplog_backup.sh) | Archives the oplog entries written since its last run, for point-in-time recovery |
| [backup/oplog_collect.sh](backup/oplog_collect.sh) | Selects and joins the archived oplog files needed after a full backup, and stops at a gap |
| [backup/backup_restore_runbook.md](backup/backup_restore_runbook.md) | Runbook (in Turkish): setting up backups, restoring one collection, bringing back dropped data to the moment before the drop, rebuilding a lost replica set, file copies, restore drills |

---

## health_check.js

Runs in `mongosh` and only reads. It works on a primary, a secondary and a standalone server.

```bash
mongosh "mongodb://monitor@mongo1/?authSource=admin" --quiet --file health_check.js
```

`mongosh` asks for the password. Connect to **one server**, not to the whole replica set: sections 1 and 3 to 9 describe the server you are connected to. Section 2 shows all members from any of them. Run it on every member to see each oplog, disk and cache.

### Privileges

```js
db.getSiblingDB("admin").createUser({ user: "monitor", pwd: passwordPrompt(), roles: ["clusterMonitor", "readAnyDatabase"] })
```

With `clusterMonitor` alone everything works except section 8 (largest collections), which is then reported as not readable.

### Sections

1. Server: version, feature compatibility version, role, uptime
2. Replica set members: state, lag, priority, votes, hidden, delay, sync source; how many voting members can still be lost
3. Oplog and write concern: size, usage, the time it covers, default write concern
4. Connections: usage of the limit, top five clients by address and application name
5. Memory and queues: WiredTiger cache, waiting operations, free read and write tickets
6. Long operations and transactions, including transactions that are open but idle. The `opid` can be passed to `db.killOp()`; an idle transaction has none
7. Data disk usage and databases by size
8. Largest collections: documents, data, size on disk, reusable space, indexes
9. Startup warnings of the server

### Thresholds

Constants at the top of the file:

| Constant | Default | Finding |
|---|---|---|
| `LAG_WARN_SEC` | `30` | A secondary is further behind. The configured delay of a delayed member is subtracted first |
| `OPLOG_MIN_HOURS` | `24` | The oplog covers less time. Not evaluated while the oplog is less than 5% full, because the estimate would mean nothing |
| `CONNECTIONS_WARN_PCT` | `80` | Share of the connection limit in use |
| `CACHE_USED_WARN_PCT` / `CACHE_DIRTY_WARN_PCT` | `95` / `20` | At these levels WiredTiger makes the operations themselves free memory, so they slow down |
| `DISK_WARN_PCT` | `85` | Data disk usage; from 95% it is critical |
| `LONG_OP_SEC` | `60` | Running operations of clients |
| `LONG_TRANSACTION_SEC` | `30` | Open transactions. Lower than the previous one because the server aborts transactions after 60 seconds by default |
| `TOP_N` / `MAX_COLLECTIONS` | `10` / `2000` | Rows per list, and the number of collections read for section 8 |

It also reports: no primary, unreachable members, members in an unexpected state, no spare voting member, an even number of votes, a default write concern of `w: 1`, a feature compatibility version behind the server version, and queued operations.

### Exit codes

| Code | Meaning |
|---|---|
| `0` | No findings |
| `1` | At least one warning. `mongosh` itself also returns 1 when it cannot connect or log in |
| `2` | At least one critical finding, or the user has no permission |

---

## what_is_running.js

For the moment when something is wrong. Run it on the server with the problem, usually the primary:

```bash
mongosh "mongodb://monitor@mongo1/?authSource=admin" --quiet --file what_is_running.js
```

It only reads and needs the role `clusterMonitor`. Ending an operation needs more, for example `hostManager`; the script prints the command but never runs it.

It looks at the running operations every half second for `SAMPLE_SEC` seconds (default `10`) and compares the server counters before and after. Output:

- **Verdict**: what is stuck and which section shows it
1. Load during the sample: operations per second and average latency, connections, lock queue, tickets, cache, write conflicts, lag of the secondaries
2. What the active operations do, grouped by operation, collection, plan, wait and query shape. `average_active` is the average number running at the same time, so the top row takes the most time. Values in the shape are replaced by `?`
3. Who blocks whom: from `lockInfo`, the operation or transaction at the start of the chain, not the ones that wait in between
4. Longest running operations with their `opid`
5. Open transactions, with a ready `killSessions` command for each

The thresholds are constants at the top. Operations shorter than half a second can be missed in section 2; section 1 counts all of them.

---

## index_review.js

Read-only. Run it on **every member**: the usage counters belong to one member, and reads sent to secondaries are counted only there.

```bash
mongosh "mongodb://monitor@mongo1/?authSource=admin" --quiet --file index_review.js
```

It needs the roles `clusterMonitor` and `readAnyDatabase`; without them it stops with exit code `2`.

1. Collections read from start to end, ordered by scans times documents
2. Indexes not used on this member. `days_counted` is the age of the counter; it starts again after a restart and after hiding or unhiding the index
3. Indexes that a longer index can replace, for example `{ a: 1 }` next to `{ a: 1, b: 1 }`. Unique, partial, sparse, TTL, collation, text and hidden indexes are never compared
4. Collections with many indexes
5. Largest indexes
6. Ready `hideIndex` commands for the candidates. The script never runs them. Unique and TTL indexes are left out, because they do a job even when no query reads them. An index that section 3 names as a replacement is left out as well, so running all the commands never removes both

| Constant | Default | |
|---|---|---|
| `DATABASES` | `[]` | Limit the review to these databases; empty means all |
| `MIN_DAYS_OF_STATISTICS` | `7` | Warns when a counter is younger |
| `MANY_INDEXES` | `10` | Section 4 |
| `MIN_DOCUMENTS_FOR_SCANS` | `1000` | Smaller collections are left out of section 1; reading them whole is normal |
| `TOP_N` / `MAX_COLLECTIONS` | `20` / `2000` | Rows per list, and the number of collections read |

---

## Backup scripts

They need a replica set (one member is enough), the MongoDB Database Tools, `gzip` and `flock`. Run them on a separate backup server. The connection comes from a file in the format of the `--config` option of `mongodump`, so the password never appears in the process list:

```yaml
uri: mongodb://backup:PASSWORD@mongo1,mongo2,mongo3/?replicaSet=rs0&authSource=admin&readPreference=secondaryPreferred&readConcernLevel=majority
```

The user needs the role `backup`. Protect the file with mode `600`. All output is readable only by the user who runs the scripts, because it contains the data and the password hashes.

### mongodump_backup.sh

Writes `BACKUP_ROOT/YYYYMMDD_HHMMSS/` with `dump.archive.gz`, `backup.log`, and an empty `BACKUP_OK` when everything succeeded. The archive is checked with `gzip -t`, which finds a truncated or damaged file; it does not replace a restore test.

| Variable | Default | |
|---|---|---|
| `CONFIG` | `/etc/mongodump.yaml` | Connection file |
| `BACKUP_ROOT` | `/backup/mongodump` | Where the run directories go |
| `RETENTION_DAYS` | `7` | Older run directories are removed, only after a successful run. Anything not named `YYYYMMDD_HHMMSS` or without a `backup.log` is left alone |
| `JOBS` | `4` | Collections dumped in parallel |
| `OPLOG` | `1` | Adds `--oplog`, so all collections belong to the same moment. Set `0` for a standalone server, which has no oplog |

### oplog_backup.sh

Writes files named `<first>__<last>.bson.gz` to `OPLOG_ROOT`; the names are the oplog timestamps. Each run starts with the last entry of the previous one. If the server no longer has that entry, some entries were lost: the script reports a gap, still saves what is there, and returns 1. The first run takes the last 60 seconds, so run it **before** the first full backup.

| Variable | Default | |
|---|---|---|
| `CONFIG` | `/etc/mongodump.yaml` | Connection file |
| `OPLOG_ROOT` | `/backup/oplog` | Archive, state file `last_timestamp` and log |
| `RETENTION_DAYS` | `8` | Keep it longer than the full backups |

### oplog_collect.sh

```bash
oplog_collect.sh <full backup directory> <output directory>
```

Reads the start time of the full backup, takes the oplog files from there on, removes the entry that neighbouring files share, and writes `oplog.bson` plus the directory `empty`, which `mongorestore` needs as an argument. It starts `MARGIN_SECONDS` (default `600`) earlier, in case the full backup was read from a secondary that was behind. Applying the same entries twice is harmless. Raise the margin if your secondaries lag more than that.

Exit codes of all three: `0` success, `1` the backup failed or has a gap, `2` the script could not start.

---

## Testing

Tested on MongoDB 7.0.50 and 8.0.40 (Community, `mongodb-org` packages on Rocky Linux 9, `mongosh` 2.14.4) with three-member replica sets and authentication.

The health check was run on a primary, a secondary, a standalone server, a member in `RECOVERING`, and without login. These findings were provoked and checked: lag, unreachable member, stale member, no primary, no spare member, even number of votes, short oplog, long query, idle transaction. The connection, cache, disk, queue, `w: 1` and feature compatibility findings were not provoked.

Every scenario in the runbook was carried out on both versions, unless the runbook names one. Not tested: Atlas, Ops Manager, sharded clusters, and the effect of SELinux and firewalls.

The backup scripts were tested with MongoDB Database Tools 100.20.1 under a continuous write load, and with a wrong password, a missing role, a full disk, a truncated archive, two runs at once, a gap, a missing oplog file, a standalone server, and from cron. Snapshots of the disk or the virtual machine were not tested either.

`what_is_running.js` was tested by creating each problem: an idle transaction that blocks an index build and all writes, `fsyncLock`, writes waiting for the secondaries, flow control, collection scans under load, waiting for tickets (seen on 8.0 only), an index build with a member down, and write conflicts. The cache and connection limit lines were not provoked.

`index_review.js` was run on primaries and secondaries of both versions with unused, redundant, mirrored, partial, unique, TTL, text and collation indexes, an unusual collection name, a missing role and no login. The timings in the index guide come from a collection of 300,000 documents.
