#!/bin/bash
set -e
cd "$(dirname "$0")/../.."
D=$(mktemp -d)
trap 'rm -rf "$D"' EXIT
mkdir -p "$D"/sellf-{a,b}/admin-panel
eval "$(sed -n '/^find_dir() {/,/^}/p' apps/sellf/apply-migrations.sh | sed "s|/opt/stacks|$D|g;s|/root|$D/old|g")"
[[ $(find_dir b) == "$D/sellf-b" ]]
test -z "$(find_dir missing)" || exit 1
grep -q '/auth/callback' lib/sellf-setup.sh
if find_dir ''; then exit 1; fi
export PATH="$PWD/tests/mocks:$PATH" MOCK_CURL_LOG="$D/log"
export MOCK_CURL_RESPONSE='{"site_url":"https://b.example.com","uri_allow_list":"https://old.example.com"}'
source lib/sellf-setup.sh
server_exec() { bash -c "${1//\/opt\/stacks/$D}"; }
configure_supabase_settings b.example.com '' mock >/dev/null
grep -q 'https://old.example.com,https://b.example.com/auth/callback' "$D/log"
