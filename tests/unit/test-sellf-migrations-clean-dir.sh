#!/bin/bash
# Sellf migrations: only the release's files, refused before any database write when ambiguous.
set -e
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export REPO_ROOT
node <<'NODE'
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const http = require('node:http');
const { execFile, execFileSync } = require('node:child_process');

const read = (file) => fs.readFileSync(path.join(process.env.REPO_ROOT, file), 'utf8');

async function applyMigrations(files, registry, env = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'sellf-migrations-'));
  const applied = [];
  const server = http.createServer(async (request, response) => {
    let body = '';
    for await (const chunk of request) body += chunk;
    if (request.url.endsWith('/get_migration_status')) {
      return response.end(typeof registry === 'string' ? registry : JSON.stringify(registry.map(version => ({ version }))));
    }
    applied.push(JSON.parse(body).migration_version);
    response.end('{"success":true}');
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  try {
    fs.mkdirSync(path.join(dir, 'admin-panel/supabase/migrations'), { recursive: true });
    fs.writeFileSync(path.join(dir, 'admin-panel/.env.local'),
      `SUPABASE_URL=http://127.0.0.1:${server.address().port}\nSUPABASE_SERVICE_ROLE_KEY=fixture\n`);
    for (const name of files) fs.writeFileSync(path.join(dir, `admin-panel/supabase/migrations/${name}.sql`), 'SELECT 1;');
    const script = read('apps/sellf/apply-migrations.sh');
    const body = script.replace('D="$(find_dir "$INSTANCE")"', `D=${JSON.stringify(dir)}`);
    assert.notEqual(body, script, 'instance lookup missing');
    const result = await new Promise(resolve => execFile('bash', ['-c', body], { env: { ...process.env, ...env } },
      (error, stdout, stderr) => resolve({ code: error ? error.code : 0, output: stdout + stderr })));
    return { ...result, applied };
  } finally {
    server.close();
    fs.rmSync(dir, { recursive: true, force: true });
  }
}

const core = '20261110235900_release_2026_11_0_storefront_core';
const templates = '20261110235901_release_2026_11_0_storefront_templates';

test('applies only migrations missing from the registry', async () => {
  const result = await applyMigrations([core, templates], [core]);
  assert.equal(result.code, 0, result.output);
  assert.deepEqual(result.applied, [templates]);
});

test('stops before any database write when a timestamp repeats', async () => {
  const result = await applyMigrations([core, templates, '20261110235901_release_2026_11_0_pricing'], []);
  assert.equal(result.code, 1);
  assert.deepEqual(result.applied, []);
  assert.match(result.output, /Migration timestamp 20261110235901 is used by more than one file in this release\. Database untouched\./);
});

test('stops before any database write when the registry names a timestamp differently', async () => {
  const result = await applyMigrations([core, templates], ['20261110235901_release_2026_11_0_pricing']);
  assert.equal(result.code, 1);
  assert.deepEqual(result.applied, []);
  assert.match(result.output, /Migration 20261110235901 is recorded in the database as release_2026_11_0_pricing, but this release names it release_2026_11_0_storefront_templates\. Database untouched; restore the database from the backup taken before the failed upgrade\./);
});

test('refuses a status response that is not a list of versions before any database write', async () => {
  for (const status of ['{}', 'null', '[{"version":1}]', '["x"]']) {
    const result = await applyMigrations([core, templates], status);
    assert.equal(result.code, 1, status);
    assert.deepEqual(result.applied, [], status);
    assert.match(result.output, /Migration status response is invalid\. Database untouched\./, status);
  }
});

test('check-only mode validates a release directory without writing', async () => {
  const release = fs.mkdtempSync(path.join(os.tmpdir(), 'sellf-release-migrations-'));
  try {
    fs.writeFileSync(path.join(release, `${templates}.sql`), 'SELECT 1;');
    const clean = await applyMigrations([], [], { CHECK_ONLY: '1', SELLF_MIGRATIONS_DIR: release });
    assert.equal(clean.code, 0, clean.output);
    assert.deepEqual(clean.applied, []);
    const conflict = await applyMigrations([], ['20261110235901_release_2026_11_0_pricing'], { CHECK_ONLY: '1', SELLF_MIGRATIONS_DIR: release });
    assert.equal(conflict.code, 1);
    assert.deepEqual(conflict.applied, []);
    assert.match(conflict.output, /recorded in the database as release_2026_11_0_pricing/);
  } finally { fs.rmSync(release, { recursive: true, force: true }); }
});

test('legacy update checks the release migrations before stopping the application', () => {
  const script = read('apps/sellf/update.sh');
  const block = script.slice(script.indexOf('# ----- SELLF MIGRATION CHECK START -----'), script.indexOf('# ----- SELLF MIGRATION CHECK END -----'));
  assert.ok(block.length > 0, 'migration check block missing');
  assert.ok(script.indexOf('# ----- SELLF MIGRATION CHECK END -----') < script.indexOf('pm2 stop $PM2_NAME'), 'check must run before the stop');
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'sellf-migration-check-'));
  try {
    const run = (code) => {
      fs.writeFileSync(path.join(dir, 'check.sh'), `printf '%s %s\\n' "$CHECK_ONLY" "$SELLF_MIGRATIONS_DIR" > "${dir}/called"; exit ${code}\n`);
      try {
        execFileSync('bash', ['-euc', block + '\necho continued'], { encoding: 'utf8', stdio: 'pipe', env: {
          ...process.env, RESTART_ONLY: 'false', TEMP_DIR: dir, SELLF_MIGRATION_CHECK: path.join(dir, 'check.sh'), INSTANCE: 'x',
        } });
        return 0;
      } catch (error) { return error.status; }
    };
    assert.equal(run(1), 1);
    assert.equal(fs.readFileSync(path.join(dir, 'called'), 'utf8'), `1 ${dir}/supabase/migrations\n`);
    assert.equal(run(0), 0);
    assert.equal(run(3), 0);
  } finally { fs.rmSync(dir, { recursive: true, force: true }); }
});

test('deploy stops when the update migration step fails', () => {
  const deploy = read('local/deploy.sh');
  const call = deploy.split('\n').find(line => line.includes('"$REPO_ROOT/local/setup-supabase-migrations.sh"') && line.includes('_MIG_INSTANCE'));
  assert.ok(call, 'update migration call missing');
  assert.doesNotMatch(call, /\|\|\s*true/);
  assert.match(deploy, /SELLF_MIGRATION_CHECK=/);
});

test('legacy update replaces the migration directory instead of merging it', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'sellf-migration-dir-'));
  try {
    fs.mkdirSync(path.join(dir, 'release/supabase/migrations'), { recursive: true });
    fs.mkdirSync(path.join(dir, 'install/admin-panel/supabase/migrations'), { recursive: true });
    fs.writeFileSync(path.join(dir, `release/supabase/migrations/${templates}.sql`), 'SELECT 1;');
    fs.writeFileSync(path.join(dir, 'install/admin-panel/supabase/migrations/20261110235901_release_2026_11_0_pricing.sql'), 'SELECT 1;');
    const script = read('apps/sellf/update.sh');
    const block = script.slice(script.indexOf('    # Replace the migration directory'), script.indexOf('    echo -e', script.indexOf('    # Replace the migration directory')));
    assert.ok(block.length > 0, 'migration directory block missing');
    execFileSync('bash', ['-euc', block], { env: { ...process.env, TEMP_DIR: path.join(dir, 'release'), INSTALL_DIR: path.join(dir, 'install') } });
    assert.deepEqual(fs.readdirSync(path.join(dir, 'install/admin-panel/supabase/migrations')), [`${templates}.sql`]);
  } finally { fs.rmSync(dir, { recursive: true, force: true }); }
});
NODE
