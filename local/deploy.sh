#!/bin/bash

# StackPilot - Remote Deployer
# Author: Paweł (Lazy Engineer)
#
# Usage:
#   ./local/deploy.sh APP [--ssh=ALIAS] [--db-source=bundled|custom] [--domain=DOMAIN] [--yes]
#
# Examples:
#   ./local/deploy.sh n8n --ssh=vps                                # interactive
#   ./local/deploy.sh n8n --ssh=vps --db-source=bundled --domain=auto --yes  # automatic
#   ./local/deploy.sh uptime-kuma --domain-type=local --yes        # no domain
#
# FLOW:
#   1. Parse CLI arguments
#   2. User confirmation (skip with --yes)
#   3. GATHER PHASE - questions about DB and domain (skip with CLI)
#   4. "Now sit back and relax - working..."
#   5. EXECUTION PHASE - API calls, Docker, installation
#   6. Domain configuration (AFTER service is running!)
#   7. Summary

set -e

# Find repo directory
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# Load libraries
source "$REPO_ROOT/lib/cli-parser.sh"
source "$REPO_ROOT/lib/db-setup.sh"
source "$REPO_ROOT/lib/domain-setup.sh"
source "$REPO_ROOT/lib/sellf-setup.sh" 2>/dev/null || true  # Optional for Sellf
source "$REPO_ROOT/lib/port-utils.sh"
source "$REPO_ROOT/lib/validation.sh"
source "$REPO_ROOT/lib/i18n.sh"
source "$REPO_ROOT/lib/providers/detect.sh"

# =============================================================================
# CUSTOM HELP
# =============================================================================

show_deploy_help() {
    cat <<EOF
StackPilot - Deploy

Usage:
  ./local/deploy.sh APP [options]

Arguments:
  APP                  Application name (e.g. n8n, uptime-kuma) or path to script

SSH Options:
  --ssh=ALIAS          SSH alias from ~/.ssh/config (default: vps)

Database Options:
  --db-source=TYPE     Database source: bundled (Docker container) or custom
  --db-host=HOST       Database host
  --db-port=PORT       Database port (default: 5432)
  --db-name=NAME       Database name
  --db-schema=SCHEMA   PostgreSQL schema (default: public)
  --db-user=USER       Database user
  --db-pass=PASS       Database password

Domain Options:
  --domain=DOMAIN      Application domain (e.g. app.example.com)
  --domain-type=TYPE   Type: cloudflare, caddy, local

Modes:
  --supabase=MODE      Supabase mode for Sellf: cloud (default) | local
  --admin-email=EMAIL  Sellf shop administrator (or SELLF_ADMIN_EMAIL); without it
                       the first account with a confirmed email becomes admin
  --yes, -y            Skip all confirmations
  --dry-run            Show what would be executed without running
  --update             Update existing application (instead of installing)
  --restart            Restart without updating (e.g. after .env change) - used with --update
  --build-file=PATH    Local Sellf build or MailCheap Docker image archive
  --help, -h           Show this help

Examples:
  # Sellf with external Supabase cloud (default)
  ./local/deploy.sh sellf --ssh=vps --domain-type=cloudflare --domain=shop.example.com

  # Sellf with self-hosted Supabase on the same server (deploy supabase first!)
  ./local/deploy.sh supabase --ssh=vps --domain-type=local --yes
  ./local/deploy.sh sellf --ssh=vps --supabase=local --domain-type=cloudflare --domain=shop.example.com

  # Interactive (prompts for missing data)
  ./local/deploy.sh n8n --ssh=vps

  # Automatic with Caddy (point A record to server IP first)
  ./local/deploy.sh uptime-kuma --ssh=vps --domain-type=caddy --domain=kuma.example.com --yes

  # Automatic with Cloudflare
  ./local/deploy.sh n8n --ssh=vps \\
    --db-source=custom --db-host=psql.example.com \\
    --db-name=n8n --db-user=user --db-pass=secret \\
    --domain-type=cloudflare --domain=n8n.example.com --yes

  # Local only (no domain)
  ./local/deploy.sh dockge --ssh=vps --domain-type=local --yes

  # Dry-run (preview without executing)
  ./local/deploy.sh n8n --ssh=vps --dry-run

  # Update existing application
  ./local/deploy.sh sellf --ssh=vps --update

  # Update from local file (when repo is private)
  ./local/deploy.sh sellf --ssh=vps --update --build-file=~/Downloads/sellf-build.tar.gz

  # Install MailCheap from a locally built Docker image
  ./local/deploy.sh mailcheap --ssh=vps --build-file=/tmp/mailcheap-image.tar --domain-type=local --yes

  # Restart without updating (e.g. after .env change)
  ./local/deploy.sh sellf --ssh=vps --update --restart

EOF
}

# Override show_help from cli-parser
show_help() {
    show_deploy_help
}

# =============================================================================
# ARGUMENT PARSING
# =============================================================================

# Applications that provision Cloudflare and the server themselves (apps/<app>/deploy.mjs) take over the whole command.
if [[ "${1:-}" =~ ^[a-z0-9-]+$ ]] && [ -f "$REPO_ROOT/apps/$1/deploy.mjs" ]; then
    APP_ENTRY="$REPO_ROOT/apps/$1/deploy.mjs"
    shift
    [ "$(node -p 'process.versions.node.split(".")[0]' 2>/dev/null || echo 0)" -ge 24 ] || { echo "Node.js 24 or newer is required for this application."; exit 1; }
    exec node "$APP_ENTRY" "$@"
fi

load_defaults
parse_args "$@"

# First positional argument = APP
SCRIPT_PATH="${POSITIONAL_ARGS[0]:-}"

if [ -z "$SCRIPT_PATH" ]; then
    msg "$MSG_DEPLOY_NO_APP"
    echo ""
    show_deploy_help
    exit 1
fi

# Sellf: a bad administrator address stops here, before the first server call
if [ "$SCRIPT_PATH" = "sellf" ]; then
    source "$REPO_ROOT/apps/sellf/release-verify.sh"
    sellf_resolve_admin_email || exit 1
fi

# SSH_ALIAS from --ssh or default
SSH_ALIAS="${SSH_ALIAS:-vps}"

# Detect provider now that SSH_ALIAS is known
if [ -z "${TOOLBOX_PROVIDER+x}" ] || [ "${TOOLBOX_PROVIDER:-}" = "" ]; then
    detect_provider
    load_provider_hooks
fi

# =============================================================================
# SSH CONNECTION CHECK
# =============================================================================

if ! is_on_server; then
    # Check if SSH alias is configured (ssh -G parses config without connecting)
    _SSH_RESOLVED_HOST=$(ssh -G "$SSH_ALIAS" 2>/dev/null | awk '/^hostname / {print $2}')

    if [ -z "$_SSH_RESOLVED_HOST" ] || [ "$_SSH_RESOLVED_HOST" = "$SSH_ALIAS" ]; then
        # Alias is not configured in ~/.ssh/config
        echo ""
        msg "$MSG_SSH_NOT_CONFIGURED" "$SSH_ALIAS"
        echo ""
        msg "$MSG_SSH_NEED_DETAILS"
        echo ""

        SETUP_SCRIPT="$REPO_ROOT/local/setup-ssh.sh"
        if [[ "$IS_GITBASH" == "true" ]] || [[ "$YES_MODE" == "true" ]]; then
            # Windows (Git Bash) or --yes mode — show instructions
            msg "$MSG_SSH_RUN_SETUP"
            echo -e "   ${BLUE}bash local/setup-ssh.sh${NC}"
            exit 1
        elif [ -f "$SETUP_SCRIPT" ]; then
            # macOS/Linux — offer automatic setup
            if confirm "$MSG_SSH_CONFIGURE_NOW"; then
                echo ""
                bash "$SETUP_SCRIPT"
                # After configuration, check again
                if ! ssh -o ConnectTimeout=5 -o BatchMode=yes "$SSH_ALIAS" "echo ok" &>/dev/null; then
                    echo ""
                    msg "$MSG_SSH_STILL_FAILING"
                    exit 1
                fi
            else
                exit 1
            fi
        else
            msg "$MSG_SSH_CONFIGURE"
            echo -e "   ${BLUE}bash <(curl -s https://raw.githubusercontent.com/jurczykpawel/stackpilot/main/local/setup-ssh.sh)${NC}"
            exit 1
        fi
    else
        # Alias configured — check if connection works
        msg_n "$MSG_SSH_CHECKING" "$SSH_ALIAS"
        if ssh -o ConnectTimeout=5 -o BatchMode=yes "$SSH_ALIAS" "echo ok" &>/dev/null; then
            echo -e "${GREEN}✓${NC}"
        else
            echo -e "${RED}✗${NC}"
            echo ""
            msg "$MSG_SSH_CANNOT_CONNECT" "$SSH_ALIAS" "$_SSH_RESOLVED_HOST"
            echo ""
            msg "$MSG_SSH_POSSIBLE_CAUSES"
            msg "$MSG_SSH_CAUSE_DOWN"
            msg "$MSG_SSH_CAUSE_KEY"
            msg "$MSG_SSH_CAUSE_CONFIG"
            echo ""
            msg "$MSG_SSH_DIAGNOSTICS"
            echo -e "   ${BLUE}ssh -v $SSH_ALIAS${NC}"
            echo ""
            msg "$MSG_SSH_RECONFIGURE"
            echo -e "   ${BLUE}bash local/setup-ssh.sh${NC}"
            exit 1
        fi
    fi
fi

# =============================================================================
# LOAD SAVED CONFIGURATION (for Sellf)
# =============================================================================

SELLF_CONFIG="$HOME/.config/stackpilot/sellf/deploy-config.env"
# Fallback to legacy path for backwards compatibility
if [ ! -f "$SELLF_CONFIG" ] && [ -f "$HOME/.config/sellf/deploy-config.env" ]; then
    SELLF_CONFIG="$HOME/.config/sellf/deploy-config.env"
fi
if [ -f "$SELLF_CONFIG" ] && [[ "$SCRIPT_PATH" == "sellf" ]]; then
    # Preserve CLI values (they take priority over config)
    CLI_SSH_ALIAS="$SSH_ALIAS"
    CLI_DOMAIN="$DOMAIN"
    CLI_DOMAIN_TYPE="$DOMAIN_TYPE"
    CLI_SUPABASE_PROJECT="$SUPABASE_PROJECT"

    # Load config
    source "$SELLF_CONFIG"

    # Restore CLI values if provided (CLI > config)
    [ -n "$CLI_SSH_ALIAS" ] && SSH_ALIAS="$CLI_SSH_ALIAS"
    [ -n "$CLI_DOMAIN" ] && DOMAIN="$CLI_DOMAIN"
    [ -n "$CLI_DOMAIN_TYPE" ] && DOMAIN_TYPE="$CLI_DOMAIN_TYPE"
    [ -n "$CLI_SUPABASE_PROJECT" ] && SUPABASE_PROJECT="$CLI_SUPABASE_PROJECT"

    if [ "$YES_MODE" = true ]; then
        # --yes mode: use saved configuration (with CLI overrides)
        msg "$MSG_SELLF_LOADING_CONFIG"

        # Supabase
        [ -n "$SUPABASE_URL" ] && export SUPABASE_URL
        [ -n "$PROJECT_REF" ] && export PROJECT_REF
        [ -n "$SUPABASE_ANON_KEY" ] && export SUPABASE_ANON_KEY
        [ -n "$SUPABASE_SERVICE_KEY" ] && export SUPABASE_SERVICE_KEY

        # Stripe
        [ -n "$STRIPE_PK" ] && export STRIPE_PK
        [ -n "$STRIPE_SK" ] && export STRIPE_SK
        [ -n "$STRIPE_WEBHOOK_SECRET" ] && export STRIPE_WEBHOOK_SECRET

        # Turnstile
        [ -n "$CLOUDFLARE_TURNSTILE_SITE_KEY" ] && export CLOUDFLARE_TURNSTILE_SITE_KEY
        [ -n "$CLOUDFLARE_TURNSTILE_SECRET_KEY" ] && export CLOUDFLARE_TURNSTILE_SECRET_KEY

        msg "$MSG_SELLF_CONFIG_LOADED"
    else
        # Interactive mode: ask about everything, only keep Supabase token
        msg "$MSG_SELLF_INTERACTIVE"

        # Clear everything except token (so you don't have to log in again)
        unset SUPABASE_URL PROJECT_REF SUPABASE_ANON_KEY SUPABASE_SERVICE_KEY
        unset STRIPE_PK STRIPE_SK STRIPE_WEBHOOK_SECRET
        unset CLOUDFLARE_TURNSTILE_SITE_KEY CLOUDFLARE_TURNSTILE_SECRET_KEY
        unset DOMAIN DOMAIN_TYPE
    fi
fi

# =============================================================================
# UPDATE MODE (--update)
# =============================================================================

if [ "$UPDATE_MODE" = true ]; then
    APP_NAME="$SCRIPT_PATH"

    # Check if the application has an update.sh script
    UPDATE_SCRIPT="$REPO_ROOT/apps/$APP_NAME/update.sh"
    if [ ! -f "$UPDATE_SCRIPT" ]; then
        msg "$MSG_UPDATE_NO_SCRIPT" "$APP_NAME"
        msg "$MSG_UPDATE_MISSING" "$APP_NAME"
        exit 1
    fi

    echo ""
    echo "╔════════════════════════════════════════════════════════════════╗"
    printf "║  %s\n" "$(printf "$MSG_UPDATE_HEADER" "$APP_NAME")"
    echo "╠════════════════════════════════════════════════════════════════╣"
    printf "║  %s\n" "$(printf "$MSG_UPDATE_SERVER" "$SSH_ALIAS")"
    echo "╚════════════════════════════════════════════════════════════════╝"
    echo ""

    if ! confirm "$(printf "$MSG_UPDATE_CONFIRM" "$APP_NAME" "$SSH_ALIAS")"; then
        msg "$MSG_CANCELLED"
        exit 0
    fi

    echo ""
    msg "$MSG_UPDATE_STARTING"

    # Copy script to server
    REMOTE_SCRIPT="/tmp/sp-update-$$.sh"
    server_copy "$UPDATE_SCRIPT" "$REMOTE_SCRIPT"

    # Sellf: release verification helpers sourced by update.sh
    REMOTE_RELEASE_LIB=""
    REMOTE_MIGRATION_CHECK=""
    if [ "$APP_NAME" = "sellf" ]; then
        REMOTE_RELEASE_LIB="/tmp/sp-sellf-release-$$.sh"
        server_copy "$REPO_ROOT/apps/sellf/release-verify.sh" "$REMOTE_RELEASE_LIB"
        REMOTE_MIGRATION_CHECK="/tmp/sp-sellf-migration-check-$$.sh"
        server_copy "$REPO_ROOT/apps/sellf/apply-migrations.sh" "$REMOTE_MIGRATION_CHECK"
    fi

    # WordPress: shared Redis helper sourced by update.sh
    REMOTE_REDIS_LIB=""
    if [ "$APP_NAME" = "wordpress" ]; then
        REMOTE_REDIS_LIB="/tmp/sp-wp-redis-$$.sh"
        server_copy "$REPO_ROOT/apps/wordpress/redis-shared.sh" "$REMOTE_REDIS_LIB"
    fi

    # If we have a local build file, copy it to the server
    REMOTE_BUILD_FILE=""
    if [ -n "$BUILD_FILE" ]; then
        # Expand ~ to full path
        BUILD_FILE="${BUILD_FILE/#\~/$HOME}"

        if [ ! -f "$BUILD_FILE" ]; then
            msg "$MSG_UPDATE_FILE_MISSING" "$BUILD_FILE"
            exit 1
        fi

        msg "$MSG_UPDATE_COPYING"
        REMOTE_BUILD_FILE="/tmp/sellf-build-$$.tar.gz"
        server_copy "$BUILD_FILE" "$REMOTE_BUILD_FILE"
        msg "$MSG_UPDATE_COPIED"
    fi

    # Pass environment variables
    # YES_MODE lets update.sh skip its interactive "already latest" prompt.
    # RUNTIME tells update.sh whether this is a Docker install for a brand-new
    # instance that has no docker-compose.yml yet to auto-detect from (an
    # existing instance is detected from that file regardless of this value).
    ENV_VARS="SKIP_MIGRATIONS=1 YES_MODE='$YES_MODE' RUNTIME='${RUNTIME:-pm2}'"  # Migrations are run locally via API
    if [ "$APP_NAME" = "sellf" ]; then
        ENV_VARS="$ENV_VARS MSG_UPDATE_LOCAL_VERSION_MISSING=$(printf '%q' "$MSG_UPDATE_LOCAL_VERSION_MISSING")"
        ENV_VARS="$ENV_VARS MSG_SELLF_SYSTEM_BINARY_MISSING=$(printf '%q' "$MSG_SELLF_SYSTEM_BINARY_MISSING")"
    fi
    if [ -n "$REMOTE_BUILD_FILE" ]; then
        ENV_VARS="$ENV_VARS BUILD_FILE='$REMOTE_BUILD_FILE'"
    fi
    if [ -n "$REMOTE_RELEASE_LIB" ]; then
        ENV_VARS="$ENV_VARS SELLF_RELEASE_LIB='$REMOTE_RELEASE_LIB'"
    fi
    if [ -n "$REMOTE_MIGRATION_CHECK" ]; then
        ENV_VARS="$ENV_VARS SELLF_MIGRATION_CHECK='$REMOTE_MIGRATION_CHECK'"
    fi

    if [ -n "$REMOTE_REDIS_LIB" ]; then
        ENV_VARS="$ENV_VARS WP_REDIS_SHARED_LIB='$REMOTE_REDIS_LIB'"
    fi

    # For multi-instance: pass instance name (from --instance or --domain)
    if [ -n "$INSTANCE" ]; then
        ENV_VARS="$ENV_VARS INSTANCE='$INSTANCE'"
    elif [ -n "$DOMAIN" ]; then
        # Derive instance from domain
        UPDATE_INSTANCE="${DOMAIN%%.*}"
        ENV_VARS="$ENV_VARS INSTANCE='$UPDATE_INSTANCE'"
    fi

    # Prepare arguments for update.sh
    UPDATE_SCRIPT_ARGS=""
    if [ "$RESTART_ONLY" = true ]; then
        UPDATE_SCRIPT_ARGS="--restart"
    fi

    # Run script and clean up
    CLEANUP_CMD="rm -f '$REMOTE_SCRIPT'"
    if [ -n "$REMOTE_BUILD_FILE" ]; then
        CLEANUP_CMD="$CLEANUP_CMD '$REMOTE_BUILD_FILE'"
    fi
    if [ -n "$REMOTE_RELEASE_LIB" ]; then
        CLEANUP_CMD="$CLEANUP_CMD '$REMOTE_RELEASE_LIB'"
    fi
    if [ -n "$REMOTE_REDIS_LIB" ]; then
        CLEANUP_CMD="$CLEANUP_CMD '$REMOTE_REDIS_LIB'"
    fi
    if [ -n "$REMOTE_MIGRATION_CHECK" ]; then
        CLEANUP_CMD="$CLEANUP_CMD '$REMOTE_MIGRATION_CHECK'"
    fi

    if server_exec_tty "export $ENV_VARS; bash '$REMOTE_SCRIPT' $UPDATE_SCRIPT_ARGS; EXIT_CODE=\$?; $CLEANUP_CMD; exit \$EXIT_CODE"; then
        echo ""
        if [ "$RESTART_ONLY" = true ]; then
            msg "$MSG_UPDATE_SELLF_RESTARTED"
        else
            msg "$MSG_UPDATE_FILES_UPDATED"
        fi
    else
        echo ""
        msg "$MSG_UPDATE_FAILED"
        exit 1
    fi

    # For Sellf - run migrations via API (locally) - only in update mode, not restart
    if [ "$APP_NAME" = "sellf" ] && [ "$RESTART_ONLY" = false ]; then
        echo ""
        msg "$MSG_UPDATE_DB"

        if [ -f "$REPO_ROOT/local/setup-supabase-migrations.sh" ]; then
            # Pass INSTANCE so the migration step targets the right instance. The
            # primary path applies migrations on the server with the instance's
            # service-role key; SUPABASE_URL (read here) only feeds the Management-
            # API bootstrap fallback for a brand-new database.
            _MIG_INSTANCE="${INSTANCE:-${UPDATE_INSTANCE:-}}"
            _INSTANCE_DIR="/opt/stacks/sellf-${_MIG_INSTANCE:-default}"
            _INSTANCE_SUPABASE_URL=$(server_exec "grep '^SUPABASE_URL=' '$_INSTANCE_DIR/admin-panel/.env.local' 2>/dev/null | cut -d= -f2-" 2>/dev/null || true)
            if ! SSH_ALIAS="$SSH_ALIAS" INSTANCE="$_MIG_INSTANCE" SUPABASE_URL="$_INSTANCE_SUPABASE_URL" "$REPO_ROOT/local/setup-supabase-migrations.sh"; then
                msg "$MSG_UPDATE_DB_FAILED"
                exit 1
            fi
        fi
    fi

    echo ""
    if [ "$RESTART_ONLY" = true ]; then
        msg "$MSG_UPDATE_RESTART_DONE"
    else
        msg "$MSG_UPDATE_DONE"
    fi

    exit 0
fi

# =============================================================================
# RESOLVE APP/SCRIPT PATH
# =============================================================================

APP_NAME=""
if [ -f "$REPO_ROOT/apps/$SCRIPT_PATH/install.sh" ]; then
    msg "$MSG_APP_DETECTED" "$SCRIPT_PATH"
    APP_NAME="$SCRIPT_PATH"
    SCRIPT_PATH="$REPO_ROOT/apps/$SCRIPT_PATH/install.sh"
elif [ -f "$SCRIPT_PATH" ]; then
    :  # Direct file exists
elif [ -f "$REPO_ROOT/$SCRIPT_PATH" ]; then
    SCRIPT_PATH="$REPO_ROOT/$SCRIPT_PATH"
else
    msg "$MSG_APP_NOT_FOUND" "$SCRIPT_PATH"
    msg "$MSG_APP_SEARCHED"
    echo "   - apps/$SCRIPT_PATH/install.sh"
    echo "   - $SCRIPT_PATH"
    exit 1
fi

# =============================================================================
# CONFIRMATION
# =============================================================================

REMOTE_HOST=$(server_hostname)
REMOTE_USER=$(server_user)
SCRIPT_DISPLAY="${SCRIPT_PATH#$REPO_ROOT/}"

echo ""
echo "╔════════════════════════════════════════════════════════════════╗"
if is_on_server; then
echo "║  $MSG_WARN_LOCAL                        ║"
else
echo "║  $MSG_WARN_REMOTE                    ║"
fi
echo "╠════════════════════════════════════════════════════════════════╣"
printf "║  %s\n" "$(printf "$MSG_CONFIRM_SERVER" "$REMOTE_USER" "$REMOTE_HOST")"
printf "║  %s\n" "$(printf "$MSG_CONFIRM_SCRIPT" "$SCRIPT_DISPLAY")"
echo "╚════════════════════════════════════════════════════════════════╝"
echo ""

# Warning for Git Bash + MinTTY (before interactive prompts)
warn_gitbash_mintty

if ! confirm "$MSG_CONFIRM_RUN"; then
    msg "$MSG_CANCELLED"
    exit 1
fi

# =============================================================================
# PHASE 0: SERVER RESOURCE CHECK
# =============================================================================

# Detect RAM requirements from docker-compose (sum of all memory limits)
REQUIRED_RAM=256  # default
if grep -q "memory:" "$SCRIPT_PATH" 2>/dev/null; then
    # Sum all memory: limits across all containers in the script
    MEM_TOTAL=$(grep "memory:" "$SCRIPT_PATH" | sed -E 's/[^0-9]*([0-9]+)[MmGg]?.*/\1/' | awk '{s+=$1} END {print s}')
    if [ -n "$MEM_TOTAL" ] && [ "$MEM_TOTAL" -gt 0 ]; then
        REQUIRED_RAM=$MEM_TOTAL
    fi
fi

# Detect Docker image size
# 1. Try Docker Hub API (dynamically)
# 2. Fallback to IMAGE_SIZE_MB from script header
REQUIRED_DISK=500  # default 500MB
IMAGE_SIZE=""
IMAGE_SIZE_SOURCE=""

# Extract image name from docker-compose in the script
DOCKER_IMAGE=$(grep -E "^[[:space:]]*image:" "$SCRIPT_PATH" 2>/dev/null | head -1 | awk -F'image:' '{gsub(/^[[:space:]]*|[[:space:]]*$/,"",$2); print $2}')

if [ -n "$DOCKER_IMAGE" ]; then
    # Only Docker Hub supports our API query (not ghcr.io, quay.io, etc.)
    if [[ "$DOCKER_IMAGE" != *"ghcr.io"* ]] && [[ "$DOCKER_IMAGE" != *"quay.io"* ]] && [[ "$DOCKER_IMAGE" != *"gcr.io"* ]]; then
        # Parse image name: owner/repo:tag or library/repo:tag
        if [[ "$DOCKER_IMAGE" == *"/"* ]]; then
            REPO_OWNER=$(echo "$DOCKER_IMAGE" | cut -d'/' -f1)
            REPO_NAME=$(echo "$DOCKER_IMAGE" | cut -d'/' -f2 | cut -d':' -f1)
            TAG=$(echo "$DOCKER_IMAGE" | grep -o ':[^:]*$' | tr -d ':')
            [ -z "$TAG" ] && TAG="latest"
        else
            # Official image (e.g., redis:alpine)
            REPO_OWNER="library"
            REPO_NAME=$(echo "$DOCKER_IMAGE" | cut -d':' -f1)
            TAG=$(echo "$DOCKER_IMAGE" | grep -o ':[^:]*$' | tr -d ':')
            [ -z "$TAG" ] && TAG="latest"
        fi

        # Try Docker Hub API (timeout 5s)
        API_URL="https://hub.docker.com/v2/repositories/${REPO_OWNER}/${REPO_NAME}/tags/${TAG}"
        COMPRESSED_SIZE=$(curl -sf --max-time 5 "$API_URL" 2>/dev/null | grep -o '"full_size":[0-9]*' | grep -o '[0-9]*' || true)

        if [ -n "$COMPRESSED_SIZE" ] && [ "$COMPRESSED_SIZE" -gt 0 ]; then
            # Compressed * 2.5 ≈ uncompressed size on disk
            IMAGE_SIZE=$((COMPRESSED_SIZE / 1024 / 1024 * 25 / 10))
            IMAGE_SIZE_SOURCE="Docker Hub API"
        fi
    fi
fi

# Fallback to hardcoded IMAGE_SIZE_MB
if [ -z "$IMAGE_SIZE" ]; then
    IMAGE_SIZE=$(grep "^# IMAGE_SIZE_MB=" "$SCRIPT_PATH" 2>/dev/null | sed -E 's/.*IMAGE_SIZE_MB=([0-9]+).*/\1/' | head -1)
    [ -n "$IMAGE_SIZE" ] && IMAGE_SIZE_SOURCE="script"
fi

if [ -n "$IMAGE_SIZE" ]; then
    # Add 20% margin for temp files during download
    REQUIRED_DISK=$((IMAGE_SIZE + IMAGE_SIZE / 5))
fi

# Check server resources
echo ""
echo "╔════════════════════════════════════════════════════════════════╗"
printf "║  %s                                ║\n" "$MSG_RES_CHECKING"
echo "╚════════════════════════════════════════════════════════════════╝"

RESOURCES=$(server_exec_timeout 10 "free -m | awk '/^Mem:/ {print \$7}'; df -m / | awk 'NR==2 {print \$4}'; free -m | awk '/^Mem:/ {print \$2}'" 2>/dev/null)
AVAILABLE_RAM=$(echo "$RESOURCES" | sed -n '1p')
AVAILABLE_DISK=$(echo "$RESOURCES" | sed -n '2p')
TOTAL_RAM=$(echo "$RESOURCES" | sed -n '3p')

if [ -n "$AVAILABLE_RAM" ] && [ -n "$AVAILABLE_DISK" ]; then
    echo ""
    msg_n "$MSG_RES_RAM" "$AVAILABLE_RAM" "$TOTAL_RAM"
    if [ "$AVAILABLE_RAM" -lt "$REQUIRED_RAM" ]; then
        msg "$MSG_RES_RAM_FAIL" "$REQUIRED_RAM"
        if [ "$YES_MODE" != "true" ]; then
            echo ""
            msg "$MSG_RES_RAM_LOW"
            if ! confirm "$MSG_RES_CONTINUE"; then
                msg "$MSG_CANCELLED"
                exit 1
            fi
        fi
    elif [ "$AVAILABLE_RAM" -lt $((REQUIRED_RAM + 100)) ]; then
        msg "$MSG_RES_RAM_TIGHT"
    else
        echo -e " ${GREEN}✓${NC}"
    fi

    msg_n "$MSG_RES_DISK" "$AVAILABLE_DISK"
    if [ "$AVAILABLE_DISK" -lt "$REQUIRED_DISK" ]; then
        msg "$MSG_RES_DISK_FAIL" "$REQUIRED_DISK"
        echo ""
        msg "$MSG_RES_DISK_LOW"
        if [ -n "$IMAGE_SIZE_SOURCE" ]; then
            msg "$MSG_RES_DISK_IMAGE" "$IMAGE_SIZE" "$IMAGE_SIZE_SOURCE"
        else
            msg "$MSG_RES_DISK_DEFAULT"
        fi
        if [ "$YES_MODE" == "true" ]; then
            msg "$MSG_RES_DISK_ABORT"
            exit 1
        fi
        if ! confirm "$MSG_RES_CONTINUE"; then
            msg "$MSG_CANCELLED"
            exit 1
        fi
    elif [ "$AVAILABLE_DISK" -lt $((REQUIRED_DISK + 500)) ]; then
        msg "$MSG_RES_DISK_TIGHT" "$REQUIRED_DISK"
    else
        echo -e " ${GREEN}✓${NC}"
    fi

    # Warning for heavy applications on low RAM
    if [ "$REQUIRED_RAM" -ge 400 ] && [ "$TOTAL_RAM" -lt 2000 ]; then
        echo ""
        msg "$MSG_RES_HEAVY_APP" "$REQUIRED_RAM"
        msg "$MSG_RES_UPGRADE_REC"
    fi
else
    msg "$MSG_RES_CHECK_FAILED"
fi

# =============================================================================
# PHASE 0.5: PORT CHECK
# =============================================================================

# Get default port from install.sh
# Handles: PORT=3000 and PORT=${PORT:-3000}
DEFAULT_PORT=$(grep -E "^PORT=" "$SCRIPT_PATH" 2>/dev/null | head -1 | sed -E 's/.*[=:-]([0-9]+).*/\1/')
PORT_OVERRIDE=""

if [ -n "$DEFAULT_PORT" ] && ! grep -qx '# PORT_MANAGED=true' "$SCRIPT_PATH"; then
    # Reuse the installer host-port marker, with Sellf .env.local fallback.
    # This avoids picking a different port when the old process still holds the
    # original port (it will be stopped by install.sh before Docker/PM2 starts).
    # Derive INSTALL_DIR using the same logic as install.sh (domain → instance name).
    if [ -n "$DOMAIN" ]; then
        _INSTANCE="${DOMAIN%%.*}"
        _EXISTING_ENV="/opt/stacks/${APP_NAME}-${_INSTANCE}/admin-panel/.env.local"
    else
        _EXISTING_ENV="/opt/stacks/${APP_NAME}/admin-panel/.env.local"
    fi
    _EXISTING_PORT=$(read_existing_app_port "/opt/stacks/$APP_NAME/.stackpilot-port" "$_EXISTING_ENV") || _EXISTING_PORT=""

    if [ -n "$_EXISTING_PORT" ] && [ "$_EXISTING_PORT" != "$DEFAULT_PORT" ]; then
        # Re-deploy with a previously assigned non-default port — preserve it
        PORT_OVERRIDE="$_EXISTING_PORT"
        echo "   Reusing existing port $PORT_OVERRIDE (from previous install)"
    elif [ -z "$_EXISTING_PORT" ]; then
        # No port marker — check if default port is free (one call, search in memory).
        # Ports of the app's own running containers are not taken: install.sh recreates them.
        USED_PORTS=$(listening_ports "$SSH_ALIAS") || { msg "$MSG_PORT_CHECK_FAILED"; exit 1; }
        OWN_PORTS=$(app_published_ports "$APP_NAME")
        [ -z "$OWN_PORTS" ] || USED_PORTS=$(grep -vxF "$OWN_PORTS" <<< "$USED_PORTS" || true)

        if grep -qx "$DEFAULT_PORT" <<< "$USED_PORTS"; then
            echo ""
            msg "$MSG_PORT_IN_USE" "$DEFAULT_PORT"
            PORT_OVERRIDE=$(next_free_port $((DEFAULT_PORT + 1)) "$USED_PORTS")
            msg "$MSG_PORT_OVERRIDE" "$PORT_OVERRIDE" "$DEFAULT_PORT"
        fi
    fi
    # else: re-deploy, existing port == default port → no override needed,
    #       install.sh will stop the old process and reuse the same port.
fi

# =============================================================================
# PHASE 1: GATHERING INFORMATION (no API/heavy operations)
# =============================================================================

# Variables to pass
DB_ENV_VARS=""
DB_TYPE=""
NEEDS_DB=false
NEEDS_DOMAIN=false
APP_PORT="$DEFAULT_PORT"

# Check if application requires a database
# WordPress with WP_DB_MODE=sqlite does not need MySQL
# Apps with DB_BUNDLED=true have their own database in docker-compose (e.g. Postiz, AFFiNE)
if grep -qiE "DB_HOST|DATABASE_URL" "$SCRIPT_PATH" 2>/dev/null; then
    if [ "$APP_NAME" = "wordpress" ] && [ "$WP_DB_MODE" = "sqlite" ]; then
        echo ""
        msg "$MSG_DB_WP_SQLITE"
    elif grep -q '# DB_BUNDLED=true' "$SCRIPT_PATH" 2>/dev/null; then
        echo ""
        msg "$MSG_DB_BUNDLED"
    elif grep -q '# DB_OPTIONAL=true' "$SCRIPT_PATH" 2>/dev/null; then
        echo ""
        msg "$MSG_DB_OPTIONAL"
    else
        NEEDS_DB=true

        # Detect database type
        if grep -qi "mysql" "$SCRIPT_PATH"; then
            DB_TYPE="mysql"
        elif grep -qi "mongo" "$SCRIPT_PATH"; then
            DB_TYPE="mongo"
        else
            DB_TYPE="postgres"
        fi

        echo ""
        echo "╔════════════════════════════════════════════════════════════════╗"
        printf "║  %s             ║\n" "$(printf "$MSG_DB_REQUIRED" "$DB_TYPE")"
        echo "╚════════════════════════════════════════════════════════════════╝"

        if ! ask_database "$DB_TYPE" "$APP_NAME"; then
            msg "$MSG_DB_SETUP_FAILED"
            exit 1
        fi
    fi
fi

# Check if this is an app and requires a domain
if [[ "$SCRIPT_DISPLAY" == apps/* ]]; then
    APP_PORT=$(grep -E "^PORT=" "$SCRIPT_PATH" | head -1 | sed -E 's/.*[=:-]([0-9]+).*/\1/')

    # Also check if script requires DOMAIN (e.g. static sites without Docker)
    REQUIRES_DOMAIN_UPFRONT=false
    if grep -q 'if \[ -z "\$DOMAIN" \]' "$SCRIPT_PATH" 2>/dev/null; then
        REQUIRES_DOMAIN_UPFRONT=true
        APP_PORT="${APP_PORT:-443}"  # Static sites use HTTPS via Caddy
    fi

    if [ -n "$APP_PORT" ] || [ "$REQUIRES_DOMAIN_UPFRONT" = true ]; then
        NEEDS_DOMAIN=true

        echo ""
        echo "╔════════════════════════════════════════════════════════════════╗"
        printf "║  %s                         ║\n" "$(printf "$MSG_DOMAIN_CONFIG" "$APP_NAME")"
        echo "╚════════════════════════════════════════════════════════════════╝"

        if ! ask_domain "$APP_NAME" "$APP_PORT" "$SSH_ALIAS"; then
            echo ""
            msg "$MSG_DOMAIN_FAILED"
            exit 1
        fi
    fi
fi

# =============================================================================
# PHASE 1.5: SELLF CONFIGURATION (Supabase questions)
# =============================================================================

# Sellf variables
SELLF_TURNSTILE_SECRET=""
SETUP_TURNSTILE_LATER=false
TURNSTILE_OFFERED=false
SELLF_STRIPE_CONFIGURED=false

if [ "$APP_NAME" = "sellf" ]; then
    # Asked first: the local Supabase step below already changes the server (an update has its administrator)
    if [ -z "$SELLF_ADMIN_EMAIL" ] && [ "$YES_MODE" != true ] && [ "$UPDATE_MODE" != true ]; then
        sellf_resolve_admin_email true || exit 1
    fi

    # 1. Collect Supabase configuration
    # Mode: cloud (default) = external Supabase.com
    #       local            = self-hosted Supabase on the same server

    if [ "${SUPABASE_MODE:-cloud}" = "local" ]; then
        # LOCAL MODE: read keys from self-hosted Supabase deploy-config.env
        # The config is written by apps/supabase/install.sh on the server,
        # then fetched here via SSH for use in deploy.sh environment
        echo ""
        msg "$MSG_SELLF_LOCAL_SUPABASE"

        LOCAL_SUPABASE_CONFIG_REMOTE='$HOME/.config/stackpilot/supabase/deploy-config.env'

        # Helper: fetch Supabase config from server into SUPABASE_ENV_TMP
        # Returns 0 and populates SUPABASE_URL/ANON_KEY/SERVICE_KEY on success.
        _load_local_supabase_config() {
            SUPABASE_ENV_TMP=$(mktemp)
            if ssh "$SSH_ALIAS" "cat $LOCAL_SUPABASE_CONFIG_REMOTE" > "$SUPABASE_ENV_TMP" 2>/dev/null; then
                source "$SUPABASE_ENV_TMP"
                rm -f "$SUPABASE_ENV_TMP"
                if [ -n "$SUPABASE_URL" ] && [ -n "$SUPABASE_ANON_KEY" ] && [ -n "$SUPABASE_SERVICE_KEY" ]; then
                    return 0
                fi
            fi
            rm -f "$SUPABASE_ENV_TMP"
            return 1
        }

        # Fetch the config from the server ($HOME expanded on the server side)
        if _load_local_supabase_config; then
            msg "$MSG_SELLF_LOCAL_SUPABASE_OK" "$SUPABASE_URL"
            export SUPABASE_URL SUPABASE_ANON_KEY SUPABASE_SERVICE_KEY
        else
            # Config missing or incomplete — auto-deploy Supabase, then retry
            echo ""
            msg "$MSG_SELLF_LOCAL_SUPABASE_AUTO"
            echo ""

            if "$REPO_ROOT/local/deploy.sh" supabase \
                    --ssh="$SSH_ALIAS" \
                    --domain-type=local \
                    --yes; then
                # Retry loading config after successful deploy
                if _load_local_supabase_config; then
                    msg "$MSG_SELLF_LOCAL_SUPABASE_OK" "$SUPABASE_URL"
                    export SUPABASE_URL SUPABASE_ANON_KEY SUPABASE_SERVICE_KEY
                else
                    echo ""
                    msg "$MSG_SELLF_LOCAL_SUPABASE_MISSING"
                    exit 1
                fi
            else
                echo ""
                msg "$MSG_SELLF_LOCAL_SUPABASE_AUTO_FAIL"
                echo "   ./local/deploy.sh supabase --ssh=$SSH_ALIAS --domain-type=local --yes"
                exit 1
            fi
        fi

    else
        # CLOUD MODE (default): external Supabase.com
        # Fetch keys if:
        # - We don't have SUPABASE_URL, OR
        # - --supabase-project was provided and differs from current PROJECT_REF
        NEED_SUPABASE_FETCH=false
        if [ -z "$SUPABASE_URL" ]; then
            NEED_SUPABASE_FETCH=true
        elif [ -n "$SUPABASE_PROJECT" ] && [ "$SUPABASE_PROJECT" != "$PROJECT_REF" ]; then
            NEED_SUPABASE_FETCH=true
            msg "$MSG_SELLF_CHANGING_PROJECT" "$PROJECT_REF" "$SUPABASE_PROJECT"
        fi

        if [ "$NEED_SUPABASE_FETCH" = true ]; then
            if [ -n "$SUPABASE_PROJECT" ]; then
                echo ""
                msg "$MSG_SELLF_SUPABASE_CONFIG" "$SUPABASE_PROJECT"

                if ! check_saved_supabase_token; then
                    if ! supabase_manual_token_flow; then
                        msg "$MSG_SELLF_NO_TOKEN"
                        exit 1
                    fi
                    save_supabase_token "$SUPABASE_TOKEN"
                fi

                if ! fetch_supabase_keys_by_ref "$SUPABASE_PROJECT"; then
                    msg "$MSG_SELLF_KEYS_FAILED" "$SUPABASE_PROJECT"
                    exit 1
                fi
            else
                if ! sellf_collect_config "$DOMAIN"; then
                    msg "$MSG_SELLF_CONFIG_FAILED"
                    exit 1
                fi
            fi
        fi
    fi

    # 2. Collect Stripe configuration (local prompt)
    sellf_collect_stripe_config
fi

# Turnstile for Sellf - CAPTCHA configuration prompt
# Turnstile works on any domain (not just Cloudflare DNS), only requires a Cloudflare account
# Skip only for: local (dev) or missing domain
if [ "$APP_NAME" = "sellf" ] && [ "$DOMAIN_TYPE" != "local" ] && [ -n "$DOMAIN" ]; then
    TURNSTILE_OFFERED=true
    echo ""
    msg "$MSG_TURNSTILE_HEADER"
    echo ""

    if [ "$YES_MODE" = true ]; then
        # In --yes mode check if we have saved keys
        KEYS_FILE="$HOME/.config/cloudflare/turnstile_keys_$DOMAIN"
        if [ -f "$KEYS_FILE" ]; then
            source "$KEYS_FILE"
            if [ -n "$CLOUDFLARE_TURNSTILE_SECRET_KEY" ]; then
                SELLF_TURNSTILE_SECRET="$CLOUDFLARE_TURNSTILE_SECRET_KEY"
                msg "$MSG_TURNSTILE_SAVED"
            fi
        fi
        if [ -z "$SELLF_TURNSTILE_SECRET" ]; then
            msg "$MSG_TURNSTILE_NO_KEYS"
            msg "$MSG_TURNSTILE_LATER" "$DOMAIN" "$SSH_ALIAS"
            SETUP_TURNSTILE_LATER=true
        fi
    else
        # Interactive mode - ask
        read -p "$MSG_TURNSTILE_PROMPT" SETUP_TURNSTILE
        if [[ ! "$SETUP_TURNSTILE" =~ ^[Nn]$ ]]; then
            if [ -f "$REPO_ROOT/local/setup-turnstile.sh" ]; then
                "$REPO_ROOT/local/setup-turnstile.sh" "$DOMAIN"

                # Read keys from saved file
                KEYS_FILE="$HOME/.config/cloudflare/turnstile_keys_$DOMAIN"
                if [ -f "$KEYS_FILE" ]; then
                    source "$KEYS_FILE"
                    if [ -n "$CLOUDFLARE_TURNSTILE_SECRET_KEY" ]; then
                        SELLF_TURNSTILE_SECRET="$CLOUDFLARE_TURNSTILE_SECRET_KEY"
                        EXTRA_ENV="$EXTRA_ENV CLOUDFLARE_TURNSTILE_SITE_KEY='$CLOUDFLARE_TURNSTILE_SITE_KEY' CLOUDFLARE_TURNSTILE_SECRET_KEY='$CLOUDFLARE_TURNSTILE_SECRET_KEY'"
                        msg "$MSG_TURNSTILE_KEYS_PASSED"
                    fi
                fi
            else
                msg "$MSG_TURNSTILE_MISSING_SCRIPT"
            fi
        else
            echo ""
            msg "$MSG_TURNSTILE_SKIPPED"
            echo "   ./local/setup-turnstile.sh $DOMAIN $SSH_ALIAS"
            SETUP_TURNSTILE_LATER=true
        fi
    fi
    echo ""
fi

# =============================================================================
# PHASE 2: EXECUTION (heavy operations)
# =============================================================================

echo ""
echo "╔════════════════════════════════════════════════════════════════╗"
printf "║  %s\n" "$MSG_EXEC_RELAX"
echo "╚════════════════════════════════════════════════════════════════╝"
echo ""

# Set up database (bundled generates credentials, custom already has them)
if [ "$NEEDS_DB" = true ]; then
    if ! fetch_database "$DB_TYPE" "$SSH_ALIAS"; then
        msg "$MSG_DB_FETCH_FAILED"
        exit 1
    fi

    # Check if schema already exists (warning for user) - only for custom/external DBs
    if [ "$DB_TYPE" = "postgres" ] && [ "$DB_SOURCE" = "custom" ]; then
        if ! warn_if_schema_exists "$SSH_ALIAS" "$APP_NAME"; then
            msg "$MSG_DB_CANCELLED"
            exit 1
        fi
    fi

    # Escape single quotes in DB_PASS (prevent shell injection)
    ESCAPED_DB_PASS="${DB_PASS//\'/\'\\\'\'}"

    # Prepare environment variables
    DB_ENV_VARS="DB_SOURCE='$DB_SOURCE' DB_HOST='$DB_HOST' DB_PORT='$DB_PORT' DB_NAME='$DB_NAME' DB_SCHEMA='$DB_SCHEMA' DB_USER='$DB_USER' DB_PASS='$ESCAPED_DB_PASS'"
    [ -n "$BUNDLED_DB_TYPE" ] && DB_ENV_VARS="$DB_ENV_VARS BUNDLED_DB_TYPE='$BUNDLED_DB_TYPE'"

    echo ""
    msg "$MSG_DB_SUMMARY" "$DB_SOURCE"
    msg "$MSG_DB_HOST" "$DB_HOST"
    msg "$MSG_DB_NAME" "$DB_NAME"
    if [ -n "$DB_SCHEMA" ] && [ "$DB_SCHEMA" != "public" ]; then
        msg "$MSG_DB_SCHEMA" "$DB_SCHEMA"
    fi
    echo ""
fi

# Prepare DOMAIN variable for passing
# Always pass domain when available — even in local mode.
# install.sh uses domain for instance naming (e.g. WordPress multi-instance).
DOMAIN_ENV=""
if [ "$NEEDS_DOMAIN" = true ] && [ -n "$DOMAIN" ]; then
    DOMAIN_ENV="DOMAIN='$DOMAIN'"
fi

# Prepare PORT variable for passing (if overridden)
PORT_ENV=""
if [ -n "$PORT_OVERRIDE" ]; then
    PORT_ENV="PORT='$PORT_OVERRIDE'"
    # Also update APP_PORT for configure_domain
    APP_PORT="$PORT_OVERRIDE"
fi

# Pass additional environment variables (for special apps like Cap)
EXTRA_ENV=""
[ -n "$USE_LOCAL_MINIO" ] && EXTRA_ENV="$EXTRA_ENV USE_LOCAL_MINIO='$USE_LOCAL_MINIO'"
[ -n "$S3_ENDPOINT" ] && EXTRA_ENV="$EXTRA_ENV S3_ENDPOINT='$S3_ENDPOINT'"
[ -n "$S3_ACCESS_KEY" ] && EXTRA_ENV="$EXTRA_ENV S3_ACCESS_KEY='$S3_ACCESS_KEY'"
[ -n "$S3_SECRET_KEY" ] && EXTRA_ENV="$EXTRA_ENV S3_SECRET_KEY='$S3_SECRET_KEY'"
[ -n "$S3_BUCKET" ] && EXTRA_ENV="$EXTRA_ENV S3_BUCKET='$S3_BUCKET'"
[ -n "$S3_REGION" ] && EXTRA_ENV="$EXTRA_ENV S3_REGION='$S3_REGION'"
[ -n "$S3_PUBLIC_URL" ] && EXTRA_ENV="$EXTRA_ENV S3_PUBLIC_URL='$S3_PUBLIC_URL'"
[ -n "$MYSQL_ROOT_PASS" ] && EXTRA_ENV="$EXTRA_ENV MYSQL_ROOT_PASS='$MYSQL_ROOT_PASS'"
[ -n "$DOMAIN_PUBLIC" ] && EXTRA_ENV="$EXTRA_ENV DOMAIN_PUBLIC='$DOMAIN_PUBLIC'"
[ -n "$DOMAIN_TYPE" ] && EXTRA_ENV="$EXTRA_ENV DOMAIN_TYPE='$DOMAIN_TYPE'"
[ -n "$WP_DB_MODE" ] && EXTRA_ENV="$EXTRA_ENV WP_DB_MODE='$WP_DB_MODE'"
[ -n "$WP_REDIS" ] && EXTRA_ENV="$EXTRA_ENV WP_REDIS='$WP_REDIS'"
[ -n "$POSTIZ_REDIS" ] && EXTRA_ENV="$EXTRA_ENV POSTIZ_REDIS='$POSTIZ_REDIS'"
if [ -n "$REDIS_PASS" ] && [[ "$APP_NAME" =~ ^(wordpress|postiz)$ ]]; then
    EXTRA_ENV="$EXTRA_ENV REDIS_PASS=$(printf '%q' "$REDIS_PASS")"
fi
[ -n "$CONTAINER_CONFIG" ] && EXTRA_ENV="$EXTRA_ENV CONTAINER_CONFIG='$CONTAINER_CONFIG'"
if [ "$APP_NAME" = "sgtm" ]; then
    EXTRA_ENV="$EXTRA_ENV SGTM_REPLACE_CONFIG=$(printf '%q' "${SGTM_REPLACE_CONFIG:-}") MSG_SGTM_OTHER_CONFIG=$(printf '%q' "$MSG_SGTM_OTHER_CONFIG")"
fi
[ -n "$NOTIFICATION_URL" ] && EXTRA_ENV="$EXTRA_ENV NOTIFICATION_URL='$NOTIFICATION_URL'"
[ -n "$REPO_USER" ] && EXTRA_ENV="$EXTRA_ENV REPO_USER='$REPO_USER'"
[ -n "$REPO_PASS" ] && EXTRA_ENV="$EXTRA_ENV REPO_PASS='$REPO_PASS'"
[ -n "$WATCHTOWER_SCHEDULE" ] && EXTRA_ENV="$EXTRA_ENV WATCHTOWER_SCHEDULE='$WATCHTOWER_SCHEDULE'"
[ -n "$WATCHTOWER_MODE" ] && EXTRA_ENV="$EXTRA_ENV WATCHTOWER_MODE='$WATCHTOWER_MODE'"
[ -n "$NTFY_INSTANCE" ] && EXTRA_ENV="$EXTRA_ENV NTFY_INSTANCE='$NTFY_INSTANCE'"
[ -n "$NTFY_UPSTREAM" ] && EXTRA_ENV="$EXTRA_ENV NTFY_UPSTREAM='$NTFY_UPSTREAM'"

# For Sellf - add variables to EXTRA_ENV (collected earlier in PHASE 1.5)
if [ "$APP_NAME" = "sellf" ]; then
    # Runtime mode (pm2 = default, docker = containerized)
    EXTRA_ENV="$EXTRA_ENV RUNTIME='${RUNTIME:-pm2}'"
    EXTRA_ENV="$EXTRA_ENV MSG_SELLF_SYSTEM_BINARY_MISSING=$(printf '%q' "$MSG_SELLF_SYSTEM_BINARY_MISSING")"
    # Pass update mode so install.sh can skip the single-instance guard on re-deploy
    [ "$UPDATE_MODE" = "true" ] && EXTRA_ENV="$EXTRA_ENV UPDATE_MODE='true'"

    # Always passed, also empty, so install.sh does not ask again
    EXTRA_ENV="$EXTRA_ENV SELLF_ADMIN_EMAIL='$SELLF_ADMIN_EMAIL'"
    EXTRA_ENV="$EXTRA_ENV MSG_SELLF_ADMIN_EMAIL_MISSING=$(printf '%q' "$MSG_SELLF_ADMIN_EMAIL_MISSING")"
    EXTRA_ENV="$EXTRA_ENV MSG_SELLF_ADMIN_EMAIL_KEPT=$(printf '%q' "$MSG_SELLF_ADMIN_EMAIL_KEPT")"

    # Supabase mode + keys
    EXTRA_ENV="$EXTRA_ENV SUPABASE_MODE='${SUPABASE_MODE:-cloud}'"
    if [ -n "$SUPABASE_URL" ]; then
        EXTRA_ENV="$EXTRA_ENV SUPABASE_URL='$SUPABASE_URL' SUPABASE_ANON_KEY='$SUPABASE_ANON_KEY' SUPABASE_SERVICE_KEY='$SUPABASE_SERVICE_KEY'"
    fi

    # Stripe (if collected locally)
    if [ -n "$STRIPE_PK" ] && [ -n "$STRIPE_SK" ]; then
        EXTRA_ENV="$EXTRA_ENV STRIPE_PK='$STRIPE_PK' STRIPE_SK='$STRIPE_SK'"
        [ -n "$STRIPE_WEBHOOK_SECRET" ] && EXTRA_ENV="$EXTRA_ENV STRIPE_WEBHOOK_SECRET='$STRIPE_WEBHOOK_SECRET'"
    fi

    # Turnstile (if collected)
    if [ -n "$SELLF_TURNSTILE_SECRET" ]; then
        EXTRA_ENV="$EXTRA_ENV CLOUDFLARE_TURNSTILE_SITE_KEY='$CLOUDFLARE_TURNSTILE_SITE_KEY' CLOUDFLARE_TURNSTILE_SECRET_KEY='$CLOUDFLARE_TURNSTILE_SECRET_KEY'"
    fi
fi

# Dry-run mode
# The preview gets pasted into issues and chats, so it names variables without their values.
# A name has to be listed here to show up.
PREVIEW_NAMES="DB_SOURCE DB_HOST DB_PORT DB_NAME DB_SCHEMA DB_USER DB_PASS BUNDLED_DB_TYPE
    USE_LOCAL_MINIO S3_ENDPOINT S3_ACCESS_KEY S3_SECRET_KEY S3_BUCKET S3_REGION S3_PUBLIC_URL
    MYSQL_ROOT_PASS DOMAIN_PUBLIC DOMAIN_TYPE WP_DB_MODE WP_REDIS POSTIZ_REDIS REDIS_PASS
    CONTAINER_CONFIG SGTM_REPLACE_CONFIG MSG_SGTM_OTHER_CONFIG NOTIFICATION_URL REPO_USER REPO_PASS WATCHTOWER_SCHEDULE WATCHTOWER_MODE
    NTFY_INSTANCE NTFY_UPSTREAM RUNTIME UPDATE_MODE SELLF_ADMIN_EMAIL SUPABASE_MODE SUPABASE_URL
    SUPABASE_ANON_KEY SUPABASE_SERVICE_KEY STRIPE_PK STRIPE_SK STRIPE_WEBHOOK_SECRET
    CLOUDFLARE_TURNSTILE_SITE_KEY CLOUDFLARE_TURNSTILE_SECRET_KEY MSG_SELLF_SYSTEM_BINARY_MISSING
    MSG_SELLF_ADMIN_EMAIL_MISSING MSG_SELLF_ADMIN_EMAIL_KEPT"
if [ "$DRY_RUN" = true ]; then
    PREVIEW_ENV=""
    for name in $PREVIEW_NAMES; do
        case " $DB_ENV_VARS $EXTRA_ENV" in *" $name="*) PREVIEW_ENV="$PREVIEW_ENV $name" ;; esac
    done
    echo -e "$MSG_EXEC_DRYRUN_SIM"
    if is_on_server; then
        echo "  bash $SCRIPT_PATH"
        echo "  env: DEPLOY_SSH_ALIAS='$SSH_ALIAS' $PORT_ENV $DOMAIN_ENV$PREVIEW_ENV"
    else
        echo "  scp $SCRIPT_PATH $SSH_ALIAS:/tmp/sp-deploy-$$.sh"
        echo "  ssh -t $SSH_ALIAS \"export DEPLOY_SSH_ALIAS='$SSH_ALIAS' $PORT_ENV $DOMAIN_ENV$PREVIEW_ENV; bash '/tmp/sp-deploy-$$.sh'\""
    fi
    echo ""
    echo -e "$MSG_EXEC_DRYRUN_AFTER"
    if [ "$NEEDS_DOMAIN" = true ]; then
        echo "  configure_domain $APP_PORT $SSH_ALIAS"
    fi
    echo ""
    echo -e "$MSG_EXEC_DRYRUN_DONE"
    exit 0
fi

# Port checks in installers need ss (iproute2), which minimal images lack
listening_ports "$SSH_ALIAS" > /dev/null || { msg "$MSG_PORT_CHECK_FAILED"; exit 1; }

# Auto-install Docker if missing (skip for sellf pm2 mode — doesn't need Docker)
DOCKER_REQUIRED=true
if grep -qx '# DOCKER_REQUIRED=false' "$SCRIPT_PATH"; then
    DOCKER_REQUIRED=false
fi
if [ "$DOCKER_REQUIRED" = true ] && { [ "$APP_NAME" != "sellf" ] || [ "${RUNTIME:-pm2}" = "docker" ]; }; then
    if ! server_exec "command -v docker >/dev/null 2>&1"; then
        echo ""
        msg "$MSG_DOCKER_MISSING"
        server_exec "bash -s" < "$REPO_ROOT/system/docker-setup.sh" || { msg "$MSG_DOCKER_INSTALL_FAILED"; exit 1; }
    fi
fi

# Installers find Caddy in place when the domain goes through it
if [ "$NEEDS_DOMAIN" = true ] && { [ "$DOMAIN_TYPE" = "caddy" ] || [ "$DOMAIN_TYPE" = "cloudflare" ]; }; then
    ensure_caddy "$SSH_ALIAS" || exit 1
fi

# Upload script to server and execute
msg "$MSG_EXEC_STARTING"
echo ""

# =============================================================================
# BUILD FILE (for Sellf from private repo)
# =============================================================================

REMOTE_BUILD_FILE=""
if [ -n "$BUILD_FILE" ]; then
    # Expand ~ to full path
    BUILD_FILE="${BUILD_FILE/#\~/$HOME}"

    if [ ! -f "$BUILD_FILE" ]; then
        msg "$MSG_UPDATE_FILE_MISSING" "$BUILD_FILE"
        exit 1
    fi

    REMOTE_BUILD_FILE="/tmp/sellf-build-$$.tar.gz"
    EXTRA_ENV="$EXTRA_ENV BUILD_FILE='$REMOTE_BUILD_FILE'"
fi

upload_build_file() {
    msg "$MSG_EXEC_UPLOADING"
    server_copy "$BUILD_FILE" "$REMOTE_BUILD_FILE" || return 1
    msg "$MSG_EXEC_UPLOADED"
}

DEPLOY_SUCCESS=false
if is_on_server; then
    EXTRA_ENV="$EXTRA_ENV STACKPILOT_LIB='$REPO_ROOT/lib'"
    [ -z "$REMOTE_BUILD_FILE" ] || upload_build_file
    # On server: run script directly (no scp/cleanup).
    # eval is required so the single quotes baked into *_ENV values
    # (e.g. DOMAIN='foo.bar') are processed by the shell rather than
    # treated as literal characters inside the value.
    if (eval "export DEPLOY_SSH_ALIAS='$SSH_ALIAS' SSH_ALIAS='$SSH_ALIAS' YES_MODE='$YES_MODE' $PORT_ENV $DB_ENV_VARS $DOMAIN_ENV $EXTRA_ENV"; bash "$SCRIPT_PATH"); then
        DEPLOY_SUCCESS=true
    fi
    [ -n "$REMOTE_BUILD_FILE" ] && rm -f "$REMOTE_BUILD_FILE"
else
    REMOTE_SCRIPT="/tmp/sp-deploy-$$.sh"
    CLEANUP_CMD=""
    [ -z "$REMOTE_BUILD_FILE" ] || CLEANUP_CMD="rm -f '$REMOTE_BUILD_FILE';"

    # Sellf: release verification helpers sourced by install.sh (on the server
    # itself install.sh finds them next to it in the stackpilot checkout)
    REMOTE_RELEASE_LIB=""
    if [ "$APP_NAME" = "sellf" ]; then
        REMOTE_RELEASE_LIB="/tmp/sp-sellf-release-$$.sh"
        EXTRA_ENV="$EXTRA_ENV SELLF_RELEASE_LIB='$REMOTE_RELEASE_LIB'"
        CLEANUP_CMD="$CLEANUP_CMD rm -f '$REMOTE_RELEASE_LIB';"
    fi

    # Helpers installers source from STACKPILOT_LIB (the toolbox on the server may be older)
    REMOTE_LIB_DIR="/tmp/sp-lib-$$"
    EXTRA_ENV="$EXTRA_ENV STACKPILOT_LIB='$REMOTE_LIB_DIR'"
    CLEANUP_CMD="$CLEANUP_CMD rm -rf '$REMOTE_LIB_DIR';"

    # WordPress: shared Redis helper sourced by install.sh
    REMOTE_REDIS_LIB=""
    if [ "$APP_NAME" = "wordpress" ]; then
        REMOTE_REDIS_LIB="/tmp/sp-wp-redis-$$.sh"
        EXTRA_ENV="$EXTRA_ENV WP_REDIS_SHARED_LIB='$REMOTE_REDIS_LIB'"
        CLEANUP_CMD="$CLEANUP_CMD rm -f '$REMOTE_REDIS_LIB';"
    fi

    # Every file the installer reads; a run removes them, so each attempt uploads them again
    upload_install_files() {
        scp -q "$SCRIPT_PATH" "$SSH_ALIAS:$REMOTE_SCRIPT" || return 1
        server_exec "mkdir -p '$REMOTE_LIB_DIR'" && scp -q "$REPO_ROOT/lib/stack-config.sh" "$SSH_ALIAS:$REMOTE_LIB_DIR/" || return 1
        [ -z "$REMOTE_RELEASE_LIB" ] || scp -q "$REPO_ROOT/apps/sellf/release-verify.sh" "$SSH_ALIAS:$REMOTE_RELEASE_LIB" || return 1
        [ -z "$REMOTE_REDIS_LIB" ] || scp -q "$REPO_ROOT/apps/wordpress/redis-shared.sh" "$SSH_ALIAS:$REMOTE_REDIS_LIB" || return 1
        [ -z "$REMOTE_BUILD_FILE" ] || upload_build_file
    }
    run_remote_install() {
        upload_install_files && ssh -t "$SSH_ALIAS" "export DEPLOY_SSH_ALIAS='$SSH_ALIAS' SSH_ALIAS='$SSH_ALIAS' YES_MODE='$YES_MODE' $PORT_ENV $DB_ENV_VARS $DOMAIN_ENV $EXTRA_ENV; bash '$REMOTE_SCRIPT'; EXIT_CODE=\$?; rm -f '$REMOTE_SCRIPT'; $CLEANUP_CMD exit \$EXIT_CODE"
    }

    if run_remote_install; then
        DEPLOY_SUCCESS=true
    fi
fi

if [ "$DEPLOY_SUCCESS" = true ]; then
    : # Success - continue to database preparation and domain configuration
else
    # Auto-fix: if containerd had an overlayfs storage error (transient kernel bug),
    # restart the daemon and retry once — transparent to the user.
    if ! is_on_server; then
        _CONTAINERD_ERRORS=$(ssh "$SSH_ALIAS" "
            journalctl -u containerd --since '10 min ago' --no-pager -q 2>/dev/null | \
            grep -cE 'Lchown|lease does not exist|failed to extract layer|failed to commit snapshot' 2>/dev/null || echo 0
        " 2>/dev/null | tail -1 | tr -d '[:space:]')
        if [ "${_CONTAINERD_ERRORS:-0}" -gt 0 ] 2>/dev/null; then
            echo ""
            msg "$MSG_DOCKER_STORAGE_RETRY"
            ssh "$SSH_ALIAS" "sudo systemctl restart containerd 2>/dev/null; sleep 5; sudo systemctl restart docker 2>/dev/null; sleep 3" 2>/dev/null
            if run_remote_install; then
                DEPLOY_SUCCESS=true
            fi
        fi
    fi

    if [ "$DEPLOY_SUCCESS" != true ]; then
        echo ""
        msg "$MSG_EXEC_FAILED"
        exit 1
    fi
fi

# =============================================================================
# SELLF POST-INSTALLATION CONFIGURATION
# =============================================================================

if [ "$APP_NAME" = "sellf" ]; then
    # 1. Database migrations
    echo ""
    msg "$MSG_SELLF_DB_PREP"

    if [ -f "$REPO_ROOT/local/setup-supabase-migrations.sh" ] && [ "${SUPABASE_MODE:-cloud}" != "local" ]; then
        _MIG_INSTANCE="${INSTANCE:-${DOMAIN%%.*}}"
        SSH_ALIAS="$SSH_ALIAS" INSTANCE="$_MIG_INSTANCE" PROJECT_REF="$PROJECT_REF" SUPABASE_URL="$SUPABASE_URL" "$REPO_ROOT/local/setup-supabase-migrations.sh" || {
            msg "$MSG_SELLF_DB_PREP_FAILED" >&2
            printf '   SSH_ALIAS=%q INSTANCE=%q PROJECT_REF=%q SUPABASE_URL=%q ./local/setup-supabase-migrations.sh\n' \
                "$SSH_ALIAS" "$_MIG_INSTANCE" "$PROJECT_REF" "$SUPABASE_URL" >&2
            exit 1
        }
    else
        msg "$MSG_SELLF_DB_SCRIPT_MISSING"
    fi

    # 2. Consolidated Supabase configuration (Site URL, CAPTCHA, email templates)
    # sellf_configure_supabase_post_install (lib/sellf-setup.sh) picks the right
    # path: Cloud Management API, a stackpilot-managed self-hosted Supabase
    # (SUPABASE_MODE=local, wires GoTrue directly), or an unmanaged self-hosted
    # Supabase (prints copy-pasteable GoTrue env instructions).
    sellf_configure_supabase_post_install "$DOMAIN" "$SELLF_TURNSTILE_SECRET" "$SSH_ALIAS" || {
        msg "$MSG_SELLF_PARTIAL_CONFIG"
    }
    # Reminders (Stripe, Turnstile, SMTP) will be displayed at the end
fi

# =============================================================================
# PHASE 3: DOMAIN CONFIGURATION (after service is running!)
# =============================================================================

# Check if install.sh saved a port (for dynamic ports like Docker static sites)
INSTALLED_PORT=$(server_exec "cat /tmp/app_port 2>/dev/null; rm -f /tmp/app_port" 2>/dev/null)
if [ -n "$INSTALLED_PORT" ]; then
    APP_PORT="$INSTALLED_PORT"
fi

# Check if install.sh saved STACK_DIR (for multi-instance apps like WordPress)
INSTALLED_STACK_DIR=$(server_exec 'marker="${STACKPILOT_STACK_MARKER:-/tmp/app_stack_dir}"; cat "$marker" 2>/dev/null; rm -f "$marker"' 2>/dev/null)
APP_STACK_DIR="${INSTALLED_STACK_DIR:-/opt/stacks/$APP_NAME}"

DOMAIN_FAILED=false
PUBLIC_DOMAIN_FAILED=false
if [ "$NEEDS_DOMAIN" = true ] && [ "$DOMAIN_TYPE" != "local" ]; then
    echo ""
    if configure_domain "$APP_PORT" "$SSH_ALIAS"; then
        # Wait for domain to start responding (timeout 90s)
        wait_for_domain 90
    else
        DOMAIN_FAILED=true
    fi
fi

# Provider post-deploy hook (e.g. Mikrus Cytrus domain registration)
if declare -f provider_post_deploy > /dev/null 2>&1; then
    provider_post_deploy "$APP_NAME" "$APP_PORT" "${DOMAIN:-}" "${DOMAIN_TYPE:-}"
fi

# DOMAIN_PUBLIC configuration (for FileBrowser and similar)
if [ -n "$DOMAIN_PUBLIC" ]; then
    echo ""
    msg "$MSG_DOMAIN_PUBLIC_CONFIG" "$DOMAIN_PUBLIC"

    WEBROOT=$(server_exec "cat /tmp/domain_public_webroot 2>/dev/null || echo /var/www/public")

    # Configure DNS via Cloudflare if available
    if [ -f "$REPO_ROOT/local/dns-add.sh" ]; then
        "$REPO_ROOT/local/dns-add.sh" "$DOMAIN_PUBLIC" "$SSH_ALIAS" || echo "   DNS already configured or error - continuing"
    fi

    # Configure Caddy file_server
    if sp_validate_domain "$DOMAIN_PUBLIC" && ensure_caddy "$SSH_ALIAS" \
        && caddy_publish_site "$DOMAIN_PUBLIC" "$WEBROOT" static; then
        msg "$MSG_DOMAIN_STATIC_OK" "$DOMAIN_PUBLIC"
    else
        msg "$MSG_DOMAIN_CADDY_FAIL" "$DOMAIN_PUBLIC"
        PUBLIC_DOMAIN_FAILED=true
    fi
    # Cleanup
    server_exec "rm -f /tmp/domain_public_webroot" 2>/dev/null
fi

# =============================================================================
# SUMMARY
# =============================================================================

echo ""
if [ "$DOMAIN_FAILED" = true ] || [ "$PUBLIC_DOMAIN_FAILED" = true ]; then
    msg "$MSG_DOMAIN_SERVICE_OK_BUT"
    msg "$MSG_DOMAIN_MANUAL_LATER"
else
    echo "╔════════════════════════════════════════════════════════════════╗"
    printf "║  %s\n" "$MSG_SUMMARY_DONE"
    echo "╚════════════════════════════════════════════════════════════════╝"
fi

if [ "$DOMAIN_TYPE" = "local" ]; then
    echo ""
    msg "$MSG_SUMMARY_TUNNEL"
    echo -e "   ${BLUE}ssh -L $APP_PORT:localhost:$APP_PORT $SSH_ALIAS${NC}"
    msg "$MSG_SUMMARY_THEN_OPEN" "$APP_PORT"
elif [ -n "$DOMAIN" ] && [ "$DOMAIN_FAILED" != true ]; then
    echo ""
    msg "$MSG_SUMMARY_AVAILABLE" "$DOMAIN"
fi

# Backup suggestion until setup-backup.sh has configured this server
if ! server_exec "test -f /opt/stackpilot/config/backup.env" < /dev/null 2>/dev/null; then
    echo ""
    msg "$MSG_SUMMARY_BACKUP"
    msg "$MSG_SUMMARY_BACKUP_HINT"
    echo -e "      ${BLUE}./local/setup-backup.sh $SSH_ALIAS${NC}"
    echo ""
fi

# Post-installation reminders for Sellf
if [ "$APP_NAME" = "sellf" ]; then
    # Determine if Turnstile is configured
    TURNSTILE_CONFIGURED=false
    [ -n "$SELLF_TURNSTILE_SECRET" ] && TURNSTILE_CONFIGURED=true

    echo ""
    msg "$MSG_SUMMARY_NEXT_STEPS"
    sellf_show_post_install_reminders "$DOMAIN" "$SSH_ALIAS" "$SELLF_STRIPE_CONFIGURED" "$TURNSTILE_CONFIGURED" "$APP_PORT"
fi

# =============================================================================
# SERVER HEALTH (after installation)
# =============================================================================

POST_RESOURCES=$(server_exec_timeout 10 "free -m | awk '/^Mem:/ {print \$2, \$7}'; df -m / | awk 'NR==2 {print \$2, \$4}'" 2>/dev/null)
POST_RAM_LINE=$(echo "$POST_RESOURCES" | sed -n '1p')
POST_DISK_LINE=$(echo "$POST_RESOURCES" | sed -n '2p')

POST_RAM_TOTAL=$(echo "$POST_RAM_LINE" | awk '{print $1}')
POST_RAM_AVAIL=$(echo "$POST_RAM_LINE" | awk '{print $2}')
POST_DISK_TOTAL=$(echo "$POST_DISK_LINE" | awk '{print $1}')
POST_DISK_AVAIL=$(echo "$POST_DISK_LINE" | awk '{print $2}')

if [ -n "$POST_RAM_TOTAL" ] && [ "$POST_RAM_TOTAL" -gt 0 ] 2>/dev/null && \
   [ -n "$POST_DISK_TOTAL" ] && [ "$POST_DISK_TOTAL" -gt 0 ] 2>/dev/null; then

    RAM_USED_PCT=$(( (POST_RAM_TOTAL - POST_RAM_AVAIL) * 100 / POST_RAM_TOTAL ))
    DISK_USED_PCT=$(( (POST_DISK_TOTAL - POST_DISK_AVAIL) * 100 / POST_DISK_TOTAL ))
    DISK_AVAIL_GB=$(awk "BEGIN {printf \"%.1f\", $POST_DISK_AVAIL / 1024}")
    DISK_TOTAL_GB=$(awk "BEGIN {printf \"%.1f\", $POST_DISK_TOTAL / 1024}")

    # RAM label
    if [ "$RAM_USED_PCT" -gt 80 ]; then
        RAM_LABEL="$MSG_HEALTH_LABEL_CRITICAL"
        RAM_LEVEL=2
    elif [ "$RAM_USED_PCT" -gt 60 ]; then
        RAM_LABEL="$MSG_HEALTH_LABEL_TIGHT"
        RAM_LEVEL=1
    else
        RAM_LABEL="$MSG_HEALTH_LABEL_OK"
        RAM_LEVEL=0
    fi

    # Disk label
    if [ "$DISK_USED_PCT" -gt 85 ]; then
        DISK_LABEL="$MSG_HEALTH_LABEL_CRITICAL"
        DISK_LEVEL=2
    elif [ "$DISK_USED_PCT" -gt 60 ]; then
        DISK_LABEL="$MSG_HEALTH_LABEL_TIGHT"
        DISK_LEVEL=1
    else
        DISK_LABEL="$MSG_HEALTH_LABEL_OK"
        DISK_LEVEL=0
    fi

    # Worst level
    HEALTH_LEVEL=$RAM_LEVEL
    [ "$DISK_LEVEL" -gt "$HEALTH_LEVEL" ] && HEALTH_LEVEL=$DISK_LEVEL

    echo ""
    echo "╔════════════════════════════════════════════════════════════════╗"
    printf "║  %s\n" "$MSG_HEALTH_HEADER"
    echo "╚════════════════════════════════════════════════════════════════╝"
    echo ""
    # Labels carry \033 colour codes; %s arguments are not escape-interpreted.
    msg "$MSG_HEALTH_RAM" "$POST_RAM_AVAIL" "$POST_RAM_TOTAL" "$RAM_USED_PCT" "$(printf '%b' "$RAM_LABEL")"
    msg "$MSG_HEALTH_DISK" "$DISK_AVAIL_GB" "$DISK_TOTAL_GB" "$DISK_USED_PCT" "$(printf '%b' "$DISK_LABEL")"
    echo ""

    if [ "$HEALTH_LEVEL" -eq 0 ]; then
        msg "$MSG_HEALTH_OK"
    elif [ "$HEALTH_LEVEL" -eq 1 ]; then
        msg "$MSG_HEALTH_TIGHT"
    else
        msg "$MSG_HEALTH_CRITICAL"
    fi

    # Upgrade suggestion
    if [ "$HEALTH_LEVEL" -ge 1 ]; then
        UPGRADE=""
        if [ "$POST_RAM_TOTAL" -le 1024 ]; then
            UPGRADE="$MSG_HEALTH_UPGRADE_2GB"
        elif [ "$POST_RAM_TOTAL" -le 2048 ]; then
            UPGRADE="$MSG_HEALTH_UPGRADE_4GB"
        elif [ "$POST_RAM_TOTAL" -le 4096 ]; then
            UPGRADE="$MSG_HEALTH_UPGRADE_8GB"
        elif [ "$POST_RAM_TOTAL" -le 8192 ]; then
            UPGRADE="$MSG_HEALTH_UPGRADE_16GB"
        fi
        if [ -n "$UPGRADE" ]; then
            msg "$MSG_HEALTH_UPGRADE" "$UPGRADE"
        fi
    fi
fi

echo ""

if [ "$DOMAIN_FAILED" = true ] || [ "$PUBLIC_DOMAIN_FAILED" = true ]; then
    exit 1
fi
