#!/usr/bin/env bash
# Checks that the build works: the tests pass, and the running app creates a
# short link and redirects it. Run it from anywhere:  ./check-build-works.sh
#
# The app starts on port 8765 (set CHECK_PORT to change it), so a dev server
# already running on 8000 is never the one that answers.

set -euo pipefail

port="${CHECK_PORT:-8765}"
base="http://127.0.0.1:${port}"
long_url="https://www.python.org/downloads/"

fail() {
    echo "FAIL: $1" >&2
    exit 1
}

cd "$(dirname "$0")"

echo "== 1. The tests pass"
uv sync --locked || fail "uv sync --locked failed. Check uv --version against README.md, and that uv.lock matches pyproject.toml."
uv run pytest || fail "the tests failed. Their errors are above."

echo "== 2. The running app creates a link and redirects it"
if curl -s -o /dev/null "${base}/"; then
    fail "something already answers on port ${port}. Stop it, or run with CHECK_PORT set to a free port."
fi

uv run uvicorn app.main:app --port "$port" --log-level warning &
server_pid=$!
trap 'kill "$server_pid" 2>/dev/null || true; wait "$server_pid" 2>/dev/null || true' EXIT

for _ in $(seq 1 30); do
    kill -0 "$server_pid" 2>/dev/null || fail "the app stopped while starting. Its error is above."
    if curl -s -o /dev/null "${base}/docs"; then
        break
    fi
    sleep 0.5
done

curl -sf -o /dev/null "${base}/docs" || fail "the app did not answer at ${base}/docs within 15 seconds."
kill -0 "$server_pid" 2>/dev/null || fail "the app that answered is not the one this script started."
echo "GET /docs answered: the app is running."

# Create a link. Any 2xx will do; the code comes out of the JSON with Python,
# because jq may not be installed.
response="$(curl -s -w '\n%{http_code}' -X POST "${base}/links" \
    -H "Content-Type: application/json" -d "{\"url\": \"${long_url}\"}")" \
    || fail "POST /links got no answer."
status="${response##*$'\n'}"
body="${response%$'\n'*}"
case "$status" in
    2??) ;;
    *) fail "POST /links answered ${status}, not 2xx. Its body: ${body}" ;;
esac
link_code="$(printf '%s' "$body" | uv run python -c 'import json, sys; sys.stdout.write(json.load(sys.stdin)["code"])')" \
    || fail "POST /links answered ${status}, but its body has no \"code\": ${body}"
echo "POST /links answered ${status} with code ${link_code}."

# Follow the link without following the redirect: a temporary redirect (302
# or 307) whose location is exactly the address sent.
result="$(curl -s -o /dev/null -w '%{http_code} %{redirect_url}' "${base}/${link_code}")" \
    || fail "GET /${link_code} got no answer."
status="${result%% *}"
location="${result#* }"
case "$status" in
    302|307) ;;
    *) fail "GET /${link_code} answered ${status}, not a temporary redirect (302 or 307)." ;;
esac
[ "$location" = "$long_url" ] || fail "GET /${link_code} redirected to \"${location}\", not \"${long_url}\"."
echo "GET /${link_code} answered ${status} with location ${long_url}."

echo "PASS: the build works."
