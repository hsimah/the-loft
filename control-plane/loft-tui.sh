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

# Entries applicable to this host; later tasks append here.
menu_entries() {
  :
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
    Quit|"") exit 0 ;;
  esac
done
