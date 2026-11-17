#!/bin/bash
# Sellf migrations: all pending files of a release in one apply_migration call (one transaction).
# Optional real-database check: SELLF_TEST_SUPABASE_URL + SELLF_TEST_SERVICE_KEY + SELLF_TEST_DB_CONTAINER
# pointing at a disposable local Supabase stack with Sellf's migration RPC.
set -e
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export REPO_ROOT
node <<'NODE'
const { test } = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const http = require('node:http');
const { execFile, execFileSync } = require('node:child_process');

const script = fs.readFileSync(path.join(process.env.REPO_ROOT, 'apps/sellf/apply-migrations.sh'), 'utf8');

async function runRunner(files, supabaseUrl, serviceKey, env = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'sellf-migrations-tx-'));
  try {
    fs.mkdirSync(path.join(dir, 'admin-panel/supabase/migrations'), { recursive: true });
    fs.writeFileSync(path.join(dir, 'admin-panel/.env.local'), `SUPABASE_URL=${supabaseUrl}\nSUPABASE_SERVICE_ROLE_KEY=${serviceKey}\n`, { mode: 0o600 });
    for (const [name, sql] of Object.entries(files)) fs.writeFileSync(path.join(dir, `admin-panel/supabase/migrations/${name}.sql`), sql);
    const body = script.replace('D="$(find_dir "$INSTANCE")"', `D=${JSON.stringify(dir)}`);
    assert.notEqual(body, script, 'instance lookup missing');
    return await new Promise(resolve => execFile('bash', ['-c', body], { env: { ...process.env, SELLF_MIGRATION_RECHECK_SECONDS: '0', ...env } }, (error, stdout, stderr) =>
      resolve({ code: error ? error.code : 0, output: stdout + stderr })));
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
}

async function withFakeRpc(registry, reply, callback) {
  const calls = [];
  const keys = [];
  const server = http.createServer(async (request, response) => {
    let body = '';
    for await (const chunk of request) body += chunk;
    keys.push(request.headers.apikey);
    if (request.url.endsWith('/get_migration_status')) {
      const after = calls.length ? reply.registryAfter : undefined;
      if (after && after.status) { response.writeHead(after.status); return response.end(after.body ?? 'unavailable'); }
      return response.end(JSON.stringify((after || registry).map(version => ({ version }))));
    }
    calls.push(JSON.parse(body));
    if (reply.drop) return request.socket.destroy();
    response.writeHead(reply.status || 200);
    response.end(reply.body);
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  try {
    return { ...(await callback(`http://127.0.0.1:${server.address().port}`)), calls, keys };
  } finally {
    server.close();
  }
}

const first = '20261114110001_alpha';
const second = '20261114110002_beta';
const third = '20261114110003_gamma';
const files = { [first]: 'SELECT 1;', [second]: 'SELECT 2;', [third]: 'SELECT 3 -- no final newline' };

test('sends every pending migration in one call that records all of them', async () => {
  const result = await withFakeRpc([], { body: '{"success":true,"skipped":false}' }, url => runRunner(files, url, 'fixture'));
  assert.equal(result.code, 0, result.output);
  assert.equal(result.calls.length, 1);
  const [call] = result.calls;
  assert.equal(call.migration_version, third);
  for (const sql of Object.values(files)) assert.ok(call.migration_sql.includes(sql));
  assert.ok(call.migration_sql.includes(`VALUES ('20261114110001', 'alpha')`));
  assert.ok(call.migration_sql.includes(`VALUES ('20261114110002', 'beta')`));
  assert.ok(!call.migration_sql.includes(`VALUES ('20261114110003', 'gamma')`), 'the RPC records the last version itself');
  assert.equal(call.content_checksum, crypto.createHash('sha256').update(call.migration_sql).digest('hex'));
  assert.match(result.output, /3 applied in one transaction, 0 already present/);
});

test('keeps the service-role key out of every process argument list', async () => {
  const bin = fs.mkdtempSync(path.join(os.tmpdir(), 'sellf-migrations-argv-'));
  const log = path.join(bin, 'argv.log');
  try {
    for (const tool of ['curl', 'python3']) {
      const real = execFileSync('bash', ['-c', `command -v ${tool}`], { encoding: 'utf8' }).trim();
      fs.writeFileSync(path.join(bin, tool), `#!/bin/bash\nprintf '%s\\n' "$@" >> ${JSON.stringify(log)}\nexec ${JSON.stringify(real)} "$@"\n`, { mode: 0o755 });
    }
    const key = 'argv-marker-key';
    const result = await withFakeRpc([], { body: '{"success":true,"skipped":false}' },
      url => runRunner(files, url, key, { PATH: `${bin}:${process.env.PATH}` }));
    assert.equal(result.code, 0, result.output);
    assert.ok(result.keys.length >= 2 && result.keys.every(k => k === key), 'every request authenticates with the key');
    assert.ok(!fs.readFileSync(log, 'utf8').includes(key), 'the key must not appear in curl or python3 arguments');
  } finally {
    fs.rmSync(bin, { recursive: true, force: true });
  }
});

test('treats a timestamp-only registry entry as applied', async () => {
  const result = await withFakeRpc(['20261114110001'], { body: '{"success":true}' }, url => runRunner(files, url, 'fixture'));
  assert.equal(result.code, 0, result.output);
  assert.ok(!result.calls[0].migration_sql.includes('SELECT 1;'));
  assert.match(result.output, /2 applied in one transaction, 1 already present/);
});

test('reports the failing migration and that nothing was applied', async () => {
  const body = JSON.stringify({ code: '42P01', details: null, hint: null, message: `Migration ${second} failed: relation "x" does not exist` });
  const result = await withFakeRpc([], { status: 400, body }, url => runRunner(files, url, 'fixture'));
  assert.equal(result.code, 1);
  assert.match(result.output, /Migration 20261114110002_beta failed: relation "x" does not exist/);
  assert.match(result.output, /none of the 3 migrations were applied/);
});

test('treats a batch the database reports as already applied as a failure when the registry lacks it', async () => {
  const result = await withFakeRpc([], { body: '{"success":true,"skipped":true}' }, url => runRunner(files, url, 'fixture'));
  assert.equal(result.code, 1);
  assert.match(result.output, /registry changed during the update/);
});

const all = Object.keys(files);
test('a lost response after COMMIT counts as applied when the registry has every migration', async () => {
  const result = await withFakeRpc([], { drop: true, registryAfter: all }, url => runRunner(files, url, 'fixture'));
  assert.equal(result.code, 0, result.output);
  assert.match(result.output, /the registry shows all 3 migrations applied/);
  assert.doesNotMatch(result.output, /none of the 3/);
});

test('a lost response counts as rolled back only when the registry has none of them', async () => {
  const result = await withFakeRpc([], { drop: true }, url => runRunner(files, url, 'fixture'));
  assert.equal(result.code, 1);
  assert.match(result.output, /registry shows none of them[\s\S]*none of the 3 migrations were applied/);
});

for (const [name, registryAfter, text] of [
  ['unreadable', { status: 503 }, /could not be read/],
  ['partial', [first], /shows 1 of 3/],
]) {
  test(`an unknown outcome (${name} registry) is reported as unknown, not as rolled back`, async () => {
    const result = await withFakeRpc([], { drop: true, registryAfter }, url => runRunner(files, url, 'fixture'));
    assert.equal(result.code, 4, result.output);
    assert.match(result.output, text);
    assert.match(result.output, /result is unknown/);
    assert.doesNotMatch(result.output, /none of the 3 migrations were applied/);
  });
}

// A registry read after the request was sent must be a list of valid entries;
// anything else leaves the outcome unknown instead of proving a rollback.
const gatewayError = JSON.stringify({ code: 'GW_AFTER_COMMIT', details: null, hint: null, message: 'upstream closed' });
const badRegistries = [
  ['empty object', { status: 200, body: '{}' }],
  ['object', { status: 200, body: '{"versions":[]}' }],
  ['HTML page', { status: 200, body: '<html><body>Bad gateway</body></html>' }],
  ['empty body', { status: 200, body: '' }],
  ['success:false', { status: 200, body: '{"success":false,"message":"nope"}' }],
  ['gateway error with a database-like body', { status: 502, body: gatewayError }],
  ['entry without a version', { status: 200, body: '[{}]' }],
  ['numeric version', { status: 200, body: '[{"version":20261114110001}]' }],
  ['version that is not a timestamp', { status: 200, body: '[{"version":"latest"}]' }],
  ['nested list', { status: 200, body: '[[]]' }],
];
for (const [name, registryAfter] of badRegistries) {
  test(`a lost response with a malformed registry read (${name}) is unknown, not rolled back`, async () => {
    const result = await withFakeRpc([], { drop: true, registryAfter }, url => runRunner(files, url, 'fixture'));
    assert.equal(result.code, 4, result.output);
    assert.match(result.output, /result is unknown/);
    assert.match(result.output, /could not be read/);
    assert.doesNotMatch(result.output, /none of the 3 migrations were applied/);
  });
}

const sentReplies = [
  ['gateway error with a database-like body', { status: 502, body: gatewayError }],
  ['success:false', { status: 200, body: '{"success":false,"message":"reported failure"}' }],
  ['database error', { status: 400, body: JSON.stringify({ code: '42P01', details: null, hint: null, message: 'boom' }) }],
];
for (const [name, reply] of sentReplies) {
  test(`after a sent request answered with ${name}, a malformed registry read is unknown`, async () => {
    const result = await withFakeRpc([], { ...reply, registryAfter: { status: 200, body: '{}' } }, url => runRunner(files, url, 'fixture'));
    assert.equal(result.code, 4, result.output);
    assert.match(result.output, /result is unknown/);
    assert.doesNotMatch(result.output, /none of the 3 migrations were applied/);
  });
  test(`after a sent request answered with ${name}, a registry with every migration counts as applied`, async () => {
    const result = await withFakeRpc([], { ...reply, registryAfter: all }, url => runRunner(files, url, 'fixture'));
    assert.equal(result.code, 0, result.output);
    assert.match(result.output, /registry shows all 3 migrations applied/);
  });
}

test('a request that could not be sent is a rollback without asking the registry', async () => {
  let statusReads = 0;
  // The server stops listening after the preflight status read, so the apply call is refused.
  const server = http.createServer((request, response) => {
    statusReads++;
    response.end('[]', () => server.close());
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  const result = await runRunner(files, `http://127.0.0.1:${server.address().port}`, 'fixture');
  assert.equal(result.code, 1, result.output);
  assert.match(result.output, /could not be sent/);
  assert.match(result.output, /none of the 3 migrations were applied/);
  assert.equal(statusReads, 1, 'only the preflight status read');
});

test('makes no call when nothing is pending', async () => {
  const result = await withFakeRpc([first, second, third], { body: 'unused' }, url => runRunner(files, url, 'fixture'));
  assert.equal(result.code, 0, result.output);
  assert.equal(result.calls.length, 0);
  assert.match(result.output, /0 applied in one transaction, 3 already present/);
});

const real = process.env.SELLF_TEST_SUPABASE_URL && process.env.SELLF_TEST_SERVICE_KEY && process.env.SELLF_TEST_DB_CONTAINER;
test('real database: a failing second migration leaves registry and schema unchanged', { skip: !real && 'no disposable Supabase stack configured' }, async () => {
  const psql = sql => execFileSync('docker', ['exec', '-i', process.env.SELLF_TEST_DB_CONTAINER, 'psql', '-X', '-U', 'postgres', '-At', '-v', 'ON_ERROR_STOP=1'],
    { input: sql, encoding: 'utf8' }).trim();
  const base = 20990000000000 + crypto.randomInt(1, 9_000_000) * 100;
  const table = `public.sp_${base}_first`;
  const names = [`${base + 1}_sp_first`, `${base + 2}_sp_second`, `${base + 3}_sp_third`];
  const registered = () => psql(`SELECT count(*) FROM supabase_migrations.schema_migrations WHERE version IN ('${names.map(n => n.slice(0, 14)).join("','")}');`);
  try {
    const result = await runRunner({
      [names[0]]: `CREATE TABLE ${table} (id integer);`,
      [names[1]]: `SELECT id FROM public.sp_${base}_missing;`,
      [names[2]]: `CREATE TABLE public.sp_${base}_third (id integer);`,
    }, process.env.SELLF_TEST_SUPABASE_URL, process.env.SELLF_TEST_SERVICE_KEY);
    assert.equal(result.code, 1, result.output);
    assert.match(result.output, new RegExp(`Migration ${names[1]} failed: relation .* does not exist`));
    assert.equal(registered(), '0');
    assert.equal(psql(`SELECT to_regclass('${table}') IS NULL AND to_regclass('public.sp_${base}_third') IS NULL;`), 't');
  } finally {
    psql(`DROP TABLE IF EXISTS ${table}, public.sp_${base}_third; DELETE FROM supabase_migrations.schema_migrations WHERE version IN ('${names.map(n => n.slice(0, 14)).join("','")}');`);
  }
});
test('real database: a connection dropped after COMMIT is reported as applied', { skip: !real && 'no disposable Supabase stack configured' }, async () => {
  const psql = sql => execFileSync('docker', ['exec', '-i', process.env.SELLF_TEST_DB_CONTAINER, 'psql', '-X', '-U', 'postgres', '-At', '-v', 'ON_ERROR_STOP=1'],
    { input: sql, encoding: 'utf8' }).trim();
  const base = 20990000000000 + crypto.randomInt(1, 9_000_000) * 100;
  const names = [`${base + 1}_sp_drop_first`, `${base + 2}_sp_drop_second`];
  const proxy = http.createServer(async (request, response) => {
    let body = '';
    for await (const chunk of request) body += chunk;
    const upstream = await fetch(process.env.SELLF_TEST_SUPABASE_URL + request.url, { method: 'POST', body,
      headers: { apikey: process.env.SELLF_TEST_SERVICE_KEY, Authorization: 'Bearer ' + process.env.SELLF_TEST_SERVICE_KEY, 'Content-Type': 'application/json' } });
    const text = await upstream.text();
    if (request.url.endsWith('/apply_migration')) return request.socket.destroy();
    response.writeHead(upstream.status); response.end(text);
  });
  await new Promise(resolve => proxy.listen(0, '127.0.0.1', resolve));
  try {
    const result = await runRunner({ [names[0]]: `CREATE TABLE public.sp_${base}_a (id integer);`, [names[1]]: `CREATE TABLE public.sp_${base}_b (id integer);` },
      `http://127.0.0.1:${proxy.address().port}`, process.env.SELLF_TEST_SERVICE_KEY);
    assert.equal(result.code, 0, result.output);
    assert.match(result.output, /registry shows all 2 migrations applied/);
    assert.equal(psql(`SELECT count(*) FROM supabase_migrations.schema_migrations WHERE version IN ('${names.map(n => n.slice(0, 14)).join("','")}');`), '2');
  } finally {
    proxy.close();
    psql(`DROP TABLE IF EXISTS public.sp_${base}_a, public.sp_${base}_b; DELETE FROM supabase_migrations.schema_migrations WHERE version IN ('${names.map(n => n.slice(0, 14)).join("','")}');`);
  }
});
NODE
