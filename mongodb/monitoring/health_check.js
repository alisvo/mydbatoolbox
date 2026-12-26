const LAG_WARN_SEC = 30;
const OPLOG_MIN_HOURS = 24;
const CONNECTIONS_WARN_PCT = 80;
const CACHE_USED_WARN_PCT = 95;
const CACHE_DIRTY_WARN_PCT = 20;
const DISK_WARN_PCT = 85;
const LONG_OP_SEC = 60;
const LONG_TRANSACTION_SEC = 30;
const TOP_N = 10;
const MAX_COLLECTIONS = 2000;

const admin = db.getSiblingDB('admin');
const report = [];
const findings = [];
let level = 0;

function run(target, command) {
  try {
    const result = target.runCommand(command);
    return result;
  } catch (e) {
    return { ok: 0, errmsg: e.message, codeName: e.codeName };
  }
}

const num = v => (v === null || v === undefined ? 0 : Number(v));
const pct = (a, b) => (num(b) > 0 ? Math.round((1000 * num(a)) / num(b)) / 10 : 0);
const cut = (s, n) => (String(s).length > n ? String(s).slice(0, n - 3) + '...' : String(s));

function size(bytes) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  let v = num(bytes);
  let i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  return `${i === 0 ? v : v.toFixed(1)} ${units[i]}`;
}

function span(seconds) {
  const s = Math.max(0, Math.round(num(seconds)));
  if (s < 120) return `${s} s`;
  if (s < 7200) return `${Math.round(s / 60)} min`;
  if (s < 172800) return `${(s / 3600).toFixed(1)} h`;
  return `${(s / 86400).toFixed(1)} days`;
}

const isTransaction = op => op.transaction && num(op.transaction.timeOpenMicros) > 0;

function describe(command) {
  const hidden = ['lsid', '$clusterTime', '$db', '$readPreference', 'txnNumber'];
  const shown = Object.entries(command || {}).filter(([key]) => !hidden.includes(key));
  return shown.length > 0 ? JSON.stringify(Object.fromEntries(shown)) : '';
}

function add(severity, text) {
  findings.push(`${severity}: ${text}`);
  level = Math.max(level, severity === 'CRITICAL' ? 2 : 1);
}

function table(rows) {
  if (rows.length === 0) return ['  None'];
  const cols = Object.keys(rows[0]);
  const text = rows.map(r => cols.map(c => (r[c] === null || r[c] === undefined ? '' : String(r[c]))));
  const width = cols.map((c, i) => Math.max(c.length, ...text.map(r => r[i].length)));
  const line = cells => '  ' + cells.map((v, i) => v.padEnd(width[i])).join('  ').trimEnd();
  return [line(cols), line(width.map(w => '-'.repeat(w))), ...text.map(line)];
}

function pairs(obj) {
  const keys = Object.keys(obj);
  const width = Math.max(...keys.map(k => k.length));
  return keys.map(k => `  ${k.padEnd(width)}  ${obj[k]}`);
}

function section(title, build) {
  let lines;
  try {
    lines = build();
  } catch (e) {
    const reason = cut(e.message.split(' to execute command')[0], 160);
    lines = [`  Not available: ${reason}`];
    if (!reason.includes('node is recovering')) add('WARNING', `section "${title}" could not be read: ${reason}`);
  }
  report.push('', `=== ${title} ===`, ...lines);
}

const hello = run(admin, { hello: 1 });
const ss = run(admin, { serverStatus: 1 });
if (!ss.ok) {
  print(`CRITICAL: the health check cannot run: ${ss.errmsg.split(' to execute command')[0]}`);
  print('Log in with a user that has the roles clusterMonitor and readAnyDatabase.');
  quit(2);
}

section('1. Server', () => {
  const build = admin.runCommand({ buildInfo: 1 });
  const fcv = run(admin, { getParameter: 1, featureCompatibilityVersion: 1 });
  const fcvText = fcv.ok ? fcv.featureCompatibilityVersion.version : 'not readable';
  if (fcv.ok && !build.version.startsWith(fcvText + '.')) {
    add('WARNING', `feature compatibility version is ${fcvText} but the server is ${build.version}`);
  }
  const role = hello.isWritablePrimary ? 'PRIMARY' : hello.secondary ? 'SECONDARY' : hello.arbiterOnly ? 'ARBITER' : 'neither primary nor secondary, see section 2';
  return pairs({
    host: ss.host,
    version: build.version,
    'feature compatibility': fcvText,
    'storage engine': ss.storageEngine ? ss.storageEngine.name : '',
    'replica set': hello.setName ? `${hello.setName} (${role})` : 'none, standalone server',
    uptime: span(ss.uptime),
    'time on server': new Date(ss.localTime).toISOString(),
  });
});

section('2. Replica set members', () => {
  if (!hello.setName) {
    add('WARNING', 'this server is not a member of a replica set');
    return ['  Standalone server'];
  }
  const status = admin.runCommand({ replSetGetStatus: 1 });
  if (!status.ok) throw new Error(status.errmsg);
  const conf = admin.runCommand({ replSetGetConfig: 1 });
  if (!conf.ok) throw new Error(conf.errmsg);
  const confById = {};
  conf.config.members.forEach(m => (confById[m._id] = m));
  const primary = status.members.find(m => m.stateStr === 'PRIMARY');
  const newest = Math.max(...status.members.map(m => (m.optimeDate ? m.optimeDate.getTime() : 0)));
  const reference = primary ? primary.optimeDate.getTime() : newest;
  if (!primary) add('CRITICAL', 'the replica set has no primary, so writes are not possible');

  const rows = status.members.map(m => {
    const c = confById[m._id] || {};
    const delay = num(c.secondaryDelaySecs);
    const hasData = m.optimeDate && m.optimeDate.getTime() > 0 && m.health === 1;
    const lag = hasData && m.stateStr !== 'PRIMARY' ? Math.max(0, (reference - m.optimeDate.getTime()) / 1000) : null;
    if (m.health !== 1) {
      add('CRITICAL', `${m.name} cannot be reached: ${cut(m.lastHeartbeatMessage || m.stateStr, 120)}`);
    } else if (!['PRIMARY', 'SECONDARY', 'ARBITER'].includes(m.stateStr)) {
      const message = m.infoMessage || m.lastHeartbeatMessage;
      add('CRITICAL', `${m.name} is in state ${m.stateStr}${message ? ': ' + cut(message, 120) : ''}`);
    } else if (lag !== null && lag - delay > LAG_WARN_SEC) {
      add('WARNING', `${m.name} is ${span(lag - delay)} behind`);
    }
    return {
      member: m.name + (m.self ? ' *' : ''),
      state: m.stateStr,
      lag: lag === null ? '' : span(lag),
      priority: c.priority,
      votes: c.votes,
      hidden: c.hidden ? 'yes' : '',
      delay: delay ? span(delay) : '',
      syncs_from: m.syncSourceHost || '',
      uptime: span(m.uptime),
    };
  });

  const voters = conf.config.members.filter(m => m.votes > 0);
  const up = voters.filter(v => {
    const s = status.members.find(m => m._id === v._id);
    return s && s.health === 1 && ['PRIMARY', 'SECONDARY', 'ARBITER'].includes(s.stateStr);
  }).length;
  const majority = num(status.majorityVoteCount) || Math.floor(voters.length / 2) + 1;
  const spare = up - majority;
  if (primary && spare <= 0) add('WARNING', 'losing one more voting member would stop all writes');
  if (voters.length % 2 === 0) add('WARNING', `${voters.length} voting members: an even number adds no extra protection`);

  const lines = table(rows);
  lines.push('', '  * this server');
  lines.push(`  Voting members up: ${up} of ${voters.length}, needed for a primary: ${majority}, can still lose: ${Math.max(0, spare)}`);
  if (primary && primary.electionDate) lines.push(`  Primary since: ${primary.electionDate.toISOString()}`);
  return lines;
});

if (hello.setName) {
  section('3. Oplog and write concern', () => {
    const oplog = db.getSiblingDB('local').getCollection('oplog.rs');
    const first = oplog.find({}, { wall: 1 }).sort({ $natural: 1 }).limit(1).toArray()[0];
    const last = oplog.find({}, { wall: 1 }).sort({ $natural: -1 }).limit(1).toArray()[0];
    const st = oplog.aggregate([{ $collStats: { storageStats: {} } }]).toArray()[0].storageStats;
    const hours = (last.wall - first.wall) / 3600000;
    const usedPct = pct(st.size, st.maxSize);
    const known = usedPct >= 5;
    const whenFull = known ? (hours * 100) / Math.min(usedPct, 100) : 0;
    if (known && whenFull < OPLOG_MIN_HOURS) {
      add('WARNING', `the oplog covers only about ${span(whenFull * 3600)}; a member that is down longer needs a full resync`);
    }
    const rw = run(admin, { getDefaultRWConcern: 1 });
    const w = rw.ok && rw.defaultWriteConcern ? rw.defaultWriteConcern.w : 'not readable';
    if (w === 1) add('WARNING', 'default write concern is w:1; acknowledged writes can be lost in a failover');
    return pairs({
      'oplog size': size(st.maxSize),
      'oplog used': `${usedPct} %`,
      'covers now': span(hours * 3600),
      'covers when full': known ? `${span(whenFull * 3600)} (estimate)` : 'not known yet, the oplog is almost empty',
      'default write concern': `w: ${w}`,
    });
  });
}

section('4. Connections', () => {
  const c = ss.connections;
  const limit = num(c.current) + num(c.available);
  const used = pct(c.current, limit);
  if (used >= CONNECTIONS_WARN_PCT) add('WARNING', `${used} % of the connection limit is in use`);
  const clients = admin
    .aggregate([
      { $currentOp: { allUsers: true, idleConnections: true } },
      { $match: { client: { $exists: true } } },
      { $group: { _id: { ip: { $arrayElemAt: [{ $split: ['$client', ':'] }, 0] }, app: '$appName' }, n: { $sum: 1 } } },
      { $sort: { n: -1 } },
      { $limit: 5 },
    ])
    .toArray();
  return [
    ...pairs({
      'open connections': `${c.current} of ${limit} (${used} %)`,
      'running something': num(c.active),
      'created since start': num(c.totalCreated),
    }),
    '',
    ...table(clients.map(r => ({ client: r._id.ip, application: cut(r._id.app || '', 50), connections: r.n }))),
  ];
});

section('5. Memory and queues', () => {
  const cache = ss.wiredTiger.cache;
  const max = num(cache['maximum bytes configured']);
  const used = pct(cache['bytes currently in the cache'], max);
  const dirty = pct(cache['tracked dirty bytes in the cache'], max);
  if (used >= CACHE_USED_WARN_PCT) add('WARNING', `the WiredTiger cache is ${used} % full; operations may have to free memory themselves`);
  if (dirty >= CACHE_DIRTY_WARN_PCT) add('WARNING', `${dirty} % of the cache waits to be written to disk; the disk cannot keep up`);
  const queue = ss.globalLock.currentQueue;
  if (num(queue.total) > 0) add('WARNING', `${queue.total} operations are waiting in the queue`);
  const tickets = ss.queues && ss.queues.execution ? ss.queues.execution : ss.wiredTiger.concurrentTransactions;
  const free = t => (t ? `${num(t.available)} of ${num(t.totalTickets)} free` : 'not readable');
  return pairs({
    'cache size': size(max),
    'cache used': `${used} %`,
    'cache dirty': `${dirty} %`,
    'pages evicted by operations': num(cache['pages evicted by application threads']),
    'waiting reads / writes': `${num(queue.readers)} / ${num(queue.writers)}`,
    'read tickets': free(tickets && tickets.read),
    'write tickets': free(tickets && tickets.write),
  });
});

section('6. Long operations and transactions', () => {
  const ops = admin
    .aggregate([
      { $currentOp: { allUsers: true, idleSessions: true } },
      {
        $match: {
          $or: [
            { active: true, secs_running: { $gte: LONG_OP_SEC }, client: { $exists: true }, op: { $ne: 'none' } },
            { 'transaction.timeOpenMicros': { $gte: LONG_TRANSACTION_SEC * 1000000 } },
          ],
          ns: { $ne: 'local.oplog.rs' },
          'command.hello': { $exists: false },
          'command.isMaster': { $exists: false },
        },
      },
    ])
    .toArray()
    .map(o => ({
      seconds: isTransaction(o) ? Math.round(num(o.transaction.timeOpenMicros) / 1000000) : num(o.secs_running),
      opid: o.opid || '',
      what: o.type === 'idleSession' ? 'idle transaction' : isTransaction(o) ? 'transaction' : o.op,
      namespace: o.ns || '',
      client: o.client || '',
      application: cut(o.appName || '', 25),
      waits_for_lock: o.waitingForLock ? 'yes' : '',
      plan: o.planSummary || '',
      command: cut(describe(o.command), 90),
    }))
    .sort((a, b) => b.seconds - a.seconds)
    .slice(0, TOP_N);
  if (ops.length > 0) add('WARNING', `${ops.length} long operation(s) or transaction(s), the longest runs for ${ops[0].seconds} s`);
  return table(ops);
});

section('7. Disk and databases', () => {
  const st = admin.runCommand({ dbStats: 1 });
  if (!st.ok) throw new Error(st.errmsg);
  const lines = [];
  if (st.fsTotalSize) {
    const used = pct(st.fsUsedSize, st.fsTotalSize);
    if (used >= DISK_WARN_PCT) add(used >= 95 ? 'CRITICAL' : 'WARNING', `the data disk is ${used} % full`);
    lines.push(...pairs({ 'data disk': `${size(st.fsUsedSize)} of ${size(st.fsTotalSize)} used (${used} %)` }), '');
  }
  const dbs = admin.runCommand({ listDatabases: 1 }).databases.sort((a, b) => num(b.sizeOnDisk) - num(a.sizeOnDisk));
  lines.push(...table(dbs.slice(0, TOP_N).map(d => ({ database: d.name, on_disk: size(d.sizeOnDisk) }))));
  return lines;
});

section(`8. Largest ${TOP_N} collections`, () => {
  const names = admin
    .runCommand({ listDatabases: 1, nameOnly: true })
    .databases.map(d => d.name)
    .filter(n => !['admin', 'config', 'local'].includes(n));
  const rows = [];
  let seen = 0;
  for (const name of names) {
    const d = db.getSiblingDB(name);
    for (const info of d.getCollectionInfos({ type: 'collection' }, { nameOnly: true })) {
      if (++seen > MAX_COLLECTIONS) break;
      const r = d.getCollection(info.name).aggregate([{ $collStats: { storageStats: {} } }]).toArray()[0];
      if (r) rows.push({ ns: `${name}.${info.name}`, s: r.storageStats });
    }
  }
  const total = s => num(s.storageSize) + num(s.totalIndexSize);
  const lines = table(
    rows
      .sort((a, b) => total(b.s) - total(a.s))
      .slice(0, TOP_N)
      .map(r => ({
        collection: r.ns,
        documents: num(r.s.count),
        data: size(r.s.size),
        on_disk: size(r.s.storageSize),
        reusable: size(r.s.freeStorageSize),
        indexes: size(r.s.totalIndexSize),
        index_count: num(r.s.nindexes),
      }))
  );
  if (seen > MAX_COLLECTIONS) lines.push(`  Only the first ${MAX_COLLECTIONS} collections were read`);
  return lines;
});

section('9. Startup warnings', () => {
  const log = admin.runCommand({ getLog: 'startupWarnings' });
  if (!log.ok) throw new Error(log.errmsg);
  const lines = [...new Set(log.log.map(l => JSON.parse(l)).map(l => {
    const target = l.attr && l.attr.sysfsFile ? ` (${l.attr.sysfsFile})` : '';
    return `  - ${l.msg}${target}`;
  }))];
  return lines.length > 0 ? lines : ['  None'];
});

print(`MongoDB health check, ${new Date().toISOString()}`);
print('');
print('=== Findings ===');
print(findings.length > 0 ? findings.sort().map(f => `  ${f}`).join('\n') : '  OK, nothing to report');
print(report.join('\n'));
quit(level);
