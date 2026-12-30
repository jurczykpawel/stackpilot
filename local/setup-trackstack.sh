#!/bin/bash

# StackPilot - TrackStack Setup
# Publishes a TrackStack instance (consent banner and Tag Manager containers), installs
# its measurement server (sGTM) with HTTPS and checks that everything answers.
# With hosting.type "server" the banner and the consent log run on the server too,
# behind the Caddy blocks of the sites.
#
# Usage:
#   ./local/setup-trackstack.sh --instance=DIR [--ssh=ALIAS] [--domain-type=caddy|cloudflare] [--yes]
#
# Keys (GTM_SA_KEY, CLOUDFLARE_API_TOKEN, TRACKSTACK_SECRET_...) are read by TrackStack
# from the environment. TRACKSTACK_DIR points at an existing TrackStack checkout.

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$REPO_ROOT/lib/i18n.sh"
source "$REPO_ROOT/lib/cli-parser.sh"
source "$REPO_ROOT/lib/server-exec.sh"

TRACKSTACK_VERSION="v1.1.1"
TRACKSTACK_REPO="https://github.com/jurczykpawel/trackstack.git"

show_help() { msg "$MSG_TSK_USAGE"; }

load_defaults
parse_args "$@"

# A dry run would confirm by itself and publish
if [ -z "$INSTANCE" ] || [ ! -d "$INSTANCE/brands" ] || [ "$DRY_RUN" = true ]; then
    show_help
    exit 1
fi
INSTANCE="$(cd "$INSTANCE" && pwd)"

NODE_MAJOR=$(node -p 'process.versions.node.split(".")[0]' 2>/dev/null || echo 0)
if [ "$NODE_MAJOR" -lt 26 ] || ! command -v npm >/dev/null || ! command -v git >/dev/null; then
    msg "$MSG_TSK_NEEDS"
    exit 1
fi

TS_DIR="${TRACKSTACK_DIR:-}"
if [ -z "$TS_DIR" ]; then
    TS_DIR="$HOME/.cache/stackpilot/trackstack-$TRACKSTACK_VERSION"
    if [ ! -f "$TS_DIR/.stackpilot-installed" ]; then
        msg "$MSG_TSK_DOWNLOADING" "$TRACKSTACK_VERSION" "$TS_DIR"
        [ -d "$TS_DIR/.git" ] || git clone --depth 1 --branch "$TRACKSTACK_VERSION" "$TRACKSTACK_REPO" "$TS_DIR"
        (cd "$TS_DIR" && npm ci && cd cookiestack-edge && npm ci)
        touch "$TS_DIR/.stackpilot-installed"
    fi
fi

trackstack() { (cd "$TS_DIR" && npm run --silent trackstack -- "$@" --instance "$INSTANCE"); }

trackstack check

HOSTING=$(node -e 'try { process.stdout.write(require(process.argv[1]).hosting.type) } catch {}' "$INSTANCE/instance.json")

# dist/hosts/<host>/_c/consent.js of every host, without keys
build_hosts() { (cd "$TS_DIR/cookiestack-edge" && npm run --silent build -- --instance "$INSTANCE"); }

# One line per server container: "<id> <address>"; a "new" one is made per domain
SERVERS=$(node -e '
const fs = require("fs"), dir = process.argv[1] + "/brands/";
const all = fs.readdirSync(dir).filter((f) => f.endsWith(".json"))
    .flatMap((f) => JSON.parse(fs.readFileSync(dir + f, "utf8")).tracking || []).filter((t) => t.server);
const line = (t) => `${t.server === "new" ? `new(${t.domain})` : t.server} ${(t.sgtm_url || `https://t.${t.domain}`).replace(/\/$/, "")}`;
console.log([...new Set(all.map(line))].join("\n"));
' "$INSTANCE")

SERVER_DOMAIN=""
if [ -n "$SERVERS" ]; then
    if [ "$(wc -l <<< "$SERVERS")" -gt 1 ]; then
        msg "$MSG_TSK_SEVERAL"
        while read -r ID URL; do echo "   $ID  $URL"; done <<< "$SERVERS"
        msg "$MSG_TSK_BY_HAND"
        echo "   cd $(printf '%q' "$TS_DIR")"
        echo "   npm run --silent trackstack -- publish --instance $(printf '%q' "$INSTANCE")"
        echo "   npm run --silent trackstack -- server-config --instance $(printf '%q' "$INSTANCE")"
        echo "   cd $(printf '%q' "$REPO_ROOT")"
        while read -r ID URL; do
            echo "   CONTAINER_CONFIG='<$ID>' ./local/deploy.sh sgtm --ssh=<VPS> --domain-type=caddy --domain=${URL#https://}"
        done <<< "$SERVERS"
        exit 1
    fi
    URL="${SERVERS#* }"
    if [[ ! "$URL" =~ ^https://[A-Za-z0-9.-]+$ ]]; then
        msg "$MSG_TSK_ADDRESS" "$URL"
        exit 1
    fi
    SERVER_DOMAIN="${URL#https://}"
    if [ "$DOMAIN_TYPE" != "caddy" ] && [ "$DOMAIN_TYPE" != "cloudflare" ]; then
        msg "$MSG_TSK_DOMAIN_TYPE"
        exit 1
    fi
fi

# New container IDs are assigned by publish, so the first build must wait.
HOSTS=""
if [ "$HOSTING" = server ]; then
    HOSTS=$(node -e '
const fs = require("fs"), dir = process.argv[1] + "/brands/";
const hosts = fs.readdirSync(dir).filter(f => f.endsWith(".json"))
    .flatMap(f => JSON.parse(fs.readFileSync(dir + f, "utf8")).groups || [])
    .flatMap(g => g.sites).flatMap(s => s.hosts)
    .concat(require(process.argv[1] + "/instance.json").moduleOnlyHosts ?? []);
if (hosts.some(h => typeof h !== "string" || !/^[a-z0-9-]+(\.[a-z0-9-]+)+$/.test(h))) process.exit(1);
console.log([...new Set(hosts)].join(" "));
' "$INSTANCE")
fi
if [ -n "$HOSTS" ]; then
    REPLACE=no
    [ "${CONSENT_REPLACE_INSTANCE:-}" != yes ] || REPLACE=yes
    CHECK_CODE=0
    FOUND=$(server_exec "REPLACE=$REPLACE bash -s -- check $HOSTS" \
        < "$REPO_ROOT/system/consent-server.sh") || CHECK_CODE=$?
    case "$CHECK_CODE" in
        0) [[ "$FOUND" != *no-cloudflare-trust* ]] || msg "$MSG_TSK_NO_CF_TRUST" ;;
        3) msg "$MSG_TSK_NO_BLOCK" "$SSH_ALIAS" "$(echo $FOUND)" ;;
        4) msg "$MSG_TSK_OTHER_INSTANCE" "$SSH_ALIAS" "$(echo $FOUND)" ;;
        5) msg "$MSG_TSK_NO_DOCKER" "$SSH_ALIAS" ;;
        7) msg "$MSG_TSK_CUSTOM_ERRORS" "$FOUND" ;;
        8) msg "$MSG_TSK_BAD_PORT" "$SSH_ALIAS" ;;
        *) msg "$MSG_TSK_CHECK_FAILED" "$SSH_ALIAS" ;;
    esac
    [ "$CHECK_CODE" -eq 0 ] || exit 1
fi

# 2 = there are differences
PLAN_CODE=0
trackstack plan || PLAN_CODE=$?
[ "$PLAN_CODE" -eq 0 ] || [ "$PLAN_CODE" -eq 2 ] || exit "$PLAN_CODE"

if [ -n "$SERVER_DOMAIN" ]; then
    QUESTION=$(msg "$MSG_TSK_CONFIRM_SERVER" "$INSTANCE" "$SERVER_DOMAIN" "$SSH_ALIAS")
else
    QUESTION=$(msg "$MSG_TSK_CONFIRM" "$INSTANCE")
fi
[ -z "$HOSTS" ] || QUESTION="$QUESTION $(msg "$MSG_TSK_CONFIRM_BANNER" "$SSH_ALIAS" "$HOSTS")"
confirm "$QUESTION" || { msg "$MSG_CANCELLED"; exit 1; }

# publish asks the address for an answer, and a missing record is remembered as missing for up to 30 minutes
if [ -n "$SERVER_DOMAIN" ] && [ "$DOMAIN_TYPE" = "cloudflare" ]; then
    bash "$REPO_ROOT/local/dns-add.sh" "$SERVER_DOMAIN" "$SSH_ALIAS" || exit 1
fi

# 3 = published, only the measurement server is silent
PUBLISH_CODE=0
trackstack publish || PUBLISH_CODE=$?
[ "$PUBLISH_CODE" -eq 0 ] || [ "$PUBLISH_CODE" -eq 3 ] || exit "$PUBLISH_CODE"
[ -z "$HOSTS$SERVER_DOMAIN" ] || msg "$MSG_TSK_SERVER_PART" "$SSH_ALIAS"

if [ -n "$HOSTS" ]; then
    build_hosts
    RELEASE=$(mktemp -d)
    cp -R "$INSTANCE/dist/server/server.mjs" "$INSTANCE/dist/server/compose.yaml" "$INSTANCE/dist/hosts" \
        "$REPO_ROOT/system/consent-server.sh" "$RELEASE/"
    msg "$MSG_TSK_VOLUME_KEPT" > "$RELEASE/volume-message"
    INSTALL_CODE=0
    COPYFILE_DISABLE=1 tar --no-xattrs -C "$RELEASE" -cf - . | server_exec \
        "export REPLACE=$REPLACE; "'d=$(mktemp -d) && tar -xf - -C "$d" && bash "$d/consent-server.sh" install "$d"; c=$?; rm -rf "$d"; exit $c' || INSTALL_CODE=$?
    rm -rf "$RELEASE"
    if [ "$INSTALL_CODE" -ne 0 ]; then
        msg "$MSG_TSK_INSTALL_FAILED" "$SSH_ALIAS"
        exit 1
    fi
fi

if [ -z "$SERVER_DOMAIN" ] && [ -z "$HOSTS" ]; then
    STATUS_CODE=0
    trackstack status || STATUS_CODE=$?
    msg "$MSG_TSK_NO_SERVER"
    exit "$STATUS_CODE"
fi

if [ -n "$SERVER_DOMAIN" ]; then
    # The value opens the configuration of the container: it stays in variables
    SERVER_JSON=$(trackstack server-config --json)
    CONTAINER_CONFIG=$(node -e 'process.stdout.write(JSON.parse(require("fs").readFileSync(0, "utf8"))[0].config)' <<< "$SERVER_JSON")
    CONTAINER_CONFIG="$CONTAINER_CONFIG" "$REPO_ROOT/local/deploy.sh" sgtm \
        --ssh="$SSH_ALIAS" --domain-type="$DOMAIN_TYPE" --domain="$SERVER_DOMAIN" --yes
fi

# The handler refuses cross-site requests before it reads or records a choice.
failed_log_hosts() {
    node --input-type=module -e '
import { readFileSync } from "node:fs";
const [dir, ...hosts] = process.argv.slice(1);
await Promise.all(hosts.map(async host => {
    try {
        const reply = await fetch(`https://${host}/_c/log`, {
            method: "POST", headers: { "Sec-Fetch-Site": "cross-site" },
            redirect: "error", signal: AbortSignal.timeout(10000)
        });
        // no-store tells it from the 403 of cf-only; a Cache-Control of the site may stand next to it.
        if (reply.status === 403 && reply.headers.get("cache-control")?.includes("no-store") &&
            await reply.text() === "Forbidden") return;
        // TrackStack omits the endpoint for hosts without a log in the published banner.
        if (reply.status === 404 && await reply.text() === "Not found" &&
            !readFileSync(`${dir}/${host}/_c/consent.js`, "utf8").includes(`"logPath":"/_c/log"`)) return;
    } catch {}
    console.log(host);
}));
' "$INSTANCE/dist/hosts" $HOSTS
}

# A new domain may need a moment for DNS and its certificate
LOG_ERRORS=""
for ATTEMPT in 1 2 3 4 5 6; do
    STATUS_CODE=0
    trackstack status || STATUS_CODE=$?
    if [ -n "$HOSTS" ]; then LOG_ERRORS=$(failed_log_hosts) || LOG_ERRORS="$HOSTS"; fi
    if [ "$STATUS_CODE" -eq 0 ] && [ -z "$LOG_ERRORS" ]; then break; fi
    [ "$ATTEMPT" -lt 6 ] || break
    sleep 10
done
if [ "$STATUS_CODE" -ne 0 ]; then
    if [ -n "$SERVER_DOMAIN" ]; then
        msg "$MSG_TSK_CHECK_LATER" "$SERVER_DOMAIN"
    else
        msg "$MSG_TSK_CHECK_AGAIN"
    fi
    echo "   cd $(printf '%q' "$TS_DIR") && npm run --silent trackstack -- status --instance $(printf '%q' "$INSTANCE")"
fi
for HOST in $LOG_ERRORS; do
    msg "$MSG_TSK_LOG_FAILED" "$HOST"
    STATUS_CODE=1
done
[ -n "$SERVER_DOMAIN" ] || msg "$MSG_TSK_NO_SERVER"
exit "$STATUS_CODE"
