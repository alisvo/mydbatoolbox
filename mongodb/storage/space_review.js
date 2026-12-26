const DISK_WARN_PCT = 80;
const MIN_REUSABLE_MB = 100;
const MIN_REUSABLE_PCT = 20;
const TOP_N = 20;
const MAX_COLLECTIONS = 5000;

const MB = 1024 * 1024;
const admin = db.getSiblingDB('admin');
const num = v => (v === null || v === undefined ? 0 : Number(v));
const pct = (part, whole) => (num(whole) > 0 ? Math.round((num(part) * 100) / num(whole)) : 0);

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

const short = e => e.message.split(' to execute command')[0];

function stop(error) {
  print(`Cannot read the sizes: ${short(error)}`);
  print('Log in with a user that has the roles clusterMonitor and readAnyDatabase.');
  quit(2);
}

function attempt(work) {
  try {
    const result = work();
    return result;
  } catch (e) {
    return stop(e);
  }
}

function measure(name, collection) {
  const s = db.getSiblingDB(name).getCollection(collection).aggregate([{ $collStats: { storageStats: {} } }]).toArray()[0].storageStats;
  const inIndexes = Object.values(s.indexDetails || {}).reduce((a, d) => a + num(d['block-manager'] && d['block-manager']['file bytes available for reuse']), 0);
  const onDisk = num(s.storageSize) + num(s.totalIndexSize);
  const reusable = num(s.freeStorageSize) + inIndexes;
  return { name, collection, ns: `${name}.${collection}`, count: num(s.count), data: num(s.size), file: num(s.storageSize), index: num(s.totalIndexSize), onDisk, reusable, max: num(s.maxSize) };
}

const hello = admin.runCommand({ hello: 1 });
const databases = attempt(() => admin.runCommand({ listDatabases: 1 })).databases;
const disk = attempt(() => admin.runCommand({ dbStats: 1 }));

const rows = [];
const ttl = [];
const failed = [];
let skipped = 0;
for (const d of databases.filter(x => !['admin', 'config', 'local'].includes(x.name))) {
  const infos = attempt(() => db.getSiblingDB(d.name).getCollectionInfos({ type: 'collection' }, { nameOnly: true }));
  for (const info of infos) {
    if (rows.length >= MAX_COLLECTIONS) {
      skipped++;
      continue;
    }
    try {
      rows.push(measure(d.name, info.name));
      db.getSiblingDB(d.name).getCollection(info.name).getIndexes()
        .filter(i => i.expireAfterSeconds !== undefined)
        .forEach(i => ttl.push({ collection: `${d.name}.${info.name}`, index: i.name, field: Object.keys(i.key)[0], deleted_after_days: (num(i.expireAfterSeconds) / 86400).toFixed(1), hidden: i.hidden ? 'yes' : '' }));
    } catch (e) {
      failed.push(`${d.name}.${info.name}: ${short(e)}`);
    }
  }
}

const used = pct(disk.fsUsedSize, disk.fsTotalSize);
const free = num(disk.fsTotalSize) - num(disk.fsUsedSize);
const inDatabases = databases.reduce((a, d) => a + num(d.sizeOnDisk), 0);
const reusable = rows.reduce((a, r) => a + r.reusable, 0);
const role = hello.isWritablePrimary ? 'primary' : hello.secondary ? 'secondary' : 'other';

print(`Space review of ${hello.me || 'this server'} (${role}), ${new Date().toISOString()}`);
print('Sizes belong to this member only; other members can differ.');
if (used >= DISK_WARN_PCT) print(`WARNING: the data disk is ${used} % full, ${size(free)} left`);

print('\n=== 1. Data disk ===');
print(table([
  { what: 'disk', size: size(disk.fsTotalSize) },
  { what: 'used', size: `${size(disk.fsUsedSize)} (${used} %)` },
  { what: 'free', size: size(free) },
  { what: 'all databases', size: size(inDatabases) },
  { what: 'everything else on this disk', size: size(Math.max(0, num(disk.fsUsedSize) - inDatabases)) },
  { what: 'reusable inside the collections', size: size(reusable) },
]));

print('\n=== 2. Databases ===');
print(table([...databases].sort((a, b) => num(b.sizeOnDisk) - num(a.sizeOnDisk)).slice(0, TOP_N).map(d => ({ database: d.name, on_disk: size(d.sizeOnDisk) }))));

print('\n=== 3. Oplog ===');
try {
  const o = measure('local', 'oplog.rs');
  print(table([{ limit: size(o.max), data: size(o.data), on_disk: size(o.file), reusable: size(o.reusable) }]));
} catch (e) {
  print(`  Not readable or no replica set: ${short(e)}`);
}

const collection = r => ({
  collection: r.ns,
  documents: r.count,
  data: size(r.data),
  file: size(r.file),
  indexes: size(r.index),
  on_disk: size(r.onDisk),
  reusable: `${size(r.reusable)} (${pct(r.reusable, r.onDisk)} %)`,
});

print('\n=== 4. Largest collections ===');
print(table([...rows].sort((a, b) => b.onDisk - a.onDisk).slice(0, TOP_N).map(collection)));

print(`\n=== 5. Collections with at least ${MIN_REUSABLE_MB} MB and ${MIN_REUSABLE_PCT} % reusable space ===`);
const candidates = rows
  .filter(r => r.reusable >= MIN_REUSABLE_MB * MB && pct(r.reusable, r.onDisk) >= MIN_REUSABLE_PCT)
  .sort((a, b) => b.reusable - a.reusable)
  .slice(0, TOP_N);
print(table(candidates.map(collection)));

print('\n=== 6. Collections that delete old documents by themselves (TTL) ===');
print(table(ttl.slice(0, TOP_N)));

print('\n=== 7. Commands for section 5 ===');
if (candidates.length === 0) {
  print('  None');
} else {
  print(role === 'primary' ? '  This is the primary. Start with the secondaries and step down before this one:' : '  They work on this member only:');
  candidates.forEach(r => print(`  db.getSiblingDB(${JSON.stringify(r.name)}).runCommand({ compact: ${JSON.stringify(r.collection)} })`));
}

if (failed.length > 0) print(`\nNot readable:\n  ${failed.slice(0, TOP_N).join('\n  ')}`);
if (skipped > 0) print(`\nOnly the first ${MAX_COLLECTIONS} collections were read; ${skipped} were skipped`);
