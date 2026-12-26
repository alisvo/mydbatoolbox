const DATABASES = [];
const MIN_DAYS_OF_STATISTICS = 7;
const MANY_INDEXES = 10;
const MIN_DOCUMENTS_FOR_SCANS = 1000;
const TOP_N = 20;
const MAX_COLLECTIONS = 2000;

const admin = db.getSiblingDB('admin');
const num = v => (v === null || v === undefined ? 0 : Number(v));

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

function table(rows) {
  if (rows.length === 0) return '  None';
  const cols = Object.keys(rows[0]);
  const text = rows.map(r => cols.map(c => (r[c] === null || r[c] === undefined ? '' : String(r[c]))));
  const width = cols.map((c, i) => Math.max(c.length, ...text.map(r => r[i].length)));
  const line = cells => '  ' + cells.map((v, i) => v.padEnd(width[i])).join('  ').trimEnd();
  return [line(cols), line(width.map(w => '-'.repeat(w))), ...text.map(line)].join('\n');
}

const keyText = key => '{ ' + Object.entries(key).map(([k, v]) => `${k}: ${typeof v === 'string' ? `"${v}"` : v}`).join(', ') + ' }';
const quoted = name => JSON.stringify(name);
const command = (ns, name, action) => {
  const dot = ns.indexOf('.');
  return `db.getSiblingDB(${quoted(ns.slice(0, dot))}).getCollection(${quoted(ns.slice(dot + 1))}).${action}(${quoted(name)})`;
};

const special = ['unique', 'sparse', 'expireAfterSeconds', 'partialFilterExpression', 'collation', 'prepareUnique', 'wildcardProjection'];
const isPlain = spec => special.every(k => spec[k] === undefined) && Object.values(spec.key).every(v => typeof v === 'number' || (v && v._bsontype));
const purpose = spec =>
  [spec.unique ? 'unique' : '', spec.expireAfterSeconds !== undefined ? 'TTL' : '', spec.partialFilterExpression ? 'partial' : '', spec.sparse ? 'sparse' : '', spec.collation ? 'collation' : '', spec.hidden ? 'hidden' : '']
    .filter(x => x)
    .join(', ');

function covers(longer, shorter) {
  const a = Object.entries(longer);
  const b = Object.entries(shorter);
  if (b.length > a.length) return false;
  const same = b.every(([k, v], i) => a[i][0] === k && Number(a[i][1]) === Number(v));
  const mirrored = b.every(([k, v], i) => a[i][0] === k && Number(a[i][1]) === -Number(v));
  return same || mirrored;
}

function stop(error) {
  print(`Cannot read the indexes: ${error.message.split(' to execute command')[0]}`);
  print('Log in with a user that has the roles clusterMonitor and readAnyDatabase.');
  quit(2);
}

function listDatabases() {
  try {
    const result = admin.runCommand({ listDatabases: 1, nameOnly: true });
    return result;
  } catch (e) {
    return stop(e);
  }
}

function listCollections(d) {
  try {
    const result = d.getCollectionInfos({ type: 'collection' }, { nameOnly: true });
    return result;
  } catch (e) {
    return stop(e);
  }
}

const hello = admin.runCommand({ hello: 1 });
const list = listDatabases();
const names = list.databases.map(d => d.name).filter(n => !['admin', 'config', 'local'].includes(n) && (DATABASES.length === 0 || DATABASES.includes(n)));

const indexes = [];
const collections = [];
const failed = [];
let skipped = 0;
for (const name of names) {
  const d = db.getSiblingDB(name);
  for (const info of listCollections(d)) {
    if (info.name.startsWith('system.')) continue;
    if (collections.length >= MAX_COLLECTIONS) {
      skipped++;
      continue;
    }
    const ns = `${name}.${info.name}`;
    try {
      const coll = d.getCollection(info.name);
      const stats = coll.aggregate([{ $collStats: { storageStats: {}, queryExecStats: {} } }]).toArray()[0];
      const usage = coll.aggregate([{ $indexStats: {} }]).toArray();
      const s = stats.storageStats;
      const scans = stats.queryExecStats ? num(stats.queryExecStats.collectionScans.nonTailable) : 0;
      collections.push({ ns, count: num(s.count), data: num(s.size), index: num(s.totalIndexSize), n: usage.length, scans });
      usage.forEach(u => indexes.push({
        ns,
        name: u.name,
        spec: u.spec || { key: u.key },
        building: u.building,
        ops: num(u.accesses.ops),
        since: u.accesses.since,
        bytes: num(s.indexSizes[u.name]),
      }));
    } catch (e) {
      failed.push(`${ns}: ${e.message.split(' to execute command')[0]}`);
    }
  }
}

const now = new Date();
const days = since => (now - since) / 86400000;
const ready = indexes.filter(i => !i.building && i.name !== '_id_');
const shortest = indexes.length > 0 ? Math.min(...indexes.map(i => days(i.since))) : 0;

print(`Index review of ${hello.me || 'this server'} (${hello.isWritablePrimary ? 'primary' : hello.secondary ? 'secondary' : 'other'}), ${now.toISOString()}`);
print(`${collections.length} collections, ${indexes.length} indexes, ${size(indexes.reduce((a, i) => a + i.bytes, 0))} of indexes`);
print('Usage counters belong to this member only and start again after a restart.');
if (shortest < MIN_DAYS_OF_STATISTICS) print(`WARNING: some counters are only ${shortest.toFixed(1)} days old. Do not drop an index because of them yet.`);

print('\n=== 1. Collections read from start to end ===');
print(table(
  collections
    .filter(c => c.scans > 0 && c.count >= MIN_DOCUMENTS_FOR_SCANS)
    .sort((a, b) => b.scans * b.count - a.scans * a.count)
    .slice(0, TOP_N)
    .map(c => ({ collection: c.ns, documents: c.count, data: size(c.data), collection_scans: c.scans }))
));

print('\n=== 2. Indexes not used on this member ===');
const unused = ready.filter(i => i.ops === 0).sort((a, b) => b.bytes - a.bytes);
print(table(unused.slice(0, TOP_N).map(i => ({
  collection: i.ns,
  index: i.name,
  key: keyText(i.spec.key),
  size: size(i.bytes),
  days_counted: days(i.since).toFixed(1),
  careful: purpose(i.spec),
}))));

print('\n=== 3. Indexes that a longer index can replace ===');
const redundant = [];
const keeps = (big, small) => {
  if (Object.keys(big.spec.key).length > Object.keys(small.spec.key).length) return true;
  return big.ops > small.ops || (big.ops === small.ops && big.name < small.name);
};
for (const small of ready.filter(i => isPlain(i.spec) && !i.spec.hidden)) {
  const big = ready.find(
    i => i.ns === small.ns && i.name !== small.name && isPlain(i.spec) && !i.spec.hidden && covers(i.spec.key, small.spec.key) && keeps(i, small)
  );
  if (big) redundant.push({ small, big });
}
redundant.sort((a, b) => b.small.bytes - a.small.bytes);
print(table(redundant.slice(0, TOP_N).map(r => ({
  collection: r.small.ns,
  index: r.small.name,
  key: keyText(r.small.spec.key),
  size: size(r.small.bytes),
  used: r.small.ops,
  replaced_by: r.big.name,
}))));

print(`\n=== 4. Collections with ${MANY_INDEXES} indexes or more ===`);
print(table(
  collections
    .filter(c => c.n >= MANY_INDEXES)
    .sort((a, b) => b.n - a.n)
    .slice(0, TOP_N)
    .map(c => ({ collection: c.ns, indexes: c.n, data: size(c.data), index_size: size(c.index) }))
));

print('\n=== 5. Largest indexes ===');
print(table(
  [...indexes]
    .sort((a, b) => b.bytes - a.bytes)
    .slice(0, TOP_N)
    .map(i => ({ collection: i.ns, index: i.name, key: keyText(i.spec.key), size: size(i.bytes), used: i.ops, note: i.building ? 'building' : purpose(i.spec) }))
));

const replacements = redundant.map(r => r.big);
const removable = i => !i.spec.unique && i.spec.expireAfterSeconds === undefined && !i.spec.hidden && !replacements.includes(i);
const candidates = [...new Map([...redundant.map(r => r.small), ...unused.filter(removable)].map(i => [`${i.ns}|${i.name}`, i])).values()];
print('\n=== 6. Next step for the candidates of sections 2 and 3 ===');
if (candidates.length === 0) {
  print('  None');
} else {
  print('  Check the other members first. Then hide on the primary, watch, and drop only later:');
  candidates.slice(0, TOP_N).forEach(i => print(`  ${command(i.ns, i.name, 'hideIndex')}`));
}

if (failed.length > 0) print(`\nNot readable:\n  ${failed.slice(0, TOP_N).join('\n  ')}`);
if (skipped > 0) print(`\nOnly the first ${MAX_COLLECTIONS} collections were read; ${skipped} were skipped`);
