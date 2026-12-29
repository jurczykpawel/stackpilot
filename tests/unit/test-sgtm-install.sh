#!/bin/bash

# Unit tests for apps/sgtm/install.sh
# Tests validation logic (CONTAINER_CONFIG check) and compose file generation.
# Docker/sudo calls are mocked; STACK_DIR is overridden via env so no server is needed.

set -e

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$TESTS_DIR/../.." && pwd)"
INSTALL_SH="$REPO_ROOT/apps/sgtm/install.sh"

source "$TESTS_DIR/test-runner.sh"

# =============================================================================
# Helpers
# =============================================================================

MOCK_BIN=""
ORIGINAL_PATH="$PATH"

setup() {
    TEST_TMPDIR=$(mktemp -d)

    # Create mock bin directory
    MOCK_BIN="$TEST_TMPDIR/bin"
    mkdir -p "$MOCK_BIN"

    # Mock sudo: strip 'sudo' and run as current user
    cat > "$MOCK_BIN/sudo" << 'EOF'
#!/bin/bash
"$@"
EOF
    chmod +x "$MOCK_BIN/sudo"

    # Mock docker: succeed silently (compose up -d / ps)
    cat > "$MOCK_BIN/docker" << 'EOF'
#!/bin/bash
if [ "$1" = "compose" ] && [ "$2" = "ps" ]; then
    printf '{"Name":"sgtm","State":"running"}\n'
    exit 0
fi
exit 0
EOF
    chmod +x "$MOCK_BIN/docker"

    # Mock sleep: no-op for fast tests
    cat > "$MOCK_BIN/sleep" << 'EOF'
#!/bin/bash
exit 0
EOF
    chmod +x "$MOCK_BIN/sleep"

    cat > "$MOCK_BIN/curl" <<'EOF'
#!/bin/bash
printf '%s' "${CURL_STATUS:-200}"
EOF
    chmod +x "$MOCK_BIN/curl"
    printf 'source "%s/lib/health-check.sh"\n' "$REPO_ROOT" > "$TEST_TMPDIR/bash-env"
    export PATH="$MOCK_BIN:$ORIGINAL_PATH"
    export STACKPILOT_LIB="$REPO_ROOT/lib"
}

teardown() {
    PATH="$ORIGINAL_PATH"
    unset CONTAINER_CONFIG DOMAIN PORT STACK_DIR CURL_STATUS STACKPILOT_LIB SGTM_REPLACE_CONFIG
    if [ -n "$TEST_TMPDIR" ] && [ -d "$TEST_TMPDIR" ]; then
        rm -rf "$TEST_TMPDIR"
    fi
}

# Run install.sh with STACK_DIR redirected to TEST_TMPDIR so no /opt/stacks writes occur.
run_install() {
    local extra_env="${1:-}"
    local stack_dir="$TEST_TMPDIR/stacks/sgtm"
    mkdir -p "$stack_dir"
    eval "$extra_env BASH_ENV='$TEST_TMPDIR/bash-env' STACK_DIR='$stack_dir' bash '$INSTALL_SH'" 2>&1
}

compose_file() {
    echo "$TEST_TMPDIR/stacks/sgtm/docker-compose.yaml"
}

# =============================================================================
# Validation tests
# =============================================================================

test_fails_without_container_config() {
    set +e
    output=$(CONTAINER_CONFIG="" bash "$INSTALL_SH" 2>&1)
    rc=$?
    set -e
    assert_eq "1" "$rc" "exits 1 when CONTAINER_CONFIG is missing"
    assert_contains "$output" "CONTAINER_CONFIG" "error message mentions CONTAINER_CONFIG"
    assert_contains "$output" "GTM" "error message references GTM"
}

test_error_shows_example_command() {
    set +e
    output=$(CONTAINER_CONFIG="" bash "$INSTALL_SH" 2>&1)
    set -e
    assert_contains "$output" "deploy.sh sgtm" "error shows deploy.sh sgtm example"
}

test_default_port_is_8084() {
    assert_contains "$(grep 'PORT:-' "$INSTALL_SH")" "8084" "default port is 8084"
}

# =============================================================================
# Compose file generation tests
# =============================================================================

test_succeeds_with_container_config() {
    local fake_config="ZW52LCJodHRwczovL2V4YW1wbGUuY29tIl0="
    set +e
    output=$(run_install "CONTAINER_CONFIG='$fake_config'" 2>&1)
    rc=$?
    set -e
    assert_eq "0" "$rc" "exits 0 when CONTAINER_CONFIG is provided (output: ${output:0:200})"
    assert_contains "$output" 'HTTP 200' 'shared HTTP readiness helper is exercised'
}

test_compose_file_created() {
    local fake_config="ZW52LCJodHRwczovL2V4YW1wbGUuY29tIl0="
    run_install "CONTAINER_CONFIG='$fake_config'" > /dev/null 2>&1 || true
    local cf
    cf="$(compose_file)"
    assert_eq "exists" "$(test -f "$cf" && echo exists || echo missing)" "docker-compose.yaml created in STACK_DIR"
}

test_compose_contains_sgtm_image() {
    local fake_config="ZW52LCJodHRwczovL2V4YW1wbGUuY29tIl0="
    run_install "CONTAINER_CONFIG='$fake_config'" > /dev/null 2>&1 || true
    local content
    content=$(cat "$(compose_file)" 2>/dev/null || echo "")
    assert_contains "$content" "gtm-cloud-image" "compose uses Google sGTM image"
}

test_compose_refers_to_env_file() {
    local fake_config="ZW52LCJodHRwczovL2V4YW1wbGUuY29tIl0="
    run_install "CONTAINER_CONFIG='$fake_config'" > /dev/null 2>&1 || true
    local content
    content=$(cat "$(compose_file)" 2>/dev/null || echo "")
    assert_contains "$content" "env_file" "compose reads the .env file"
    assert_not_contains "$content" "$fake_config" "compose does not hold CONTAINER_CONFIG"
}

test_compose_healthcheck_runs_image_checker() {
    run_install "CONTAINER_CONFIG='example-config'" > /dev/null 2>&1 || true
    assert_contains "$(cat "$(compose_file)" 2>/dev/null)" \
        'test: ["CMD", "/nodejs/bin/node", "/app/health_checker_bin.js"]' "healthcheck uses the checker shipped in the image"
}

# =============================================================================
# Where the configuration lives
# =============================================================================

env_file() { echo "$TEST_TMPDIR/stacks/sgtm/.env"; }
file_mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }

# The compose file written by earlier versions of this installer
old_compose() {
    mkdir -p "$TEST_TMPDIR/stacks/sgtm"
    printf 'services:\n  sgtm:\n    environment:\n      - CONTAINER_CONFIG=%s\n' "$1" > "$(compose_file)"
}

test_config_lives_in_env_file_600() {
    run_install "CONTAINER_CONFIG='Y29uZmlnLWE='" > /dev/null 2>&1
    assert_eq "CONTAINER_CONFIG=Y29uZmlnLWE=" "$(cat "$(env_file)" 2>/dev/null)" ".env holds the value"
    assert_eq "600" "$(file_mode "$(env_file)")" ".env is readable by its owner only"
}

test_other_config_is_refused() {
    local output code=0
    run_install "CONTAINER_CONFIG='Y29uZmlnLWE='" > /dev/null 2>&1
    output=$(run_install "CONTAINER_CONFIG='Y29uZmlnLWI='") || code=$?
    assert_eq 1 "$code" "another configuration is refused"
    assert_contains "$output" "SGTM_REPLACE_CONFIG=yes" "says how to confirm"
    assert_not_contains "$output" "Y29uZmlnLW" "prints neither value"
    assert_eq "CONTAINER_CONFIG=Y29uZmlnLWE=" "$(cat "$(env_file)")" "the running configuration stays"
    code=0
    run_install "SGTM_REPLACE_CONFIG=yes CONTAINER_CONFIG='Y29uZmlnLWI='" > /dev/null 2>&1 || code=$?
    assert_eq 0 "$code" "confirmed replacement succeeds"
    assert_eq "CONTAINER_CONFIG=Y29uZmlnLWI=" "$(cat "$(env_file)")" "the new configuration is stored"
}

test_same_config_reinstalls() {
    local code=0
    run_install "CONTAINER_CONFIG='Y29uZmlnLWE='" > /dev/null 2>&1
    run_install "CONTAINER_CONFIG='Y29uZmlnLWE='" > /dev/null 2>&1 || code=$?
    assert_eq 0 "$code" "same configuration needs no confirmation"
    assert_eq "CONTAINER_CONFIG=Y29uZmlnLWE=" "$(cat "$(env_file)" 2>/dev/null)" "value stays in .env"
}

test_old_compose_moves_to_env() {
    local code=0
    old_compose "Y29uZmlnLWE="
    run_install "CONTAINER_CONFIG='Y29uZmlnLWI='" > /dev/null 2>&1 || code=$?
    assert_eq 1 "$code" "another configuration in an old compose file is refused"
    assert_contains "$(cat "$(compose_file)")" "Y29uZmlnLWE=" "the old compose file stays"
    code=0
    run_install "CONTAINER_CONFIG='Y29uZmlnLWE='" > /dev/null 2>&1 || code=$?
    assert_eq 0 "$code" "same configuration moves without asking"
    assert_eq "CONTAINER_CONFIG=Y29uZmlnLWE=" "$(cat "$(env_file)" 2>/dev/null)" "value moved to .env"
    assert_not_contains "$(cat "$(compose_file)")" "Y29uZmlnLWE=" "compose no longer holds it"
}

test_deploy_passes_the_replace_confirmation() {
    assert_contains "$(cat "$REPO_ROOT/local/deploy.sh")" "SGTM_REPLACE_CONFIG=" "deploy.sh forwards the confirmation"
    assert_contains "$(cat "$REPO_ROOT/local/deploy.sh")" "MSG_SGTM_OTHER_CONFIG=" "deploy.sh forwards the translated refusal"
}

test_compose_memory_limit_256m() {
    local fake_config="ZW52LCJodHRwczovL2V4YW1wbGUuY29tIl0="
    run_install "CONTAINER_CONFIG='$fake_config'" > /dev/null 2>&1 || true
    local content
    content=$(cat "$(compose_file)" 2>/dev/null || echo "")
    assert_contains "$content" "256M" "compose sets 256M memory limit"
}

# =============================================================================
# Success output tests
# =============================================================================

test_success_output_shows_domain() {
    local fake_config="ZW52LCJodHRwczovL2V4YW1wbGUuY29tIl0="
    output=$(run_install "CONTAINER_CONFIG='$fake_config' DOMAIN='gtm.example.com'" 2>&1) || true
    assert_contains "$output" "gtm.example.com" "success output shows configured domain"
}

test_success_warns_when_no_domain() {
    local fake_config="ZW52LCJodHRwczovL2V4YW1wbGUuY29tIl0="
    output=$(run_install "CONTAINER_CONFIG='$fake_config'" 2>&1) || true
    assert_contains "$output" "domain" "warns when no domain is configured"
}

test_unresponsive_http_does_not_report_success() {
    local code=0
    CURL_STATUS=000 run_install "CONTAINER_CONFIG='example-config'" > /dev/null 2>&1 || code=$?
    assert_eq 1 "$code" 'running containers without HTTP readiness are not successful'
}

# =============================================================================
# Run
# =============================================================================

run_tests "$0"
