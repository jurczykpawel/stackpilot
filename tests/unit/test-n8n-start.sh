#!/bin/bash
set -e
cd "$(dirname "$0")/../.."
ROOT=$PWD
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
source lib/validation.sh
source lib/providers/mikrus/hooks.sh
msg() { :; }
sleep() { :; }
curl() {
    touch "$TMP/registered"
    echo '{"domain" : "demo.byst.re"}'
}
ATTEMPTS=0
server_exec() {
    case "$1" in
        cat*|hostname) echo fake ;;
        *curl*) ATTEMPTS=$((ATTEMPTS+1)); [ "$ATTEMPTS" -ge "$READY" ] ;;
        *) echo "$1" > "$TMP/update" ;;
    esac
}
READY=3
DOMAIN=-
YES_MODE=true
provider_post_deploy n8n 5678 - cytrus
[ "$DOMAIN" = demo.byst.re ]
grep -q 'N8N_HOST=demo.byst.re' "$TMP/update"
grep -q 'WEBHOOK_URL=https://demo.byst.re/' "$TMP/update"
grep -q 'compose up -d.*n8n' "$TMP/update"
rm "$TMP/registered"
READY=999
YES_MODE=false
if provider_post_deploy n8n 5678 - cytrus <<<y; then exit 1; fi
[ ! -e "$TMP/registered" ]

grep -q 'Alias = "vps"' local/setup-ssh.ps1
for LANG_FILE in locale/{en,pl}.sh; do
    grep -F 'MSG_DOM_CHOOSE=' "$LANG_FILE" | grep -F '[1-%s]'
done

# Run the README form without a checkout beside the script.
export ROOT
curl() { cat "$ROOT/${2#*/main/}"; }
export -f curl
cd "$TMP"
TOOLBOX_LANG=en TERM=xterm bash <(cat "$ROOT/local/setup-ssh.sh") </dev/null >output 2>&1 || true
grep -q 'Host and Port are required' output
