#!/bin/bash

# StackPilot - consent banner and log of a TrackStack instance on this server.
# local/setup-trackstack.sh runs it here:
#   consent-server.sh check HOST...     may the hosts be served from this server?
#   consent-server.sh install RELEASE   server.mjs, compose.yaml and hosts/ of one publication
#   consent-server.sh route HOST...     pass /_c/* of every host to the container
# Exit codes of check: 3 hosts without a Caddy block, 4 another instance, 5 no Docker Compose.
# 6 Caddy refused the change, 7 custom error handling, 8 invalid port.

set -eo pipefail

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
            if (marker != "") {
                token = $1; sub(/\r$/, "", token)
                if (token == marker) marker = ""
                out($0); next
            }
            code = $0
            sub(/\r$/, "", code); sub(/(^|[ \t])#.*$/, "", code); gsub(/^[ \t]+|[ \t]+$/, "", code)
            if (inside && $0 ~ /# BEGIN StackPilot consent route/) old = 1
            if (old) { if ($0 ~ /# END StackPilot consent route/) old = 0; next }
            if (match(code, /(^|[ \t])<<[^ \t]+$/)) {
                marker = substr(code, RSTART); sub(/^[ \t]*<</, "", marker)
            }
            if (inside && code ~ /^handle_errors([ \t]|$)/) { conflict = inside; exit 7 }
            if (inside && code == "import cf-only") locked = 1
            if (code ~ /(^|[ \t])\{$/) {
                if (depth++ == 0) {
                    n = split(site " " code, address, /[ \t,]+/)
                    for (i = 1; i <= n; i++) {
                        h = tolower(address[i])
                        sub(/^https?:\/\//, "", h); sub(/\/.*$/, "", h); sub(/:[0-9]+$/, "", h)
                        if (h in wanted && address[1] !~ /^\(/) { inside = h; found[h] = 1 }
                    }
                    site = ""
                }
            } else if (code == "}") {
                if (--depth == 0 && inside) {
                    route = ENVIRON["ROUTE"]
                    # Caddy runs handle before respond, so a Cloudflare-only site repeats its rule inside
                    if (locked) sub(/handle @consent \{/, "&\n\t\trespond @notcf \"Forbidden\" 403", route)
                    out(route); inside = ""; locked = 0
                }
            } else if (depth == 0 && code != "") {
                # Addresses may go on over several lines, each ending with a comma
                site = code ~ /,$/ ? site " " code : ""
            }
            out($0)
        }
        END {
            if (conflict) print conflict
            else if (inside || marker != "") exit 1
            else if (ENVIRON["ROUTE"] == "") for (h in found) print h
            else if (newline) printf "\n"
        }'
}

# Read only the two literal settings we use. Never execute .env as shell code.
setting() {
    $SUDO test -f "$STACK_DIR/.env" || { echo "$2"; return; }
    $SUDO awk -v key="$1" -v value="$2" '
        { sub(/^[ \t]*(export[ \t]+)?/, "") }
        $0 ~ "^" key "[ \t]*=" {
            sub(/^[^=]*=[ \t]*/, ""); sub(/[ \t]+#.*/, ""); sub(/[ \t\r]+$/, "")
            if (/^".*"$/ || /^\047.*\047$/) $0 = substr($0, 2, length($0)-2)
            value = $0
        }
        END { print value }' "$STACK_DIR/.env"
}

check_instance() {
    local file host there=()
    REPLACING=false
    for host in "$@"; do [ ! -d "$STACK_DIR/hosts/$host" ] || return 0; done
    for file in "$STACK_DIR"/hosts/*; do [ ! -d "$file" ] || there+=("${file##*/}"); done
    [ ${#there[@]} -gt 0 ] || return 0
    if [ "${REPLACE:-}" != yes ]; then printf '%s\n' "${there[@]}"; exit 4; fi
    REPLACING=true
}

check() {
    local host file matches rc found="" missing=""
    $SUDO docker compose version >/dev/null 2>&1 || exit 5
    while IFS= read -r file; do
        matches=$(blocks "$file" "$*") || { rc=$?; echo "$matches"; exit "$rc"; }
        found="$found ${matches//$'\n'/ }"
    done < <(caddy_files)
    for host in "$@"; do
        [[ " $found " == *" $host "* ]] || missing="$missing $host"
    done
    if [ -n "$missing" ]; then printf '%s\n' $missing; exit 3; fi
    check_instance "$@"
    $SUDO sed 's/#.*//' "$CADDY_DIR/Caddyfile" 2>/dev/null | grep -i 'Cf-Connecting-IP' >/dev/null || echo no-cloudflare-trust
}

reload_caddy() {
    if command -v systemctl >/dev/null 2>&1; then
        $SUDO systemctl reload caddy
    else
        $SUDO rc-service caddy reload
    fi
}

route() (
    local text file new matches files=() staged=() changed=() i
    # A choice keeps its error so that the browser sends it again; only the banner has a copy
    text=$(printf '\t%s\n' \
        "# BEGIN StackPilot consent route" \
        "@consent {" \
        "	host $*" \
        "	path /_c/*" \
        "}" \
        "handle @consent {" \
        "	reverse_proxy 127.0.0.1:$PORT {" \
        "		header_up X-Forwarded-For {client_ip}" \
        "	}" \
        "}" \
        "handle_errors 502 503 504 {" \
        "	@consent_copy {" \
        "		host $*" \
        "		path /_c/consent.js" \
        "	}" \
        "	handle @consent_copy {" \
        "		root * $STACK_DIR/hosts/{host}" \
        "		header Cache-Control \"public, max-age=300\"" \
        "		file_server {" \
        "			status 200" \
        "		}" \
        "	}" \
        "}" \
        "# END StackPilot consent route")
    # Stage every file before changing any site. Keep temporary names outside *.caddy.
    trap 'for file in "${changed[@]}"; do $SUDO mv -f "$file.before-consent" "$file"; done
          for new in "${staged[@]}"; do $SUDO rm -f "$new"; done' EXIT
    while IFS= read -r file; do
        file=$($SUDO readlink -f "$file")
        matches=$(blocks "$file" "$*")
        [ -n "$matches" ] || continue
        new=$($SUDO mktemp "$file.consent.XXXXXXXX")
        staged+=("$new")
        files+=("$file")
        $SUDO cp -p "$file" "$new"
        blocks "$file" "$*" "$text" | $SUDO tee "$new" >/dev/null
    done < <(caddy_files)
    for i in "${!files[@]}"; do
        file=${files[i]}
        $SUDO cp -p "$file" "$file.before-consent"
        changed+=("$file")
        $SUDO mv -f "${staged[i]}" "$file"
    done
    $SUDO caddy validate --config "$CADDY_DIR/Caddyfile" --adapter caddyfile && reload_caddy || exit 6
    trap - EXIT
)

compose() (unset COMPOSE_PROJECT_NAME; cd "$STACK_DIR" && $SUDO docker compose "$@")
start_consent() { compose up -d --force-recreate --wait; }

install_release() (
    local hosts=("$1"/hosts/*) work next project
    check_instance "${hosts[@]##*/}"
    $SUDO mkdir -p "$(dirname "$STACK_DIR")"
    work=$($SUDO mktemp -d "$STACK_DIR.XXXXXXXXXX")
    next="$work/new"
    trap '$SUDO rm -rf "$work"' EXIT
    $SUDO mkdir "$next"
    $SUDO cp -R "$1/server.mjs" "$1/compose.yaml" "$1/hosts" "$next/"
    $SUDO chmod 755 "$next"
    $SUDO chmod -R a+rX "$next/server.mjs" "$next/compose.yaml" "$next/hosts"
    # Preserve .env and any local files outside the generated release.
    local file
    for file in "$STACK_DIR"/{*,.[!.]*,..?*}; do
        [ -e "$file" ] || [ -L "$file" ] || continue
        case "${file##*/}" in hosts|server.mjs|compose.yaml) continue ;; esac
        $SUDO cp -a "$file" "$next/"
    done
    if $REPLACING; then
        project=$(setting COMPOSE_PROJECT_NAME trackstack-consent)
        [[ "$project" =~ ^[a-z0-9][a-z0-9_-]*$ ]] || exit 1
        local suffix env_file=/dev/null
        suffix=$(echo "${work##*.}" | tr '[:upper:]' '[:lower:]')
        [ ! -f "$STACK_DIR/.env" ] || env_file="$STACK_DIR/.env"
        $SUDO awk -v suffix="$suffix" '
            !/^[ \t]*(export[ \t]+)?COMPOSE_PROJECT_NAME[ \t]*=/
            END { print "COMPOSE_PROJECT_NAME=trackstack-consent-" suffix }
        ' "$env_file" | $SUDO tee "$work/env" >/dev/null
        $SUDO chmod 600 "$work/env"
        $SUDO mv "$work/env" "$next/.env"
    fi

    # On error stop the candidate before restoring the old project on the same port.
    trap 'if ! $SUDO test -d "$next"; then
              compose down || true
              $SUDO mv "$STACK_DIR" "$next"
          fi
          if $SUDO test -d "$work/old"; then $SUDO mv "$work/old" "$STACK_DIR"; fi
          if [ -f "$STACK_DIR/compose.yaml" ]; then start_consent; fi
          $SUDO rm -rf "$work"' EXIT
    if $REPLACING; then
        [ ! -f "$STACK_DIR/compose.yaml" ] || compose down
        echo "${project}_consent-data"
    fi
    [ ! -d "$STACK_DIR" ] || $SUDO mv "$STACK_DIR" "$work/old"
    $SUDO mv "$next" "$STACK_DIR"
    start_consent
    route "${hosts[@]##*/}"
    trap - EXIT
    $SUDO rm -rf "$work"
)

PORT=$(setting PORT 8790)
[[ "$PORT" =~ ^[0-9]+$ ]] || exit 8
ACTION="$1"
shift
case "$ACTION" in
    check) check "$@" ;;
    route) route "$@" ;;
    install) install_release "$1" ;;
    *) echo "Usage: consent-server.sh check|route HOST... | install RELEASE" >&2; exit 2 ;;
esac
