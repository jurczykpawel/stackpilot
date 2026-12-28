#!/bin/bash

# StackPilot - Sellf DB migrations (runs ON the server)
# Author: Paweł (Lazy Engineer)
#
# Applies pending Sellf migrations to the instance's OWN Supabase project using
# the instance's SUPABASE_SERVICE_ROLE_KEY together with Sellf's apply_migration
# RPC (created by migration 20260303_migration_rpc.sql). All pending files go in
# one RPC call, i.e. one transaction: a failing file leaves the database as it was. The service-role key is
# read from the instance's .env.local and NEVER leaves the server — no global
# Personal Access Token, no global PROJECT_REF, always the correct project.
#
# This is invoked by local/setup-supabase-migrations.sh, which ships it here and
# runs it via server_exec. It can also be run directly on a server.
#
# Exit codes:
#   0  - migrations applied (or already up to date)
#   1  - hard error (bad config, a migration failed, auth error)
#   3  - apply_migration RPC not present yet (fresh DB) -> caller should bootstrap
#   4  - migration result unknown: the request was sent and the registry read
#        afterwards is unreadable, malformed or shows only some versions
#
# Env:
#   INSTANCE - instance name -> /opt/stacks/sellf-<INSTANCE> (otherwise require a unique installation)
#
# Requires on the server: python3, curl.

find_dir() {
  local name="$1" dir found=""
  for dir in /opt/stacks/sellf /opt/stacks/sellf-* /root/sellf /root/sellf-*; do
    [ -d "$dir/admin-panel" ] || continue
    [ -z "$name" ] || [ "${dir##*/}" = "sellf-$name" ] || continue
    if [ -n "$found" ]; then
      echo "Ambiguous Sellf installation. Specify --instance or --domain." >&2
      return 1
    fi
    found="$dir"
  done
  if [ -z "$found" ]; then
    echo "No Sellf installation found for ${name:-the requested instance}" >&2
    return 1
  fi
  echo "$found"
}

# The standalone runner is also the source of the lookup used over SSH.
sellf_remote_dir() {
  local name="$1"
  [[ $name =~ ^[a-zA-Z0-9._-]*$ ]] || { echo "Invalid Sellf instance" >&2; return 1; }
  server_exec "$(declare -f find_dir)
find_dir '$name'"
}

if [ -n "${BASH_SOURCE[0]:-}" ] && [ "${BASH_SOURCE[0]}" != "$0" ]; then return 0; fi

set -euo pipefail

INSTANCE="${INSTANCE:-}"

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'

# ---------------------------------------------------------------------------
# 1. Locate the instance directory
# ---------------------------------------------------------------------------
D="$(find_dir "$INSTANCE")"
if [ -z "$D" ] || [ ! -d "$D" ]; then
  echo -e "${RED}❌ No Sellf instance directory found (looked for sellf-${INSTANCE:-*})${NC}" >&2
  exit 1
fi

ENV_FILE="$D/admin-panel/.env.local"
# SELLF_MIGRATIONS_DIR + CHECK_ONLY=1 checks a release's migrations before update.sh
# installs them; nothing is written in that mode.
MIG_DIR="${SELLF_MIGRATIONS_DIR:-$D/admin-panel/supabase/migrations}"

if [ ! -f "$ENV_FILE" ]; then
  echo -e "${RED}❌ Missing $ENV_FILE${NC}" >&2
  exit 1
fi
if [ ! -d "$MIG_DIR" ]; then
  echo -e "${YELLOW}⚠️  No migrations directory at $MIG_DIR — nothing to apply${NC}"
  exit 0
fi

# ---------------------------------------------------------------------------
# 2. Read connection details from the instance's own .env.local
# ---------------------------------------------------------------------------
SUPABASE_URL="$(grep -E '^SUPABASE_URL=' "$ENV_FILE" | head -1 | cut -d= -f2-)"
SERVICE_KEY="$(grep -E '^SUPABASE_SERVICE_ROLE_KEY=' "$ENV_FILE" | head -1 | cut -d= -f2-)"
SUPABASE_URL="${SUPABASE_URL%\"}"; SUPABASE_URL="${SUPABASE_URL#\"}"
SERVICE_KEY="${SERVICE_KEY%\"}"; SERVICE_KEY="${SERVICE_KEY#\"}"

if [ -z "$SUPABASE_URL" ] || [ -z "$SERVICE_KEY" ]; then
  echo -e "${RED}❌ SUPABASE_URL / SUPABASE_SERVICE_ROLE_KEY not set in $ENV_FILE${NC}" >&2
  exit 1
fi
command -v python3 >/dev/null 2>&1 || { echo -e "${RED}❌ python3 is required on the server${NC}" >&2; exit 1; }
command -v curl    >/dev/null 2>&1 || { echo -e "${RED}❌ curl is required on the server${NC}" >&2; exit 1; }

PROJECT="$(printf '%s' "$SUPABASE_URL" | sed -E 's#^https?://([^./]+).*#\1#')"
echo -e "${BLUE}🗄️  Sellf migrations${NC} → instance '$(basename "$D")' (project: ${PROJECT})"

# The service-role key is never a process argument (other local users can read
# /proc/<pid>/cmdline): curl reads the headers from a file only this user can
# read, written by the printf builtin; python3 gets the key through its environment.
RPC_HEADERS_DIR="$(mktemp -d)"
trap 'rm -rf "$RPC_HEADERS_DIR"' EXIT
(umask 077; printf 'apikey: %s\nAuthorization: Bearer %s\nContent-Type: application/json\n' \
  "$SERVICE_KEY" "$SERVICE_KEY" > "$RPC_HEADERS_DIR/headers")

rpc() {
  # rpc <name> <json-body-file-or-inline> -> prints "<http_code>\n<body>"
  local name="$1" data="$2"
  curl -sS -o /tmp/.sp-rpc-body."$$" -w '%{http_code}' \
    -X POST "${SUPABASE_URL%/}/rest/v1/rpc/${name}" \
    -H "@$RPC_HEADERS_DIR/headers" --data "$data"
}

# ---------------------------------------------------------------------------
# 3. Which migrations are already applied? (get_migration_status RPC)
# ---------------------------------------------------------------------------
STATUS_CODE="$(rpc get_migration_status '{}' || true)"
STATUS_BODY="$(cat /tmp/.sp-rpc-body."$$" 2>/dev/null || true)"
rm -f /tmp/.sp-rpc-body."$$"

case "$STATUS_CODE" in
  200) : ;;  # ok
  404)
    echo -e "${YELLOW}ℹ️  apply_migration RPC not present yet (fresh database).${NC}"
    exit 3 ;;
  *)
    echo -e "${RED}❌ get_migration_status RPC failed (HTTP ${STATUS_CODE:-???})${NC}" >&2
    echo "   $STATUS_BODY" | head -1 >&2
    # PostgREST reports a missing function as 404, but some setups answer 400/PGRST202.
    if grep -q 'PGRST202\|Could not find the function' <<< "$STATUS_BODY"; then
      echo -e "${YELLOW}ℹ️  Treating as fresh database (RPC missing).${NC}"
      exit 3
    fi
    exit 1 ;;
esac

# ---------------------------------------------------------------------------
# 4. Refuse an ambiguous migration set before any database write
# ---------------------------------------------------------------------------
if ! problem="$(python3 - "$MIG_DIR" "$STATUS_BODY" <<'PY'
import json, os, sys
directory, status = sys.argv[1:3]
try:
    entries = json.loads(status)
except ValueError:
    entries = None
if not isinstance(entries, list) or not all(isinstance(e, dict) and isinstance(e.get('version'), str) for e in entries):
    print('Migration status response is invalid. Database untouched.')
    sys.exit(1)
release = {}
for name in sorted(f[:-4] for f in os.listdir(directory) if f.endswith('.sql')):
    ts, _, rest = name.partition('_')
    if ts in release:
        print('Migration timestamp %s is used by more than one file in this release. Database untouched.' % ts)
        sys.exit(1)
    release[ts] = rest
for entry in entries:
    ts, _, recorded = entry['version'].partition('_')
    if recorded and ts in release and release[ts] != recorded:
        print('Migration %s is recorded in the database as %s, but this release names it %s. '
              'Database untouched; restore the database from the backup taken before the failed upgrade.'
              % (ts, recorded, release[ts]))
        sys.exit(1)
PY
)"; then
  echo -e "${RED}❌ ${problem:-Could not check the migration set. Database untouched.}${NC}" >&2
  exit 1
fi
if [ "${CHECK_ONLY:-}" = 1 ]; then
  echo -e "${GREEN}✅ Release migrations checked${NC} — database untouched"
  exit 0
fi

# ---------------------------------------------------------------------------
# 5. Apply all pending migrations in ONE apply_migration call (one transaction)
# ---------------------------------------------------------------------------
# An error in any file rolls back every file and every registry row. Each file
# runs in its own block so the error names it; the RPC records the last version
# and the batch records the others. Same format as Sellf's scripts/upgrade.sh.
set +e
SELLF_SERVICE_KEY="$SERVICE_KEY" python3 - "$MIG_DIR" "$STATUS_BODY" "$SUPABASE_URL" <<'PY'
import hashlib, json, os, re, secrets, socket, sys, time, urllib.request, urllib.error
directory, status, url = sys.argv[1:4]
key = os.environ['SELLF_SERVICE_KEY']
applied = {entry['version'].partition('_')[0] for entry in json.loads(status)}
release = sorted(f[:-4] for f in os.listdir(directory) if f.endswith('.sql'))
pending = [name for name in release if name.partition('_')[0] not in applied]
already = len(release) - len(pending)
if not pending:
    print('\033[0;32m✅ Database ready\033[0m — 0 applied in one transaction, %d already present' % already)
    sys.exit(0)
quote = 'sellf_' + secrets.token_hex(8)
parts = []
for name in pending:
    if not re.fullmatch(r'[0-9]{14}_[a-z0-9_]+', name):
        sys.stderr.write('Migration file name %s is not in the YYYYMMDDHHMMSS_name format; none of the %d migrations were applied.\n' % (name, len(pending)))
        sys.exit(1)
    sql = open(os.path.join(directory, name + '.sql'), encoding='utf-8').read()
    if '$' + quote in sql:
        sys.stderr.write('Migration %s contains the batch quote; retry.\n' % name)
        sys.exit(1)
    parts.append('DO $%s_block$\nBEGIN\nEXECUTE $%s_sql$\n%s\n$%s_sql$;\nEXCEPTION WHEN OTHERS THEN\n'
                 "  RAISE EXCEPTION 'Migration %% failed: %%', '%s', SQLERRM USING ERRCODE = SQLSTATE;\n"
                 'END\n$%s_block$;\n' % (quote, quote, sql, quote, name, quote))
    if name != pending[-1]:
        ts, _, label = name.partition('_')
        parts.append("INSERT INTO supabase_migrations.schema_migrations (version, name) VALUES ('%s', '%s');\n" % (ts, label))
batch = ''.join(parts)
body = json.dumps({
    "migration_version": pending[-1],
    "migration_sql": batch,
    "content_checksum": hashlib.sha256(batch.encode('utf-8')).hexdigest(),
}).encode('utf-8')
req = urllib.request.Request(
    url.rstrip('/') + "/rest/v1/rpc/apply_migration", data=body, method="POST",
    headers={"apikey": key, "Authorization": "Bearer " + key, "Content-Type": "application/json"})
def fail(reason):
    sys.stderr.write('\033[0;31m❌ %s\033[0m\n   The migrations ran in one transaction: none of the %d migrations were applied.\n' % (reason, len(pending)))
    sys.exit(1)
def registry_state():
    """all, none, (present, total) or None when the registry cannot be read.
    Only a list of entries with a timestamped version counts as a reading."""
    status_req = urllib.request.Request(
        url.rstrip('/') + "/rest/v1/rpc/get_migration_status", data=b'{}', method="POST",
        headers={"apikey": key, "Authorization": "Bearer " + key, "Content-Type": "application/json"})
    try:
        entries = json.loads(urllib.request.urlopen(status_req, timeout=60).read())
    except Exception:  # noqa: BLE001
        return None
    if not isinstance(entries, list) or not all(
            isinstance(e, dict) and isinstance(e.get('version'), str)
            and re.fullmatch(r'[0-9]{14}(_.+)?', e['version']) for e in entries):
        return None
    have = {entry['version'][:14] for entry in entries}
    present = sum(1 for name in pending if name.partition('_')[0] in have)
    return 'all' if present == len(pending) else 'none' if present == 0 else (present, len(pending))
def settle(reason):
    """Any answer to a request that was sent, error or not, may follow a COMMIT:
    only the registry tells whether the migrations are in the database."""
    state = registry_state()
    if state == 'none':
        time.sleep(float(os.environ.get('SELLF_MIGRATION_RECHECK_SECONDS', '15')))  # a cut-off request may still commit
        state = registry_state()
    if state == 'all':
        print('\033[1;33m⚠️  %s, but the registry shows all %d migrations applied\033[0m' % (reason, len(pending)))
        return
    if state == 'none':
        fail('%s; the migration registry shows none of them' % reason)
    where = 'could not be read' if state is None else 'shows %d of %d' % state
    sys.stderr.write('\033[0;31m❌ %s. The result is unknown: the migration registry %s migrations of this release.\033[0m\n'
                     '   Check supabase_migrations.schema_migrations for %s to %s before starting any version;\n'
                     '   if only some are present, restore the database from your latest backup.\n'
                     % (reason, where, pending[0][:14], pending[-1][:14]))
    sys.exit(4)
try:
    raw = urllib.request.urlopen(req, timeout=600).read().decode()
except urllib.error.HTTPError as e:
    text = e.read().decode(errors='replace')
    try:
        error = json.loads(text)
    except ValueError:
        error = None
    message = error.get('message') if isinstance(error, dict) and isinstance(error.get('message'), str) else text[:300]
    settle('Migration failed (HTTP %s): %s' % (e.code, message))
    raw = None
except urllib.error.URLError as e:
    if isinstance(e.reason, (ConnectionRefusedError, socket.gaierror)):
        fail('Migration request could not be sent: %s' % e.reason)
    settle('Migration request failed: %s' % e.reason)
    raw = None
except Exception as e:  # noqa: BLE001  (connection reset, timeout, incomplete read)
    settle('Migration request failed: %s' % e)
    raw = None
if raw is not None:
    try:
        result = json.loads(raw)
    except ValueError:
        result = None
    if not isinstance(result, dict) or not isinstance(result.get('success'), bool):
        settle('Invalid migration RPC response: %s' % raw[:300])
    elif not result['success']:
        settle('Migration failed: %s' % result.get('message', raw[:300]))
    elif result.get('skipped') is True:
        settle('The migration registry changed during the update')
for name in pending:
    print('  \033[0;32m✅\033[0m ' + name)
print('\033[0;32m✅ Database ready\033[0m — %d applied in one transaction, %d already present' % (len(pending), already))
PY
APPLY_EXIT=$?
set -e
case "$APPLY_EXIT" in
  0) exit 0 ;;
  4) echo -e "${RED}❌ Migration result unknown — do not start any version before checking the registry${NC}" >&2
     exit 4 ;;
esac
echo -e "${RED}❌ Migration failed — aborting${NC}" >&2
exit 1
