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

LOG_TAIL=200

source "${REPO_DIR}/control-plane/common.sh"
set +e # common.sh enables errexit; the menu must survive failed commands

# Logs: pick a service, then a Compose service from status --json (stopped and
# missing ones included; compose logs reads stopped containers), then a mode.
logs_menu() {
  local svc json args target mode
  local -a targets cmd
  svc="$(gum choose "${SERVICES[@]}")" || return 0
  json="$("${REPO_DIR}/loft-ctl" status --json "$svc" 2>/dev/null)"
  mapfile -t targets < <(jq -r '.services[0]
    | ([.containers[] | "\(.service)  (\(.name): \(.state))"]
       + [.missing[] | "\(.)  (no container)"]) | .[]' <<< "$json" 2>/dev/null)
  if [[ ${#targets[@]} -eq 0 ]]; then
    gum style "No containers found for ${svc}."
    sleep 2
    return 0
  fi
  target="$(gum choose "${targets[@]}")" || return 0
  if [[ "$target" == *"(no container)" ]]; then
    gum style "${svc}: no container created yet, so no logs. Start it first."
    sleep 2
    return 0
  fi
  target="${target%% *}"
  mode="$(gum choose Follow Snapshot)" || return 0
  args="$(compose_args_for "$svc")" || { sleep 2; return 0; }
  # shellcheck disable=SC2206
  cmd=(docker compose $args logs --tail "$LOG_TAIL")
  case "$mode" in
    Follow)
      if [[ -n "${TMUX:-}" ]]; then
        # The pane closes when the command exits (Ctrl-C in the pane).
        tmux split-window -h -d "bash -c $(printf '%q' "$(printf '%q ' "${cmd[@]}" -f "$target")")"
      else
        (trap ':' INT; "${cmd[@]}" -f "$target")
      fi ;;
    Snapshot)
      "${cmd[@]}" "$target" 2>&1 | gum pager ;;
  esac
}

# Entries applicable to this host; later tasks append here.
menu_entries() {
  echo "Logs"
}

while true; do
  clear
  header
  entries=()
  while IFS= read -r e; do
    [[ -n "$e" ]] && entries+=("$e")
  done < <(menu_entries)
  entries+=("Quit")
  choice="$(gum choose "${entries[@]}")" || exit 0
  case "$choice" in
    Logs) logs_menu ;;
    Quit|"") exit 0 ;;
  esac
done
