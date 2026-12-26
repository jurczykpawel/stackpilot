#!/bin/bash
set -e
cd "$(dirname "$0")/../.."
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
export PATH="$T:$PATH" HOME="$T"
D="$T/etc/caddy/conf.d"
mkdir -p "$D" "$T/etc/cron.weekly" "$T/usr/local/bin" "$T/system"
echo "import $D/*.caddy" > "$T/etc/caddy/Caddyfile"
for F in system/caddy-install.sh system/cf-ranges-refresh.sh; do
    [ -f "$F" ] || continue
    sed "s|/etc/periodic|$T/etc/periodic|g;s|/etc/caddy|$T/etc/caddy|g;s|/usr/local/bin|$T/usr/local/bin|g;s|/etc/cron.weekly|$T/etc/cron.weekly|g;s|/opt/stackpilot|$T/opt/stackpilot|g" "$F" > "$T/$F"
done
stub() { printf '#!/bin/bash\n%s\n' "$2" > "$T/$1"; chmod +x "$T/$1"; }
stub sudo 'exec "$@"'
stub systemctl 'echo "$1" >> "$HOME/events"'
stub sleep 'echo "sleep $1" >> "$HOME/events"'
stub curl 'case "$*" in
    *ips-v4*) echo 192.0.2.0/24 ;;
    *ips-v6*) echo "${V6-2001:db8::/32}" ;;
    *) echo probe >> "$HOME/events"
       if [ "${MOCK_STATUS-}" = pending ] && [ "$(grep -c ^probe "$HOME/events")" -le 2 ]; then
           echo 526
       elif [ "${MOCK_STATUS-}" = pending ]; then echo 200
       else echo "${MOCK_STATUS-200}"; fi ;;
esac'
command -v caddy >/dev/null || stub caddy 'exit 0'
bash "$T/system/caddy-install.sh" --tools-only
export PATH="$T/usr/local/bin:$PATH"
sp-expose plain.test 1234 proxy
grep -q 'trusted_proxies private_ranges' "$D/plain.test.caddy"
! grep -q Cf-Connecting "$D/plain.test.caddy" || exit 1
V6='' sp-expose shop.test 1234 proxy --cf-lock && exit 1
test ! -e "$D/_cf-only-snippet.caddy"
test ! -e "$D/shop.test.caddy"
sp-expose shop.test 1234 proxy --cf-lock
if grep -q trusted_proxies "$D/shop.test.caddy"; then exit 1; fi
grep -q 'import cf-only' "$D/shop.test.caddy"
grep -q 'header_up X-Forwarded-For {http.request.header.Cf-Connecting-Ip}' "$D/shop.test.caddy"
S="$D/_cf-only-snippet.caddy"
grep -q 'not remote_ip 192.0.2.0/24 2001:db8::/32' "$S"
cp "$S" "$T/before"
V6='' "$T/etc/cron.weekly/sp-cf-ranges" && exit 1
cmp "$S" "$T/before"
MOCK_STATUS=403 V6=2001:db8:1::/48 "$T/etc/cron.weekly/sp-cf-ranges" && exit 1
cmp "$S" "$T/before"
V6=2001:db8:1::/48 "$T/etc/cron.weekly/sp-cf-ranges"
grep -q '2001:db8:1::/48' "$S"
: > "$T/events"
MOCK_STATUS=403 sp-expose --cf-lock failed.test 8080 && exit 1
test ! -e "$D/failed.test.caddy"
test "$(grep -c ^reload "$T/events")" = 2
test "$(grep -c ^probe "$T/events")" = 1
: > "$T/events"
MOCK_STATUS=pending sp-expose --cf-lock pending.test 8080
test -f "$D/pending.test.caddy"
test "$(grep -c ^probe "$T/events")" = 3
test "$(grep -c '^sleep 5$' "$T/events")" = 2
: > "$T/events"
MOCK_STATUS=526 sp-expose --cf-lock timeout.test 8080 && exit 1
test ! -e "$D/timeout.test.caddy"
test "$(grep -c ^probe "$T/events")" = 18
test "$(grep -c '^sleep 5$' "$T/events")" = 17
echo PASS
