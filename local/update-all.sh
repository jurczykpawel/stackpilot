#!/bin/bash
set -eo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
export RED='' GREEN='' BLUE='' YELLOW='' NC=''
source "$ROOT/lib/server-exec.sh"
SSH_ALIAS=vps
ONLY='' SKIP='' APPLY=false
usage() { msg "$MSG_UA_USAGE"; exit "$1"; }
for ARG in "$@"; do
    case "$ARG" in
        --ssh=*) is_on_server && { msg "$MSG_UA_LOCAL"; exit 1; }; SSH_ALIAS=${ARG#*=} ;;
        --only=*) ONLY=${ARG#*=}; [ -n "$ONLY" ] || usage 2 ;;
        --skip=*) SKIP=${ARG#*=}; [ -n "$SKIP" ] || usage 2 ;;
        --yes) APPLY=true ;;
        --help|-h) usage 0 ;;
        *) usage 2 ;;
    esac
done
[[ $SSH_ALIAS =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$ ]] || usage 2
if is_on_server; then SSH_ALIAS=localhost; fi
LOG_DIR="$HOME/.local/state/stackpilot"
mkdir -p "$LOG_DIR"
LOG=$(mktemp "$LOG_DIR/update-$(date +%Y%m%d-%H%M%S).XXXXXX")
msg "$MSG_UA_LOG" "$LOG"

IFS= read -r -d '' DISCOVER <<'REMOTE' || true
set -eo pipefail
for DIR in /opt/stacks/*; do
    [ -d "$DIR" ] || continue
    for FILE in "$DIR"/{docker-compose,compose}.{yaml,yml}; do
        if [ -f "$FILE" ]; then echo "compose ${DIR##*/}"; break; fi
    done
done
if [ -d /var/www/countdown-timer/.git ]; then echo 'php countdown-timer'; fi
if [ -S "${PM2_HOME:-$HOME/.pm2}/rpc.sock" ]; then
    pm2 jlist | node -e '
    for (const p of JSON.parse(require("fs").readFileSync(0,"utf8"))) {
        const dir = p.pm2_env.pm_cwd
        const panel = "/opt/stacks/"+p.name+"/admin-panel"
        if (/^sellf(-.+)?$/.test(p.name) && (dir === panel || dir === panel+"/.next/standalone/admin-panel"))
            console.log("pm2",p.name,panel)
        else if (require("fs").existsSync(dir+"/.git")) console.log("pm2",p.name,dir)
    }' | sort -u
fi
REMOTE
IFS= read -r -d '' CHECK <<'REMOTE' || true
set -e
SERVICES=$(sudo docker compose config --services)
[ -n "$SERVICES" ]
for TRY in {1..30}; do
    READY=true
    for SERVICE in $SERVICES; do
        IDS=$(sudo docker compose ps -aq "$SERVICE")
        [ -n "$IDS" ] || { READY=false; break; }
        STATES=$(sudo docker inspect -f '{{.State.Status}}:{{if .State.Health}}{{.State.Health.Status}}{{end}}' $IDS)
        for STATE in $STATES; do
            case "$STATE" in running:|running:healthy) ;; *) READY=false ;; esac
        done
    done
    if $READY; then exit 0; fi
    sleep 2
done
exit 1
REMOTE
remote() { server_exec "bash -se" <<< "$1"; }

update_one() {
    msg "$MSG_UA_BEFORE" "$APP"
    case "$TYPE" in
        compose) remote "$CD sudo docker compose images && sudo docker compose images -q" ;;
        pm2) remote "$CD $VERSION" ;;
        php) remote "$CD sudo -u www-data git rev-parse HEAD" ;;
    esac
    case "$METHOD" in
        compose) remote "$CD sudo docker compose pull && sudo docker compose up -d" ;;
        git) remote "$CD git pull --ff-only && pm2 restart '$APP'" ;;
        apps/immich/*)
            # Immich sources maintenance.sh beside the updater.
            tar -C "$ROOT/apps/immich" -cf - update.sh maintenance.sh |
                server_exec 'set -e; D=$(mktemp -d); trap "rm -rf -- $D" EXIT; cd "$D"; tar xf -; bash update.sh'
            ;;
        *) bash "$ROOT/local/deploy.sh" "$BASE" --ssh="$SSH_ALIAS" --update --yes "${OPTIONS[@]}" </dev/null ;;
    esac
    case "$TYPE" in
        compose) remote "$CD $CHECK" ;;
        pm2) remote "sleep 2; pm2 pid '$APP' | grep -Eq '^[1-9][0-9]*$'" ;;
        php) remote 'systemctl is-active --quiet php$(php -r "echo PHP_MAJOR_VERSION, chr(46), PHP_MINOR_VERSION;")-fpm' ;;
    esac
}

main() {
    DONE='' APP=SSH
    trap 'RC=$?; if [ "$RC" -ne 0 ]; then msg "$MSG_UA_FAILED" "$APP"; fi; msg "$MSG_UA_DONE" "$DONE"' EXIT
    INVENTORY=$(remote "$DISCOVER")
    msg "$MSG_UA_PLAN" "$SSH_ALIAS"
    PLAN=''
    while read -r TYPE APP DIR; do
        [ -n "$TYPE" ] || continue
        [[ $APP =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$ ]] || { msg "$MSG_UA_INVALID" "$APP"; exit 1; }
        [[ -z $ONLY || ,$ONLY, == *",$APP,"* ]] || continue
        [[ ,$SKIP, != *",$APP,"* ]] || continue
        BASE=$APP METHOD=compose
        case "$TYPE" in
            compose) DIR=/opt/stacks/$APP; [[ $APP != sellf-* ]] || BASE=sellf ;;
            php) DIR=/var/www/countdown-timer ;;
            pm2)
                [[ $DIR =~ ^/[a-zA-Z0-9_./-]+$ ]] || { msg "$MSG_UA_INVALID" "$APP"; exit 1; }
                METHOD=git
                if [[ ( $APP == sellf || $APP == sellf-* ) && $DIR == "/opt/stacks/$APP/admin-panel" ]]; then BASE=sellf; fi ;;
            *) msg "$MSG_UA_INVALID" "$TYPE"; exit 1 ;;
        esac
        if [[ $METHOD != git || $BASE == sellf ]] && [ -f "$ROOT/apps/$BASE/update.sh" ]; then
            METHOD=apps/$BASE/update.sh
        fi
        msg '%s (%s) -> %s' "$APP" "$TYPE" "$METHOD"
        PLAN+="$TYPE $APP $DIR $BASE $METHOD"$'\n'
    done <<< "$INVENTORY"
    $APPLY || return 0
    while read -r TYPE APP DIR BASE METHOD; do
        [ -n "$TYPE" ] || continue
        CD="cd '$DIR' || exit 1;"
        OPTIONS=() VERSION='git rev-parse HEAD'
        if [[ $BASE == sellf ]]; then
            if [[ $APP == sellf-* ]]; then
                OPTIONS=("--instance=${APP#sellf-}")
            else
                # The legacy updater otherwise selects the first named instance.
                remote 'if compgen -G "/opt/stacks/sellf-*" || compgen -G "/root/sellf-*"; then exit 1; fi' || exit 1
                export PM2_NAME=sellf
            fi
            VERSION='cat version.txt'
        fi
        update_one
        DONE="${DONE:+$DONE, }$APP"
    done <<< "$PLAN"
}
main 2>&1 | tee "$LOG"
