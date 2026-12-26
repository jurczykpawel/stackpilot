#!/bin/bash
set -e
cd "$(dirname "$0")/../.."
for SCRIPT in apps/poststack/{install,update}.sh; do
    BLOCK=$(sed -n '/location = \/api\/v1\/media {/,/^    }/p' "$SCRIPT")
    grep -q 'client_max_body_size 4096M;' <<< "$BLOCK"
    grep -q 'proxy_request_buffering off;' <<< "$BLOCK"
    grep -q 'proxy_read_timeout 3600s;' <<< "$BLOCK"
done
grep -q 'client_max_body_size 10M;' apps/poststack/install.sh
STACK_DIR=$(mktemp -d)
trap 'rm -rf "$STACK_DIR"' EXIT
sudo() { "$@"; }
echo '    location / { # custom
    }' > "$STACK_DIR/nginx.conf"
migration() { sed -n '/^# Keep this migration/,/^# End media migration/p' "$1"; }
[[ $(migration apps/poststack/install.sh) == "$(migration apps/poststack/update.sh)" ]]
for PASS in 1 2; do
    eval "$(migration apps/poststack/update.sh)"
done
grep -q custom "$STACK_DIR/nginx.conf"
grep -q custom "$STACK_DIR"/nginx.conf.bak.*
[[ $(grep -c '4096M' "$STACK_DIR/nginx.conf") == 1 ]]
