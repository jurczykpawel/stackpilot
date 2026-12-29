#!/bin/bash

# deploy.sh --dry-run lists the variables the installer gets, without their values.
# No network and no servers: ssh, scp and docker are stubs.

set -e

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$TESTS_DIR/../.." && pwd)"
source "$TESTS_DIR/test-runner.sh"

setup() {
    TEST_TMPDIR=$(mktemp -d)
    mkdir -p "$TEST_TMPDIR/bin" "$TEST_TMPDIR/home/.config/cloudflare"
    CALLS="$TEST_TMPDIR/calls"
    : > "$CALLS"
    export CALLS
    stub ssh 'if [ "$1" = "-G" ]; then echo "hostname mock.example.com"; echo "user root"; else echo 4000; fi'
    stub scp
    stub docker
    stub ss
    stub curl 'exit 1'
}

stub() {
    printf '#!/bin/bash\necho "%s $*" >> "$CALLS"\n%s\n' "$1" "${2:-exit 0}" > "$TEST_TMPDIR/bin/$1"
    chmod +x "$TEST_TMPDIR/bin/$1"
}

# deploy ROOT [VAR=VALUE...] -- ARGS... — sets OUT (stdout and stderr) and RC
deploy() {
    local root="$1" vars=()
    shift
    while [ "$1" != "--" ]; do vars+=("$1"); shift; done
    shift
    OUT=$(env HOME="$TEST_TMPDIR/home" PATH="$TEST_TMPDIR/bin:$PATH" TOOLBOX_LANG=en TOOLBOX_PROVIDER=generic \
        ${vars[@]+"${vars[@]}"} bash "$root/local/deploy.sh" "$@" --ssh=mock --yes 2>&1 < /dev/null) && RC=0 || RC=$?
}

# A copy of the repo that believes it runs on the server, or on your computer
repo_copy() {
    mkdir -p "$TEST_TMPDIR/repo"
    cp -R "$REPO_ROOT/local" "$REPO_ROOT/lib" "$REPO_ROOT/locale" "$REPO_ROOT/apps" "$REPO_ROOT/system" "$TEST_TMPDIR/repo/"
    echo "_ON_SERVER=$1" >> "$TEST_TMPDIR/repo/lib/server-exec.sh"
}

assert_hidden() {
    local secret
    for secret in "$@"; do
        assert_not_contains "$OUT" "$secret" "value on screen"
    done
}

sellf_preview() {
    echo "CLOUDFLARE_TURNSTILE_SITE_KEY=zzsite81x CLOUDFLARE_TURNSTILE_SECRET_KEY=zzturn92x" \
        | tr ' ' '\n' > "$TEST_TMPDIR/home/.config/cloudflare/turnstile_keys_shop.example.com"
    deploy "$1" SUPABASE_URL=https://zzurl13x.supabase.co SUPABASE_ANON_KEY=zzanon24x SUPABASE_SERVICE_KEY=zzserv35x \
        STRIPE_PK=pk_zzpub46x STRIPE_SK=sk_zzsec57x STRIPE_WEBHOOK_SECRET=whsec_zzhook68x \
        -- sellf --domain-type=caddy --domain=shop.example.com --admin-email=zzadmin@example.com --dry-run
}

SELLF_SECRETS=(zzanon24x zzserv35x pk_zzpub46x sk_zzsec57x whsec_zzhook68x zzsite81x zzturn92x zzadmin@example.com)

test_preview_lists_names_without_values() {
    repo_copy false
    sellf_preview "$TEST_TMPDIR/repo"
    assert_eq "0" "$RC"
    local name line
    line=$(grep -a 'ssh -t mock' <<< "$OUT")
    for name in SUPABASE_URL SUPABASE_ANON_KEY SUPABASE_SERVICE_KEY STRIPE_PK STRIPE_SK STRIPE_WEBHOOK_SECRET \
        CLOUDFLARE_TURNSTILE_SITE_KEY CLOUDFLARE_TURNSTILE_SECRET_KEY SELLF_ADMIN_EMAIL DOMAIN_TYPE RUNTIME; do
        assert_contains "$line" " $name" "$name listed"
    done
    assert_contains "$line" "DEPLOY_SSH_ALIAS='mock'"
    assert_contains "$line" "DOMAIN='shop.example.com'"
    assert_hidden "${SELLF_SECRETS[@]}"
}

test_preview_hides_database_password() {
    repo_copy false
    deploy "$TEST_TMPDIR/repo" -- n8n --db-source=custom --db-host=db.example.com --db-name=n8n \
        --db-user=zzuser14x --db-pass=zzdbpass25x --domain-type=local --dry-run
    assert_eq "0" "$RC"
    assert_contains "$OUT" " DB_PASS"
    assert_contains "$OUT" " DB_USER"
    assert_hidden zzdbpass25x zzuser14x
}

test_preview_survives_quotes_and_newlines_in_values() {
    repo_copy false
    local tricky=$'zzaaa1x\' zzbbb2x=zzccc3x INNE=\'zzddd4x\'\nzzeee5x zzfff6x'
    deploy "$TEST_TMPDIR/repo" "REPO_PASS=$tricky" "CONTAINER_CONFIG=$tricky" "S3_SECRET_KEY=$tricky" \
        "REDIS_PASS=$tricky" -- wordpress --db-source=custom --db-host=db.example.com --db-name=wp \
        --db-user=wp "--db-pass=$tricky" --domain-type=local --dry-run
    assert_eq "0" "$RC"
    local name
    for name in REPO_PASS CONTAINER_CONFIG S3_SECRET_KEY REDIS_PASS DB_PASS; do
        assert_contains "$OUT" " $name"
    done
    assert_hidden zzaaa1x zzbbb2x zzccc3x zzddd4x zzeee5x zzfff6x INNE
}

test_preview_on_the_server_hides_values_too() {
    repo_copy true
    sellf_preview "$TEST_TMPDIR/repo"
    assert_eq "0" "$RC"
    local line
    line=$(grep -a 'env: DEPLOY_SSH_ALIAS' <<< "$OUT")
    assert_contains "$line" " STRIPE_SK"
    assert_contains "$line" "DOMAIN='shop.example.com'"
    assert_hidden "${SELLF_SECRETS[@]}"
}

test_every_passed_variable_is_in_the_preview_list() {
    local name list
    list=" $(sed -n '/^PREVIEW_NAMES="/,/"$/p' "$REPO_ROOT/local/deploy.sh" | tr '\n"=' '   ') "
    for name in $(sed '/^# Dry-run mode/q' "$REPO_ROOT/local/deploy.sh" | grep -E '(DB_ENV_VARS|EXTRA_ENV)="' \
        | grep -oE "[A-Z][A-Z0-9_]*=['\$]" | sed 's/=.$//' | grep -vxE 'DB_ENV_VARS|EXTRA_ENV' | sort -u); do
        assert_contains "$list" " $name " "$name is passed but not listed"
    done
}

test_real_deploy_still_passes_values() {
    repo_copy false
    deploy "$TEST_TMPDIR/repo" REPO_PASS=zzrepo36x -- n8n --db-source=custom --db-host=db.example.com \
        --db-name=n8n --db-user=zzuser14x --db-pass=zzdbpass25x --domain-type=local
    local sent
    sent=$(grep -a '^ssh -t mock export' "$CALLS")
    assert_contains "$sent" "DB_PASS='zzdbpass25x'"
    assert_contains "$sent" "DB_USER='zzuser14x'"
    assert_contains "$sent" "REPO_PASS='zzrepo36x'"
}

run_tests "$0"
