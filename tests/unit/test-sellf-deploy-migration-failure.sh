#!/bin/bash
set -e
cd "$(dirname "$0")/../.."
REPO_ROOT=$(mktemp -d)
trap 'rm -rf "$REPO_ROOT"' EXIT
mkdir "$REPO_ROOT/local"
printf '%s\n' '#!/bin/bash' 'echo "attempt $INSTANCE"' 'exit 9' > "$REPO_ROOT/local/setup-supabase-migrations.sh"
chmod +x "$REPO_ROOT/local/setup-supabase-migrations.sh"
sed -n '/^# SELLF POST-INSTALLATION CONFIGURATION/,/^# PHASE 3:/p' local/deploy.sh > "$REPO_ROOT/phase"
echo 'echo reached-domain' >> "$REPO_ROOT/phase"
APP_NAME=sellf
DOMAIN=shop.example.com
SSH_ALIAS=fixture
SUPABASE_MODE=cloud
msg() { echo "$1"; }
sellf_configure_supabase_post_install() { echo reached-auth; }
for INSTANCE in '' custom; do
    EXPECTED=${INSTANCE:-shop}
    if (source "$REPO_ROOT/phase") > "$REPO_ROOT/log" 2>&1; then
        echo 'Deployment succeeded after failed migrations'
        exit 1
    fi
    grep -q "attempt $EXPECTED" "$REPO_ROOT/log"
    grep -q "SSH_ALIAS=fixture INSTANCE=$EXPECTED .*setup-supabase-migrations.sh" "$REPO_ROOT/log"
    if grep -q reached- "$REPO_ROOT/log"; then exit 1; fi
done
