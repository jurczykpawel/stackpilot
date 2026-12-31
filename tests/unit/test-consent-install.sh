#!/bin/bash

# Exercise real release and Caddy files with a local stand-in for Compose.
set -e
TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$TESTS_DIR/../.." && pwd)"
source "$TESTS_DIR/test-runner.sh"

setup() {
    TEST_TMPDIR=$(mktemp -d)
    STACK="$TEST_TMPDIR/stack"
    RELEASE="$TEST_TMPDIR/release"
    CADDY="$TEST_TMPDIR/caddy"
    CALLS="$TEST_TMPDIR/calls"
    mkdir -p "$CADDY/conf.d" "$TEST_TMPDIR/bin" "$STACK/hosts/old.test/_c" "$RELEASE/hosts/new.test/_c"
    printf 'old.test {\n file_server\n}\nnew.test {\n file_server\n}\n' > "$CADDY/Caddyfile"
    echo old > "$STACK/server.mjs"
    echo original > "$STACK/compose.yaml"
    echo copy > "$STACK/hosts/old.test/_c/consent.js"
    printf "PORT='8791'\n# keep this line\n" > "$STACK/.env"
    echo new > "$RELEASE/server.mjs"
    echo update > "$RELEASE/compose.yaml"
    echo banner > "$RELEASE/hosts/new.test/_c/consent.js"
    cp -R "$STACK" "$TEST_TMPDIR/before"
    cp "$CADDY/Caddyfile" "$TEST_TMPDIR/site"
    printf '#!/bin/bash\nexec "$@"\n' > "$TEST_TMPDIR/bin/sudo"
    printf '#!/bin/bash\nexit "${RELOAD_RC:-0}"\n' > "$TEST_TMPDIR/bin/systemctl"
    printf '#!/bin/bash\nexit "${CADDY_RC:-0}"\n' > "$TEST_TMPDIR/bin/caddy"
    cat > "$TEST_TMPDIR/bin/docker" <<'MOCK'
#!/bin/bash
project=$(sed -n 's/^COMPOSE_PROJECT_NAME=//p' .env 2>/dev/null)
echo "${project:-trackstack-consent} $(cat server.mjs) $*" >> "$CALLS"
if [ "$2" = up ] && grep -q new server.mjs; then exit "${UP_RC:-0}"; fi
MOCK
    chmod +x "$TEST_TMPDIR/bin/"*
}

install_release() {
    env PATH="$TEST_TMPDIR/bin:$PATH" SP_CADDY_DIR="$CADDY" SP_CONSENT_DIR="$STACK" CALLS="$CALLS" REPLACE=yes \
        bash "$REPO_ROOT/system/consent-server.sh" install "$RELEASE" 2>&1
}

test_replacement_keeps_the_previous_log_volume() {
    local output project code=0
    output=$(install_release) || code=$?
    assert_eq 0 "$code" "replacement succeeds"
    project=$(sed -n 's/^COMPOSE_PROJECT_NAME=//p' "$STACK/.env")
    assert_not_eq "" "$project" "new project recorded"
    assert_not_eq trackstack-consent "$project" "separate volume"
    assert_contains "$output" "trackstack-consent_consent-data" "previous volume named"
    assert_eq "trackstack-consent old compose down" "$(head -1 "$CALLS")" "stop without deleting volumes"
    assert_contains "$(cat "$CALLS")" "$project new compose up" "new project starts"
    head -2 "$STACK/.env" | cmp -s - "$TEST_TMPDIR/before/.env" || code=1
    assert_eq 0 "$code" "other lines unchanged"
    assert_contains "$(cat "$CADDY/Caddyfile")" "127.0.0.1:8791 {" "single quoted port"
    cp "$STACK/.env" "$TEST_TMPDIR/env"
    install_release >/dev/null || code=$?
    assert_eq 0 "$code" "reinstall"
    assert_true cmp "$STACK/.env" "$TEST_TMPDIR/env"
    assert_eq 1 "$(grep -c 'compose down' "$CALLS")" "same project keeps running"
    assert_eq 2 "$(grep -c "^$project new compose up" "$CALLS")" "same volume reused"
}

test_replacing_a_named_project_keeps_its_volume() {
    local output code=0
    echo 'COMPOSE_PROJECT_NAME=previous' >> "$STACK/.env"
    output=$(install_release) || code=$?
    assert_eq 0 "$code" "confirmed replacement"
    assert_contains "$output" "previous_consent-data" "uses the recorded name"
    assert_eq "previous old compose down" "$(head -1 "$CALLS")" "stops the recorded project"
    assert_eq 1 "$(grep -c '^COMPOSE_PROJECT_NAME=' "$STACK/.env")" "one project name"
    assert_false grep -q '^COMPOSE_PROJECT_NAME=previous$' "$STACK/.env"
}

test_first_install_rejected_by_caddy_leaves_no_route() {
    local code=0
    rm -rf "$STACK"
    CADDY_RC=1 install_release >/dev/null || code=$?
    assert_not_eq 0 "$code" "Caddy refused the first install"
    assert_true cmp "$CADDY/Caddyfile" "$TEST_TMPDIR/site"
    assert_contains "$(tail -1 "$CALLS")" "new compose down" "failed release stopped"
}

test_failed_copy_keeps_the_running_release() {
    local code=0
    cat > "$TEST_TMPDIR/bin/cp" <<'MOCK'
#!/bin/bash
if [[ "$*" == *server.mjs* ]]; then
    /bin/cp "$2" "${@: -1}"
    exit 1
fi
exec /bin/cp "$@"
MOCK
    chmod +x "$TEST_TMPDIR/bin/cp"
    install_release >/dev/null || code=$?
    assert_not_eq 0 "$code" "copy failed"
    assert_true diff -r "$TEST_TMPDIR/before" "$STACK"
    assert_false test -s "$CALLS"
}

test_failed_route_brings_the_previous_instance_back() {
    local code=0
    RELOAD_RC=1 install_release >/dev/null || code=$?
    assert_not_eq 0 "$code" "reload refused"
    assert_true diff -r "$TEST_TMPDIR/before" "$STACK"
    assert_true cmp "$CADDY/Caddyfile" "$TEST_TMPDIR/site"
    assert_contains "$(tail -1 "$CALLS")" "trackstack-consent old compose up" "old container started last"
    assert_contains "$(cat "$CALLS")" "new compose down --volumes" "new container releases the port and its empty volume"
    assert_eq 1 "$(grep -c -- --volumes "$CALLS")" "the previous log volume stays"
}

test_failed_container_restores_the_same_project() {
    local code=0
    mv "$RELEASE/hosts/new.test" "$RELEASE/hosts/old.test"
    echo COMPOSE_PROJECT_NAME=previous >> "$STACK/.env"
    cp "$STACK/.env" "$TEST_TMPDIR/before/.env"
    UP_RC=1 install_release >/dev/null || code=$?
    assert_not_eq 0 "$code" "unhealthy"
    assert_true diff -r "$TEST_TMPDIR/before" "$STACK"
    assert_true cmp "$CADDY/Caddyfile" "$TEST_TMPDIR/site"
    assert_contains "$(tail -1 "$CALLS")" "previous old compose up" "old container recreated"
    assert_false grep -q -- --volumes "$CALLS"
}

test_bad_port_stops_before_install() {
    local code=0
    echo 'PORT=abc' > "$STACK/.env"
    cp "$STACK/.env" "$TEST_TMPDIR/before/.env"
    install_release >/dev/null || code=$?
    assert_not_eq 0 "$code" "invalid port"
    assert_true diff -r "$TEST_TMPDIR/before" "$STACK"
    assert_false test -s "$CALLS"
}
run_tests "$0"
