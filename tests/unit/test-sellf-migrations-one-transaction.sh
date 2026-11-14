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

async function runRunner(files, supabaseUrl, serviceKey) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'sellf-migrations-tx-'));
  try {
    fs.mkdirSync(path.join(dir, 'admin-panel/supabase/migrations'), { recursive: true });
    fs.writeFileSync(path.join(dir, 'admin-panel/.env.local'), `SUPABASE_URL=${supabaseUrl}\nSUPABASE_SERVICE_ROLE_KEY=${serviceKey}\n`, { mode: 0o600 });
    for (const [name, sql] of Object.entries(files)) fs.writeFileSync(path.join(dir, `admin-panel/supabase/migrations/${name}.sql`), sql);
    const body = script.replace('D="$(find_dir "$INSTANCE")"', `D=${JSON.stringify(dir)}`);
    assert.notEqual(body, script, 'instance lookup missing');
    return await new Promise(resolve => execFile('bash', ['-c', body], (error, stdout, stderr) =>
      resolve({ code: error ? error.code : 0, output: stdout + stderr })));
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
}

async function withFakeRpc(registry, reply, callback) {
  const calls = [];
  const server = http.createServer(async (request, response) => {
    let body = '';
    for await (const chunk of request) body += chunk;
    if (request.url.endsWith('/get_migration_status')) return response.end(JSON.stringify(registry.map(version => ({ version }))));
    calls.push(JSON.parse(body));
    response.writeHead(reply.status || 200);
    response.end(reply.body);
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  try {
    return { ...(await callback(`http://127.0.0.1:${server.address().port}`)), calls };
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

test('treats a timestamp-only registry entry as applied', async () => {
  const result = await withFakeRpc(['20261114110001'], { body: '{"success":true}' }, url => runRunner(files, url, 'fixture'));
  assert.equal(result.code, 0, result.output);
  assert.ok(!result.calls[0].migration_sql.includes('SELECT 1;'));
  assert.match(result.output, /2 applied in one transaction, 1 already present/);
});

test('reports the failing migration and that nothing was applied', async () => {
  const body = JSON.stringify({ code: '42P01', message: `Migration ${second} failed: relation "x" does not exist` });
  const result = await withFakeRpc([], { status: 400, body }, url => runRunner(files, url, 'fixture'));
  assert.equal(result.code, 1);
  assert.match(result.output, /Migration 20261114110002_beta failed: relation "x" does not exist/);
  assert.match(result.output, /none of the 3 migrations were applied/);
});

test('treats a batch the database reports as already applied as a failure', async () => {
  const result = await withFakeRpc([], { body: '{"success":true,"skipped":true}' }, url => runRunner(files, url, 'fixture'));
  assert.equal(result.code, 1);
  assert.match(result.output, /registry changed during the update/);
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
NODE
