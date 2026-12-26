#!/bin/bash
set -e
cd "$(dirname "$0")/../.."
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP" PATH="$TMP:$PATH" TOOLBOX_LANG=en TRACE="$TMP/trace"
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
    *'git rev-parse'*) echo abc123 ;;
    *'docker inspect'*) [[ "$*" != *"/${FAIL:-none}"* ]] ;;
esac
STUB
echo 'echo "$*" >> "$TRACE"' > "$TMP/scp"
chmod +x "$TMP/ssh" "$TMP/scp"
run_update() { bash local/update-all.sh --ssh=fixture "$@" > "$TMP/out"; }
run_update --skip=last
grep -q custom "$TMP/out"
if grep -Eq 'last|pull|sp-update-|restart' "$TMP/out" "$TRACE"; then exit 1; fi
: > "$TRACE"
run_update --yes --only=custom,umami,demo
if grep -q '/last' "$TRACE"; then exit 1; fi
grep -q 'fixture.*compose pull' "$TRACE"
grep -q 'apps/umami/update.sh' "$TRACE"
grep -q 'git pull --ff-only.*pm2 restart' "$TRACE"
grep -Rq sha256:old "$HOME/.local/state/stackpilot"
: > "$TRACE"
if FAIL=umami run_update --yes; then exit 1; fi
grep -q 'Completed: custom' "$TMP/out"
if grep -q '/last' "$TRACE"; then exit 1; fi
echo PASS
