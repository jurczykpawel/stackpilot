#!/bin/bash

# The shop administrator address (SELLF_ADMIN_EMAIL) across the Sellf installers,
# plus the sign-in code settings of setup-supabase-email.sh.
# No network and no servers: every external command is a stub.

set -e

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$TESTS_DIR/../.." && pwd)"
LIB="$REPO_ROOT/apps/sellf/release-verify.sh"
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

admin_lines() {
    grep '^SELLF_ADMIN_EMAIL=' "$1" 2>/dev/null || true
}

# =============================================================================
# Shared rule
# =============================================================================

normalize() {
    bash -c 'source "$1"; sellf_normalize_admin_email "$2"' _ "$LIB" "$1"
}

test_valid_address_is_lowercased() {
    assert_eq "ania.k+sklep@sklep.co.pl" "$(normalize 'Ania.K+Sklep@Sklep.CO.pl')"
}

test_malformed_addresses_are_rejected() {
    local bad
    for bad in 'ania@sklep' 'ania' '@sklep.pl' 'ania@.pl' 'ania@sklep.' 'a@b@sklep.pl' \
        'a nia@sklep.pl' $'ania@sklep.pl\nX=1' $'ania@sklep.pl\r' 'a"b@sklep.pl' "a'b@sklep.pl" \
        'a$b@sklep.pl' 'a`b@sklep.pl' 'a\b@sklep.pl' 'a#b@sklep.pl' 'a;b@sklep.pl'; do
        assert_false normalize "$bad"
    done
}

test_typed_answer_is_normalized() {
    local out
    out=$(printf 'Ania@Sklep.pl\n' | bash -c 'source "$1"; sellf_resolve_admin_email true >/dev/null; echo "$SELLF_ADMIN_EMAIL"' _ "$LIB")
    assert_eq "ania@sklep.pl" "$out"
}

# =============================================================================
# apps/sellf/install.sh
# =============================================================================

# The real installer with /opt/stacks moved into the tmp dir. Docker mode stops at
# the image download (curl stub fails), after .env.local is written.
run_install() {
    sed "s#/opt/stacks#$TEST_TMPDIR/stacks#g" "$REPO_ROOT/apps/sellf/install.sh" > "$TEST_TMPDIR/install.sh"
    stub docker
    stub curl 'exit 1'
    run_stubbed env DOMAIN=shop.example.com RUNTIME=docker YES_MODE=true SELLF_RELEASE_LIB="$LIB" \
        SUPABASE_URL=https://x.supabase.co SUPABASE_ANON_KEY=a SUPABASE_SERVICE_KEY=s \
        bash "$TEST_TMPDIR/install.sh" "$@"
    ENV_FILE="$TEST_TMPDIR/stacks/sellf-shop/admin-panel/.env.local"
}

test_install_writes_the_address_once() {
    run_install --admin-email=Ania@Sklep.pl
    assert_eq "SELLF_ADMIN_EMAIL=ania@sklep.pl" "$(admin_lines "$ENV_FILE")"
}

test_reinstall_keeps_the_existing_address() {
    run_install --admin-email=stary@sklep.pl
    run_install --admin-email=nowy@sklep.pl
    assert_eq "SELLF_ADMIN_EMAIL=stary@sklep.pl" "$(admin_lines "$ENV_FILE")"
    assert_contains "$OUT" "stary@sklep.pl" "says which address stays"
}

test_install_yes_without_address_warns_and_continues() {
    run_install
    assert_contains "$OUT" "No shop administrator email"
    assert_true test -f "$ENV_FILE"
    assert_eq "" "$(admin_lines "$ENV_FILE")"
}

test_update_without_address_stays_quiet() {
    # A running shop already has its administrator
    printf 'A=1\n' > "$TEST_TMPDIR/env"
    OUT=$(UPDATE_MODE=true bash -c 'source "$1"; sellf_ensure_admin_email "$2"' _ "$LIB" "$TEST_TMPDIR/env" 2>&1)
    assert_eq "" "$OUT"
    OUT=$(UPDATE_MODE=true SELLF_ADMIN_EMAIL=ania@sklep.pl bash -c 'source "$1"; sellf_ensure_admin_email "$2"' _ "$LIB" "$TEST_TMPDIR/env" 2>&1)
    assert_eq "SELLF_ADMIN_EMAIL=ania@sklep.pl" "$(admin_lines "$TEST_TMPDIR/env")"
}

test_install_rejects_bad_address_before_touching_the_server() {
    SELLF_ADMIN_EMAIL=ania@sklep run_install
    assert_eq "1" "$RC"
    assert_contains "$OUT" "Enter a full address"
    assert_false test -e "$TEST_TMPDIR/stacks"
    assert_eq "" "$(cat "$CALLS")" "no docker or download call"
}

# =============================================================================
# local/deploy.sh
# =============================================================================

run_deploy() {
    stub ssh 'if [ "$1" = "-G" ]; then echo "hostname mock.example.com"; echo "user root"; else echo 4000; fi'
    stub scp
    stub curl 'exit 1'
    run_stubbed bash "$REPO_ROOT/local/deploy.sh" sellf --ssh=mock "$@"
}

test_deploy_rejects_bad_address_without_connecting() {
    run_deploy --admin-email=ania@sklep
    assert_eq "1" "$RC"
    assert_contains "$OUT" "Podaj pełny adres, np. ania@sklep.pl"
    assert_eq "" "$(cat "$CALLS")" "ssh is never called"
}

test_deploy_passes_the_address_to_the_installer() {
    SUPABASE_URL=https://x.supabase.co SUPABASE_ANON_KEY=a SUPABASE_SERVICE_KEY=s \
        run_deploy --admin-email=Ania@Sklep.pl --domain-type=local --yes --dry-run
    assert_eq "0" "$RC"
    # the dry-run line carries %q-escaped bytes, so match it byte by byte
    assert_contains "$(printf '%s' "$OUT" | LC_ALL=C grep -ao "SELLF_ADMIN_EMAIL='[^']*'")" "SELLF_ADMIN_EMAIL='ania@sklep.pl'"
}

# =============================================================================
# install-vercel.sh / install-netlify.sh / install-coolify.sh
# =============================================================================

cloud_stubs() {
    mkdir -p "$TEST_TMPDIR/repo/admin-panel" "$TEST_TMPDIR/repo/supabase/migrations"
    touch "$TEST_TMPDIR/repo/admin-panel/package.json" "$TEST_TMPDIR/repo/netlify.toml"
    stub sleep
    stub ssh 'exit 1'
    stub stripe 'case "$1" in config) echo "test_mode_api_key = x" ;; *) echo "{\"id\":\"we_1\",\"secret\":\"whsec_1\"}" ;; esac'
    stub supabase 'case "$2" in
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

test_vercel_sets_the_production_variable() {
    run_cloud install-vercel.sh "${VERCEL_ARGS[@]}" --admin-email Ania@Sklep.pl
    assert_eq "0" "$RC"
    assert_contains "$(cat "$CALLS")" "vercel env add SELLF_ADMIN_EMAIL production --value ania@sklep.pl"
}

test_netlify_sets_the_variable() {
    run_cloud install-netlify.sh --admin-email Ania@Sklep.pl
    assert_eq "0" "$RC"
    assert_contains "$(cat "$CALLS")" "netlify env:set SELLF_ADMIN_EMAIL ania@sklep.pl"
}

test_vercel_and_netlify_without_address_warn_and_continue() {
    run_cloud install-vercel.sh "${VERCEL_ARGS[@]}"
    assert_eq "0" "$RC"
    assert_contains "$OUT" "Brak adresu administratora"
    run_cloud install-netlify.sh
    assert_eq "0" "$RC"
    assert_contains "$OUT" "Brak adresu administratora"
    assert_not_contains "$(cat "$CALLS")" "SELLF_ADMIN_EMAIL"
}

test_cloud_installers_reject_a_bad_address_first() {
    local script extra
    for script in install-vercel.sh install-netlify.sh install-coolify.sh; do
        extra=""
        [ "$script" != install-coolify.sh ] || extra=yes
        : > "$CALLS"
        run_cloud "$script" ${extra:+--ssh-host x} --admin-email ania@sklep
        assert_eq "1" "$RC" "$script"
        assert_contains "$OUT" "ania@sklep.pl" "$script"
        assert_eq "" "$(cat "$CALLS")" "$script runs no external command"
    done
}

test_coolify_self_hosted_without_address_and_terminal_fails() {
    run_cloud install-coolify.sh --ssh-host my-vps
    assert_eq "1" "$RC"
    assert_contains "$OUT" "--admin-email"
    assert_eq "" "$(cat "$CALLS")" "nothing is contacted"
}

test_coolify_self_hosted_uses_the_address_for_the_coolify_account() {
    run_cloud install-coolify.sh --ssh-host my-vps --admin-email Ania@Sklep.pl
    assert_contains "$OUT" "SSH host:"
    assert_not_contains "$OUT" "--admin-email"
    assert_contains "$(cat "$REPO_ROOT/apps/sellf/install-coolify.sh")" 'email=$ADMIN_EMAIL'
    assert_not_contains "$(cat "$REPO_ROOT/apps/sellf/install-coolify.sh")" "@gmail.com"
}

test_coolify_cloud_sets_the_application_variable() {
    run_cloud install-coolify.sh "${COOLIFY_CLOUD_ARGS[@]}" --admin-email Ania@Sklep.pl
    assert_eq "0" "$RC"
    assert_contains "$(cat "$CALLS")" '{"key":"SELLF_ADMIN_EMAIL","value":"ania@sklep.pl"}'
}

test_coolify_cloud_without_address_warns() {
    run_cloud install-coolify.sh "${COOLIFY_CLOUD_ARGS[@]}"
    assert_eq "0" "$RC"
    assert_contains "$OUT" "Brak adresu administratora"
    assert_not_contains "$(cat "$CALLS")" "SELLF_ADMIN_EMAIL"
}

# =============================================================================
# local/setup-supabase-email.sh
# =============================================================================

test_supabase_auth_payload_sets_the_sign_in_code() {
    mkdir -p "$TEST_TMPDIR/home/.config/supabase"
    echo token > "$TEST_TMPDIR/home/.config/supabase/access_token"
    stub curl 'case "$*" in
        *PATCH*) while [ $# -gt 1 ]; do [ "$1" = "-d" ] && printf "%s" "$2" > "$HOME/payload"; shift; done; echo "{}" ;;
        *api-keys*) echo "[{\"name\":\"anon\",\"api_key\":\"a\"},{\"name\":\"service_role\",\"api_key\":\"s\"}]" ;;
        *) echo "[{\"id\":\"abc\",\"name\":\"shop\"}]" ;;
    esac'
    OUT=$(printf '1\nsmtp.example.com\n587\nu@example.com\npw\nno@example.com\nShop\n' \
        | HOME="$TEST_TMPDIR/home" PATH="$TEST_TMPDIR/bin:$PATH" bash "$REPO_ROOT/local/setup-supabase-email.sh" 2>&1) && RC=0 || RC=$?
    assert_eq "0" "$RC"
    assert_true jq -e '.mailer_otp_length == 10 and .mailer_otp_exp == 1800' "$TEST_TMPDIR/home/payload"
    assert_contains "$OUT" "10 digits"
    assert_contains "$OUT" "1800"
    assert_contains "$OUT" "CAPTCHA"
}

run_tests "$0"
