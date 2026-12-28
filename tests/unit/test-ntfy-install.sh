#!/bin/bash

# Unit tests for apps/ntfy/install.sh
# Default install keeps the single instance with the ntfy.sh upstream (phone push);
# NTFY_INSTANCE gives a separate stack/container, NTFY_UPSTREAM=none drops the upstream
# so a test server never spends the production server's ntfy.sh daily allowance.

set -e

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$TESTS_DIR/../.." && pwd)"
INSTALL_SH="$REPO_ROOT/apps/ntfy/install.sh"

source "$TESTS_DIR/test-runner.sh"

setup() {
    rm -f /tmp/app_stack_dir # a global file: clear what an earlier run left
    TEST_TMPDIR=$(mktemp -d)
    export STACKPILOT_STACK_MARKER="$TEST_TMPDIR/app_stack_dir"
    MOCK_BIN="$TEST_TMPDIR/bin"
    mkdir -p "$MOCK_BIN"
    printf '#!/bin/bash\n"$@"\n' > "$MOCK_BIN/sudo"
    cat > "$MOCK_BIN/docker" << 'EOF'
#!/bin/bash
if [ "$1" = "compose" ] && [ "$2" = "ps" ]; then printf '{"State":"running"}\n'; fi
exit 0
EOF
    printf '#!/bin/bash\nexit 0\n' > "$MOCK_BIN/sleep"
    chmod +x "$MOCK_BIN"/*
    export PATH="$MOCK_BIN:$PATH"
}

teardown() {
    [ -n "$TEST_TMPDIR" ] && rm -rf "$TEST_TMPDIR"
}

run_install() {
    eval "$1 STACKS_DIR='$TEST_TMPDIR/stacks' DOMAIN='n.example.com' bash '$INSTALL_SH'" 2>&1
}

test_default_install_keeps_single_stack_and_upstream() {
    run_install "" > /dev/null
    local content
    content=$(cat "$TEST_TMPDIR/stacks/ntfy/docker-compose.yaml")
    assert_contains "$content" "NTFY_UPSTREAM_BASE_URL=https://ntfy.sh" "default keeps the ntfy.sh upstream"
    assert_eq "missing" "$(test -f "$STACKPILOT_STACK_MARKER" && echo present || echo missing)" "default writes no stack-dir marker"
}

test_instance_gets_own_stack_and_marker() {
    run_install "NTFY_INSTANCE=test" > /dev/null
    assert_eq "exists" "$(test -f "$TEST_TMPDIR/stacks/ntfy-test/docker-compose.yaml" && echo exists)" "instance stack dir"
    assert_eq "missing" "$(test -e "$TEST_TMPDIR/stacks/ntfy" && echo present || echo missing)" "default stack untouched"
    assert_eq "$TEST_TMPDIR/stacks/ntfy-test" "$(cat "$STACKPILOT_STACK_MARKER")" "stack-dir marker for deploy.sh"
}

test_upstream_none_drops_upstream() {
    run_install "NTFY_INSTANCE=test NTFY_UPSTREAM=none" > /dev/null
    local content
    content=$(cat "$TEST_TMPDIR/stacks/ntfy-test/docker-compose.yaml")
    assert_eq "0" "$(grep -c 'NTFY_UPSTREAM_BASE_URL' <<< "$content" || true)" "no upstream line"
    assert_contains "$content" "NTFY_AUTH_DEFAULT_ACCESS=deny-all" "auth stays deny-all"
}

test_invalid_instance_name_is_rejected() {
    set +e
    output=$(run_install "NTFY_INSTANCE='../x'")
    rc=$?
    set -e
    assert_eq "1" "$rc" "invalid instance name fails (output: ${output:0:120})"
}

run_tests "$0"
