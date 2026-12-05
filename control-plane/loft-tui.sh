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

# Same condition `loft-ctl deploy` accepts: Viking with the app in SERVICES.
can_deploy() {
  [[ "$HOST_NAME" == viking && " ${SERVICES[*]} " == *" $1 "* ]]
}

# Entries applicable to this host; later tasks append here.
menu_entries() {
  if can_deploy clog || can_deploy pawst; then
    echo "Deploy"
  fi
  [[ " ${SCRIPTS[*]:-} " == *" llama-swap "* ]] && echo "llama-swap"
  :
}

pause() {
  gum input --placeholder "Press Enter to return to the menu" >/dev/null || true
}

# Run loft-ctl deploy in the foreground (sudo prompts work), then show the
# exit status before returning to the menu.
run_deploy() {
  local rc=0
  trap ':' INT
  "${REPO_DIR}/loft-ctl" deploy "$@" || rc=$?
  trap - INT
  echo
  echo "deploy exit status: ${rc}"
  pause
}

deploy_clog() {
  local version rc=0
  local args=()
  version="$(gum input --placeholder "Clog version (empty = latest)")" || return 0
  [[ -n "$version" ]] && args=("$version")
  trap ':' INT
  "${REPO_DIR}/loft-ctl" deploy clog --plan "${args[@]}" || rc=$?
  trap - INT
  if [[ $rc -ne 0 ]]; then
    echo "plan exit status: ${rc}"
    pause
    return 0
  fi
  gum confirm "Deploy Clog ${version:-latest} per the plan above?" || return 0
  run_deploy clog "${args[@]}"
}

deploy_pawst() {
  local site=hsimah tag current
  local args=()
  current="$(cat "/var/lib/loft/deploy/pawst-${site}.version" 2>/dev/null || echo unknown)"
  echo "Pawst ${site}: currently deployed tag ${current}"
  tag="$(gum input --placeholder "Pawst tag (empty = latest)")" || return 0
  [[ -n "$tag" ]] && args=("$tag")
  gum confirm "Deploy Pawst ${site} ${tag:-latest} (current: ${current})?" || return 0
  run_deploy pawst "$site" "${args[@]}"
}

deploy_menu() {
  local apps=() pick
  can_deploy clog && apps+=("Clog")
  can_deploy pawst && apps+=("Pawst")
  pick="$(gum choose "${apps[@]}" "Back")" || return 0
  case "$pick" in
    Clog) deploy_clog ;;
    Pawst) deploy_pawst ;;
  esac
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
    Deploy) deploy_menu ;;
    Quit|"") exit 0 ;;
    llama-swap) llama_swap_panel ;;
  esac
done
