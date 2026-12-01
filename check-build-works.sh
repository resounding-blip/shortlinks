#!/usr/bin/env bash
# Checks that the build works: the tests pass, the image builds, a container
# from it creates a short link and redirects it, and a new container has lost
# the link. Needs Docker Desktop running. Run it from anywhere:
#   ./check-build-works.sh
#
# The containers answer on port 8765 (set CHECK_PORT to change it), so a dev
# server or container already running on 8000 is never the one that answers.

set -euo pipefail

port="${CHECK_PORT:-8765}"
base="http://127.0.0.1:${port}"
long_url="https://www.python.org/downloads/"
image="link-shortener"
first="link-shortener-check-1"
second="link-shortener-check-2"

fail() {
    echo "FAIL: $1" >&2
    exit 1
}

# Removes both check containers, quietly, whether they exist or not.
remove_containers() {
    docker rm -f "$first" "$second" >/dev/null 2>&1 || true
}

# Starts a container from the image on the check port, and waits up to 15
# seconds for /docs to answer. If the container stops, or never answers, its
# logs are printed before the script fails.
start_container() {
    local name="$1"
    docker run -d --name "$name" -p "${port}:8000" "$image" >/dev/null \
        || fail "docker run could not start ${name}. Its error is above."
    for _ in $(seq 1 30); do
        if [ "$(docker inspect -f '{{.State.Running}}' "$name" 2>/dev/null)" != "true" ]; then
            docker logs "$name" || true
            fail "the container ${name} stopped while starting. Its logs are above."
        fi
        if curl -s -o /dev/null "${base}/docs"; then
            echo "GET /docs answered: ${name} is running."
            return 0
        fi
        sleep 0.5
    done
    docker logs "$name" || true
    fail "${name} did not answer at ${base}/docs within 15 seconds. Its logs are above."
}

cd "$(dirname "$0")"

echo "== 1. The tests pass"
uv sync --locked || fail "uv sync --locked failed. Check uv --version against README.md, and that uv.lock matches pyproject.toml."
uv run pytest || fail "the tests failed. Their errors are above."

echo "== 2. Docker answers"
docker info >/dev/null 2>&1 \
    || fail "Docker does not answer: Docker Desktop is not running. Start Docker Desktop, wait until it says it is running, and run this script again."
echo "docker info answered."

echo "== 3. The image builds"
docker build -t "$image" . || fail "docker build failed. Its error is above."

echo "== 4. A container creates a link and redirects it"
if curl -s -o /dev/null "${base}/"; then
    fail "something already answers on port ${port}. Stop it, or run with CHECK_PORT set to a free port."
fi

# A run that was killed may have left a container with either name behind.
remove_containers
trap remove_containers EXIT

start_container "$first"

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

echo "== 5. A new container has lost the link"
docker stop "$first" >/dev/null || fail "docker stop could not stop ${first}. Its error is above."
start_container "$second"

status="$(curl -s -o /dev/null -w '%{http_code}' "${base}/${link_code}")" \
    || fail "GET /${link_code} got no answer from ${second}."
[ "$status" = "404" ] \
    || fail "GET /${link_code} answered ${status} from a new container, not 404. The link should have gone with the first container, because links are kept in memory inside the container that made them."
echo "GET /${link_code} answered 404 from ${second}: the link went with ${first}."

echo "PASS: the build works."
