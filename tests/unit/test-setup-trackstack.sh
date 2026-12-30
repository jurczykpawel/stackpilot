#!/bin/bash

# Unit tests for local/setup-trackstack.sh. npm, git and deploy.sh are stand-ins;
# the script runs from a copy of the repository so the stand-in deploy.sh is the one it calls.

set -e

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$TESTS_DIR/../.." && pwd)"
source "$TESTS_DIR/test-runner.sh"

REAL_NODE="$(command -v node)"
CONFIG_VALUE="c2VjcmV0LWNvbnRhaW5lci1jb25maWc="

setup() {
    TEST_TMPDIR=$(mktemp -d)
    local repo="$TEST_TMPDIR/repo"
    mkdir -p "$repo/local" "$TEST_TMPDIR/bin" "$TEST_TMPDIR/ts/cookiestack-edge" "$TEST_TMPDIR/trackstack/brands"
    cp -R "$REPO_ROOT/lib" "$REPO_ROOT/locale" "$repo/"
    cp "$REPO_ROOT/local/setup-trackstack.sh" "$repo/local/" 2>/dev/null || true
    mkdir -p "$repo/system" "$TEST_TMPDIR/caddy/conf.d"
    cp "$REPO_ROOT/system/consent-server.sh" "$repo/system/" 2>/dev/null || true
    # The "server": ssh runs the command here, on a Caddy directory and a stack directory of its own
    printf '#!/bin/bash\nshift\necho "ssh" >> "$CALLS"\nexec bash -c "$*"\n' > "$TEST_TMPDIR/bin/ssh"
    printf '#!/bin/bash\nexec "$@"\n' > "$TEST_TMPDIR/bin/sudo"
    printf '#!/bin/bash\necho "docker $*" >> "$CALLS"\n' > "$TEST_TMPDIR/bin/docker"
    printf '#!/bin/bash\nexit 0\n' > "$TEST_TMPDIR/bin/systemctl"
    printf '#!/bin/bash\nexit "${CADDY_RC:-0}"\n' > "$TEST_TMPDIR/bin/caddy"
    CALLS="$TEST_TMPDIR/calls"
    : > "$CALLS"

    cat > "$repo/local/deploy.sh" <<'MOCK'
#!/bin/bash
echo "deploy $*" >> "$CALLS"
printf '%s' "$CONTAINER_CONFIG" > "$CALLS.config"
exit "${DEPLOY_RC:-0}"
MOCK
    printf '#!/bin/bash\necho "dns $*" >> "$CALLS"\nexit "${DNS_RC:-0}"\n' > "$repo/local/dns-add.sh"
    cat > "$TEST_TMPDIR/bin/npm" <<'MOCK'
#!/bin/bash
if [ "$1" = ci ]; then echo "ci $(basename "$PWD")" >> "$CALLS"; exit 0; fi
if [ "$3" = build ]; then
    echo "build $*" >> "$CALLS"
    if grep -q '"gtmId":"new"' "${@: -1}/brands/shop.json" && ! grep -q '^publish ' "$CALLS"; then exit 1; fi
    for h in ${HOSTS:-shop.example.org}; do
        mkdir -p "${@: -1}/dist/hosts/$h/_c"
        file="${@: -1}/dist/hosts/$h/_c/consent.js"
        echo "banner of $h" > "$file"
        if [[ " ${LOG_HOSTS:-} " == *" $h "* ]]; then
            echo 'let settings={"logPath":"/_c/log"};' >> "$file"
        fi
    done
    exit 0
fi
while [ "$1" != -- ]; do shift; done
shift
echo "$*" >> "$CALLS"
case "$1" in
    plan) exit "${PLAN_RC:-2}" ;;
    publish)
        if grep -q '"server"' "${@: -1}/instance.json" 2>/dev/null; then
            mkdir -p "${@: -1}/dist/server"
            echo release > "${@: -1}/dist/server/server.mjs"
            echo compose > "${@: -1}/dist/server/compose.yaml"
        fi
        [ "${PUBLISH_RC:-0}" != 1 ] || echo "trackstack: route is taken" >&2; exit "${PUBLISH_RC:-0}" ;;
    status) exit "${STATUS_RC:-0}" ;;
    server-config)
        printf '[{"id":"GTM-BBB222","urls":["https://t.shop.example.org"],"config":"%s"}]\n' "$CONFIG_VALUE"
        exit "${CONFIG_RC:-0}" ;;
esac
MOCK
    cat > "$TEST_TMPDIR/bin/git" <<'MOCK'
#!/bin/bash
echo "git $*" >> "$CALLS"
mkdir -p "${@: -1}/cookiestack-edge" "${@: -1}/.git"
MOCK
    cat > "$TEST_TMPDIR/fetch.cjs" <<'MOCK'
const fs = require("node:fs");
const {CALLS, BAD_RESPONSE} = process.env;
global.fetch = async (url, options) => {
    const request = new Request(url, options);
    fs.appendFileSync(CALLS, `probe ${request.method} ${request.url} ${request.headers.get("sec-fetch-site")} ${request.redirect} ${(await request.text()).length}\n`);
    const host = new URL(request.url).hostname;
    const bad = BAD_RESPONSE === "mixed" ? host.split(".")[0] : host === "blog.example.org" && BAD_RESPONSE;
    if (bad === "offline") throw Error("offline");
    if (bad === "missing" || !(process.env.LOG_HOSTS || "").split(" ").includes(host)) return new Response("Not found", {status: 404});
    if (bad === "first" && fs.readFileSync(CALLS, "utf8").split("status --").length === 2) return new Response("app");
    return new Response(bad === "body" ? "Forbidden page" : "Forbidden", {
        status: bad === "status" ? 200 : 403,
        headers: bad === "cache" ? {} : {"Cache-Control": bad === "joined" ? "public, max-age=3600, no-store" : "no-store"}
    });
};
MOCK
    cat > "$TEST_TMPDIR/bin/node" <<MOCK
#!/bin/bash
[ "\$1" = -p ] && { echo "\${NODE_MAJOR:-26}"; exit 0; }
exec "$REAL_NODE" --require "$TEST_TMPDIR/fetch.cjs" "\$@"
MOCK
    printf '#!/bin/bash\nexit 0\n' > "$TEST_TMPDIR/bin/sleep"
    chmod +x "$TEST_TMPDIR/bin/"* "$repo/local/deploy.sh"
    brand shop '{"domain":"shop.example.org","server":"new"}'
}

brand() {
    printf '{"groups":[{"sites":[{"hosts":["shop.example.org"]}]}],"tracking":[%s]}\n' "$2" > "$TEST_TMPDIR/trackstack/brands/$1.json"
}

# run_setup [VAR=value ...] — runs the script from the instance's parent with a relative path
run_setup() {
    (cd "$TEST_TMPDIR" && env CALLS="$CALLS" CONFIG_VALUE="$CONFIG_VALUE" HOME="$TEST_TMPDIR/home" \
        SP_CADDY_DIR="$TEST_TMPDIR/caddy" SP_CONSENT_DIR="$TEST_TMPDIR/stack" \
        TOOLBOX_LANG=en PATH="$TEST_TMPDIR/bin:$PATH" TRACKSTACK_DIR="$TEST_TMPDIR/ts" "$@" \
        bash repo/local/setup-trackstack.sh --instance=./trackstack --ssh=vps --domain-type=caddy ${YES---yes} 2>&1)
}

# First word of every recorded call, in order
steps() { awk '{print $1}' "$CALLS" | tr '\n' ' '; }

test_publishes_then_installs_the_server_at_its_address() {
    local output code=0 dir
    output=$(run_setup) || code=$?
    assert_eq 0 "$code" "succeeds: $output"
    assert_eq "check plan publish server-config deploy status " "$(steps)" "steps in order"
    dir="$(cd "$TEST_TMPDIR/trackstack" && pwd)"
    assert_contains "$(cat "$CALLS")" "publish --instance $dir" "instance path is absolute"
    assert_contains "$(cat "$CALLS")" "deploy sgtm --ssh=vps --domain-type=caddy --domain=t.shop.example.org --yes" "server at its address"
    assert_eq "$CONFIG_VALUE" "$(cat "$CALLS.config")" "configuration reaches deploy.sh"
    code=0
    run_setup STATUS_RC=1 > /dev/null || code=$?
    assert_eq 1 "$code" "the result is the result of status"
}

# The list of publish also names the server, which the next steps set up
test_says_what_of_the_list_it_does_itself() {
    local output
    output=$(run_setup)
    assert_contains "$output" "does the server part of the list" "after publish"
    output=$(run_setup PUBLISH_RC=1) || true
    assert_not_contains "$output" "does the server part of the list" "not after a failure"
    brand shop '{"domain":"shop.example.org"}'
    output=$(run_setup)
    assert_not_contains "$output" "does the server part of the list" "nothing to do on a server"
}

test_failed_publish_installs_nothing() {
    local output code=0
    output=$(run_setup PUBLISH_RC=1) || code=$?
    assert_eq 1 "$code" "fails"
    assert_contains "$output" "route is taken" "shows the message of TrackStack"
    assert_eq "check plan publish " "$(steps)" "nothing after publish"
}

test_silent_server_before_install_is_not_a_failure() {
    local code=0
    run_setup PUBLISH_RC=3 > /dev/null || code=$?
    assert_eq 0 "$code" "exit 3 of publish goes on"
    assert_eq "check plan publish server-config deploy status " "$(steps)" "server is installed"
}

test_no_server_container_skips_the_server() {
    local output code=0
    brand shop '{"domain":"shop.example.org"}'
    output=$(run_setup) || code=$?
    assert_eq 0 "$code" "succeeds: $output"
    assert_eq "check plan publish status " "$(steps)" "no server steps"
    assert_contains "$output" "no measurement server was set up" "says so"
}

test_several_servers_are_refused_before_publish() {
    local output code=0
    brand other '{"domain":"other.example.org","server":"GTM-CCC333"}'
    output=$(run_setup) || code=$?
    assert_eq 1 "$code" "refused"
    assert_eq "check " "$(steps)" "nothing is planned or published"
    assert_contains "$output" "GTM-CCC333  https://t.other.example.org" "lists the second server"
    assert_contains "$output" "https://t.shop.example.org" "lists the first server"
    assert_contains "$output" "server-config --instance" "gives the commands"
    assert_contains "$output" "deploy.sh sgtm" "gives the deploy command"

    : > "$CALLS"
    brand other '{"domain":"other.example.org","server":"GTM-BBB222"}'
    brand shop '{"domain":"shop.example.org","server":"GTM-BBB222"}'
    code=0
    run_setup > /dev/null || code=$?
    assert_eq 1 "$code" "one container with two addresses is refused too"
    assert_eq "check " "$(steps)" "before publish"
}

test_container_config_is_never_printed() {
    local output
    output=$(run_setup) || true
    assert_contains "$(cat "$CALLS")" "deploy sgtm" "the value was in play"
    assert_not_contains "$output" "$CONFIG_VALUE" "successful run"
    output=$(run_setup DEPLOY_RC=1) || true
    assert_not_contains "$output" "$CONFIG_VALUE" "failed install"
    output=$(run_setup CONFIG_RC=1) || true
    assert_not_contains "$output" "$CONFIG_VALUE" "failed server-config"
}

test_declined_confirmation_publishes_nothing() {
    local code=0
    printf 'n' | YES="" run_setup > /dev/null || code=$?
    assert_eq 1 "$code" "cancelled"
    assert_eq "check plan " "$(steps)" "nothing published"
}

test_dry_run_is_refused() {
    local code=0
    YES="--yes --dry-run" run_setup > /dev/null || code=$?
    assert_eq 1 "$code" "refused"
    assert_eq "" "$(steps)" "nothing runs"
}

test_clones_the_pinned_version_once() {
    local code=0
    run_setup TRACKSTACK_DIR= > /dev/null || code=$?
    assert_eq 0 "$code" "succeeds"
    assert_contains "$(cat "$CALLS")" "git clone --depth 1 --branch v1.1.1 https://github.com/jurczykpawel/trackstack.git" "pinned tag"
    assert_eq 2 "$(grep -c '^ci ' "$CALLS")" "both npm ci"
    run_setup TRACKSTACK_DIR= > /dev/null
    assert_eq 1 "$(grep -c '^git ' "$CALLS")" "second run reuses the clone"
}

test_old_node_stops_early() {
    local output code=0
    output=$(run_setup NODE_MAJOR=22) || code=$?
    assert_eq 1 "$code" "refused"
    assert_contains "$output" "Node.js 26" "says what is needed"
    assert_eq "" "$(steps)" "nothing runs"
}

# publish asks the address for an answer: a missing record would be remembered as missing for up to 30 minutes
test_cloudflare_record_is_made_before_publish() {
    local output code=0
    output=$(YES="--yes --domain-type=cloudflare" run_setup) || code=$?
    assert_eq 0 "$code" "succeeds: $output"
    assert_eq "check plan dns publish server-config deploy status " "$(steps)" "record first"
    assert_contains "$(cat "$CALLS")" "dns t.shop.example.org vps" "record of the server"
    : > "$CALLS"
    code=0
    YES="--yes --domain-type=cloudflare" run_setup DNS_RC=1 > /dev/null || code=$?
    assert_eq 1 "$code" "no record, no publication"
    assert_eq "check plan dns " "$(steps)" "nothing published"
}

test_failed_final_check_says_what_to_do() {
    local output
    output=$(run_setup STATUS_RC=1) || true
    assert_contains "$output" "up to 30 minutes" "a new address may need time"
    assert_contains "$output" "trackstack -- status --instance" "gives the command"
    output=$(run_setup)
    assert_not_contains "$output" "up to 30 minutes" "silent when all is well"
}

# An instance on your own server, and a site of shop.example.org behind Caddy
server_instance() {
    echo '{"hosting":{"type":"server"}}' > "$TEST_TMPDIR/trackstack/instance.json"
    printf 'shop.example.org {\n\troot * /var/www/shop\n\tfile_server\n}\n' > "$TEST_TMPDIR/caddy/conf.d/shop.example.org.caddy"
    : > "$TEST_TMPDIR/caddy/Caddyfile"
}

test_new_containers_reach_publish() {
    server_instance
    echo '{"groups":[{"sites":[{"hosts":["shop.example.org"],"gtmId":"new"}]}],"tracking":[{"domain":"shop.example.org","web":"new","server":"new"}]}' > "$TEST_TMPDIR/trackstack/brands/shop.json"
    local code=0
    run_setup > /dev/null || code=$?
    assert_eq 0 "$code" "new IDs can be assigned at publish"
    assert_contains "$(steps)" "plan publish build ssh" "build only after publish"
    assert_eq 1 "$(grep -c '^build ' "$CALLS")" "one build"
}

test_instance_without_hosts_installs_only_the_measurement_server() {
    server_instance
    echo '{"groups":[],"tracking":[{"domain":"shop.example.org","server":"new"}]}' > "$TEST_TMPDIR/trackstack/brands/shop.json"
    local code=0
    run_setup > /dev/null || code=$?
    assert_eq 0 "$code" "tracking without sites"
    assert_eq "check plan publish server-config deploy status " "$(steps)" "no banner steps"
}

test_module_only_hosts_get_the_banner() {
    server_instance
    echo '{}' > "$TEST_TMPDIR/trackstack/brands/shop.json"
    echo '{"hosting":{"type":"server"},"moduleOnlyHosts":["shop.example.org"]}' > "$TEST_TMPDIR/trackstack/instance.json"
    local code=0
    run_setup >/dev/null || code=$?
    assert_eq 0 "$code" "only module hosts"
    assert_true test -s "$TEST_TMPDIR/stack/hosts/shop.example.org/_c/consent.js"
    assert_contains "$(cat "$TEST_TMPDIR/caddy/conf.d/shop.example.org.caddy")" "host shop.example.org" "route installed"
}

test_module_only_host_without_a_block_stops_before_publish() {
    server_instance
    echo '{"hosting":{"type":"server"},"moduleOnlyHosts":["missing.example.org"]}' > "$TEST_TMPDIR/trackstack/instance.json"
    local output code=0
    output=$(run_setup) || code=$?
    assert_eq 1 "$code" "missing module host alongside a configured brand"
    assert_contains "$output" "missing.example.org" "names the missing host"
    assert_not_contains "$(steps)" "publish" "before publication"
}

test_custom_errors_name_the_host_and_manual_path() {
    server_instance
    printf 'shop.example.org {\n handle_errors 502 {\n respond 204\n }\n}\n' > "$TEST_TMPDIR/caddy/conf.d/shop.example.org.caddy"
    local output code=0
    output=$(run_setup) || code=$?
    assert_eq 1 "$code" "refused"
    assert_not_contains "$(steps)" "publish" "before publication"
    assert_contains "$output" "shop.example.org" "names the site"
    assert_contains "$output" "path C" "manual instructions"
    assert_contains "$output" "Python 3" "server prerequisite for imports"
    output=$(run_setup TOOLBOX_LANG=pl) || true
    assert_contains "$output" "Python 3" "server prerequisite in Polish"
}

logged_sites() {
    local hosts="$1"
    shift
    server_instance
    echo '{"hosting":{"type":"server"},"consentLog":{}}' > "$TEST_TMPDIR/trackstack/instance.json"
    printf '{"groups":[{"sites":[{"hosts":["%s"]}]}]}\n' "${hosts// /\",\"}" > "$TEST_TMPDIR/trackstack/brands/shop.json"
    printf '%s {\n file_server\n}\n' "${hosts// /, }" > "$TEST_TMPDIR/caddy/conf.d/shop.example.org.caddy"
    run_setup HOSTS="$hosts" LOG_HOSTS="$hosts" "$@"
}

test_choices_that_miss_the_log_are_reported() {
    local failure output code=0 hosts="shop.example.org"
    for failure in status body cache offline missing; do hosts="$hosts $failure.example.org"; done
    output=$(logged_sites "$hosts" BAD_RESPONSE=mixed) || code=$?
    assert_eq 1 "$code" "reject wrong responses even when status succeeds"
    assert_eq 6 "$(grep -c '^status ' "$CALLS")" "retry together with status"
    for failure in status body cache offline missing; do
        assert_eq 6 "$(grep -Fc "probe POST https://$failure.example.org/_c/log " "$CALLS")" "retry $failure"
        assert_contains "$output" "$failure.example.org" "name the host for $failure"
    done
    assert_not_contains "$output" "shop.example.org" "the working site is not blamed"
    assert_contains "$output" "consent log" "explain the missing choices"
    assert_contains "$output" "path C" "manual route"
    assert_not_contains "$output" "trackstack -- status" "status alone cannot diagnose a missing POST"
    output=$(logged_sites "shop.example.org blog.example.org" BAD_RESPONSE=cache TOOLBOX_LANG=pl) || true
    assert_contains "$output" "blog.example.org" "host in Polish"
    assert_contains "$output" "dziennika zgód" "log in Polish"
    assert_contains "$output" "ścieżki C" "manual route in Polish"
}

test_write_check_sends_nothing_to_the_log() {
    local output code=0 host
    output=$(logged_sites "shop.example.org blog.example.org" BAD_RESPONSE=first) || code=$?
    assert_eq 0 "$code" "second attempt succeeds"
    assert_eq 2 "$(grep -c '^status ' "$CALLS")" "retry together with status"
    for host in shop.example.org blog.example.org; do
        assert_eq 2 "$(grep -Fxc "probe POST https://$host/_c/log cross-site error 0" "$CALLS")" "$host empty cross-site POST, no redirects"
    done
    assert_not_contains "$output" "path C" "no warning after recovery"
}

test_site_with_its_own_cache_header_passes_the_write_check() {
    local output code=0
    output=$(logged_sites "shop.example.org blog.example.org" BAD_RESPONSE=joined) || code=$?
    assert_eq 0 "$code" "Caddy adds the site's Cache-Control to the container's: $output"
    assert_eq 1 "$(grep -c '^status ' "$CALLS")" "first attempt is enough"
}

test_host_without_logging_keeps_its_banner() {
    local code=0
    logged_sites "shop.example.org blog.example.org" LOG_HOSTS=shop.example.org >/dev/null || code=$?
    assert_eq 0 "$code" "only the shop logs choices"
    assert_eq 1 "$(grep -c '^probe POST https://blog.example.org/_c/log ' "$CALLS")" "also check the host without a log"
}

test_server_hosting_installs_banner_and_log() {
    local output code=0 stack
    server_instance
    stack="$TEST_TMPDIR/stack"
    echo '{"hosting":{"type":"server"},"consentLog":{}}' > "$TEST_TMPDIR/trackstack/instance.json"
    output=$(run_setup PUBLISH_RC=3 LOG_HOSTS=shop.example.org) || code=$?
    assert_eq 0 "$code" "succeeds: $output"
    assert_eq "check ssh docker plan publish build ssh docker server-config deploy status probe " \
        "$(steps)" "steps in order"
    assert_eq "compose.yaml hosts server.mjs " "$(ls "$stack" | tr '\n' ' ')" "the two release files and the copies"
    assert_true cmp "$TEST_TMPDIR/trackstack/dist/hosts/shop.example.org/_c/consent.js" "$stack/hosts/shop.example.org/_c/consent.js"
    assert_contains "$(cat "$CALLS")" "docker compose up -d --force-recreate --wait" "container started"
    assert_contains "$(cat "$TEST_TMPDIR/caddy/conf.d/shop.example.org.caddy")" "reverse_proxy 127.0.0.1:8790" "route"
    assert_contains "$output" "caddy-install.sh --tools-only" "no Cloudflare trust: says how to add it"

    echo 'client_ip_headers Cf-Connecting-IP X-Forwarded-For' > "$TEST_TMPDIR/caddy/Caddyfile"
    output=$(run_setup)
    assert_not_contains "$output" "caddy-install.sh" "silent with the trust"

    brand shop '{"domain":"shop.example.org"}'
    : > "$CALLS"
    code=0
    output=$(run_setup STATUS_RC=1) || code=$?
    assert_eq 1 "$code" "the result is the result of status"
    assert_eq 6 "$(grep -c '^status ' "$CALLS")" "status is retried without a measurement server too"
    assert_contains "$output" "trackstack -- status --instance" "gives the command"

    # read -p shows its question on a terminal only
    echo 'confirm() { echo "$1"; return 1; }' >> "$TEST_TMPDIR/repo/lib/cli-parser.sh"
    output=$(YES="" run_setup) || true
    assert_contains "$output" "consent log" "the question says what goes on the server"
    assert_contains "$output" "Caddy blocks of shop.example.org" "the question names the blocks"
}

test_host_missing_in_caddy_stops_before_publish() {
    local output code=0
    server_instance
    echo '{"groups":[{"sites":[{"hosts":["www.shop.example.org"]},{"hosts":["blog.example.org"]}]}]}' > "$TEST_TMPDIR/trackstack/brands/other.json"
    output=$(run_setup) || code=$?
    assert_eq 1 "$code" "refused"
    assert_contains "$output" "www.shop.example.org" "lists the first missing host"
    assert_contains "$output" "blog.example.org" "lists the second missing host"
    assert_contains "$output" "add-static-hosting.sh" "says how to add a site"
    assert_contains "$output" "add-app-hosting.sh" "says how to add an application"
    assert_eq "check ssh docker " "$(steps)" "nothing is published"
}

test_other_instance_is_refused_before_publish() {
    local output code=0
    server_instance
    mkdir -p "$TEST_TMPDIR/stack/hosts/other.example.org"
    output=$(run_setup) || code=$?
    assert_eq 1 "$code" "refused"
    assert_contains "$output" "other.example.org" "names what is there"
    assert_contains "$output" "CONSENT_REPLACE_INSTANCE=yes" "says how to confirm"
    assert_not_contains "$(steps)" "publish" "nothing is published"
    code=0
    output=$(run_setup CONSENT_REPLACE_INSTANCE=yes) || code=$?
    assert_contains "$output" "previous instance" "identifies the retained consent log"
    assert_contains "$output" "nothing was deleted" "explains that all entries remain"
    assert_eq 0 "$code" "confirmed"
    assert_eq "shop.example.org" "$(ls "$TEST_TMPDIR/stack/hosts")" "copies of this instance only"
}

test_retained_log_message_in_polish() {
    server_instance
    mkdir -p "$TEST_TMPDIR/stack/hosts/other.example.org"
    local output
    output=$(run_setup TOOLBOX_LANG=pl CONSENT_REPLACE_INSTANCE=yes)
    assert_contains "$output" "dziennik zgód poprzedniej instancji" "previous log identified"
    assert_contains "$output" "nic z niego nie usunięto" "no entries removed"
}

test_reinstall_keeps_the_log_volume() {
    local code=0
    server_instance
    run_setup > /dev/null || code=$?
    run_setup > /dev/null || code=$?
    assert_eq 0 "$code" "installs twice"
    assert_eq 2 "$(grep -c '^docker compose up ' "$CALLS")" "both installs start the container"
    assert_eq "" "$(grep -E 'down .*(-v|--volumes)|volume (rm|prune)' "$CALLS" || true)" "no command removes the volume"
}

test_cloudflare_and_files_hosting_run_as_before() {
    local type code
    for type in cloudflare files; do
        echo "{\"hosting\":{\"type\":\"$type\"}}" > "$TEST_TMPDIR/trackstack/instance.json"
        : > "$CALLS"
        code=0
        run_setup > /dev/null || code=$?
        assert_eq 0 "$code" "$type succeeds"
        assert_eq "check plan publish server-config deploy status " "$(steps)" "$type steps as before"
    done
}

run_tests "$0"
