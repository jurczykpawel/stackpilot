#!/bin/bash

# StackPilot - ntfy.sh
# Self-hosted push notifications server.
# Send alerts from n8n directly to your phone.
# Author: Paweł (Lazy Engineer)
#
# IMAGE_SIZE_MB=50  # binwiederhier/ntfy:latest (very lightweight)

set -e

APP_NAME="ntfy"
# Optional second server on the same host (e.g. a test channel): its own stack and container.
if [ -n "${NTFY_INSTANCE:-}" ]; then
    if ! [[ "$NTFY_INSTANCE" =~ ^[a-z0-9][a-z0-9-]{0,30}$ ]]; then
        echo "❌ NTFY_INSTANCE must match [a-z0-9][a-z0-9-]{0,30}"; exit 1
    fi
    APP_NAME="ntfy-$NTFY_INSTANCE"
fi
STACK_DIR="${STACKS_DIR:-/opt/stacks}/$APP_NAME"
# Upstream for instant push to the official apps; "none" for a server whose messages
# must not spend the host's ntfy.sh daily allowance (test channels, bulk alerts).
NTFY_UPSTREAM="${NTFY_UPSTREAM:-https://ntfy.sh}"
PORT=${PORT:-8085}

# Port binding: Cytrus needs 0.0.0.0, Cloudflare/Caddy/local → 127.0.0.1
if [ "${DOMAIN_TYPE:-}" = "cytrus" ]; then
    BIND_ADDR=""
else
    BIND_ADDR="127.0.0.1:"
fi

echo "--- 🔔 ntfy Setup ---"

sudo mkdir -p "$STACK_DIR"
cd "$STACK_DIR"

# Domain for BASE_URL
if [ -n "$DOMAIN" ] && [ "$DOMAIN" != "-" ]; then
    NTFY_BASE_URL="https://$DOMAIN"
    echo "✅ Domain: $DOMAIN"
elif [ "$DOMAIN" = "-" ]; then
    NTFY_BASE_URL="https://notify.example.com"
    echo "✅ Domain: automatic (Caddy) — BASE_URL will be updated"
else
    NTFY_BASE_URL="https://notify.example.com"
    echo "⚠️  No domain - use --domain=... or update BASE_URL later"
fi

# Required for instant push to the official iOS/Android apps. Self-hosted servers
# cannot talk to Apple APNs / Google FCM directly, so ntfy relays a wake-up ping
# via ntfy.sh and the app then fetches the message from THIS server (body stays here).
# Without this the apps only receive messages on manual refresh (poll), not as push.
UPSTREAM_LINE=""
if [ "$NTFY_UPSTREAM" != "none" ]; then
    UPSTREAM_LINE="      - NTFY_UPSTREAM_BASE_URL=$NTFY_UPSTREAM
"
fi

# Basic config with cache enabled
cat <<EOF | sudo tee docker-compose.yaml > /dev/null
services:
  ntfy:
    image: binwiederhier/ntfy
    restart: always
    command: serve
    environment:
      - NTFY_BASE_URL=$NTFY_BASE_URL
      - NTFY_CACHE_FILE=/var/cache/ntfy/cache.db
      - NTFY_AUTH_FILE=/var/cache/ntfy/user.db
      - NTFY_AUTH_DEFAULT_ACCESS=deny-all
      - NTFY_BEHIND_PROXY=true
$UPSTREAM_LINE    volumes:
      - ./cache:/var/cache/ntfy
    ports:
      - "${BIND_ADDR}$PORT:80"
    healthcheck:
      test: ["CMD-SHELL", "wget -q -O- http://localhost/v1/health | grep -q healthy || exit 1"]
      interval: 15s
      timeout: 5s
      retries: 3
      start_period: 10s
    deploy:
      resources:
        limits:
          memory: 128M
EOF

sudo docker compose up -d

# Multi-instance: tell deploy.sh where this stack lives.
[ -n "${NTFY_INSTANCE:-}" ] && echo "$STACK_DIR" > "${STACKPILOT_STACK_MARKER:-/tmp/app_stack_dir}"

# Health check
source /opt/stackpilot/lib/health-check.sh 2>/dev/null || true
if type wait_for_healthy &>/dev/null; then
    wait_for_healthy "$APP_NAME" "$PORT" 30 || { echo "❌ Installation failed!"; exit 1; }
else
    sleep 5
    if sudo docker compose ps --format json | grep -q '"State":"running"'; then
        echo "✅ ntfy is running on port $PORT"
    else
        echo "❌ Container failed to start!"; sudo docker compose logs --tail 20; exit 1
    fi
fi
echo ""
if [ -n "$DOMAIN" ] && [ "$DOMAIN" != "-" ]; then
    echo "🔗 Open https://$DOMAIN"
elif [ "$DOMAIN" = "-" ]; then
    echo "🔗 Domain will be configured automatically after installation"
else
    echo "🔗 Access via SSH tunnel: ssh -L $PORT:localhost:$PORT <server>"
fi
echo ""
echo "👤 Create a user for ntfy login:"
echo "   ssh $SSH_ALIAS 'docker exec -it ntfy-ntfy-1 ntfy user add --role=admin YOUR_USER'"
echo "   (this is an internal ntfy user, not a system user)"
