#!/bin/bash
set -e
cd "$(dirname "$0")/../.."
HOME=$(mktemp -d)
trap 'rm -rf "$HOME"' EXIT
export HOME PATH="$PWD/tests/mocks:$PATH" MOCK_CURL_LOG="$HOME/log"
mkdir -p "$HOME/.config/cloudflare"
echo API_TOKEN=fake > "$HOME/.config/cloudflare/config"
export MOCK_CURL_RESPONSE='{"id":"zone","success":true,"result":{"value":"strict"}}'
bash local/setup-cloudflare-optimize.sh app.example.com >/dev/null
if grep -q /settings/ "$MOCK_CURL_LOG"; then exit 1; fi
bash local/setup-cloudflare-optimize.sh app.example.com --zone-settings > "$HOME/out"
grep -q strict "$HOME/out"
grep -q 'PATCH .*/settings/ssl' "$MOCK_CURL_LOG"
