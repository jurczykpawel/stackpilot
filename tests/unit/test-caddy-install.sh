#!/bin/bash

# Tests for system/caddy-install.sh and the sp-expose helper it writes

set -e

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$TESTS_DIR/../.." && pwd)"

source "$TESTS_DIR/test-runner.sh"

stub() {
    printf '#!/bin/bash\n%s\n' "$2" > "$FAKE/bin/$1"
    chmod +x "$FAKE/bin/$1"
}

# sudo redirects every system path into the fake server; nothing touches the host
setup() {
    TEST_TMPDIR=$(mktemp -d)
    export FAKE="$TEST_TMPDIR"
    mkdir -p "$FAKE/bin" "$FAKE/etc/apt/sources.list.d" "$FAKE/usr/local/bin"
    stub sudo 'args=()
for arg in "$@"; do
    case "$arg" in /etc/*|/usr/*) arg="$FAKE$arg" ;; esac
    args+=("$arg")
done
exec "${args[@]}"'
    stub apt 'exit 0'
    stub apk 'exit 0'
    stub rc-update 'exit 0'
    stub curl 'echo downloaded'
    stub gpg 'cat > /dev/null'
    stub caddy '[ ! -e "$FAKE/caddy-invalid" ]'
    # caddy-dies: starting reports success, yet the service does not stay up
    stub systemctl '[ "$1" = list-unit-files ] && exit 0
[ "$1" != is-active ] || [ ! -e "$FAKE/caddy-dies" ] || exit 3
[ ! -e "$FAKE/caddy-down" ]'
    stub sleep 'exit 0'
    CADDYFILE="$FAKE/etc/caddy/Caddyfile"
}

install_caddy() {
    OUTPUT=$(env -i FAKE="$FAKE" HOME="$FAKE" PATH="$FAKE/bin:/usr/bin:/bin" TOOLBOX_LANG="${INSTALL_LANG:-en}" \
        bash "$REPO_ROOT/system/caddy-install.sh" "$@" 2>&1) && STATUS=0 || STATUS=$?
}

existing_caddyfile() {
    mkdir -p "$FAKE/etc/caddy"
    printf '%s\n' "$@" > "$CADDYFILE"
}

imports() { grep -c '^import /etc/caddy/conf.d/\*.caddy$' "$CADDYFILE" || true; }

trust_blocks() { grep -c 'trusted_proxies static' "$CADDYFILE" || true; }

# Caddy accepts global options only as the first block
first_block() { sed 's/#.*//' "$CADDYFILE" | grep -v '^[[:space:]]*$' | head -1 | tr -d '[:space:]'; }

managed_caddyfile() { existing_caddyfile '# Managed by StackPilot' 'import /etc/caddy/conf.d/*.caddy'; }

test_runs_with_language_preset() {
    INSTALL_LANG=pl install_caddy
    assert_eq "0" "$STATUS" "succeeds"
    assert_contains "$OUTPUT" "Instalacja Caddy" "prints translated messages"
}

test_fresh_server_gets_managed_caddyfile() {
    install_caddy
    assert_eq "0" "$STATUS" "succeeds"
    assert_eq "1" "$(imports)" "imports conf.d"
    assert_true test -x "$FAKE/usr/local/bin/sp-expose"
}

test_package_default_caddyfile_is_replaced() {
    existing_caddyfile '# The Caddyfile is an easy way to configure your Caddy web server.' '' ':80 {' \
        '	# Set this path to your site directory.' '	root * /usr/share/caddy' '' '	file_server' \
        '	# reverse_proxy localhost:8080' '}'
    install_caddy
    assert_eq "0" "$STATUS" "succeeds"
    assert_eq "1" "$(imports)" "imports conf.d"
    assert_false grep -q usr/share/caddy "$CADDYFILE"
}

test_own_configuration_is_kept() {
    existing_caddyfile 'own.example.com {' '    reverse_proxy localhost:9000' '}'
    install_caddy
    install_caddy
    assert_eq "0" "$STATUS" "succeeds"
    assert_true grep -q 'own.example.com' "$CADDYFILE"
    assert_true grep -q 'localhost:9000' "$CADDYFILE"
    assert_eq "1" "$(imports)" "imports conf.d once"
    assert_eq "1" "$(trust_blocks)" "trusts Cloudflare once"
    assert_eq "{" "$(first_block)" "global options come first"
}

test_install_takes_visitor_address_from_cloudflare() {
    install_caddy
    assert_eq "0" "$STATUS" "succeeds"
    assert_eq "1" "$(trust_blocks)" "trusts Cloudflare"
    assert_true grep -qE 'trusted_proxies static 173[.]245[.]48[.]0/20 .* 2c0f:f248::/32 127[.]0[.]0[.]1/8 ::1$' "$CADDYFILE"
    assert_true grep -q 'client_ip_headers Cf-Connecting-IP X-Forwarded-For' "$CADDYFILE"
    assert_eq "{" "$(first_block)" "global options come first"
}

test_tools_refresh_adds_cloudflare_trust_once() {
    managed_caddyfile
    install_caddy --tools-only
    install_caddy --tools-only
    assert_eq "0" "$STATUS" "succeeds"
    assert_eq "1" "$(trust_blocks)" "trusts Cloudflare once"
    assert_eq "1" "$(imports)" "imports conf.d once"
}

test_outdated_cloudflare_ranges_are_replaced() {
    existing_caddyfile '# BEGIN StackPilot Cloudflare client address' '{' '	servers {' \
        '		trusted_proxies static 10.9.9.0/24' '	}' '}' '# END StackPilot Cloudflare client address' \
        'import /etc/caddy/conf.d/*.caddy'
    install_caddy --tools-only
    assert_eq "1" "$(trust_blocks)" "one trust block"
    assert_false grep -q '10.9.9.0/24' "$CADDYFILE"
    assert_true grep -q '173.245.48.0/20' "$CADDYFILE"
}

test_own_global_options_are_left_unchanged() {
    existing_caddyfile '{' '	email admin@example.com' '}' 'import /etc/caddy/conf.d/*.caddy'
    install_caddy
    assert_eq "0" "$STATUS" "succeeds"
    assert_eq "0" "$(trust_blocks)" "no second global block"
    assert_contains "$OUTPUT" "Cf-Connecting-IP" "says what to add by hand"
}

test_cloudflare_trust_rejected_by_caddy_is_restored() {
    managed_caddyfile
    touch "$FAKE/caddy-invalid"
    install_caddy --tools-only
    assert_not_eq "0" "$STATUS" "fails"
    assert_eq "0" "$(trust_blocks)" "unchanged"
}

test_existing_relative_import_is_not_duplicated() {
    existing_caddyfile 'import conf.d/*'
    install_caddy
    assert_eq "0" "$STATUS" "succeeds"
    assert_eq "import conf.d/*" "$(grep '^import' "$CADDYFILE")" "the one import is kept"
}

test_configuration_rejected_by_caddy_is_restored() {
    existing_caddyfile 'own.example.com' 'respond ok'
    touch "$FAKE/caddy-invalid"
    install_caddy
    assert_not_eq "0" "$STATUS" "fails"
    assert_contains "$OUTPUT" "left unchanged" "explains why"
    assert_eq "$(printf 'own.example.com\nrespond ok')" "$(cat "$CADDYFILE")" "unchanged"
}

test_repository_download_failure_is_an_error() {
    stub curl 'exit 22'
    install_caddy
    assert_not_eq "0" "$STATUS" "fails"
}

# sp-expose as installed, pointed at the fake server
expose() {
    sed "s|/etc/caddy|$FAKE/etc/caddy|g" "$FAKE/usr/local/bin/sp-expose" > "$FAKE/sp-expose"
    OUTPUT=$(PATH="$FAKE/bin:/usr/bin:/bin" bash "$FAKE/sp-expose" "$@" 2>&1) && STATUS=0 || STATUS=$?
}

test_expose_reports_a_working_site() {
    install_caddy
    expose app.internal 8085
    assert_eq "0" "$STATUS" "succeeds"
    assert_contains "$OUTPUT" "https://app.internal" "prints the address"
}

test_expose_fails_when_caddy_does_not_load() {
    install_caddy
    touch "$FAKE/caddy-down"
    expose app.internal 8085
    assert_not_eq "0" "$STATUS" "fails"
    assert_not_contains "$OUTPUT" "Done!" "no success message"
}

test_expose_fails_when_caddy_exits_after_start() {
    install_caddy
    touch "$FAKE/caddy-dies"
    expose app.internal 8085
    assert_not_eq "0" "$STATUS" "fails"
    assert_not_contains "$OUTPUT" "Done!" "no success message"
}

test_expose_does_not_repeat_an_http_only_site() {
    install_caddy
    expose app.internal 8085 proxy --cloudflare
    expose app.internal 8085 proxy --cloudflare
    assert_not_eq "0" "$STATUS" "second run refuses"
    assert_eq "1" "$(grep -c '^http://app.internal {$' "$FAKE/etc/caddy/conf.d/app.internal.caddy")" "one block"
}

test_expose_behind_cloudflare_passes_visitor_address() {
    install_caddy
    expose app.internal 8085 proxy --cloudflare
    assert_eq "0" "$STATUS" "succeeds"
    assert_true grep -q '^http://app.internal {$' "$FAKE/etc/caddy/conf.d/app.internal.caddy"
    assert_true grep -q 'header_up X-Forwarded-For {client_ip}' "$FAKE/etc/caddy/conf.d/app.internal.caddy"
}

test_expose_behind_cloudflare_with_origin_tls_keeps_https() {
    install_caddy
    expose t.example.com 8084 --cloudflare-tls
    assert_eq "0" "$STATUS" "succeeds"
    assert_eq "$(printf '\nt.example.com {\n    reverse_proxy localhost:8084 {\n        trusted_proxies private_ranges\n        header_up X-Forwarded-For {client_ip}\n    }\n}')" \
        "$(cat "$FAKE/etc/caddy/conf.d/t.example.com.caddy")" "HTTPS site passing the visitor address"
}

test_expose_without_cloudflare_is_unchanged() {
    install_caddy
    expose app.internal 8085
    assert_eq "$(printf '\napp.internal {\n    reverse_proxy localhost:8085 {\n        trusted_proxies private_ranges\n    }\n}')" \
        "$(cat "$FAKE/etc/caddy/conf.d/app.internal.caddy")" "plain reverse proxy"
}

run_tests "$0"
