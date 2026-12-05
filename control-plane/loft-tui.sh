#!/usr/bin/env bash
# loft-tui.sh — gum menu front end for loft-ctl (bare `loft-ctl` on a TTY)
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOST_NAME="$(hostname)"

if ! command -v gum &>/dev/null; then
  echo "[ERROR] gum is not installed. Run: loft-ctl setup" >&2
  exit 1
fi

source "${REPO_DIR}/hosts/${HOST_NAME}/host.conf"

header() {
  local branch sha line
  branch="$(git -C "$REPO_DIR" rev-parse --abbrev-ref HEAD 2>/dev/null || echo '?')"
  sha="$(git -C "$REPO_DIR" rev-parse --short HEAD 2>/dev/null || echo '?')"
  line="${HOST_NAME}  ${branch}@${sha}"
  if [[ "${PRODUCTION_ROLE:-false}" == true ]]; then
    if [[ -f /etc/loft/dmz-ready ]]; then
      line+="  production: dmz-ready"
    else
      line+="  production: NOT dmz-ready"
    fi
  fi
  gum style --bold --border rounded --padding "0 2" "loft-ctl" "$line"
}

# Dashboard: one row per service, rolled up from `loft-ctl status --json`:
# up = ok; down = no running container; degraded = anything else.
dashboard() {
  local json errf
  errf="$(mktemp)"
  # stdout only is JSON; status exits 1 with valid JSON when a service is broken.
  json="$("${REPO_DIR}/loft-ctl" status --json 2>"$errf")"
  if ! jq -e '.services' >/dev/null 2>&1 <<<"$json"; then
    echo "[ERROR] loft-ctl status failed:" >&2
    cat "$errf" >&2
    rm -f "$errf"
    return 1
  fi
  rm -f "$errf"
  jq -r '.services[] | [.service,
      (if .ok then "up"
       elif ([(.containers // [])[] | select(.state == "running")] | length) == 0 then "down"
       else "degraded" end)] | "\(.[0])\t\(.[1])"' <<<"$json" |
    while IFS=$'\t' read -r svc state; do
      printf '%-24s %s\n' "$svc" "$state"
    done
}

# Select services, pick an action, confirm, run loft-ctl and show the result.
service_action() {
  local rows picked line action rc svcs=()
  rows="$(dashboard)" || { gum input --placeholder "Enter to continue" >/dev/null; return 0; }
  picked="$(gum choose --no-limit --header "Select services (space), enter to confirm" <<<"$rows")" || return 0
  while IFS= read -r line; do
    [[ -n "$line" ]] && svcs+=("${line%% *}")
  done <<<"$picked"
  (( ${#svcs[@]} )) || return 0
  action="$(gum choose start stop restart rebuild update)" || return 0
  if [[ "$action" =~ ^(stop|rebuild|update)$ || "${PRODUCTION_ROLE:-false}" == true ]]; then
    gum confirm "${action} ${svcs[*]} on ${HOST_NAME}?" || return 0
  fi
  # Ctrl-C stops the command only; the child gets the default handler.
  trap ':' INT
  "${REPO_DIR}/loft-ctl" "$action" "${svcs[@]}"
  rc=$?
  trap - INT
  echo ""
  if (( rc == 0 )); then
    gum style --foreground 2 "PASS: ${action} ${svcs[*]}"
  elif (( rc == 130 )); then
    gum style --foreground 3 "INTERRUPTED: ${action} ${svcs[*]}"
  else
    gum style --foreground 1 "FAIL (exit ${rc}): ${action} ${svcs[*]}"
  fi
  gum input --placeholder "Enter to return to the dashboard" >/dev/null || true
}

# Entries applicable to this host.
menu_entries() {
  echo "Services: start / stop / restart / rebuild / update"
  echo "Refresh"
}

while true; do
  clear
  header
  dashboard || true
  entries=()
  while IFS= read -r e; do
    [[ -n "$e" ]] && entries+=("$e")
  done < <(menu_entries)
  entries+=("Quit")
  choice="$(gum choose "${entries[@]}")" || exit 0
  case "$choice" in
    Quit|"") exit 0 ;;
    Services*) service_action ;;
  esac
done
