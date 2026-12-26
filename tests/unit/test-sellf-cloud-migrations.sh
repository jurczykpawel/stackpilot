#!/bin/bash

set -e

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$TESTS_DIR/../.." && pwd)"
source "$TESTS_DIR/test-runner.sh"

setup() {
    TEST_TMPDIR=$(mktemp -d)
    mkdir -p "$TEST_TMPDIR/bin" "$TEST_TMPDIR/home"
    CALLS="$TEST_TMPDIR/calls"
    : > "$CALLS"
    export CALLS
    unset SELLF_ADMIN_EMAIL
}

teardown() {
    rm -rf "$TEST_TMPDIR"
}

# stub NAME [BODY] — a command that logs its arguments, then runs BODY
stub() {
    printf '#!/bin/bash\necho "%s $*" >> "$CALLS"\n%s\n' "$1" "${2:-exit 0}" > "$TEST_TMPDIR/bin/$1"
    chmod +x "$TEST_TMPDIR/bin/$1"
}

# run_stubbed COMMAND... — sets OUT and RC
run_stubbed() {
    OUT=$(HOME="$TEST_TMPDIR/home" PATH="$TEST_TMPDIR/bin:$PATH" TOOLBOX_LANG=pl "$@" 2>&1 < /dev/null) && RC=0 || RC=$?
}

cloud_stubs() {
    mkdir -p "$TEST_TMPDIR/repo/admin-panel" "$TEST_TMPDIR/repo/supabase/migrations"
    touch "$TEST_TMPDIR/repo/admin-panel/package.json" "$TEST_TMPDIR/repo/netlify.toml"
    stub sleep
    stub ssh 'exit 1'
    stub stripe 'case "$1" in config) echo "test_mode_api_key = x" ;; *) echo "{\"id\":\"we_1\",\"secret\":\"whsec_1\"}" ;; esac'
    stub supabase 'case "$2" in
        push|--project-ref) if [ "$1" = "$FAIL_STAGE" ]; then echo "private-value" >&2; exit 2; fi ;;
        list) echo "x | abcdefghijklmnopqrst | refrefref | shop" ;;
        api-keys) printf "   anon | a\n   service_role | s\n" ;;
    esac'
    stub vercel 'if [ "$1" = link ]; then mkdir -p .vercel; echo "{\"projectId\":\"p\",\"orgId\":\"t\"}" > .vercel/project.json; fi
        echo "https://shop.vercel.app"'
    mkdir -p "$TEST_TMPDIR/home/.local/share/com.vercel.cli"
    echo '{"token":"t"}' > "$TEST_TMPDIR/home/.local/share/com.vercel.cli/auth.json"
    stub netlify 'case "$1" in
        sites:create) echo "Project ID: 11111111-1111-1111-1111-111111111111"; echo "URL: https://shop.netlify.app" ;;
        api) echo "[{\"slug\":\"me\"}]" ;;
    esac'
    stub curl 'echo "{\"uuid\":\"u\",\"domains\":\"https://shop.example.com\",\"status\":\"running:healthy\"}"'
}

run_cloud() {
    local script="$1"
    shift
    cloud_stubs
    run_stubbed bash "$REPO_ROOT/apps/sellf/$script" --project-name shop --repo-path "$TEST_TMPDIR/repo" \
        --stripe-sk sk_test_x --stripe-pk pk_test_x "$@"
}

VERCEL_ARGS=(--skip-supabase --supabase-url https://x.supabase.co --supabase-anon a --supabase-svc s --supabase-ref r --db-password p)
COOLIFY_CLOUD_ARGS=(--coolify-cloud --coolify-token t --server-uuid u "${VERCEL_ARGS[@]}")

check_install() {
    local platform=$1 stage=$2 pattern first push
    local args=()
    case "$platform" in
        vercel) pattern='^vercel --prod' ;;
        netlify) pattern='^netlify deploy' ;;
        coolify) pattern='/deploy?uuid='; args=(--coolify-cloud --coolify-token t --server-uuid u) ;;
    esac
    FAIL_STAGE="$stage" run_cloud "install-$platform.sh" "${args[@]}"
    first=$(grep -n "$pattern" "$CALLS" | head -1 | cut -d: -f1)
    push=$(grep -n '^supabase db push' "$CALLS" | cut -d: -f1)
    if [ "$stage" = success ]; then
        assert_eq 0 "$RC"
        assert_true test "$push" -lt "$first"
    else
        assert_true test "$RC" -ne 0
        assert_eq "" "$first" "no deploy after $stage failure"
        assert_not_contains "$OUT" private-value
        assert_contains "$OUT" "supabase $stage"
    fi
}

test_vercel_success() { check_install vercel success; }
test_vercel_push_failure() { check_install vercel db; }
test_vercel_link_failure() { check_install vercel link; }
test_netlify_success() { check_install netlify success; }
test_netlify_push_failure() { check_install netlify db; }
test_netlify_link_failure() { check_install netlify link; }
test_coolify_success() { check_install coolify success; }
test_coolify_push_failure() { check_install coolify db; }
test_coolify_link_failure() { check_install coolify link; }

test_vercel_reuse_still_migrates() {
    run_cloud install-vercel.sh "${VERCEL_ARGS[@]}"
    assert_eq 0 "$RC"
    assert_contains "$(cat "$CALLS")" "supabase db push"
}

test_coolify_reuse_skips_migrations() {
    run_cloud install-coolify.sh "${COOLIFY_CLOUD_ARGS[@]}"
    assert_eq 0 "$RC"
    assert_contains "$OUT" "Skipping db push"
    assert_not_contains "$(cat "$CALLS")" "supabase "
}

test_netlify_rejects_skip() {
    run_cloud install-netlify.sh --skip-supabase
    assert_eq 1 "$RC"
    assert_contains "$OUT" "Unknown flag: --skip-supabase"
}

run_tests "$0"
