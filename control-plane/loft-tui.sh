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
  [[ " ${SCRIPTS[*]:-} " == *" llama-swap "* ]] && echo "llama-swap"
  :
}

LS=("${REPO_DIR}/loft-ctl" -s llama-swap)

# Run a script command and show its output or error; never exits the TUI.
show() {
  local out rc=0
  out="$("$@" 2>&1)" || rc=$?
  printf '%s\n' "$out"
  ((rc == 0)) || printf '[exit %s] failed\n' "$rc"
  gum confirm --affirmative "OK" --negative "" "Done" || true
}

llama_swap_panel() {
  local a m st rc
  while true; do
    a="$(gum choose "Status" "Unload a model" "Tail logs" "Back")" || return 0
    case "$a" in
      Status) show "${LS[@]}" status ;;
      "Unload a model")
        st="$("${LS[@]}" status 2>&1)" || { show "${LS[@]}" status; continue; }
        [[ "$st" == *$'\t'* ]] || { show "${LS[@]}" status; continue; }
        m="$(cut -f1 <<< "$st" | gum choose)" || continue
        if "${LS[@]}" busy "$m" &>/dev/null; then
          gum confirm "${m} is processing requests. Unload anyway?" || continue
        fi
        show "${LS[@]}" unload "$m"
        ;;
      "Tail logs")
        # no-op INT handler: Ctrl-C stops the tail without exiting the TUI
        trap : INT
        rc=0
        "${LS[@]}" logs || rc=$?
        trap - INT
        ((rc == 0 || rc == 130)) || { echo "logs failed (exit $rc)"; sleep 2; }
        ;;
      *) return 0 ;;
    esac
  done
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
    llama-swap) llama_swap_panel ;;
  esac
done
