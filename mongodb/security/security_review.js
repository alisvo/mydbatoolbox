const CERTIFICATE_WARN_DAYS = 30;
const TOP_N = 50;

const POWERFUL = [
  'root', '__system', 'userAdminAnyDatabase', 'dbAdminAnyDatabase', 'readWriteAnyDatabase', 'dbOwner', 'userAdmin',
  'clusterAdmin', 'clusterManager', 'hostManager', 'restore',
];

const admin = db.getSiblingDB('admin');
const findings = [];
const add = (level, text) => findings.push({ level, text });
const short = e => e.message.split(' to execute command')[0];
const num = v => (v === null || v === undefined ? 0 : Number(v));

function table(rows) {
  if (rows.length === 0) return '  None';
  const cols = Object.keys(rows[0]);
  const text = rows.map(r => cols.map(c => (r[c] === null || r[c] === undefined ? '' : String(r[c]))));
  const width = cols.map((c, i) => Math.max(c.length, ...text.map(r => r[i].length)));
  const line = cells => '  ' + cells.map((v, i) => v.padEnd(width[i])).join('  ').trimEnd();
  return [line(cols), line(width.map(w => '-'.repeat(w))), ...text.map(line)].join('\n');
}

function run(command) {
  try {
    const result = admin.runCommand(command);
    return result;
  } catch (e) {
    return { ok: 0, errmsg: short(e) };
  }
}

const options = run({ getCmdLineOpts: 1 });
if (!options.ok) {
  print(`Cannot read the settings: ${options.errmsg}`);
  print('Log in with a user that has the role clusterMonitor.');
  quit(2);
}

const hello = admin.runCommand({ hello: 1 });
const parsed = options.parsed || {};
const security = parsed.security || {};
const net = parsed.net || {};
const parameters = run({ getParameter: 1, tlsMode: 1, authenticationMechanisms: 1 });
const status = run({ serverStatus: 1 });
const authOn = security.authorization === 'enabled' || Boolean(security.keyFile) || security.clusterAuthMode === 'x509';
const tlsMode = parameters.tlsMode || (net.tls && net.tls.mode) || 'disabled';
const bindIp = net.bindIpAll ? 'all addresses' : net.bindIp || 'localhost only';
const open = net.bindIpAll || String(net.bindIp || '').split(',').some(a => ['0.0.0.0', '::', '*'].includes(a.trim()));
const certificate = status.ok && status.security ? status.security.SSLServerCertificateExpirationDate : undefined;

if (!authOn) add('CRITICAL', 'access control is off: anyone who reaches the port can read and delete everything');
if (security.transitionToAuth) add('CRITICAL', 'transitionToAuth is on: connections without a login are still accepted');
if (tlsMode === 'disabled') add('WARNING', 'TLS is off: data travels over the network unencrypted');
if (tlsMode === 'allowTLS' || tlsMode === 'preferTLS') add('WARNING', `TLS mode is ${tlsMode}: connections without encryption are still accepted`);
if (open) add('WARNING', 'the server listens on all network addresses');
if (certificate) {
  const left = Math.floor((certificate - new Date()) / 86400000);
  if (left < CERTIFICATE_WARN_DAYS) add(left < 0 ? 'CRITICAL' : 'WARNING', `the server certificate ${left < 0 ? 'has expired' : `expires in ${left} days`}`);
}

const usersResult = run({ usersInfo: { forAllDBs: true } });
const rolesResult = run({ rolesInfo: 1, showPrivileges: false, showBuiltinRoles: false });
const users = usersResult.ok ? usersResult.users : [];
const shown = users.slice().sort((a, b) => a.user.localeCompare(b.user)).slice(0, 1000).map(u => ({ user: u.user, db: u.db }));
const detail = shown.length > 0 ? run({ usersInfo: shown, showAuthenticationRestrictions: true }) : { ok: 0 };
const allowed = new Map((detail.ok ? detail.users : []).map(u => [u._id, (u.authenticationRestrictions || []).flat().map(r => (r.clientSource || []).join(' ')).join(' ')]));
const isPowerful = u => (u.roles || []).some(r => POWERFUL.includes(r.role));
const roleText = roles => (roles || []).map(r => `${r.role}@${r.db}`).join(', ');
const inside = users.filter(u => (u.roles || []).some(r => ['root', '__system'].includes(r.role)));
if (inside.length > 2) add('WARNING', `${inside.length} users have the role root`);
users.filter(u => (u.roles || []).length === 0).forEach(u => add('WARNING', `user ${u.user}@${u.db} has no role`));

const sessions = [];
let sessionsError = '';
try {
  admin.aggregate([
    { $currentOp: { allUsers: true, idleConnections: true } },
    { $match: { client: { $exists: true }, 'clientMetadata.driver.name': { $not: /^(NetworkInterfaceTL|MongoDB Internal)/ } } },
    { $project: { user: { $arrayElemAt: ['$effectiveUsers', 0] }, ip: { $arrayElemAt: [{ $split: ['$client', ':'] }, 0] }, application: { $ifNull: ['$clientMetadata.application.name', ''] } } },
    { $group: { _id: { user: { $ifNull: [{ $concat: ['$user.user', '@', '$user.db'] }, '(no login)'] }, ip: '$ip', application: '$application' }, n: { $sum: 1 } } },
    { $sort: { n: -1 } },
  ]).forEach(r => sessions.push({ user: r._id.user, client: r._id.ip, application: r._id.application, connections: num(r.n) }));
} catch (e) {
  sessionsError = short(e);
}

print(`Security review of ${hello.me || 'this server'}, ${new Date().toISOString()}`);
print('\n=== Findings ===');
print(findings.length === 0 ? '  OK, nothing to report' : findings.map(f => `  ${f.level}: ${f.text}`).join('\n'));

print('\n=== 1. Settings of this server ===');
print(table([
  { setting: 'access control', value: authOn ? 'on' : 'OFF' },
  { setting: 'members identify themselves with', value: security.clusterAuthMode || (security.keyFile ? 'keyFile' : 'nothing') },
  { setting: 'TLS mode', value: tlsMode },
  { setting: 'server certificate valid until', value: certificate ? certificate.toISOString().slice(0, 10) : '' },
  { setting: 'listens on', value: bindIp },
  { setting: 'port', value: net.port || 27017 },
  { setting: 'login methods', value: (parameters.authenticationMechanisms || []).join(', ') },
  { setting: 'JavaScript in queries', value: security.javascriptEnabled === false ? 'off' : 'on' },
]));

print('\n=== 2. Users ===');
if (!usersResult.ok) {
  print(`  Not readable: ${usersResult.errmsg}`);
} else {
  print(table([...users].sort((a, b) => Number(isPowerful(b)) - Number(isPowerful(a))).slice(0, TOP_N).map(u => ({
    user: u.user,
    database: u.db,
    powerful: isPowerful(u) ? 'yes' : '',
    roles: roleText(u.roles),
    allowed_from: allowed.get(u._id),
  }))));
}

print('\n=== 3. Own roles in the database admin ===');
print(rolesResult.ok ? table(rolesResult.roles.slice(0, TOP_N).map(r => ({ role: r.role, database: r.db, inherits: roleText(r.roles) }))) : `  Not readable: ${rolesResult.errmsg}`);

print('\n=== 4. Who is connected now ===');
print(sessionsError ? `  Not readable: ${sessionsError}` : table(sessions.slice(0, TOP_N)));

quit(findings.some(f => f.level === 'CRITICAL') ? 2 : findings.length > 0 ? 1 : 0);
