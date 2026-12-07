#!/usr/bin/env bash
# Checks that the build works: the Compose stack builds and starts, the tests
# pass against it, it creates a short link and redirects it, the link survives
# `down` and `up`, and only `down -v` loses it. Needs Docker Desktop running,
# and no .env. Run it from anywhere:
#   ./check-build-works.sh
#
# It never touches your own stack or links: it runs in its own Compose
# project, link-shortener-check, with its own random password, the app on port
# 8765 and the database on port 55433 (set CHECK_PORT and CHECK_DB_PORT to
# change them), and removes only what it made.

set -euo pipefail

# Claude's settings point uv at .env.test; drop that, so its PGPASSWORD never reaches the check's tests.
unset UV_ENV_FILE

project="link-shortener-check"
long_url="https://www.python.org/downloads/"

# Settings exported in the shell, which Compose ranks above .env, so the
# check never uses or needs the student's own .env or .env.test.
# head closes the pipe after 24 characters, so tr ends with SIGPIPE; || true
# keeps pipefail from stopping the script there.
POSTGRES_PASSWORD="$(LC_ALL=C tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 24 || true)"
DB_PORT="${CHECK_DB_PORT:-55433}"
APP_PORT="${CHECK_PORT:-8765}"
DATABASE_URL="postgresql://links:${POSTGRES_PASSWORD}@localhost:${DB_PORT}/links_test"
export POSTGRES_PASSWORD DB_PORT APP_PORT DATABASE_URL

base="http://127.0.0.1:${APP_PORT}"

fail() {
    echo "FAIL: $1" >&2
    exit 1
}

# Exits 0 if something answers on 127.0.0.1 at port $1, 1 if nothing does,
# and 2 if the port could not be checked. Python, not nc, because Git for
# Windows ships no nc, and a missing nc used to read as a free port. Windows
# numbers a refused connection 10061.
port_answers() {
    uv run python - "$1" <<'PY'
import errno, socket, sys
try:
    with socket.socket() as s:
        s.settimeout(5)
        rc = s.connect_ex(("127.0.0.1", int(sys.argv[1])))
except Exception as e:
    print(f"could not check the port: {e}", file=sys.stderr)
    sys.exit(2)
if rc == 0:
    sys.exit(0)
if rc in (errno.ECONNREFUSED, 10061):
    sys.exit(1)
print(f"could not check the port: {errno.errorcode.get(rc, rc)}", file=sys.stderr)
sys.exit(2)
PY
}

# Fails unless nothing answers on port $1. $2 names the setting that moves it.
check_port_free() {
    local rc=0
    port_answers "$1" || rc=$?
    case "$rc" in
        0) fail "something already answers on port $1. Stop it, or run with $2 set to a free port." ;;
        1) ;;
        *) fail "could not check whether port $1 is free. The error is above." ;;
    esac
}

# Every Compose command runs in the check's own project, never the default one.
compose() {
    docker compose -p "$project" "$@"
}

# Removes the check project's containers, network and volume, quietly, whether
# they exist or not. Only the check project's: never the student's own.
clean_up() {
    compose down -v >/dev/null 2>&1 || true
}

# Waits up to 30 seconds for /docs to answer: `up -d` returns before uvicorn
# listens. If the app container stops, or never answers, its logs are printed
# before the script fails.
wait_for_app() {
    for _ in $(seq 1 60); do
        if [ -z "$(compose ps --status running -q app 2>/dev/null)" ]; then
            compose logs app || true
            fail "the app container stopped while starting. Its logs are above."
        fi
        if curl -s -o /dev/null "${base}/docs"; then
            echo "GET /docs answered: the app is running."
            return 0
        fi
        sleep 0.5
    done
    compose logs app || true
    fail "the app did not answer at ${base}/docs within 30 seconds. Its logs are above."
}

# Starts the stack and waits for the app.
start_stack() {
    compose up -d "$@" \
        || fail "docker compose up failed. Its error is above; a port that something else took is the likely cause."
    wait_for_app
}

# Answers "<status> <location>" for GET /<code>, without following a redirect.
follow() {
    curl -s -o /dev/null -w '%{http_code} %{redirect_url}' "${base}/$1" \
        || fail "GET /$1 got no answer."
}

cd "$(dirname "$0")"

echo "== 1. The tests' packages install"
uv sync --locked || fail "uv sync --locked failed. Check uv --version against README.md, and that uv.lock matches pyproject.toml."

echo "== 2. Docker answers"
docker info >/dev/null 2>&1 \
    || fail "Docker does not answer: Docker Desktop is not running. Start Docker Desktop, wait until it says it is running, and run this script again."
echo "docker info answered."

# A run that was killed may have left the check project behind: remove it
# first, then again whenever the script ends, and only then check the ports.
clean_up
trap clean_up EXIT

echo "== 3. The ports are free"
if curl -s -o /dev/null "${base}/"; then
    fail "something already answers on port ${APP_PORT}. Stop it, or run with CHECK_PORT set to a free port."
fi
check_port_free "$DB_PORT" CHECK_DB_PORT
echo "Ports ${APP_PORT} and ${DB_PORT} are free."

echo "== 4. The stack starts"
start_stack --build

echo "== 5. The tests pass"
uv run pytest || fail "the tests failed. Their errors are above."

echo "== 6. A link is created and redirects"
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

# Follow the link: a temporary redirect (302 or 307) whose location is
# exactly the address sent.
result="$(follow "$link_code")"
status="${result%% *}"
location="${result#* }"
case "$status" in
    302|307) ;;
    *) fail "GET /${link_code} answered ${status}, not a temporary redirect (302 or 307)." ;;
esac
[ "$location" = "$long_url" ] || fail "GET /${link_code} redirected to \"${location}\", not \"${long_url}\"."
echo "GET /${link_code} answered ${status} with location ${long_url}."

echo "== 7. The link survives a restart"
compose down || fail "docker compose down failed. Its error is above."
start_stack
result="$(follow "$link_code")"
status="${result%% *}"
location="${result#* }"
case "$status" in
    302|307) [ "$location" = "$long_url" ] ;;
    *) false ;;
esac || fail "after down and up, GET /${link_code} answered \"${result}\", not a redirect to ${long_url}. The link should have survived in the db-data volume."
echo "GET /${link_code} answered ${status} with location ${long_url} after down and up."

echo "== 8. Only down -v loses it"
compose down -v || fail "docker compose down -v failed. Its error is above."
start_stack
status="$(curl -s -o /dev/null -w '%{http_code}' "${base}/${link_code}")" \
    || fail "GET /${link_code} got no answer."
[ "$status" = "404" ] \
    || fail "after down -v and up, GET /${link_code} answered ${status}, not 404. down -v should have removed the db-data volume, and the link with it."
echo "GET /${link_code} answered 404 after down -v and up: the link went with the volume."

echo "PASS: the build works."
