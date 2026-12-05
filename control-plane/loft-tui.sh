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
  if [[ -n "$(git -C "$REPO_DIR" status --porcelain 2>/dev/null)" ]]; then
    line+="  DIRTY"
  fi
  # Upstream comes from git config; no fetch here, counts are as of the last fetch.
  local counts
  if counts="$(git -C "$REPO_DIR" rev-list --left-right --count '@{upstream}...HEAD' 2>/dev/null)"; then
    line+="  $(git -C "$REPO_DIR" rev-parse --abbrev-ref '@{upstream}'): ${counts%%[[:space:]]*} behind, ${counts##*[[:space:]]} ahead"
  else
    line+="  no upstream"
  fi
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
  echo "Update"
  echo "Fetch"
}

pause() { gum input --placeholder "Press Enter to continue" >/dev/null || true; }

do_fetch() {
  local out
  if out="$(git -C "$REPO_DIR" fetch --all --prune 2>&1)"; then
    gum style "Fetched."
  else
    gum style --foreground 1 "Fetch failed:" "$out"
  fi
  pause
}

# Builds the same argv a user would type, shows it, and runs it.
do_update() {
  local current branch rc svc_list
  local -a branches services args
  current="$(git -C "$REPO_DIR" rev-parse --abbrev-ref HEAD 2>/dev/null || echo '')"

  if [[ -n "$(git -C "$REPO_DIR" status --porcelain 2>/dev/null)" ]]; then
    gum confirm "Working tree has uncommitted changes. Update anyway?" || return 0
  fi

  args=(update)
  if gum confirm --default=No "Skip git pull (--no-pull)?"; then
    args+=(--no-pull)
  else
    mapfile -t branches < <(git -C "$REPO_DIR" for-each-ref \
      --format='%(refname:lstrip=3)' refs/remotes | grep -vx 'HEAD' | sort -u)
    if (( ${#branches[@]} == 0 )); then
      gum style --foreground 1 "No remote branches known; fetch first."
      pause
      return 0
    fi
    branch="$(gum choose --header "Branch (current: ${current:-?})" --selected "$current" "${branches[@]}")" || return 0
    [[ -n "$branch" ]] || return 0
    if [[ "$branch" != "$current" ]]; then
      gum confirm "Checks out ${branch}; scheduled -s jobs follow the checkout. Continue?" || return 0
    fi
    # update defaults to main, so pass the branch whenever it differs.
    [[ "$branch" == main ]] || args+=(--branch "$branch")
  fi

  svc_list="$(gum choose --no-limit --header "Services (space selects)" "${SERVICES[@]}")" || return 0
  [[ -n "$svc_list" ]] || return 0
  mapfile -t services <<<"$svc_list"
  args+=("${services[@]}")

  gum style --bold "$(printf '%q ' loft-ctl "${args[@]}")"
  rc=0
  "${REPO_DIR}/loft-ctl" "${args[@]}" || rc=$?
  if (( rc == 0 )); then
    gum style --foreground 2 "Update succeeded"
  else
    gum style --foreground 1 "Update failed (exit ${rc})"
  fi
  pause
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
    Update) do_update ;;
    Fetch) do_fetch ;;
    Quit|"") exit 0 ;;
  esac
done
