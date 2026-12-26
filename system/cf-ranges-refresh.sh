#!/bin/bash
# Called weekly without arguments, or by sp-expose for a new locked proxy.
set -eo pipefail
D=/etc/caddy/conf.d
MAIN=/etc/caddy/Caddyfile
SNIP=_cf-only-snippet.caddy
msg() { printf '%s\n' "$1" >&2; }
if [ -f /opt/stackpilot/lib/i18n.sh ]; then source /opt/stackpilot/lib/i18n.sh; fi
TMP=$(mktemp -d "$D/.refresh.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
reload() { systemctl reload caddy || caddy reload --config "$MAIN" --adapter caddyfile; }

publish() {
    local NAME=$1
    mkdir "$TMP/conf.d"
    for FILE in "$D"/*.caddy; do
        [ -f "$FILE" ] || continue
        cp "$FILE" "$TMP/conf.d/"
    done
    cp "$TMP/new" "$TMP/conf.d/$NAME"
    sed "s|$D/|$TMP/conf.d/|g;s|import conf.d/|import $TMP/conf.d/|g" "$MAIN" > "$TMP/Caddyfile"
    grep -Fq "$TMP/conf.d/*.caddy" "$TMP/Caddyfile"
    caddy validate --config "$TMP/Caddyfile" --adapter caddyfile
    rm -rf "$TMP/conf.d"
    if [ -f "$D/$NAME" ]; then cp -p "$D/$NAME" "$TMP/old"; fi
    chmod 644 "$TMP/new"
    mv "$TMP/new" "$D/$NAME"
    reload || rollback "$NAME"
}

rollback() {
    if [ -f "$TMP/old" ]; then mv "$TMP/old" "$D/$1"; else rm -f "$D/$1"; fi
    msg "${MSG_DOM_CFLOCK_FAILED:-Cloudflare check failed. Restoring previous configuration.}"
    reload
    exit 1
}

fetch() {
    curl -fsS --max-time 12 --retry 2 "https://www.cloudflare.com/ips-v$1" |
        awk -v family="$1" 'NF != 1 || !/^[0-9a-fA-F:.]+\/[1-9][0-9]*$/ || (index($0,":") ? 6 : 4) != family {exit 1}
            {print} END {if (!NR) exit 1}'
}

check_site() {
    # Allow time for Caddy to obtain its certificate after reload.
    local CODE ATTEMPT REMAINING TIMEOUT DEADLINE=$((SECONDS + 90))
    for ((ATTEMPT=1; ATTEMPT<=18; ATTEMPT++)); do
        REMAINING=$((DEADLINE - SECONDS))
        (( REMAINING > 0 )) || break
        TIMEOUT=$((REMAINING < 15 ? REMAINING : 15))
        CODE=$(curl -sS --max-time "$TIMEOUT" -o /dev/null -w '%{http_code}' "https://$1") || CODE=000
        case "$CODE" in
            [123][0-9][0-9]) return 0 ;;
            403) return 1 ;;
        esac
        (( ATTEMPT < 18 && SECONDS + 5 < DEADLINE )) || break
        sleep 5
    done
    return 1
}

if [ $# = 0 ] || [ ! -s "$D/$SNIP" ]; then
    if ! V4=$(fetch 4) || ! V6=$(fetch 6); then
        msg "${MSG_DOM_CFLOCK_FETCH:-Cannot refresh Cloudflare ranges. Configuration unchanged.}"
        exit 1
    fi
    cat > "$TMP/new" <<CONFIG
(cf-only) {
    @notcf not remote_ip ${V4//$'\n'/ } ${V6//$'\n'/ }
    respond @notcf "Forbidden" 403
}
CONFIG
    publish "$SNIP"
    if [ $# = 0 ]; then
        for FILE in "$D"/*.caddy; do
            DOMAIN=$(sed -n 's/^# StackPilot cf-lock \([a-zA-Z0-9._-]*\)$/\1/p' "$FILE")
            [ -z "$DOMAIN" ] || check_site "$DOMAIN" || rollback "$SNIP"
        done
        exit 0
    fi
    rm -f "$TMP/old"
fi

DOMAIN=$1
[[ $DOMAIN =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ && $2 =~ ^[0-9]+$ ]] || exit 1
[ ! -e "$D/$DOMAIN.caddy" ] || exit 1
grep -Eq '^[[:space:]]*@notcf not remote_ip .+' "$D/$SNIP" &&
    grep -Eq '^[[:space:]]*respond @notcf .*403' "$D/$SNIP" || exit 1
WEEKLY=/etc/cron.weekly
if [ -d /etc/periodic/weekly ]; then WEEKLY=/etc/periodic/weekly; fi
mkdir -p "$WEEKLY"
ln -sf /usr/local/bin/sp-cf-ranges "$WEEKLY/sp-cf-ranges"
SITE=$DOMAIN
if [ "$3" = true ]; then SITE=http://$DOMAIN; fi
cat > "$TMP/new" <<CONFIG
# StackPilot cf-lock $DOMAIN
$SITE {
    import cf-only
    reverse_proxy localhost:$2 {
        header_up X-Forwarded-For {http.request.header.Cf-Connecting-Ip}
    }
}
CONFIG
publish "$DOMAIN.caddy"
check_site "$DOMAIN" || rollback "$DOMAIN.caddy"
