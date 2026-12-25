# MongoDB scripts

The scripts carry no comments; this file explains what they do, how to run them and why they are written the way they are.

| File | Purpose |
|---|---|
| [monitoring/health_check.js](monitoring/health_check.js) | Read-only health check of one server and its replica set, with a list of findings at the top |
| [replication/replica_set_runbook.md](replication/replica_set_runbook.md) | Runbook (in Turkish): installing a three-member replica set, planned maintenance, primary crash and rollback, adding and removing members, stale members, oplog size, loss of majority, application settings |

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

## Testing

Tested on MongoDB 7.0.50 and 8.0.40 (Community, `mongodb-org` packages on Rocky Linux 9, `mongosh` 2.14.4) with three-member replica sets and authentication.

The health check was run on a primary, a secondary, a standalone server, a member in `RECOVERING`, and without login. These findings were provoked and checked: lag, unreachable member, stale member, no primary, no spare member, even number of votes, short oplog, long query, idle transaction. The connection, cache, disk, queue, `w: 1` and feature compatibility findings were not provoked.

Every scenario in the runbook was carried out on both versions, unless the runbook names one. Not tested: Atlas, Ops Manager, sharded clusters, and the effect of SELinux and firewalls.
