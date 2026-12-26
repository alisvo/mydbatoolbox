const SAMPLE_SEC = 10;
const SAMPLE_EVERY_MS = 500;
const TOP_N = 10;
const WAIT_WARN_SEC = 2;
const TRANSACTION_WARN_SEC = 10;
const LAG_WARN_SEC = 10;
const CONFLICTS_WARN_PER_SEC = 100;
const CONNECTIONS_WARN_PCT = 80;
const CACHE_USED_WARN_PCT = 95;
const CACHE_DIRTY_WARN_PCT = 20;
const TAG = 'what_is_running';

const admin = db.getSiblingDB('admin');
const verdict = [];
const report = [];

const num = v => (v === null || v === undefined ? 0 : Number(v));
const cut = (s, n) => (String(s).length > n ? String(s).slice(0, n - 3) + '...' : String(s));
const pct = (a, b) => (num(b) > 0 ? Math.round((1000 * num(a)) / num(b)) / 10 : 0);
const round = v => Math.round(v * 10) / 10;

function run(command) {
  try {
    const result = admin.runCommand(command);
    return result;
  } catch (e) {
    return { ok: 0, errmsg: e.message };
  }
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

function section(title, lines) {
  report.push('', `=== ${title} ===`, ...lines);
}

function shape(value, depth) {
  if (Array.isArray(value)) {
    if (value.length === 0) return [];
    if (typeof value[0] !== 'object' || value[0] === null) return ['?'];
    return value.slice(0, 5).map(v => shape(v, depth + 1));
  }
  if (Object.prototype.toString.call(value) === '[object Object]' && !value._bsontype && depth < 8) {
    return Object.fromEntries(Object.entries(value).map(([k, v]) => [k, shape(v, depth + 1)]));
  }
  return '?';
}

function describe(op) {
  const c = op.command || {};
  let kind = op.op;
  let detail = {};
  if (c.find) {
    kind = 'find';
    detail = { filter: c.filter || {} };
    if (c.sort) detail.sort = c.sort;
  } else if (c.aggregate) {
    kind = 'aggregate';
    detail = c.pipeline || {};
  } else if (c.getMore) {
    kind = 'getMore';
    const from = (op.cursor && op.cursor.originatingCommand) || {};
    detail = from.filter || from.pipeline || {};
  } else if (c.q) {
    detail = c.q;
  } else if (c.updates) {
    kind = 'update';
    detail = c.updates[0] ? c.updates[0].q : {};
  } else if (c.deletes) {
    kind = 'delete';
    detail = c.deletes[0] ? c.deletes[0].q : {};
  } else if (c.insert) {
    kind = 'insert';
  } else if (c.createIndexes) {
    return { kind: 'createIndexes', shape: (c.indexes || []).map(i => i.name).join(', ') };
  } else {
    kind = op.op === 'command' ? Object.keys(c)[0] || 'command' : op.op;
  }
  const text = Object.keys(detail).length > 0 ? JSON.stringify(shape(detail, 0)) : '';
  return { kind, shape: text.replace(/"\?"/g, '?').replace(/"([\w$.]+)":/g, '$1:') };
}

function namespace(op) {
  const c = op.command || {};
  const name = c.insert || c.update || c.delete || c.count || c.distinct;
  return String(op.ns || '').endsWith('.$cmd') && typeof name === 'string' ? op.ns.replace('$cmd', name) : op.ns || '';
}

function waitsFor(op) {
  if (op.waitingForLock) return 'lock';
  if (op.waitingForFlowControl) return 'flow control';
  if (num(op.waitForWriteConcernDurationMillis) > 0) return 'write concern';
  if (op.currentQueue && op.currentQueue.name) return `${op.currentQueue.name} queue`;
  return '';
}

function currentOps() {
  const list = admin
    .aggregate(
      [
        { $currentOp: { allUsers: true, idleSessions: true } },
        {
          $match: {
            $or: [{ active: true, client: { $exists: true } }, { 'transaction.timeOpenMicros': { $gt: 0 } }],
            op: { $ne: 'none' },
            ns: { $ne: 'local.oplog.rs' },
            'command.hello': { $exists: false },
            'command.isMaster': { $exists: false },
            'command.replSetHeartbeat': { $exists: false },
            'command.replSetUpdatePosition': { $exists: false },
            'command.comment': { $ne: TAG },
          },
        },
      ],
      { comment: TAG }
    )
    .toArray();
  return list;
}

const isTransaction = op => op.transaction && num(op.transaction.timeOpenMicros) > 0;
const lsidText = op => (op.lsid && op.lsid.id ? op.lsid.id.toString() : '');
const killSession = op =>
  `db.adminCommand({ killSessions: [{ id: UUID("${lsidText(op)}"), uid: Binary.createFromBase64("${op.lsid.uid.toString('base64')}", 0) }] })`;

const before = run({ serverStatus: 1 });
if (!before.ok) {
  print(`Cannot run: ${before.errmsg.split(' to execute command')[0]}`);
  print('Log in with a user that has the role clusterMonitor.');
  quit(2);
}

const groups = {};
let samples = 0;
let ops = [];
const until = Date.now() + SAMPLE_SEC * 1000;
while (Date.now() < until) {
  ops = currentOps();
  samples++;
  ops
    .filter(o => o.active)
    .forEach(o => {
      const d = describe(o);
      const key = [d.kind, namespace(o), d.shape, o.planSummary || '', waitsFor(o), o.appName || ''].join('|');
      groups[key] = groups[key] || { d, o, n: 0 };
      groups[key].n++;
    });
  sleep(SAMPLE_EVERY_MS);
}
const after = run({ serverStatus: 1 });
const seconds = (after.localTime - before.localTime) / 1000;

const rate = f => round((num(f(after)) - num(f(before))) / seconds);
const latency = kind => {
  const count = num(after.opLatencies[kind].ops) - num(before.opLatencies[kind].ops);
  const time = num(after.opLatencies[kind].latency) - num(before.opLatencies[kind].latency);
  return `${round(count / seconds)} per second, ${count > 0 ? round(time / count / 1000) : 0} ms on average`;
};

const conflicts = rate(s => s.metrics.operation.writeConflicts);
const cache = after.wiredTiger.cache;
const cacheMax = cache['maximum bytes configured'];
const cacheUsed = pct(cache['bytes currently in the cache'], cacheMax);
const cacheDirty = pct(cache['tracked dirty bytes in the cache'], cacheMax);
const evicted = rate(s => s.wiredTiger.cache['pages evicted by application threads']);
const connections = after.connections;
const connectionPct = pct(connections.current, num(connections.current) + num(connections.available));
const tickets = after.queues && after.queues.execution ? after.queues.execution : after.wiredTiger.concurrentTransactions;
const queued = kind => {
  const t = tickets[kind];
  return num(t.normalPriority ? t.normalPriority.queueLength : t.queueLength);
};
const flow = after.flowControl || {};

const status = run({ replSetGetStatus: 1 });
const lags = [];
if (status.ok) {
  const primary = status.members.find(m => m.stateStr === 'PRIMARY');
  status.members
    .filter(m => m.stateStr !== 'PRIMARY' && m.stateStr !== 'ARBITER')
    .forEach(m => {
      const lag = primary && m.health === 1 ? (primary.optimeDate - m.optimeDate) / 1000 : null;
      lags.push({ member: m.name, state: m.stateStr, lag });
    });
}

section('1. Load during the sample', pairs({
  host: `${after.host}, version ${after.version}, ${after.repl ? (after.repl.isWritablePrimary ? 'PRIMARY' : 'not primary') : 'standalone'}`,
  sample: `${round(seconds)} s, ${samples} looks at the running operations`,
  reads: latency('reads'),
  writes: latency('writes'),
  commands: latency('commands'),
  connections: `${connections.current} open (${connectionPct} %), ${connections.active} active`,
  'waiting for a lock': `${num(after.globalLock.currentQueue.readers)} reads, ${num(after.globalLock.currentQueue.writers)} writes`,
  'read tickets': `${num(tickets.read.out)} of ${num(tickets.read.totalTickets)} in use, ${queued('read')} waiting`,
  'write tickets': `${num(tickets.write.out)} of ${num(tickets.write.totalTickets)} in use, ${queued('write')} waiting`,
  cache: `${cacheUsed} % used, ${cacheDirty} % dirty`,
  'pages evicted by operations': `${evicted} per second`,
  'write conflicts': `${conflicts} per second`,
  secondaries: lags.map(l => `${l.member} ${l.state}${l.lag === null ? '' : ' ' + l.lag + ' s behind'}`).join(', ') || 'none',
}));

section('2. What the active operations do', table(
  Object.values(groups)
    .sort((a, b) => b.n - a.n)
    .slice(0, TOP_N)
    .map(g => ({
      average_active: round(g.n / samples),
      operation: g.d.kind,
      namespace: namespace(g.o),
      plan: cut(g.o.planSummary || '', 40),
      waits_for: waitsFor(g.o),
      application: cut(g.o.appName || '', 25),
      shape: cut(g.d.shape, 100),
    }))
));

const blocked = ops.filter(o => o.waitingForLock);
const locks = blocked.length > 0 ? run({ lockInfo: 1 }) : { ok: 1, lockInfo: [] };
const holders = {};
if (locks.ok) {
  locks.lockInfo
    .filter(l => l.pending.length > 0)
    .forEach(l =>
      l.granted.forEach(g => {
        const opid = g.clientInfo && g.clientInfo.opid;
        const found = ops.find(
          o => (opid && String(o.opid) === String(opid)) || (lsidText(o) && isTransaction(o) && String(g.debugInfo).includes(lsidText(o)))
        );
        const key = found ? lsidText(found) || found.opid : l.resourceId;
        holders[key] = holders[key] || { found, resource: String(l.resourceId).replace(/^\{\d+: |\}$/g, ''), mode: g.mode, waiting: 0 };
        holders[key].waiting = Math.max(holders[key].waiting, l.pending.length);
      })
    );
}
const root = Object.values(holders).filter(h => !h.found || !h.found.waitingForLock);
const blockedLines = [`  Operations waiting for a lock: ${blocked.length}`];
if (!locks.ok) blockedLines.push(`  Holders not readable: ${cut(locks.errmsg.split(' to execute command')[0], 120)}`);
if (root.length > 0) {
  blockedLines.push('', ...table(root.map(h => ({
    holds: `${h.mode} on ${h.resource}`,
    waiting: h.waiting,
    who: !h.found ? 'not a client operation' : isTransaction(h.found) ? (h.found.active ? 'transaction' : 'idle transaction') : describe(h.found).kind,
    client: h.found ? h.found.client : '',
    application: h.found ? cut(h.found.appName || '', 30) : '',
  }))));
}
section('3. Who blocks whom', blockedLines);

const running = ops
  .filter(o => o.active && o.opid)
  .sort((a, b) => num(b.microsecs_running) - num(a.microsecs_running))
  .slice(0, TOP_N);
section('4. Longest running operations', table(running.map(o => {
  const d = describe(o);
  return {
    seconds: round(num(o.microsecs_running) / 1000000),
    opid: o.opid,
    operation: d.kind,
    namespace: namespace(o),
    plan: cut(o.planSummary || '', 40),
    waits_for: waitsFor(o),
    client: o.client || '',
    application: cut(o.appName || '', 25),
    shape: cut(d.shape, 80),
  };
})));

const transactions = ops.filter(isTransaction).sort((a, b) => num(b.transaction.timeOpenMicros) - num(a.transaction.timeOpenMicros));
const transactionLines = table(transactions.slice(0, TOP_N).map(o => ({
  open_seconds: round(num(o.transaction.timeOpenMicros) / 1000000),
  idle_seconds: round(num(o.transaction.timeInactiveMicros) / 1000000),
  state: o.active ? 'running' : 'idle',
  client: o.client || '',
  application: cut(o.appName || '', 30),
})));
transactions.slice(0, TOP_N).filter(o => o.lsid && o.lsid.uid).forEach(o => transactionLines.push('', `  To end ${o.client || 'it'}:`, `  ${killSession(o)}`));
section('5. Open transactions', transactionLines);

const locked = run({ currentOp: 1, desc: 'none' });
if (locked.ok && locked.fsyncLock) verdict.push('The server is locked with fsyncLock: every write waits until db.fsyncUnlock() is run');
root.filter(h => h.found).forEach(h =>
  verdict.push(
    isTransaction(h.found)
      ? `${h.waiting} operation(s) wait for a lock held by ${h.found.active ? 'a running' : 'an idle'} transaction of ${h.found.appName || 'an unnamed application'} (${h.found.client}). Sections 3 and 5`
      : `${h.waiting} operation(s) wait for a lock held by opid ${h.found.opid} (${describe(h.found).kind}). Sections 3 and 4`
  )
);
if (blocked.length > 0 && root.length === 0 && !locked.fsyncLock) verdict.push(`${blocked.length} operation(s) wait for a lock. Section 3`);
const concern = ops.filter(o => num(o.waitForWriteConcernDurationMillis) > WAIT_WARN_SEC * 1000);
if (concern.length > 0) verdict.push(`${concern.length} write(s) are done here but wait for the secondaries. Look at the secondaries in section 1`);
const builds = ops.filter(o => o.command && o.command.createIndexes && !o.waitingForLock && num(o.secs_running) > WAIT_WARN_SEC);
if (builds.length > 0) verdict.push(`${builds.length} index build(s) are running${status.ok && status.members.some(m => m.health !== 1) ? '; with an unreachable member they may never finish' : ''}. Section 4`);
lags.filter(l => l.lag === null || l.lag > LAG_WARN_SEC).forEach(l => verdict.push(`${l.member} is ${l.lag === null ? 'not reachable' : l.lag + ' s behind'}`));
if (flow.enabled && flow.isLagged) verdict.push('Flow control slows down the writes because the secondaries are behind');
const idle = transactions.filter(o => !o.active && num(o.transaction.timeInactiveMicros) > TRANSACTION_WARN_SEC * 1000000);
if (idle.length > 0) verdict.push(`${idle.length} transaction(s) are open but idle. Section 5`);
if (queued('read') + queued('write') > 0) verdict.push(`Operations wait for a ticket (${queued('read')} reads, ${queued('write')} writes): the server has more work than it can do at once. Section 2`);
if (conflicts >= CONFLICTS_WARN_PER_SEC) verdict.push(`${conflicts} write conflicts per second: many writes change the same documents. Section 2`);
const scans = Object.values(groups).filter(g => String(g.o.planSummary || '').includes('COLLSCAN') && g.n / samples >= 1);
scans.slice(0, 3).forEach(g => verdict.push(`${namespace(g.o)} is read from start to end (COLLSCAN) by ${round(g.n / samples)} operation(s) at a time. Section 2`));
if (cacheUsed >= CACHE_USED_WARN_PCT || cacheDirty >= CACHE_DIRTY_WARN_PCT) verdict.push(`The cache is under pressure: ${cacheUsed} % used, ${cacheDirty} % dirty`);
if (connectionPct >= CONNECTIONS_WARN_PCT) verdict.push(`${connectionPct} % of the connection limit is in use`);

print('=== Verdict ===');
print(verdict.length > 0 ? verdict.map(v => `  - ${v}`).join('\n') : '  Nothing is stuck and no known problem was seen. Compare section 1 with a normal day');
print(report.join('\n'));
