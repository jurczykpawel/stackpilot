#!/bin/bash

# StackPilot - SSH Configurator
# Configures SSH connection to a VPS server (key + alias).
# Author: Paweł (Lazy Engineer)
#
# Usage:
#   bash local/setup-ssh.sh
#   bash <(curl -s https://raw.githubusercontent.com/jurczykpawel/stackpilot/main/local/setup-ssh.sh)

# Parse the entire script before switching piped stdin to the terminal.
{
GREEN="${GREEN:-\033[0;32m}"
BLUE="${BLUE:-\033[0;34m}"
YELLOW="${YELLOW:-\033[1;33m}"
RED="${RED:-\033[0;31m}"
NC="${NC:-\033[0m}"

if [ -z "${BASH_SOURCE[0]:-}" ]; then
    exec </dev/tty || exit 1
fi
_SSHC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-/dev/stdin}")" && pwd)"
if [ -f "$_SSHC_DIR/../lib/i18n.sh" ]; then
    source "$_SSHC_DIR/../lib/i18n.sh" || exit 1
else
    REPO_ROOT=$(mktemp -d) || exit 1
    trap 'rm -rf "$REPO_ROOT"' EXIT
    mkdir "$REPO_ROOT/lib" "$REPO_ROOT/locale" || exit 1
    for FILE in lib/i18n.sh locale/en.sh locale/pl.sh; do
        curl -fsSL "https://raw.githubusercontent.com/jurczykpawel/stackpilot/main/$FILE" > "$REPO_ROOT/$FILE" || exit 1
    done
    source "$REPO_ROOT/lib/i18n.sh" || exit 1
fi

# This script only runs on the local machine (configures SSH TO the server)
if [ -f /opt/stackpilot/.server-marker ]; then
    msg "$MSG_SSHC_LOCAL_ONLY"
    exit 1
fi

clear
msg "$MSG_SSHC_HEADER_LINE"
msg "$MSG_SSHC_HEADER_TITLE"
msg "$MSG_SSHC_HEADER_LINE"
echo ""
msg "$MSG_SSHC_INTRO"
msg "$MSG_SSHC_INTRO2"
msg "$MSG_SSHC_INTRO3"
echo ""
msg "$MSG_SSHC_PREPARE"
echo ""

# 1. Collect data (env vars override interactive prompts — used for testing/automation)
if [ -z "$SSHC_HOST" ]; then read -p "$(msg_n "$MSG_SSHC_PROMPT_HOST")" HOST; else HOST="$SSHC_HOST"; fi
if [ -z "$SSHC_PORT" ]; then read -p "$(msg_n "$MSG_SSHC_PROMPT_PORT")" PORT; else PORT="$SSHC_PORT"; fi
if [ -z "$SSHC_USER" ]; then read -p "$(msg_n "$MSG_SSHC_PROMPT_USER")" USER; else USER="$SSHC_USER"; fi
USER=${USER:-root}
if [ -z "$SSHC_ALIAS" ]; then read -p "$(msg_n "$MSG_SSHC_PROMPT_ALIAS")" ALIAS; else ALIAS="$SSHC_ALIAS"; fi
ALIAS=${ALIAS:-vps}

if [[ -z "$HOST" || -z "$PORT" ]]; then
    msg "$MSG_SSHC_MISSING"
    exit 1
fi

echo ""

# 2. Generate SSH key (if it doesn't exist)
KEY_PATH="${SSHC_KEY_PATH:-$HOME/.ssh/id_ed25519}"
if [ ! -f "$KEY_PATH" ]; then
    msg "$MSG_SSHC_KEY_GENERATING"
    mkdir -p "$HOME/.ssh" && chmod 700 "$HOME/.ssh"
    ssh-keygen -t ed25519 -f "$KEY_PATH" -N "" -C "vps_key"
    msg "$MSG_SSHC_KEY_GENERATED"
else
    msg "$MSG_SSHC_KEY_EXISTS"
fi

# 3. Copy key to server
echo ""
msg "$MSG_SSHC_COPY_KEY"
echo ""

if [ "${SSHC_SKIP_COPY:-}" != "1" ]; then
    ssh-copy-id -i "$KEY_PATH.pub" -p "$PORT" "$USER@$HOST"
    if [ $? -ne 0 ]; then
        msg "$MSG_SSHC_COPY_FAIL"
        exit 1
    fi
else
    echo "  (key already deployed — skipping ssh-copy-id)"
fi

# 4. Configure ~/.ssh/config

# write_ssh_config CONFIG_FILE ALIAS HOST PORT USER KEY_PATH
# Returns 0 on success, 1 if alias already exists.
write_ssh_config() {
    local config_file="$1" alias="$2" host="$3" port="$4" user="$5" key_path="$6"
    [ ! -f "$config_file" ] && touch "$config_file" && chmod 600 "$config_file"
    if awk -v name="$alias" '
        tolower($1) == "host" {
            for (i=2; i<=NF && $i !~ /^#/; i++)
                if (tolower($i) == tolower(name)) found=1
        }
        END {exit !found}' "$config_file"; then
        return 1
    fi
    cat >> "$config_file" <<EOF

Host $alias
    HostName $host
    Port $port
    User $user
    IdentityFile $key_path
    IdentitiesOnly yes
    ServerAliveInterval 60
EOF
}

CONFIG_FILE="$HOME/.ssh/config"
until write_ssh_config "$CONFIG_FILE" "$ALIAS" "$HOST" "$PORT" "$USER" "$KEY_PATH"; do
    msg "$MSG_SSHC_ALIAS_EXISTS" "$ALIAS"
    read -r -p "$(msg_n "$MSG_SSHC_PROMPT_ALIAS")" ALIAS || exit 1
    ALIAS=${ALIAS:-vps}
done
msg "$MSG_SSHC_ALIAS_ADDED" "$ALIAS"

echo ""
msg "$MSG_SSHC_DONE"
echo ""
msg "$MSG_SSHC_CONNECT" "$ALIAS"
echo ""
exit 0
}
