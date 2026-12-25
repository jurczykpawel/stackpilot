#!/bin/bash
# Functions and variables are consumed by the extracted update handlers.
# shellcheck disable=SC2329,SC2034,SC1091
set -e
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
cd "$TMP"
export STACKPILOT_LIB="$ROOT/lib" TOOLBOX_LANG=en
mkdir backups
echo N8N_ENCRYPTION_KEY=test-secret > .env
printf '      - DB_POSTGRESDB_PASSWORD=test-secret\n      POSTGRES_PASSWORD: test-secret\n' > docker-compose.yaml
for i in {1..8}; do touch "backups/n8n_backup_2000-01-0${i}_00-00.tar.gz"; done
sudo() {
    case "$1" in
        docker) if [ "$2" = cp ]; then echo '[]' > "$4"; fi ;;
        install) touch "$4" ;;
        *) "$@" ;;
    esac
}
export -f sudo
sed "s|/opt/stacks/n8n|$TMP|g" "$ROOT/apps/n8n/backup.sh" > backup.sh
bash backup.sh > log
tar -xzf backups/n8n_backup_*.*.tar.gz
if grep -rq test-secret ./20* log; then exit 1; fi
grep -q Vaultwarden log
grep -q DB_POSTGRESDB_PASSWORD ./*/configuration.txt
test "$(find backups -name "*.tar.gz" | wc -l)" -eq 9
bash backup.sh --key-saved > log
test "$(find backups -name "*.tar.gz" | wc -l)" -eq 7
INSTALL_DIR=$TMP
touch .env.local.backup
eval "$(grep 'rm -f .*\.env.local.backup' "$ROOT/apps/sellf/update.sh")"
test ! -e .env.local.backup
sed -n '/^finish_update()/,/^}/p' "$ROOT/apps/immich/update.sh" > finish.sh
for RESULT in true false; do
    mkdir state.lock
    touch previous.env
    (
        source finish.sh
        rollback() { "$RESULT"; }
        release_images() { :; }
        STATE=state PHASE=database RECOVERY=$TMP
        finish_update
    ) || true
    if "$RESULT"; then test ! -f previous.env; else test -f previous.env; fi
done
