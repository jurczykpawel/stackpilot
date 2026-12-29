#!/bin/bash

# Unit tests for the Caddy route of system/consent-server.sh, on real files in a temporary
# directory. The last one runs a real Caddy in Docker and is skipped without it.

set -e

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$TESTS_DIR/../.." && pwd)"
source "$TESTS_DIR/test-runner.sh"

CADDY_IMAGE="caddy:2-alpine"

setup() {
    TEST_TMPDIR=$(mktemp -d)
    CADDY="$TEST_TMPDIR/caddy"
    mkdir -p "$CADDY/conf.d" "$TEST_TMPDIR/bin"
    printf '#!/bin/bash\nexec "$@"\n' > "$TEST_TMPDIR/bin/sudo"
    printf '#!/bin/bash\nexit 0\n' > "$TEST_TMPDIR/bin/systemctl"
    printf '#!/bin/bash\nexit "${CADDY_RC:-0}"\n' > "$TEST_TMPDIR/bin/caddy"
    chmod +x "$TEST_TMPDIR/bin/"*
    echo 'import /etc/caddy/conf.d/*.caddy' > "$CADDY/Caddyfile"
}

teardown() {
    [ -z "${RUN_ID:-}" ] || docker rm -f "$RUN_ID-web" "$RUN_ID-consent" >/dev/null 2>&1 || true
    RUN_ID=""
    rm -rf "$TEST_TMPDIR"
}

route() {
    env PATH="$TEST_TMPDIR/bin:$PATH" SP_CADDY_DIR="$CADDY" SP_CONSENT_DIR="$TEST_TMPDIR/stack" \
        bash "$REPO_ROOT/system/consent-server.sh" route "$@" 2>&1
}

# Lines outside the markers
without_route() { sed '/# BEGIN StackPilot consent route/,/# END StackPilot consent route/d' "$1"; }

test_route_goes_into_the_block_of_its_host() {
    local file="$CADDY/conf.d/shop.example.org.caddy" code=0 output
    printf '\nshop.example.org {\n    root * /var/www/shop\n    file_server\n}\n' > "$file"
    printf '\napp.example.org, https://www.app.example.org:443 {\n    reverse_proxy localhost:3000 {\n        header_up X-Forwarded-For {client_ip}\n    }\n}\n' > "$CADDY/conf.d/app.example.org.caddy"
    printf '\nnotshop.example.org {\n    respond "no"\n}\n' > "$CADDY/conf.d/notshop.caddy"
    cp -R "$CADDY" "$TEST_TMPDIR/before"

    output=$(route shop.example.org www.app.example.org) || code=$?
    assert_eq 0 "$code" "succeeds: $output"
    assert_eq 1 "$(grep -c '# BEGIN StackPilot consent route' "$file")" "one route"
    assert_eq "}" "$(tail -1 "$file")" "inside the block"
    assert_contains "$(cat "$file")" "header_up X-Forwarded-For {client_ip}" "visitor address"
    assert_eq 1 "$(grep -c '# BEGIN StackPilot' "$CADDY/conf.d/app.example.org.caddy")" "block with several hosts"
    for name in shop.example.org app.example.org; do
        assert_eq "$(cat "$TEST_TMPDIR/before/conf.d/$name.caddy")" "$(without_route "$CADDY/conf.d/$name.caddy")" "$name: the rest is kept"
    done
    cmp -s "$TEST_TMPDIR/before/conf.d/notshop.caddy" "$CADDY/conf.d/notshop.caddy" || code=1
    assert_eq 0 "$code" "another host is not touched"
}

# A site of sp-expose --cf-lock stays Cloudflare-only on /_c/* too
test_route_keeps_the_cloudflare_only_rule() {
    local locked="$CADDY/conf.d/shop.example.org.caddy" open="$CADDY/conf.d/open.example.org.caddy"
    printf 'shop.example.org {\n    import cf-only\n    reverse_proxy localhost:3000\n}\n' > "$locked"
    printf 'open.example.org {\n    file_server\n}\n' > "$open"
    route shop.example.org open.example.org > /dev/null
    route shop.example.org open.example.org > /dev/null
    assert_eq 1 "$(grep -c 'respond @notcf "Forbidden" 403' "$locked")" "the lock holds on /_c/*"
    assert_eq 0 "$(grep -c '@notcf' "$open")" "an open site stays open"
}

main_caddyfile() {
    printf '# old StackPilot\n{\n\temail admin@example.org\n\tservers {\n\t\tprotocols h1 h2\n\t}\n}\n\n:80 {\n\trespond "default"\n}\n\nshop.example.org {\n\troot * /var/www/shop\n\tfile_server\n}\n\nblog.example.org,\nwww.blog.example.org {\n\troot * /var/www/blog\n\tphp_fastcgi unix//run/php/php-fpm.sock\n\tfile_server\n}' > "$CADDY/Caddyfile"
}

test_route_goes_into_a_block_of_the_main_caddyfile() {
    local code=0 output
    main_caddyfile
    cp "$CADDY/Caddyfile" "$TEST_TMPDIR/before"
    output=$(route blog.example.org) || code=$?
    assert_eq 0 "$code" "succeeds: $output"
    assert_eq 1 "$(grep -c '# BEGIN StackPilot' "$CADDY/Caddyfile")" "one route"
    assert_contains "$(sed -n '/^www.blog/,$p' "$CADDY/Caddyfile")" "reverse_proxy 127.0.0.1:8790" "in the block of the host"
    without_route "$CADDY/Caddyfile" | cmp -s - "$TEST_TMPDIR/before" || code=1
    assert_eq 0 "$code" "the rest is kept"
    assert_eq "}" "$(tail -c 1 "$CADDY/Caddyfile")" "still without a final newline"
}

test_second_run_replaces_the_route() {
    local file="$CADDY/conf.d/shop.example.org.caddy" code=0
    printf 'shop.example.org {\n\tfile_server\n}\n' > "$file"
    route shop.example.org > /dev/null || code=$?
    cp "$file" "$TEST_TMPDIR/first"
    route shop.example.org > /dev/null || code=$?
    assert_eq 0 "$code" "succeeds twice"
    cmp -s "$TEST_TMPDIR/first" "$file" || code=1
    assert_eq 0 "$code" "same file after the second run"

    mkdir -p "$TEST_TMPDIR/stack"
    echo 'PORT=8795' > "$TEST_TMPDIR/stack/.env"
    route shop.example.org > /dev/null
    assert_eq 1 "$(grep -c 'reverse_proxy 127.0.0.1' "$file")" "replaced, not added"
    assert_contains "$(cat "$file")" "reverse_proxy 127.0.0.1:8795" "with the port of the container"
}

test_rejected_configuration_is_restored() {
    local file="$CADDY/conf.d/shop.example.org.caddy" code=0 output
    printf 'shop.example.org {\n\tfile_server\n}\n' > "$file"
    cp "$file" "$TEST_TMPDIR/before"
    output=$(CADDY_RC=1 route shop.example.org) || code=$?
    assert_eq 6 "$code" "fails: $output"
    code=0
    cmp -s "$TEST_TMPDIR/before" "$file" || code=1
    assert_eq 0 "$code" "the previous content is back"
}

# get PATH HOST [curl options] — "<status> <body>"
get() {
    local path="$1" host="$2"
    shift 2
    curl -s -m 5 -H "Host: $host" -w ' %{http_code}' "$@" "http://127.0.0.1:$PORT_WEB$path" | tr '\n' ' '
}

start_web() {
    docker rm -f "$RUN_ID-web" >/dev/null 2>&1 || true
    docker run -d --name "$RUN_ID-web" -p 127.0.0.1::80 -v "$CADDY:/etc/caddy:ro" \
        -v "$TEST_TMPDIR/stack:$TEST_TMPDIR/stack:ro" -v "$TEST_TMPDIR/site:/srv/site:ro" "$CADDY_IMAGE" >/dev/null
    PORT_WEB=$(docker port "$RUN_ID-web" 80/tcp | sed 's/.*://')
    local _
    for _ in $(seq 1 50); do
        curl -s -m 1 -o /dev/null "http://127.0.0.1:$PORT_WEB/" && return 0
        sleep 0.1
    done
    docker logs "$RUN_ID-web" >&2
}

test_caddy_serves_the_copy_when_the_container_is_down() {
    if ! docker info >/dev/null 2>&1; then
        echo "  SKIPPED: Docker is not running, so the route was not tried with a real Caddy."
        return 0
    fi
    local code=0 output before_static before_missing before_proxy
    RUN_ID="consent-route-$$"
    mkdir -p "$TEST_TMPDIR/site" "$TEST_TMPDIR/stack/hosts/shop.test/_c" "$TEST_TMPDIR/stack/hosts/app.test/_c"
    echo "home" > "$TEST_TMPDIR/site/index.html"
    echo "copy-shop" > "$TEST_TMPDIR/stack/hosts/shop.test/_c/consent.js"
    echo "copy-app" > "$TEST_TMPDIR/stack/hosts/app.test/_c/consent.js"
    chmod -R a+rX "$TEST_TMPDIR"
    printf '{\n\tservers {\n\t\ttrusted_proxies static private_ranges\n\t\tclient_ip_headers Cf-Connecting-IP X-Forwarded-For\n\t}\n}\nimport /etc/caddy/conf.d/*.caddy\n:3000 {\n\trespond "app"\n}\n' > "$CADDY/Caddyfile"
    printf 'http://shop.test {\n\troot * /srv/site\n\tfile_server\n\theader Access-Control-Allow-Origin "*"\n}\n' > "$CADDY/conf.d/shop.test.caddy"
    printf 'http://app.test {\n\treverse_proxy localhost:3000 {\n\t\ttrusted_proxies private_ranges\n\t}\n}\n' > "$CADDY/conf.d/app.test.caddy"

    start_web
    before_static=$(get / shop.test)
    before_missing=$(get /none shop.test)
    before_proxy=$(get /page app.test)
    assert_eq "home  200" "$before_static" "static site before"
    assert_eq "app 200" "$before_proxy" "application before"

    output=$(route shop.test app.test) || code=$?
    assert_eq 0 "$code" "route added: $output"
    start_web
    printf '{\n\tadmin off\n}\n:8790 {\n\tbind 127.0.0.1\n\trespond "container {header.X-Forwarded-For}"\n}\n' > "$TEST_TMPDIR/consent.caddy"
    chmod a+r "$TEST_TMPDIR/consent.caddy"
    docker run -d --name "$RUN_ID-consent" --network "container:$RUN_ID-web" \
        -v "$TEST_TMPDIR/consent.caddy:/etc/caddy/Caddyfile:ro" "$CADDY_IMAGE" >/dev/null
    sleep 1

    local host
    for host in shop.test app.test; do
        assert_eq "container 9.9.9.9 200" "$(get /_c/consent.js $host -H 'X-Forwarded-For: 1.1.1.1' -H 'Cf-Connecting-IP: 9.9.9.9')" "$host: container answers with the visitor address"
        assert_eq "container 9.9.9.9 200" "$(get /_c/log $host -X POST -H 'Cf-Connecting-IP: 9.9.9.9')" "$host: a choice reaches it"
    done

    docker rm -f "$RUN_ID-consent" >/dev/null
    assert_eq "copy-shop  200" "$(get /_c/consent.js shop.test)" "static: the copy"
    assert_eq "copy-app  200" "$(get /_c/consent.js app.test)" "proxy: the copy"
    # Without an age of its own a proxy such as Cloudflare keeps the copy for hours
    assert_contains "$(docker exec "$RUN_ID-web" wget -qS -O /dev/null --header 'Host: shop.test' http://127.0.0.1/_c/consent.js 2>&1)" \
        "public, max-age=300" "the copy is as short-lived as the banner"
    assert_eq " 502" "$(get /_c/log shop.test -X POST)" "static: a choice is retried"
    assert_eq " 502" "$(get /_c/log app.test -X POST)" "proxy: a choice is retried"
    assert_eq "$before_static" "$(get / shop.test)" "static site as before"
    assert_eq "$before_missing" "$(get /none shop.test)" "missing page as before"
    assert_eq "$before_proxy" "$(get /page app.test)" "application as before"
}

run_tests "$0"
