#!/bin/bash

# StackPilot - n8n Logic Export
# Exports Workflows (JSON) and Credentials (Encrypted) from running n8n container.
# CRITICAL: This backs up data regardless of where the DB is (SQLite/Postgres).
# Author: Paweł (Lazy Engineer)

set -eo pipefail
# shellcheck source=lib/i18n.sh
source "${STACKPILOT_LIB:-$(dirname "$0")/../../lib}/i18n.sh"
msg "$MSG_N8N_SAVE_KEY"

STACK_DIR="/opt/stacks/n8n"
BACKUP_DIR="/opt/stacks/n8n/backups"
echo "--- 📦 n8n Logical Backup Start ---"

if [ ! -d "$STACK_DIR" ]; then
    echo "❌ n8n directory not found at $STACK_DIR"
    exit 1
fi

cd "$STACK_DIR"

sudo mkdir -p "$BACKUP_DIR"
TARGET_DIR=$(sudo mktemp -d "$BACKUP_DIR/$(date +%Y-%m-%d_%H-%M-%S).XXXXXX")
TIMESTAMP=${TARGET_DIR##*/}
trap 'sudo rm -rf "$TARGET_DIR" "$TARGET_DIR.tar.gz"' EXIT

echo "1. Exporting Workflows (JSON)..."
# We run the export command INSIDE the container
# --all: all workflows
# --pretty: readable JSON
sudo docker compose exec -T n8n n8n export:workflow --all --pretty --output=/tmp/workflows.json

# Copy out of container
# Assuming n8n user inside container has access to write to /tmp
# We need to copy it from container to host
CONTAINER_ID=$(sudo docker compose ps -q n8n)
sudo docker cp "$CONTAINER_ID:/tmp/workflows.json" "$TARGET_DIR/workflows.json"

echo "2. Exporting Credentials (Encrypted)..."
# Warning: These are encrypted with N8N_ENCRYPTION_KEY.
# You CANNOT restore them without the key used by this instance!
sudo docker compose exec -T n8n n8n export:credentials --all --output=/tmp/credentials.json
sudo docker cp "$CONTAINER_ID:/tmp/credentials.json" "$TARGET_DIR/credentials.json"

# Keep only setting names, never values or comments.
FILES=(docker-compose.yaml)
if sudo test -f .env; then FILES+=(.env); fi
sudo awk -v notice="$MSG_N8N_KEY_NOTICE" 'BEGIN { print "# " notice } {
    sub(/^[[:space:]-]*/, "")
    if (match($0, /^[A-Z_][A-Z_0-9]*[=:]/)) print substr($0,1,RLENGTH-1) "="
}' "${FILES[@]}" | sort -u | sudo tee "$TARGET_DIR/configuration.txt" >/dev/null

echo "3. Compressing..."
cd "$BACKUP_DIR"
sudo install -m 600 /dev/null "$TARGET_DIR.tar.gz"
sudo tar -czf "$TARGET_DIR.tar.gz" "$TIMESTAMP"
sudo mv "$TARGET_DIR.tar.gz" "n8n_backup_$TIMESTAMP.tar.gz"

if [ "${1:-}" = --key-saved ]; then
    ARCHIVES=()
    for FILE in n8n_backup_????-??-??_??-??*.tar.gz; do
        if [ "$FILE" != "n8n_backup_$TIMESTAMP.tar.gz" ]; then ARCHIVES+=("$FILE"); fi
    done
    if (( ${#ARCHIVES[@]} > 6 )); then
        sudo rm -f -- "${ARCHIVES[@]:0:${#ARCHIVES[@]}-6}"
    fi
fi

echo "✅ Backup saved to: $BACKUP_DIR/n8n_backup_$TIMESTAMP.tar.gz"
echo "👉 The server backup (./local/setup-backup.sh) includes $BACKUP_DIR."
