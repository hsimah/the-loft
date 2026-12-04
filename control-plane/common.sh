#!/usr/bin/env bash
# common.sh — shared variables and helper functions for loft-ctl
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# ── Load host config ──────────────────────────────────────────────────────────
HOST_NAME="$(hostname)"
HOST_CONF="${REPO_DIR}/hosts/${HOST_NAME}/host.conf"

if [[ ! -f "$HOST_CONF" ]]; then
  echo "ERROR: No host config found at ${HOST_CONF}" >&2
  echo "This host (${HOST_NAME}) is not configured in the fleet." >&2
  exit 1
fi

source "$HOST_CONF"

# Health-check timeout (seconds)
HC_TIMEOUT=30
HC_INTERVAL=5

# ── Resolve compose files ─────────────────────────────────────────────────────
# Returns -f flags for docker compose, including override if present.
compose_args_for() {
  local service="$1"
  local base="${REPO_DIR}/services/${service}/docker-compose.yml"
  local override="${REPO_DIR}/hosts/${HOST_NAME}/overrides/${service}/docker-compose.override.yml"

  if [[ ! -f "$base" ]]; then
    echo "ERROR: No docker-compose.yml found for '${service}'" >&2
    return 1
  fi

  local args="-f ${base}"
  [[ -f "$override" ]] && args+=" -f ${override}"
  echo "$args"
}

# ── Container health check ─────────────────────────────────────────────────────
# Shared by text and --json output. CT_EXPECTED: active Compose services;
# CT_ROWS: "service|container|state|health" lines from the latest snapshot.
CT_EXPECTED=""
CT_ROWS=""

# Respect the active profiles; one-off CLI profiles are normally inactive.
resolve_expected() {
  local compose_args="$1"
  # shellcheck disable=SC2086
  if ! CT_EXPECTED=$(docker compose ${compose_args} config --services) || [[ -z "$CT_EXPECTED" ]]; then
    CT_EXPECTED=""
    return 1
  fi
}

# Every expected service present, running, and healthy where it has a check.
containers_ok() {
  [[ -n "$CT_ROWS" ]] || return 1
  local expected_service reported_service name state health found
  while IFS= read -r expected_service; do
    found=false
    while IFS='|' read -r reported_service name state health; do
      [[ "$reported_service" == "$expected_service" ]] || continue
      found=true
      if [[ "$state" != "running" || ( -n "$health" && "$health" != "healthy" ) ]]; then
        return 1
      fi
    done <<< "$CT_ROWS"
    $found || return 1
  done <<< "$CT_EXPECTED"
}

# poll_containers args timeout — snapshot until ok or timeout (0 = one snapshot).
poll_containers() {
  local compose_args="$1" timeout="$2" elapsed=0
  while :; do
    # shellcheck disable=SC2086
    CT_ROWS=$(docker compose ${compose_args} ps --all --format '{{.Service}}|{{.Name}}|{{.State}}|{{.Health}}' 2>/dev/null) || CT_ROWS=""
    containers_ok && return 0
    (( elapsed >= timeout - HC_INTERVAL )) && return 1
    sleep "$HC_INTERVAL"
    (( elapsed += HC_INTERVAL ))
  done
}

check_containers() {
  local compose_args="$1"
  local service="$2"

  if ! resolve_expected "$compose_args"; then
    echo "  FAIL: Could not resolve active containers for ${service}."
    return 1
  fi

  echo "  Checking containers for ${service}..."
  if poll_containers "$compose_args" "$HC_TIMEOUT"; then
    echo "  All active containers running; configured Docker healthchecks healthy."
    return 0
  fi

  echo "  WARNING: Containers missing, stopped, or not healthy after ${HC_TIMEOUT}s."
  # shellcheck disable=SC2086
  docker compose ${compose_args} ps --all
  return 1
}

# containers_json args timeout — JSON report of the active services'
# containers. Returns 1 when the text check would fail.
containers_json() {
  local compose_args="$1" timeout="$2" ok=true
  if ! resolve_expected "$compose_args"; then
    echo '{"ok":false,"error":"could not resolve active containers","containers":[],"missing":[]}'
    return 1
  fi
  poll_containers "$compose_args" "$timeout" || ok=false
  jq -nc --arg expected "$CT_EXPECTED" --arg rows "$CT_ROWS" --argjson ok "$ok" '
    ($expected | split("\n") | map(select(length > 0))) as $exp
    | ($rows | split("\n") | map(select(length > 0) | split("|")
        | {service: .[0], name: .[1], state: .[2],
           health: (if (.[3] // "") == "" then null else .[3] end)})
        | map(select(.service as $s | $exp | index($s)))
        | map(. + {ok: (.state == "running" and (.health == null or .health == "healthy"))})) as $c
    | {ok: $ok, containers: $c, missing: ($exp - ($c | map(.service)))}'
  $ok
}

# ── Web UI health check ──────────────────────────────────────────────────────
TIERS=(local lan ssl)

# probe_url url [warn_only] — sets URL_CODE and URL_RESULT (ok|warn|fail).
URL_CODE=""
URL_RESULT=""
probe_url() {
  local url="$1"
  local warn_only="${2:-false}"

  # curl already emits 000 on connection failure; do not append another code.
  if ! URL_CODE=$(curl -sk -o /dev/null -w '%{http_code}' --max-time 5 "$url" 2>/dev/null); then
    URL_CODE="000"
  fi

  # Every checked URL is the app or Caddy in front of it, so 5xx means the
  # app is down or failing (a 502 is Caddy reporting a dead upstream).
  if [[ "$URL_CODE" == "000" || "$URL_CODE" == 5* ]]; then
    if $warn_only; then URL_RESULT=warn; else URL_RESULT=fail; fi
  else
    URL_RESULT=ok
  fi
}

check_url() {
  local url="$1"
  local tier="$2"
  local warn_only="${3:-false}"

  probe_url "$url" "$warn_only"

  if [[ "$URL_CODE" == "000" ]]; then
    if $warn_only; then
      printf "      %-5s  WARNING  %s (VPN-dependent)\n" "$tier" "$url"
    else
      printf "      %-5s  FAIL     %s — no response\n" "$tier" "$url"
      return 1
    fi
  elif [[ "$URL_CODE" == 5* ]]; then
    if $warn_only; then
      printf "      %-5s  WARNING  %s — HTTP %s (VPN-dependent)\n" "$tier" "$url" "$URL_CODE"
    else
      printf "      %-5s  FAIL     %s — HTTP %s\n" "$tier" "$url" "$URL_CODE"
      return 1
    fi
  else
    printf "      %-5s  OK       %s — HTTP %s\n" "$tier" "$url" "$URL_CODE"
  fi
  return 0
}

# Check all tiers for a single endpoint label
check_endpoint() {
  local label="$1"
  local warn_only="${2:-false}"
  local failed=0

  for tier in "${TIERS[@]}"; do
    local key="${label}:${tier}"
    local url=""

    if $warn_only; then
      url="${HEALTH_URLS_WARN[$key]:-}"
    else
      url="${HEALTH_URLS[$key]:-}"
    fi

    [[ -z "$url" ]] && continue
    check_url "$url" "$tier" "$warn_only" || (( failed++ ))
  done

  return "$failed"
}

# ── Data-driven web UI checks (service-scoped) ───────────────────────────────
check_web_ui() {
  local service="$1"
  local failed=0

  local endpoints="${SERVICE_ENDPOINTS[$service]:-}"
  local endpoints_warn="${SERVICE_ENDPOINTS_WARN[$service]:-}"

  if [[ -z "$endpoints" && -z "$endpoints_warn" ]]; then
    echo "  No web endpoints for ${service}."
    return 0
  fi

  echo "  Checking web endpoints for ${service}..."

  # Check required endpoints
  for label in $endpoints; do
    echo "    ${label}:"
    check_endpoint "$label" false || (( failed++ ))
  done

  # Check warn-only endpoints
  for label in $endpoints_warn; do
    echo "    ${label} (warn-only):"
    check_endpoint "$label" true
  done

  return "$failed"
}

# endpoints_json service — JSON array of endpoint results; returns 1 if any fail.
endpoints_json() {
  local service="$1" label tier url warn_only endpoints json
  local rows=()
  for warn_only in false true; do
    if [[ $warn_only == true ]]; then
      endpoints="${SERVICE_ENDPOINTS_WARN[$service]:-}"
    else
      endpoints="${SERVICE_ENDPOINTS[$service]:-}"
    fi
    for label in $endpoints; do
      for tier in "${TIERS[@]}"; do
        if [[ $warn_only == true ]]; then
          url="${HEALTH_URLS_WARN["${label}:${tier}"]:-}"
        else
          url="${HEALTH_URLS["${label}:${tier}"]:-}"
        fi
        [[ -z "$url" ]] && continue
        probe_url "$url" "$warn_only"
        rows+=("$(jq -nc --arg lbl "$label" --arg tier "$tier" --arg url "$url" \
          --arg code "$URL_CODE" --arg result "$URL_RESULT" --argjson warn "$warn_only" \
          '{"label": $lbl, tier: $tier, url: $url, http_code: ($code | tonumber),
            result: $result, warn_only: $warn}')")
      done
    done
  done
  if (( ${#rows[@]} )); then
    json=$(printf '%s\n' "${rows[@]}" | jq -sc .)
  else
    json='[]'
  fi
  echo "$json"
  jq -e 'all(.[]; .result != "fail")' <<< "$json" > /dev/null
}

# service_health_json service compose_args — one service's container and
# endpoint results; returns 1 when the text health check would fail.
service_health_json() {
  local service="$1" compose_args="$2" ok=true containers endpoints
  containers=$(containers_json "$compose_args" "$HC_TIMEOUT") || ok=false
  endpoints=$(endpoints_json "$service") || ok=false
  jq -nc --arg service "$service" --argjson containers "$containers" \
    --argjson endpoints "$endpoints" --argjson ok "$ok" \
    '{service: $service, ok: $ok, containers: $containers, endpoints: $endpoints}'
  $ok
}
