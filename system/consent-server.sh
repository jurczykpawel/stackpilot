#!/bin/bash

# StackPilot - consent banner and log of a TrackStack instance on this server.
# local/setup-trackstack.sh runs it here:
#   consent-server.sh check HOST...     may the hosts be served from this server?
#   consent-server.sh install RELEASE   server.mjs, compose.yaml and hosts/ of one publication
#   consent-server.sh route HOST...     pass /_c/* of every host to the container
# Exit codes of check: 3 hosts without a Caddy block, 4 another instance, 5 no Docker Compose.
# Exit code of route: 6 Caddy refused the change and the files are as before.

set -e

CADDY_DIR="${SP_CADDY_DIR:-/etc/caddy}"
STACK_DIR="${SP_CONSENT_DIR:-/opt/stacks/trackstack-consent}"
SUDO=""
[ "$(id -u)" = 0 ] || SUDO=sudo

# The older StackPilot writes its sites straight into the Caddyfile
caddy_files() {
    local f
    for f in "$CADDY_DIR/Caddyfile" "$CADDY_DIR"/conf.d/*.caddy; do
        [ ! -f "$f" ] || echo "$f"
    done
}

# blocks FILE HOSTS [ROUTE] — prints which of the hosts have a site block in FILE.
# With ROUTE it prints FILE instead, the route at the end of those blocks.
blocks() {
    local newline=0
    [ -n "$($SUDO tail -c 1 "$1")" ] || newline=1
    $SUDO cat "$1" | ROUTE="${3:-}" awk -v hosts="$2" -v newline="$newline" '
        function out(text) { if (ENVIRON["ROUTE"] == "") return; printf "%s%s", sep, text; sep = "\n" }
        BEGIN { split(hosts, list, " "); for (i in list) wanted[tolower(list[i])] = 1 }
        {
            code = $0
            sub(/\r$/, "", code); sub(/(^|[ \t])#.*$/, "", code); gsub(/^[ \t]+|[ \t]+$/, "", code)
            if (inside && $0 ~ /# BEGIN StackPilot consent route/) old = 1
            if (old) { if ($0 ~ /# END StackPilot consent route/) old = 0; next }
            if (inside && code == "import cf-only") locked = 1
            if (code ~ /(^|[ \t])\{$/) {
                if (depth++ == 0) {
                    n = split(site " " code, address, /[ \t,]+/)
                    for (i = 1; i <= n; i++) {
                        h = tolower(address[i])
                        sub(/^https?:\/\//, "", h); sub(/\/.*$/, "", h); sub(/:[0-9]+$/, "", h)
                        if (h in wanted && address[1] !~ /^\(/) { inside = 1; found[h] = 1 }
                    }
                    site = ""
                }
            } else if (code == "}") {
                if (--depth == 0 && inside) {
                    route = ENVIRON["ROUTE"]
                    # Caddy runs handle before respond, so a Cloudflare-only site repeats its rule inside
                    if (locked) sub(/handle \/_c\/\* \{/, "&\n\t\trespond @notcf \"Forbidden\" 403", route)
                    out(route); inside = 0; locked = 0
                }
            } else if (depth == 0) {
                # Addresses may go on over several lines, each ending with a comma
                site = code ~ /,$/ ? site " " code : ""
            }
            out($0)
        }
        END {
            if (ENVIRON["ROUTE"] == "") for (h in found) print h
            else if (newline) printf "\n"
        }'
}

check() {
    local host file found="" missing="" there=() shared=false
    $SUDO docker compose version >/dev/null 2>&1 || exit 5
    for file in $(caddy_files); do found="$found $(blocks "$file" "$*" | tr '\n' ' ')"; done
    for host in "$@"; do
        [[ " $found " == *" $host "* ]] || missing="$missing $host"
        [ ! -d "$STACK_DIR/hosts/$host" ] || shared=true
    done
    if [ -n "$missing" ]; then printf '%s\n' $missing; exit 3; fi
    for file in "$STACK_DIR"/hosts/*; do [ ! -d "$file" ] || there+=("${file##*/}"); done
    if [ "$shared" = false ] && [ ${#there[@]} -gt 0 ] && [ "${REPLACE:-}" != yes ]; then
        printf '%s\n' "${there[@]}"
        exit 4
    fi
    $SUDO cat "$CADDY_DIR/Caddyfile" 2>/dev/null | sed 's/#.*//' | grep -qi 'Cf-Connecting-IP' || echo no-cloudflare-trust
}

reload_caddy() {
    if command -v systemctl >/dev/null 2>&1; then
        $SUDO systemctl reload caddy
    else
        $SUDO rc-service caddy reload
    fi
}

route() {
    local port text file new changed=() ok=true
    port=$($SUDO sed -n 's/^PORT=//p' "$STACK_DIR/.env" 2>/dev/null || true)
    # A choice keeps its error so that the browser sends it again; only the banner has a copy
    text=$(printf '\t%s\n' \
        "# BEGIN StackPilot consent route" \
        "handle /_c/* {" \
        "	reverse_proxy 127.0.0.1:${port:-8790} {" \
        "		header_up X-Forwarded-For {client_ip}" \
        "	}" \
        "}" \
        "handle_errors 502 503 504 {" \
        "	@consent_copy path /_c/consent.js" \
        "	handle @consent_copy {" \
        "		root * $STACK_DIR/hosts/{host}" \
        "		header Cache-Control \"public, max-age=300\"" \
        "		file_server {" \
        "			status 200" \
        "		}" \
        "	}" \
        "}" \
        "# END StackPilot consent route")
    new=$(mktemp)
    for file in $(caddy_files); do
        [ -n "$(blocks "$file" "$*")" ] || continue
        blocks "$file" "$*" "$text" > "$new"
        $SUDO cp -p "$file" "$file.before-consent"
        $SUDO tee "$file" < "$new" >/dev/null
        changed+=("$file")
    done
    rm -f "$new"
    $SUDO caddy validate --config "$CADDY_DIR/Caddyfile" --adapter caddyfile && reload_caddy || ok=false
    if [ "$ok" = false ]; then
        for file in "${changed[@]}"; do $SUDO cp -p "$file.before-consent" "$file"; done
        exit 6
    fi
}

install_release() {
    $SUDO mkdir -p "$STACK_DIR"
    # The database is in a Docker volume; only the files of the publication are replaced
    $SUDO rm -rf "$STACK_DIR/hosts"
    $SUDO cp -R "$1/server.mjs" "$1/compose.yaml" "$1/hosts" "$STACK_DIR/"
    $SUDO chmod 755 "$STACK_DIR"
    $SUDO chmod -R a+rX "$STACK_DIR/server.mjs" "$STACK_DIR/compose.yaml" "$STACK_DIR/hosts"
    (cd "$STACK_DIR" && $SUDO docker compose up -d --force-recreate --wait)
    local hosts=("$1"/hosts/*)
    route "${hosts[@]##*/}"
}

ACTION="$1"
shift
case "$ACTION" in
    check) check "$@" ;;
    route) route "$@" ;;
    install) install_release "$1" ;;
    *) echo "Usage: consent-server.sh check|route HOST... | install RELEASE" >&2; exit 2 ;;
esac
