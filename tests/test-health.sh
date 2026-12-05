#!/usr/bin/env bash
# test-health.sh — exercise common.sh's check_url and check_containers with
# mocked curl and docker. No Docker daemon, no network.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "${ROOT}/tests/lib/assert.sh"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/control-plane" "$WORK/hosts/test-host"
cp "${ROOT}/control-plane/common.sh" "$WORK/control-plane/"
echo "HOST_NAME=test-host" > "$WORK/hosts/test-host/host.conf"

MOCK_BIN="$WORK/bin"
mkdir -p "$MOCK_BIN"
mock hostname 'printf test-host'
mock curl     'printf "%s" "$MOCK_HTTP"; exit "$MOCK_CURL_EXIT"'
mock sleep    'exit 0'
mock docker   'case " $* " in
  *" config --services "*) printf "%s\n" "$MOCK_EXPECTED"; exit "${MOCK_CONFIG_EXIT:-0}" ;;
  *" ps --all --format "*) printf "%s\n" "$MOCK_STATES"; exit "${MOCK_PS_EXIT:-0}" ;;
  *" ps --all "*) exit 0 ;;
  *) echo "Unexpected Docker command: $*" >&2; exit 99 ;;
esac'

# Defaults: HTTP 200, two running services, db healthy. Override per call
# with VAR=value prefixes.
helper() { # command; sets out and status
  out="$(cd "$WORK" && PATH="$MOCK_BIN:$PATH" \
    MOCK_HTTP="${MOCK_HTTP-200}" MOCK_CURL_EXIT="${MOCK_CURL_EXIT-0}" \
    MOCK_EXPECTED="${MOCK_EXPECTED-$'web\ndb'}" \
    MOCK_STATES="${MOCK_STATES-$'web|app-web-1|running|\ndb|app-db-1|running|healthy'}" \
    timeout 5 bash -c "source control-plane/common.sh
HC_TIMEOUT=1
HC_INTERVAL=1
$1" 2>&1)"
  status=$?
}
CONTAINERS='check_containers "-f unused.yml" app'

# ── check_url ────────────────────────────────────────────────────────────────
MOCK_HTTP=000 MOCK_CURL_EXIT=7 helper "check_url http://unused local"
assert_eq "$status" 1 "connection failure fails"
assert_contains "$out" "FAIL" "connection failure reports FAIL"
assert_absent   "$out" "OK"   "connection failure never reports OK (000000)"

MOCK_HTTP=200 MOCK_CURL_EXIT=28 helper "check_url http://unused local"
assert_eq "$status" 1 "timeout after headers still fails"

MOCK_HTTP=000 MOCK_CURL_EXIT=7 helper "check_url http://unused local true"
assert_eq "$status" 0 "warn-only transport failure passes"
assert_contains "$out" "WARNING" "warn-only transport failure warns"

MOCK_HTTP=000 helper "check_url http://unused local"
assert_eq "$status" 1 "HTTP 000 without a transport error is not a response"

for code in 200 302 401 403 404; do
  MOCK_HTTP=$code helper "check_url http://unused local"
  assert_eq "$status" 0 "HTTP ${code} counts as reachable"
  assert_contains "$out" "HTTP ${code}" "HTTP ${code} is reported"
done

for code in 500 502 503 504; do
  MOCK_HTTP=$code helper "check_url http://unused local"
  assert_eq "$status" 1 "HTTP ${code} fails"
  assert_contains "$out" "FAIL" "HTTP ${code} reports FAIL"
  assert_contains "$out" "HTTP ${code}" "HTTP ${code} is reported"
  assert_absent   "$out" "OK"   "HTTP ${code} never reports OK"
done

MOCK_HTTP=502 helper "check_url http://unused local true"
assert_eq "$status" 0 "warn-only HTTP 502 passes"
assert_contains "$out" "WARNING" "warn-only HTTP 502 warns"

# ── check_containers ─────────────────────────────────────────────────────────
helper "$CONTAINERS"
assert_eq "$status" 0 "running services with optional healthchecks pass"

MOCK_STATES='web|app-web-1|running|' helper "$CONTAINERS"
assert_eq "$status" 1 "missing active service fails"

MOCK_STATES=$'web|app-web-1|running|\ndb|app-db-1|running|healthy\ncli|app-cli-1|exited|' helper "$CONTAINERS"
assert_eq "$status" 0 "inactive CLI container does not fail active services"

for state in 'db|app-db-1|exited|' 'db|app-db-1|running|starting' 'db|app-db-1|running|unhealthy'; do
  MOCK_STATES=$'web|app-web-1|running|\n'"$state" helper "$CONTAINERS"
  assert_eq "$status" 1 "service state ${state#db|app-db-1|} fails"
done

MOCK_EXPECTED=web MOCK_STATES=$'web|w1|running|healthy\nweb|w2|exited|' helper "$CONTAINERS"
assert_eq "$status" 1 "failed replica is not hidden by a healthy one"

MOCK_EXPECTED='' helper "$CONTAINERS"
assert_eq "$status" 1 "empty service selection fails"

MOCK_CONFIG_EXIT=1 helper "$CONTAINERS"
assert_eq "$status" 1 "docker compose config error fails"
MOCK_PS_EXIT=1 helper "$CONTAINERS"
assert_eq "$status" 1 "docker compose ps error fails"

# ── --json: same results as text ─────────────────────────────────────────────
ENDPOINTS='declare -A SERVICE_ENDPOINTS=([app]="ui") SERVICE_ENDPOINTS_WARN=([app]="vpn")
declare -A HEALTH_URLS=(["ui:local"]=http://ui) HEALTH_URLS_WARN=(["vpn:lan"]=http://vpn)'
HJSON="$ENDPOINTS
service_health_json app '-f unused.yml'"

MOCK_HTTP=200 helper "$HJSON"
assert_eq "$status" 0 "json: running services and 200 pass"
jq -e '.ok and .containers.ok and (.containers.containers | length == 2)
  and .containers.containers[0].name == "app-web-1" and .containers.containers[0].health == null
  and .containers.containers[1].health == "healthy"
  and (.endpoints | length == 2) and .endpoints[0].http_code == 200
  and .endpoints[0].result == "ok" and .endpoints[0].warn_only == false
  and .endpoints[0].label == "ui" and .endpoints[0].tier == "local"
  and .endpoints[0].url == "http://ui"' <<< "$out" > /dev/null
assert_eq "$?" 0 "json: running schema"

MOCK_STATES=$'web|app-web-1|running|\ndb|app-db-1|exited|' helper "$HJSON"
assert_eq "$status" 1 "json: stopped container fails"
jq -e '.ok == false and (.containers.containers[1] | .state == "exited" and .ok == false)' <<< "$out" > /dev/null
assert_eq "$?" 0 "json: stopped container reported"

MOCK_STATES=$'web|app-web-1|running|\ndb|app-db-1|running|unhealthy' helper "$HJSON"
assert_eq "$status" 1 "json: unhealthy container fails"
jq -e '.containers.containers[1] | .health == "unhealthy" and .ok == false' <<< "$out" > /dev/null
assert_eq "$?" 0 "json: unhealthy reported"

MOCK_STATES='web|app-web-1|running|' helper "$HJSON"
assert_eq "$status" 1 "json: missing expected container fails"
jq -e '.containers.missing == ["db"]' <<< "$out" > /dev/null
assert_eq "$?" 0 "json: missing container listed"

MOCK_HTTP=503 helper "$HJSON"
assert_eq "$status" 1 "json: 5xx fails"
jq -e '.endpoints[0] | .result == "fail" and .http_code == 503' <<< "$out" > /dev/null
assert_eq "$?" 0 "json: 5xx result"
jq -e '.endpoints[1] | .result == "warn" and .warn_only == true and .tier == "lan"' <<< "$out" > /dev/null
assert_eq "$?" 0 "json: warn-only 5xx warns"

MOCK_HTTP=000 MOCK_CURL_EXIT=7 helper "$HJSON"
assert_eq "$status" 1 "json: no response fails"
jq -e '.endpoints[0] | .result == "fail" and .http_code == 0' <<< "$out" > /dev/null
assert_eq "$?" 0 "json: no response result"

# Warn-only alone never fails: the required endpoint is dropped.
MOCK_HTTP=000 MOCK_CURL_EXIT=7 helper "declare -A SERVICE_ENDPOINTS=() SERVICE_ENDPOINTS_WARN=([app]=vpn) HEALTH_URLS_WARN=([vpn:lan]=http://vpn)
service_health_json app '-f unused.yml'"
assert_eq "$status" 0 "json: warn-only failure passes"
jq -e '.ok and .endpoints[0].result == "warn"' <<< "$out" > /dev/null
assert_eq "$?" 0 "json: warn-only result"

# Single snapshot: no waiting, no failure exit.
helper "containers_json '-f unused.yml' 0"
assert_eq "$status" 0 "json: status snapshot of running services"
jq -e '.ok and (.containers | length == 2)' <<< "$out" > /dev/null
assert_eq "$?" 0 "json: status schema"

finish
