#!/usr/bin/env bash
# Checks that the build works: the Compose stack builds and starts, the tests
# pass against it, it creates a short link and redirects it, the link survives
# `down` and `up`, and only `down -v` loses it. Then the same image runs as
# three copies on a kind cluster: they come up, a link redirects, and it still
# redirects after a copy is deleted and after a copy crashes, and three copies
# starting together on an empty database all come up. Needs Docker Desktop
# running, kind and kubectl, and no .env. Takes a few minutes. Run it from
# anywhere:
#   ./check-build-works.sh
#
# It never touches your own stack, cluster, kubectl context or links: it runs
# in its own Compose project, link-shortener-check, with its own random
# password, the app on port 8765 and the database on port 55433 (set
# CHECK_PORT and CHECK_DB_PORT to change them), and in its own kind cluster,
# link-shortener-check, on port 8766 (set CHECK_KIND_PORT to change it), with
# its own kubeconfig in a temporary file. It removes only what it made.

set -euo pipefail

# Claude's settings point uv at .env.test; drop that, so its PGPASSWORD never reaches the check's tests.
unset UV_ENV_FILE

project="link-shortener-check"
cluster="link-shortener-check"
node="${cluster}-control-plane"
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
KIND_PORT="${CHECK_KIND_PORT:-8766}"

base="http://127.0.0.1:${APP_PORT}"

# The check cluster's own kubeconfig and its copy of kind-config.yaml, both
# temporary files, made just before the cluster.
kubeconfig=""
kind_config=""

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

# Every kubectl command uses the check's own kubeconfig, never the student's,
# so it can neither see nor change the student's cluster or current context.
kubectl() {
    [ -n "$kubeconfig" ] || fail "kubectl was called before the check's own kubeconfig was made."
    command kubectl --kubeconfig "$kubeconfig" "$@"
}

# Deletes the check's own cluster, quietly, whether it exists or not. Always
# by its name and with its own kubeconfig: never the student's cluster.
delete_cluster() {
    kind delete cluster --name "$cluster" --kubeconfig "$kubeconfig" >/dev/null 2>&1 || true
}

# Removes the check project's containers, network and volume, and the check's
# cluster and temporary files, quietly, whether they exist or not. Only the
# check's own: never the student's.
clean_up() {
    compose down -v >/dev/null 2>&1 || true
    if [ -n "$kubeconfig" ]; then
        delete_cluster
        rm -f "$kubeconfig" "$kind_config"
    fi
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

# Creates a link at $base and follows it: a temporary redirect to the address
# sent. Leaves its code in link_code.
create_and_follow() {
    local response status body result location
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
}

# Fails unless the link still redirects to the address sent. $1 says after what.
expect_redirect() {
    local result status location
    result="$(follow "$link_code")"
    status="${result%% *}"
    location="${result#* }"
    case "$status" in
        302|307) [ "$location" = "$long_url" ] ;;
        *) false ;;
    esac || fail "after ${1}, GET /${link_code} answered \"${result}\", not a redirect to ${long_url}."
    echo "GET /${link_code} answered ${status} with location ${long_url} after ${1}."
}

# Answers how many app copies are ready and not being deleted.
ready_copies() {
    kubectl get pods -l app=link-shortener \
        -o jsonpath='{range .items[*]}{.metadata.deletionTimestamp}{"|"}{.status.conditions[?(@.type=="Ready")].status}{"\n"}{end}' \
        2>/dev/null | grep -c '^|True$' || true
}

# Answers True when db-0 is ready.
db_ready() {
    kubectl get pod db-0 -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true
}

# Waits up to 3 minutes for three ready app copies and a ready db-0: the
# copies restart on "Connection refused" until PostgreSQL answers. $1 says
# after what. On a timeout, prints the pods and one copy's last crash.
wait_for_copies() {
    local start=$SECONDS pod
    while [ $((SECONDS - start)) -lt 180 ]; do
        if [ "$(ready_copies)" = "3" ] && [ "$(db_ready)" = "True" ]; then
            echo "Three copies and db-0 are ready, $((SECONDS - start)) seconds after ${1}."
            return 0
        fi
        sleep 2
    done
    kubectl get pods || true
    pod="$(kubectl get pods -l app=link-shortener -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)"
    if [ -n "$pod" ]; then
        kubectl logs "$pod" --previous || true
    fi
    fail "three ready app copies and a ready db-0 did not come within 3 minutes after ${1}. The pods and one copy's previous logs are above."
}

# Answers the app copy that has restarted least, so a crash of it waits the
# shortest back-off before Kubernetes restarts it.
least_restarted_copy() {
    kubectl get pods -l app=link-shortener --sort-by='.status.containerStatuses[0].restartCount' \
        -o jsonpath='{.items[0].metadata.name}'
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
# On Ctrl-C or a kill, bash first lets the running command finish, such as
# kind create cluster, then exits through clean_up. Without these, bash would
# clean up at once while kind went on to finish a cluster nobody deletes.
trap 'exit 130' INT
trap 'exit 143' TERM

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
create_and_follow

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

echo "== 9. kind and kubectl answer"
missing=""
if ! kind version >/dev/null 2>&1; then
    missing="kind is not installed: install kind v0.33.0 by the steps for your system at https://kind.sigs.k8s.io/docs/user/quick-start/#installation"
fi
if ! command kubectl version --client >/dev/null 2>&1; then
    missing="${missing:+${missing} }kubectl is not installed: install kubectl 1.37 by the steps for your system at https://kubernetes.io/docs/tasks/tools/"
fi
[ -z "$missing" ] || fail "$missing"
echo "kind and kubectl answered."

echo "== 10. The check's own cluster, kubeconfig and port"
# The Compose checks are done: stop their stack, so it takes no memory from the cluster.
compose down -v >/dev/null 2>&1 || true
kubeconfig="$(mktemp)"
kind_config="$(mktemp)"
# A copy of kind-config.yaml on the check's own port, so a cluster of the
# student's on 8080 is never the one that answers. Every other line stays.
# tr drops the \r that Windows line endings add, which 8080$ would not match.
kind_lines="$(tr -d '\r' < kind-config.yaml)"
grep -q 'hostPort: 8080$' <<<"$kind_lines" \
    || fail "kind-config.yaml has no line \"hostPort: 8080\", so the check cannot move its cluster to port ${KIND_PORT}."
sed "s/hostPort: 8080\$/hostPort: ${KIND_PORT}/" <<<"$kind_lines" > "$kind_config"
# A run that was killed may have left the check's cluster behind, holding its
# port: delete it first. The EXIT trap above deletes it again whenever the
# script ends, now that the kubeconfig is set.
delete_cluster
check_port_free "$KIND_PORT" CHECK_KIND_PORT
echo "Port ${KIND_PORT} is free; the kubeconfig is ${kubeconfig}."

echo "== 11. The cluster starts"
start=$SECONDS
kind create cluster --name "$cluster" --config "$kind_config" --kubeconfig "$kubeconfig" \
    || fail "kind create cluster failed. Its error is above."
echo "kind create cluster took $((SECONDS - start)) seconds."
# The image is the one the Compose checks built. kind load reads no
# kubeconfig, so it has no --kubeconfig; --name picks the check's cluster.
kind load docker-image link-shortener --name "$cluster" \
    || fail "kind load docker-image link-shortener failed. Its error is above."

echo "== 12. Three copies and db-0 are ready"
# The Secret holds the check's own random password, never the student's .env.
kubectl create secret generic db --from-literal=POSTGRES_PASSWORD="$POSTGRES_PASSWORD" \
    || fail "kubectl create secret failed. Its error is above."
kubectl apply -f k8s/ || fail "kubectl apply -f k8s/ failed. Its error is above."
wait_for_copies "kubectl apply -f k8s/"

echo "== 13. A link is created on the cluster and redirects"
base="http://127.0.0.1:${KIND_PORT}"
create_and_follow

echo "== 14. A deleted copy is replaced, and the link still redirects"
pod="$(least_restarted_copy)"
kubectl delete pod "$pod" || fail "kubectl delete pod ${pod} failed. Its error is above."
wait_for_copies "deleting ${pod}"
expect_redirect "deleting copy ${pod}"

echo "== 15. A crashed copy restarts, and the link still redirects"
# A kill from inside the pod does nothing: there the app is PID 1, which gets
# only the signals it handles. So kill it from the node, by its PID there.
pod="$(least_restarted_copy)"
restarts="$(kubectl get pod "$pod" -o jsonpath='{.status.containerStatuses[0].restartCount}')"
cid="$(docker exec "$node" crictl ps -q --label io.kubernetes.pod.name="$pod" --name app)"
[ -n "$cid" ] || fail "crictl found no running app container for ${pod} on ${node}."
pid="$(docker exec "$node" crictl inspect --output go-template --template '{{.info.pid}}' "$cid")"
docker exec "$node" kill -9 "$pid" || fail "kill -9 ${pid} on ${node} failed. Its error is above."
echo "Killed ${pod}'s app process, PID ${pid} on the node; it had restarted ${restarts} times."
start=$SECONDS
until [ "$(kubectl get pod "$pod" -o jsonpath='{.status.containerStatuses[0].restartCount}')" -gt "$restarts" ]; do
    [ $((SECONDS - start)) -lt 180 ] || {
        kubectl get pods || true
        fail "${pod}'s restart count did not rise from ${restarts} within 3 minutes of killing its app process."
    }
    sleep 2
done
wait_for_copies "killing ${pod}'s app process"
echo "${pod} restarted $(kubectl get pod "$pod" -o jsonpath='{.status.containerStatuses[0].restartCount}') times now."
expect_redirect "copy ${pod} crashed"

echo "== 16. Three copies starting together on an empty database all come up"
kubectl exec db-0 -- psql -U links -d links -c 'DROP TABLE links;' \
    || fail "dropping the links table failed. Its error is above."
kubectl delete pod -l app=link-shortener || fail "kubectl delete pod -l app=link-shortener failed. Its error is above."
wait_for_copies "deleting all three copies on an empty database"
# A copy that never restarted has no previous log, and kubectl logs --previous
# then fails with "previous terminated container ... not found": a pass.
for pod in $(kubectl get pods -l app=link-shortener -o jsonpath='{.items[*].metadata.name}'); do
    logs="$(kubectl logs "$pod" --previous 2>&1 || true)"
    if grep -q pg_type_typname_nsp_index <<<"$logs"; then
        printf '%s\n' "$logs"
        fail "${pod} crashed on pg_type_typname_nsp_index: two copies ran CREATE TABLE at once. Its previous logs are above; the advisory lock before schema.sql should prevent this."
    fi
done
echo "No copy crashed on pg_type_typname_nsp_index."
create_and_follow

echo "PASS: the build works."
