#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
TMP=$(mktemp -d /tmp/agent-ready.XXXXXXXX)
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP"/{local,lib,src,site}
cp local/add-static-hosting.sh "$TMP/local/"
cp lib/{validation,i18n}.sh "$TMP/lib/"
ln -s "$PWD/apps" "$TMP/apps"
ln -s "$PWD/locale" "$TMP/locale"
cat > "$TMP/lib/server-exec.sh" <<'STUB'
ensure_caddy() { :; }
server_exec() {
    case "$1" in
        sudo*|sp-expose*) return 0 ;;
        *alpine-release*) return 1 ;;
        *) bash -ec "$1" ;;
    esac
}
rsync() {
    local target="${!#}"
    [[ "$target" == "mock:$TMP/site/" ]] || return 1
    command rsync "${@:1:$#-1}" "$TMP/site/"
}
STUB
export TMP
unset TOOLBOX_LANG
cd "$TMP"
deploy() { bash local/add-static-hosting.sh example.org mock "$src" "$TMP/site" "$@" >/dev/null; }
src="$TMP/src"
deploy
test ! -e site/robots.txt
deploy --agent-ready
grep -q 'ai-train=no' site/robots.txt
grep -q GPTBot site/robots.txt
grep -q 'https://example.org/sitemap.xml' site/robots.txt
grep -q 'https://example.org/' site/llms.txt
python3 - <<'PY'
import datetime, json, xml.etree.ElementTree as ET
assert json.load(open('site/.well-known/ai-agent.json'))['policy'] == 'commercial'
root = ET.parse('site/sitemap.xml')
assert root.findtext('.//{*}loc') == 'https://example.org/'
datetime.date.fromisoformat(root.findtext('.//{*}lastmod'))
PY
echo custom > site/robots.txt
echo curated > src/llms.txt
deploy --agent-ready=personal
grep -qx custom site/robots.txt
grep -qx curated site/llms.txt
rm site/robots.txt
src=''
deploy --agent-ready=nonprofit
grep -q 'ai-train=yes' site/robots.txt
rm site/robots.txt site/.well-known/ai-agent.json
deploy --agent-ready=personal
grep -q 'ai-train=no' site/robots.txt
grep -q personal site/.well-known/ai-agent.json
cp -R site snapshot
deploy --agent-ready=commercial
diff -r snapshot site
for invalid in --agent-ready=bad --agent-ready=; do
    if deploy "$invalid" 2>/dev/null; then exit 1; fi
done
echo PASS
