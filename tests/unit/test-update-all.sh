#!/bin/bash
set -e
cd "$(dirname "$0")/../.."
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export TMP HOME="$TMP" PATH="$TMP:$PATH" TOOLBOX_LANG=en TRACE="$TMP/trace"
cat > "$TMP/ssh" <<'STUB'
#!/bin/bash
set -e
if [[ $* == *bash\ -se ]]; then
    SCRIPT=$(cat)
    bash -n <<< "$SCRIPT"
    set -- "$@" "$SCRIPT"
fi
echo "$*" >> "$TRACE"
case "$*" in
    -G*) echo "hostname fixture.invalid" ;;
    *"for DIR in"*) printf 'compose custom\ncompose umami\ncompose last\npm2 demo /srv/demo\n' ;;
    *'compose images'*) echo sha256:old ;;
    *'docker inspect'*)
        sudo() { "$@"; }
        sleep() { echo "$1" >> "$TMP/waits"; }
        docker() {
            case "$*" in
                'compose config --services') echo app ;;
                'compose ps -aq app') echo 'a b' ;;
                inspect*)
                    if [[ $SCRIPT == *"/${FAIL:-none}"* ]]; then echo 'exited:1'; return; fi
                    case "$MODE" in
                        slow) if (( TRY < 65 )); then echo running:starting; else echo running:healthy; fi ;;
                        stopped) echo exited:0 ;;
                        *) echo running:healthy; echo exited:0 ;;
                    esac ;;
                *) exit 1 ;;
            esac
        }
        eval "${SCRIPT#*;}" ;;
esac
STUB
echo 'echo "$*" >> "$TRACE"' > "$TMP/scp"
chmod +x "$TMP/ssh" "$TMP/scp"
run_update() { bash local/update-all.sh --ssh=fixture "$@" > "$TMP/out"; }
ERRORS=0
for MODE in mixed slow; do
    export MODE
    run_update --yes --only=custom || { echo "FAIL $MODE"; ERRORS=1; }
done
unset MODE
[ "$(awk '{sum+=$1} END {print sum}' "$TMP/waits")" = 128 ]
if MODE=stopped run_update --yes --only=custom; then exit 1; fi
: > "$TRACE"
run_update --skip=last
grep -q 'demo (pm2) -> manual' "$TMP/out" || { echo 'FAIL manual'; ERRORS=1; }
if grep -q 'Completed:' "$TMP/out"; then ERRORS=1; fi
[ "$ERRORS" = 0 ]
grep -q custom "$TMP/out"
if grep -Eq 'last|pull|sp-update-|restart' "$TMP/out" "$TRACE"; then exit 1; fi
: > "$TRACE"
run_update --yes --only=custom,umami,demo
if grep -q '/last' "$TRACE"; then exit 1; fi
grep -q 'fixture.*compose pull' "$TRACE"
grep -q 'apps/umami/update.sh' "$TRACE"
if grep -Eq 'git pull|pm2 restart|/srv/demo' "$TRACE"; then exit 1; fi
tail -1 "$TMP/out" | grep -q 'manual: demo'
grep -Rq sha256:old "$HOME/.local/state/stackpilot"
: > "$TRACE"
: > "$TMP/waits"
if FAIL=umami run_update --yes; then exit 1; fi
[ ! -s "$TMP/waits" ]
grep -q 'Completed: custom' "$TMP/out"
if grep -q '/last' "$TRACE"; then exit 1; fi
echo PASS
