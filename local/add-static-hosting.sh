#!/bin/bash

# StackPilot - Add Static Hosting
# Adds public static file hosting via Caddy file_server.
# Author: Pawel (Lazy Engineer)
#
# Usage:
#   ./local/add-static-hosting.sh DOMAIN [SSH_ALIAS] [LOCAL_DIR] [REMOTE_DIR] [--agent-ready[=commercial|nonprofit|personal]]
#
# Examples:
#   ./local/add-static-hosting.sh cdn.example.com
#   ./local/add-static-hosting.sh cdn.example.com vps ./dist
#   ./local/add-static-hosting.sh cdn.example.com vps ./dist /var/www/assets

set -e

AGENT_PROFILE=""
ARGS=()
for ARG in "$@"; do
    case "$ARG" in
        --agent-ready) AGENT_PROFILE=commercial ;;
        --agent-ready=*) AGENT_PROFILE=${ARG#*=}
            AGENT_PROFILE=${AGENT_PROFILE:-invalid} ;;
        *) ARGS+=("$ARG") ;;
    esac
done
set -- "${ARGS[@]}"
DOMAIN="$1"
SSH_ALIAS="${2:-vps}"
LOCAL_DIR="${3:-}"
REMOTE_DIR="${4:-/var/www/$DOMAIN}"

if [ -z "$DOMAIN" ]; then
    echo "Usage: $0 DOMAIN [SSH_ALIAS] [LOCAL_DIR] [REMOTE_DIR] [--agent-ready[=commercial|nonprofit|personal]]"
    echo ""
    echo "Examples:"
    echo "  $0 cdn.example.com vps                              # use existing files on server"
    echo "  $0 cdn.example.com vps ./dist                       # upload ./dist -> /var/www/cdn.example.com"
    echo "  $0 cdn.example.com vps ./dist /var/www/assets        # upload ./dist -> /var/www/assets"
    echo ""
    echo "Defaults:"
    echo "  SSH_ALIAS:  vps"
    echo "  REMOTE_DIR: /var/www/DOMAIN"
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/../lib/server-exec.sh"
source "$SCRIPT_DIR/../lib/validation.sh"

_ASH_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ -z "${TOOLBOX_LANG+x}" ]; then
    source "$_ASH_DIR/../lib/i18n.sh"
fi

AGENT_FILES=(robots.txt sitemap.xml llms.txt .well-known/ai-agent.json)
PROTECT=()
case "$AGENT_PROFILE" in
    "") ;;
    commercial|nonprofit|personal)
        # Keep server customizations across --delete when absent from the build.
        for FILE in "${AGENT_FILES[@]}"; do
            if [ -n "$LOCAL_DIR" ] && [ ! -e "$LOCAL_DIR/$FILE" ]; then
                PROTECT+=("--exclude=/$FILE")
            fi
        done ;;
    *) msg "$MSG_ASH_AGENT_READY_PROFILE" >&2; exit 1 ;;
esac

sp_validate_domain "$DOMAIN" || exit 1
sp_validate_ssh_alias "$SSH_ALIAS" || exit 1
sp_validate_absolute_path "$REMOTE_DIR" || exit 1

msg ""
msg "$MSG_ASH_HEADER"
msg ""
msg "$MSG_ASH_DOMAIN" "$DOMAIN"
msg "$MSG_ASH_SERVER" "$SSH_ALIAS"
if [ -n "$LOCAL_DIR" ]; then
    echo "   Local dir: $LOCAL_DIR"
fi
msg "$MSG_ASH_DIR" "$REMOTE_DIR"
msg ""

msg "$MSG_ASH_MODE"

# Create remote directory
server_exec "sudo mkdir -p '$REMOTE_DIR' && sudo chown -R \$(whoami) '$REMOTE_DIR' && sudo chmod -R o+rX '$REMOTE_DIR'"

# Upload local files if LOCAL_DIR provided
if [ -n "$LOCAL_DIR" ]; then
    if [ ! -d "$LOCAL_DIR" ]; then
        echo "❌ Local directory not found: $LOCAL_DIR"
        exit 1
    fi
    echo "   Uploading files..."
    rsync -az --delete "${PROTECT[@]}" --exclude='.git' --exclude='node_modules' \
        "$LOCAL_DIR/" "${SSH_ALIAS}:${REMOTE_DIR}/"
    echo "✅ Files uploaded"
fi

if [ -n "$AGENT_PROFILE" ]; then
    msg "$MSG_ASH_AGENT_READY_HEADER" "$AGENT_PROFILE"
    TEMPLATES="$SCRIPT_DIR/../apps/static-hosting/agent-ready"
    SOURCES=("robots-$AGENT_PROFILE.txt" sitemap.xml llms.txt well-known-ai-agent.json)
    LASTMOD=$(date -u +%F)
    for I in "${!AGENT_FILES[@]}"; do
        CONTENT=$(sed -e "s/{{DOMAIN}}/$DOMAIN/g" -e "s/{{LASTMOD}}/$LASTMOD/g" \
            -e "s/{{BRAND}}/$DOMAIN/g" -e "s/{{NAME}}/$DOMAIN/g" \
            -e "s/{{DESCRIPTION}}/Website for $DOMAIN/g" \
            -e "s|{{LINKS}}|- [Home](https://$DOMAIN/)|g" \
            -e "s/{{POLICY}}/$AGENT_PROFILE/g" "$TEMPLATES/${SOURCES[$I]}")
        server_exec "set -eC
            cd '$REMOTE_DIR'
            umask 022
            file='${AGENT_FILES[$I]}'
            if [ ! -e \$file ] && [ ! -L \$file ]; then
                if [ \$file = .well-known/ai-agent.json ]; then
                    [ ! -L .well-known ] || exit 1
                    mkdir -p .well-known
                fi
                cat > \$file <<'AGENT_EOF'
$CONTENT
AGENT_EOF
            fi"
    done
    msg "$MSG_ASH_AGENT_READY_REMINDER"
fi

# Install Caddy if missing
ensure_caddy "$SSH_ALIAS" || exit 1

# Detect "frog" — Mikrus free tier (Alpine, IPv6-only, no /klucz_api, no Cytrus API).
# Mikrus blocks incoming IPv6:80 from the internet for frog (no Cloudflare whitelist),
# so the standard "AAAA + Cloudflare proxy" flow returns 521 from CF. Frog must use a
# Cloudflare Tunnel: cloudflared dials out on port 7844 (allowed by Mikrus), traffic
# enters via the tunnel. DNS (CNAME to <tunnel>.cfargotunnel.com) is managed by CF
# itself when you add a Public Hostname in the Tunnel dashboard, so we skip dns-add.sh.
IS_FROG=false
if server_exec "[ -f /etc/alpine-release ] && [ ! -f /klucz_api ]" 2>/dev/null; then
    IS_FROG=true
fi

if [ "$IS_FROG" = true ]; then
    if ! server_exec "rc-service cloudflared status >/dev/null 2>&1"; then
        echo ""
        echo "❌ frog server detected but cloudflared tunnel is not running."
        echo ""
        echo "   Frog (Mikrus free tier) cannot accept inbound traffic on port 80,"
        echo "   so the standard Cloudflare-proxy flow does not work."
        echo "   You need to set up a Cloudflare Tunnel once per server."
        echo ""
        echo "   Instructions: docs/frog-setup.md"
        echo ""
        echo "   After cloudflared is running, re-run this script."
        exit 1
    fi
    echo "   🐸 frog detected — using cloudflared tunnel (DNS managed by CF Tunnel dashboard)"
    # HTTP-only block: tunnel terminates TLS at the Cloudflare edge.
    # Without this flag Caddy auto-redirects HTTP→HTTPS on its own bare site, causing
    # an infinite redirect loop because the tunnel always sends HTTP to origin.
    EXPOSE_FLAGS="--cloudflare"
else
    # Standard path: configure Cloudflare DNS (AAAA + proxy) so traffic reaches the server.
    if [ -f "$SCRIPT_DIR/dns-add.sh" ]; then
        "$SCRIPT_DIR/dns-add.sh" "$DOMAIN" "$SSH_ALIAS" || msg "$MSG_ASH_DNS_MAYBE_EXISTS"
    fi
    EXPOSE_FLAGS=""
fi

# Configure Caddy (with remote path).
# For frog: HTTP-only block is fine — cloudflared terminates TLS at the Cloudflare edge.
server_exec "sp-expose '$DOMAIN' '$REMOTE_DIR' static $EXPOSE_FLAGS"

msg "$MSG_ASH_CADDY_CONFIGURED"

msg ""
msg "$MSG_ASH_READY"
msg ""
msg "$MSG_ASH_URL" "$DOMAIN"
msg "$MSG_ASH_FILES" "$REMOTE_DIR"
msg ""
msg "$MSG_ASH_UPLOAD" "$SSH_ALIAS" "$REMOTE_DIR"
msg "$MSG_ASH_VERIFY" "$DOMAIN"
msg ""
