#!/bin/bash

# Unit tests for the Caddy route of system/consent-server.sh, on real files in a temporary
# directory. The integration tests run Caddy in Docker and are skipped without it.

set -e

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$TESTS_DIR/../.." && pwd)"
source "$TESTS_DIR/test-runner.sh"

CADDY_IMAGE="caddy:2-alpine"
RESULTS=""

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
    [ -z "${RUN_ID:-}" ] || docker rm -fv "$RUN_ID-web" "$RUN_ID-consent" >/dev/null 2>&1 || true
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
    assert_eq 1 "$(sed -n '/# END StackPilot consent route/,$p' "$locked" | grep -c 'import cf-only')" "lock imported after the route"
    assert_eq 0 "$(grep -c '@notcf' "$open")" "an open site stays open"
    if docker info >/dev/null 2>&1; then
        probe_sites
        assert_eq "Forbidden 403" "$(cat "$RESULTS/locked.test.get")" "the banner stays locked"
        assert_eq "Forbidden 403" "$(cat "$RESULTS/locked.test.post")" "the log stays locked"
        assert_eq "Forbidden 403" "$(cat "$RESULTS/locked.test.copy")" "the copy stays locked"
    fi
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

test_reinstall_moves_the_old_route_to_the_start() {
    local file="$CADDY/conf.d/shop.caddy"
    cat > "$file" <<'SITE'
shop.test {
    try_files {path} /index.html
    # BEGIN StackPilot consent route
    @stackpilot_consent {
        host shop.test
        path /_c/*
    }
    handle @stackpilot_consent {
        reverse_proxy 127.0.0.1:8790
    }
    # END StackPilot consent route
}
SITE
    route shop.test >/dev/null
    assert_eq $'\t# BEGIN StackPilot consent route' "$(sed -n '2p' "$file")" "immediately inside the site"
    assert_eq 1 "$(grep -c 'BEGIN StackPilot' "$file")" "one route"
    assert_not_contains "$(cat "$file")" 'path /_c/*' "old matcher removed"
    assert_contains "$(cat "$file")" 'try_files {path} /index.html' "site retained"
    cp "$file" "$TEST_TMPDIR/first"
    route shop.test >/dev/null
    assert_true cmp "$file" "$TEST_TMPDIR/first"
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

# get PATH HOST [curl options] — "<body> <status>"
get() {
    local path="$1" host="$2"
    shift 2
    curl -s -m 5 -H "Host: $host" -w ' %{http_code}' "$@" "http://127.0.0.1:$PORT_WEB$path" | tr '\n' ' '
}

start_web() {
    docker rm -fv "$RUN_ID-web" >/dev/null 2>&1 || true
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

start_consent() {
    printf '{\n\tadmin off\n}\n:8790 {\n\tbind 127.0.0.1\n\trespond "%s"\n}\n' "$1" > "$TEST_TMPDIR/consent.caddy"
    chmod a+r "$TEST_TMPDIR/consent.caddy"
    docker run -d --name "$RUN_ID-consent" --network "container:$RUN_ID-web" \
        -v "$TEST_TMPDIR/consent.caddy:/etc/caddy/Caddyfile:ro" "$CADDY_IMAGE" >/dev/null
    sleep 1
}

# Collect all site responses together, so one pair of containers and one outage cover all layouts.
probe_sites() {
    [ -z "$RESULTS" ] || return 0
    RESULTS=$(mktemp -d)
    trap 'rm -rf "$RESULTS"' EXIT
    RUN_ID="consent-route-$$"
    local host hosts=(spa.test rewrite.test named.test write.test own.test locked.test)
    mkdir -p "$TEST_TMPDIR/site"
    printf home > "$TEST_TMPDIR/site/index.html"
    for host in "${hosts[@]}"; do
        mkdir -p "$TEST_TMPDIR/stack/hosts/$host/_c"
        printf 'copy-%s' "$host" > "$TEST_TMPDIR/stack/hosts/$host/_c/consent.js"
    done
    cat > "$CADDY/Caddyfile" <<'SITES'
(cf-only) {
    @notcf not remote_ip 192.0.2.0/24
    respond @notcf "Forbidden" 403
}
http://spa.test {
    root * /srv/site
    try_files {path} /index.html
    file_server
}
http://rewrite.test {
    root * /srv/site
    rewrite * /index.html
    file_server
}
http://named.test, http://other.test {
    @shop host named.test
    handle @shop {
        respond "shop"
    }
}
http://write.test {
    @write method POST PUT DELETE
    handle @write {
        respond "site write"
    }
    respond "store"
}
http://own.test {
    handle /_c/* {
        respond "site handler"
    }
    respond "original"
}
http://locked.test {
    import cf-only
    respond "private"
}
SITES
    route "${hosts[@]}" >/dev/null || return 1
    start_web
    start_consent '{method} {uri}'
    for host in "${hosts[@]}"; do
        get '/_c/consent.js?v=1' "$host" > "$RESULTS/$host.get"
        get /_c/log "$host" -X POST > "$RESULTS/$host.post"
        get /page "$host" > "$RESULTS/$host.page"
    done
    get /order write.test -X POST > "$RESULTS/order"
    docker rm -fv "$RUN_ID-consent" >/dev/null
    for host in "${hosts[@]}"; do
        get '/_c/consent.js?v=1' "$host" > "$RESULTS/$host.copy"
    done
}

assert_site() {
    local host="$1"
    assert_eq "GET /_c/consent.js?v=1 200" "$(cat "$RESULTS/$host.get")" "$host banner"
    assert_eq "POST /_c/log 200" "$(cat "$RESULTS/$host.post")" "$host choice"
    assert_eq "copy-$host 200" "$(cat "$RESULTS/$host.copy")" "$host fallback"
    assert_eq "$2 200" "$(cat "$RESULTS/$host.page")" "$host ordinary page"
}

test_single_page_site_gets_the_banner() {
    if ! docker info >/dev/null 2>&1; then skip_test "Docker is unavailable for the Caddy test."; return; fi
    probe_sites
    assert_site spa.test home
    assert_site rewrite.test home
}

test_site_with_named_handles_gets_the_banner() {
    if ! docker info >/dev/null 2>&1; then skip_test "Docker is unavailable for the Caddy test."; return; fi
    probe_sites
    assert_site named.test shop
    assert_site write.test store
    assert_eq "site write 200" "$(cat "$RESULTS/order")" "the site's own POST still works"
}

test_site_with_its_own_c_path_gets_the_banner() {
    if ! docker info >/dev/null 2>&1; then skip_test "Docker is unavailable for the Caddy test."; return; fi
    probe_sites
    assert_site own.test original
}

test_caddy_serves_the_copy_when_the_container_is_down() {
    if ! docker info >/dev/null 2>&1; then
        skip_test "Docker is not running, so the route was not tried with a real Caddy."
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
    start_consent 'container {header.X-Forwarded-For}'

    local host
    for host in shop.test app.test; do
        assert_eq "container 9.9.9.9 200" "$(get /_c/consent.js $host -H 'X-Forwarded-For: 1.1.1.1' -H 'Cf-Connecting-IP: 9.9.9.9')" "$host: container answers with the visitor address"
        assert_eq "container 9.9.9.9 200" "$(get /_c/log $host -X POST -H 'Cf-Connecting-IP: 9.9.9.9')" "$host: a choice reaches it"
    done

    docker rm -fv "$RUN_ID-consent" >/dev/null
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

test_heredoc_braces_do_not_end_the_block() {
    local file="$CADDY/conf.d/shop.caddy"
    cat > "$file" <<'SITE'
shop.test,
# The second name
www.shop.test {
    respond <<JSON
    { "ok": true
    }
    JSON 200
}
SITE
    route shop.test >/dev/null
    assert_eq 1 "$(sed -n '/^www.shop.test {/,/respond <<JSON/p' "$file" | grep -c 'BEGIN StackPilot')" "before the body"
    assert_eq $'    { "ok": true\n    }\n    JSON 200' "$(sed -n '/^    { "ok"/,/JSON 200/p' "$file")" "body unchanged"
    assert_eq 2 "$(grep -c 'host shop.test' "$file")" "host on both matchers"
}

test_own_handle_errors_is_refused_before_publish() {
    local code=0 output
    printf 'shop.test {\n handle_errors 502 {\n respond 204\n }\n}\n' > "$CADDY/conf.d/shop.caddy"
    printf '#!/bin/bash\nexit 0\n' > "$TEST_TMPDIR/bin/docker"
    chmod +x "$TEST_TMPDIR/bin/docker"
    output=$(PATH="$TEST_TMPDIR/bin:$PATH" SP_CADDY_DIR="$CADDY" SP_CONSENT_DIR="$TEST_TMPDIR/stack" \
        bash "$REPO_ROOT/system/consent-server.sh" check shop.test) || code=$?
    assert_not_eq 0 "$code" "custom error handling needs manual setup"
    assert_contains "$output" "shop.test" "names the host"
}

test_interrupted_write_leaves_every_file_whole() {
    local a="$CADDY/conf.d/a.caddy" b="$CADDY/conf.d/b.caddy" code=0
    printf 'a.test {\n file_server\n}\n' > "$a"
    printf 'b.test {\n file_server\n}\n' > "$b"
    cp -R "$CADDY/conf.d" "$TEST_TMPDIR/before"
    cat > "$TEST_TMPDIR/bin/tee" <<'TEE'
#!/bin/bash
if [ -f "$SP_CADDY_DIR/written" ]; then
    head -c 10 > "$1"
    exit 1
fi
touch "$SP_CADDY_DIR/written"
exec /usr/bin/tee "$@"
TEE
    chmod +x "$TEST_TMPDIR/bin/tee"
    route a.test b.test >/dev/null || code=$?
    assert_not_eq 0 "$code" "write interrupted"
    assert_true cmp "$a" "$TEST_TMPDIR/before/a.caddy"
    assert_true cmp "$b" "$TEST_TMPDIR/before/b.caddy"
    assert_eq 2 "$(find "$CADDY/conf.d" -name '*.caddy' | wc -l | tr -d ' ')" "no extra imports"
}

test_route_preserves_symlink_and_permissions_and_checks_port() {
    local file="$CADDY/conf.d/shop.caddy" target="$TEST_TMPDIR/site" code=0
    printf 'shop.test {\n file_server\n}\n' > "$target"
    chmod 640 "$target"
    ln -s "$target" "$file"
    mkdir "$TEST_TMPDIR/stack"
    echo 'PORT="8792"' > "$TEST_TMPDIR/stack/.env"
    route shop.test >/dev/null
    assert_true test -L "$file"
    assert_eq '-rw-r-----' "$(ls -l "$target" | cut -c1-10)" "permissions"
    assert_contains "$(cat "$target")" "127.0.0.1:8792 {" "quoted port"
    cp "$target" "$TEST_TMPDIR/before"
    echo 'PORT=invalid' > "$TEST_TMPDIR/stack/.env"
    route shop.test >/dev/null || code=$?
    assert_not_eq 0 "$code" "invalid port"
    assert_true cmp "$target" "$TEST_TMPDIR/before"
}

test_other_host_of_the_block_is_untouched() {
    if ! docker info >/dev/null 2>&1; then skip_test "Docker is unavailable for the Caddy test."; return; fi
    RUN_ID="consent-route-$$"
    mkdir -p "$TEST_TMPDIR/site" "$TEST_TMPDIR/stack/hosts/shop.test/_c"
    echo copy > "$TEST_TMPDIR/stack/hosts/shop.test/_c/consent.js"
    printf 'http://shop.test, http://other.test {\n respond "original"\n}\n' > "$CADDY/conf.d/shop.caddy"
    route shop.test >/dev/null
    start_web
    assert_eq "copy  200" "$(get /_c/consent.js shop.test)" "shop gets its copy"
    assert_eq "original 200" "$(get /_c/consent.js other.test)" "other host keeps the original response"
    assert_eq "original 200" "$(get /_c/log other.test -X POST)" "other host keeps its POST handler"
}

check_shop() {
    env PATH="$TEST_TMPDIR/bin:$PATH" SP_CADDY_DIR="$CADDY" SP_CONSENT_DIR="$TEST_TMPDIR/stack" \
        bash "$REPO_ROOT/system/consent-server.sh" check shop.test
}

real_caddy() {
    echo 'import conf.d/*.caddy' > "$CADDY/Caddyfile"
    cat > "$TEST_TMPDIR/bin/caddy" <<'SCRIPT'
#!/bin/bash
exec docker run --rm -v "$SP_CADDY_DIR:$SP_CADDY_DIR:ro" caddy:2-alpine caddy "$@"
SCRIPT
}

test_imported_handle_errors_is_refused_before_publish() {
    if ! docker info >/dev/null 2>&1; then skip_test "Docker is unavailable for the Caddy test."; return; fi
    real_caddy
    local name code output
    printf 'handle_errors 502 {\n respond 204\n}\n' > "$CADDY/errors.inc"
    printf '(errors) {\n handle_errors 5xx {\n respond 200\n }\n}\n(nested) {\n import errors\n}\nimport conf.d/*.caddy\n' > "$CADDY/Caddyfile"
    for name in errors ../errors.inc nested missing; do
        printf 'shop.test {\n import %s\n file_server\n}\n' "$name" > "$CADDY/conf.d/shop.caddy"
        code=0
        output=$(check_shop) || code=$?
        assert_eq 7 "$code" "refuse import $name"
        assert_eq shop.test "$output" "name the host for $name"
    done

    # A snippet declared later must not hide an earlier file import from the check.
    cp "$CADDY/errors.inc" "$CADDY/conf.d/late"
    printf 'shop.test {\n import late\n}\n(late) {\n respond 200\n}\n' > "$CADDY/conf.d/shop.caddy"
    code=0
    output=$(check_shop) || code=$?
    assert_eq 7 "$code" "resolve names in the original order"
    printf 'shop.test {\n "import" errors\n}\n' > "$CADDY/conf.d/shop.caddy"
    code=0
    output=$(check_shop) || code=$?
    assert_eq 7 "$code" "quoted import directive"
}

test_harmless_import_is_accepted() {
    if ! docker info >/dev/null 2>&1; then skip_test "Docker is unavailable for the Caddy test."; return; fi
    real_caddy
    printf '(safe) {\n import headers.inc\n}\n(cf-only) {\n @notcf not remote_ip 192.0.2.0/24\n respond @notcf "Forbidden" 403\n}\nimport conf.d/*.caddy\n' > "$CADDY/Caddyfile"
    printf '# handle_errors\nheader X-Test "ok"\n' > "$CADDY/headers.inc"
    printf 'shop.test {\n import cf-only\n import safe\n file_server\n}\nother.test {\n handle_errors {\n respond 204\n }\n}\n' > "$CADDY/conf.d/shop.caddy"
    local code=0
    check_shop >/dev/null || code=$?
    assert_eq 0 "$code" "a harmless nested import and another site's errors"
    route shop.test >/dev/null || code=$?
    check_shop >/dev/null || code=$?
    assert_eq 0 "$code" "a previous fallback is safe"
    printf 'handle_errors 502 {\n respond 200\n}\n' > "$CADDY/headers.inc"
    check_shop >/dev/null || code=$?
    assert_eq 7 "$code" "an extra handler on reinstall is unsafe"
}

test_multiline_text_is_refused_before_publish() {
    local quote code output
    printf '#!/bin/bash\nexit 0\n' > "$TEST_TMPDIR/bin/docker"
    chmod +x "$TEST_TMPDIR/bin/docker"
    printf 'shop.test {\n respond "quoted # text" 200 # `\n}\n' > "$CADDY/conf.d/shop.caddy"
    assert_true check_shop
    for quote in '`' '"'; do
        printf 'shop.test {\n respond %sfirst\n}\nlast%s 200\n}\n' "$quote" "$quote" > "$CADDY/conf.d/shop.caddy"
        code=0
        output=$(check_shop) || code=$?
        assert_eq 7 "$code" "refuse multiline $quote"
        assert_eq shop.test "$output" "name the host"
    done
}

test_route_inside_page_text_is_rolled_back() {
    if ! docker info >/dev/null 2>&1; then skip_test "Docker is unavailable for the Caddy test."; return; fi
    real_caddy
    local file="$CADDY/conf.d/shop.caddy" code=0
    printf 'http://shop.test {\n respond `first\n}\nlast` 200\n}\n' > "$file"
    cp "$file" "$TEST_TMPDIR/before"
    printf '#!/bin/bash\ntouch "$SP_CADDY_DIR/reloaded"\n' > "$TEST_TMPDIR/bin/systemctl"
    route shop.test >/dev/null || code=$?
    assert_eq 6 "$code" "direct route also refuses multiline page text"
    assert_true cmp "$file" "$TEST_TMPDIR/before"
    assert_false test -e "$CADDY/reloaded"

    # A site opening inside a different page can fool the line reader even at the start of a block.
    printf 'http://other.test {\n respond `first\n}\nhttp://shop.test {\n}\nlast` 200\n}\n' > "$file"
    cp "$file" "$TEST_TMPDIR/before"
    code=0
    route shop.test >/dev/null || code=$?
    assert_eq 6 "$code" "roll back the route in the other site's response"
    assert_true cmp "$file" "$TEST_TMPDIR/before"
    assert_false test -e "$CADDY/reloaded"
}

test_site_with_its_own_consent_matcher_works() {
    if ! docker info >/dev/null 2>&1; then skip_test "Docker is unavailable for the Caddy test."; return; fi
    real_caddy
    local code=0
    printf 'http://shop.test {\n @consent path /privacy\n respond @consent "original"\n}\n' > "$CADDY/conf.d/shop.caddy"
    route shop.test >/dev/null || code=$?
    assert_eq 0 "$code" "Caddy accepts both matchers"
    assert_contains "$(cat "$CADDY/conf.d/shop.caddy")" "@stackpilot_consent" "namespaced matcher"
}

run_tests "$0"
