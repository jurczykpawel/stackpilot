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
    *"for DIR in"*) mkdir -p "$TMP/stacks"/{dormant,custom,umami,last}
        touch "$TMP/stacks"/{dormant,custom,umami,last}/compose.yaml
        sudo() {
            [[ $* == "docker ps -q --filter status=running --filter label=com.docker.compose.project.working_dir=$TMP/stacks/"* ]] || exit 1
            if [[ $* != */dormant ]]; then echo id; fi
        }
        # Preserve the fixture order for the stop-on-failure assertion.
        DISCOVER=$(sed -e '/^if .*var.*www/,$d' -e 's@/opt/stacks/[*]@"$TMP/stacks"/{custom,dormant,umami,last}@' <<< "$SCRIPT")
        eval "$DISCOVER"
        echo 'pm2 demo /srv/demo' ;;
    *'compose pull'*) if [[ $MODE == interrupt ]]; then kill -INT "$PPID"; fi ;;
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
# A suite started with "&" inherits an ignored SIGINT, which bash cannot trap again.
run_update() { perl -e '$SIG{INT}="DEFAULT"; exec @ARGV' bash local/update-all.sh --ssh=fixture "$@" > "$TMP/out"; }
ERRORS=0
for MODE in mixed slow; do
    export MODE
    run_update --yes --only=custom || { echo "FAIL $MODE"; ERRORS=1; }
done
unset MODE
run_update --yes
if ! grep -q 'dormant.*stopped' "$TMP/out" || grep -q '/dormant' "$TRACE"; then echo FAIL-stopped; ERRORS=1; fi
run_update --yes --only=dormant
grep -q '/dormant.*compose pull' "$TRACE" || ERRORS=1
: > "$TRACE"
if run_update --yes --only=custom,typo || grep -q 'compose pull' "$TRACE"; then echo FAIL-unknown; ERRORS=1; fi
if MODE=interrupt run_update --yes --only=custom || ! grep -Rq 'Interrupted.*custom' "$HOME/.local/state"; then echo FAIL-int; ERRORS=1; fi
for LANG_FILE in locale/{en,pl}.sh; do
    [ "$(grep -c '^MSG_UA_DONE=' "$LANG_FILE")" = 1 ] || { echo FAIL-locale; ERRORS=1; }
done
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
