#!/bin/bash
set -e
cd "$(dirname "$0")/../.."
export PATH="$PWD/tests/mocks:$PATH"
SCRIPT=local/setup-supabase-migrations.sh
eval "$(sed -n '/^run_sql() {/,/^}/p' "$SCRIPT")"
for RESPONSE in $'[]\n429' $'{"message":"failed"}\n200' $'{"error":"failed"}\n200' $'invalid\n200'; do
    if MOCK_CURL_RESPONSE="$RESPONSE" run_sql 'SELECT 1' >/dev/null; then
        echo "Accepted failed SQL response $RESPONSE"
        exit 1
    fi
done
[[ $(MOCK_CURL_RESPONSE=$'[]\n201' run_sql 'SELECT 1') == '[]' ]]
grep -q 'Failed to record' "$SCRIPT"
