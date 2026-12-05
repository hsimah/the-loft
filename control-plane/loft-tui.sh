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

# ─── Scripts panel ────────────────────────────────────────────────────────────
# Scheduled = a systemd service or /etc/cron.d/loft-* entry running
# `loft-ctl -s <name>`. Last run: timer trigger time (a service without a timer
# shows its state), else the cron log redirect, else the CRON journal/syslog.
script_schedule() {
  local name="$1" f unit log last
  f="$(grep -lsE "loft-ctl -s ${name}( |\$)" /etc/systemd/system/*.service 2>/dev/null | head -n1)"
  if [[ -n "$f" ]]; then
    unit="$(basename "$f" .service)"
    if [[ -f "/etc/systemd/system/${unit}.timer" ]]; then
      last="$(systemctl show "${unit}.timer" -p LastTriggerUSec --value 2>/dev/null)"
      echo "scheduled (systemd ${unit}.timer); last run: ${last:-unknown}"
    else
      last="$(systemctl show "${unit}.service" -p ActiveState --value 2>/dev/null)"
      echo "systemd service ${unit}: ${last:-unknown}"
    fi
    return
  fi
  f="$(grep -lsE "loft-ctl -s ${name}( |\$)" /etc/cron.d/loft-* 2>/dev/null | head -n1)"
  if [[ -n "$f" ]]; then
    log="$(grep -oE ">> *[^ ]+" "$f" | head -n1 | sed 's/^>> *//')"
    if [[ -n "$log" && -r "$log" ]]; then
      echo "scheduled (cron); last log: $(tail -n1 "$log")"
      return
    fi
    last="$(journalctl -t CRON --no-pager 2>/dev/null | grep -E "loft-ctl -s ${name}( |\)|\$)" | tail -n1)"
    if [[ -z "$last" ]]; then
      last="$(grep -E "loft-ctl -s ${name}( |\)|\$)" /var/log/syslog 2>/dev/null | tail -n1)"
    fi
    echo "scheduled (cron); last run: ${last:-not readable}"
    return
  fi
  echo "not scheduled"
}

scripts_panel() {
  local s desc rows choice name args rc listing
  listing="$("${REPO_DIR}/loft-ctl" -s 2>/dev/null)"
  while true; do
    clear
    rows=()
    for s in "${SCRIPTS[@]}"; do
      desc="$(awk -v n="$s" '$1 == n { $1 = ""; sub(/^ +/, ""); print }' <<<"$listing")"
      rows+=("${s} — ${desc} [$(script_schedule "$s")]")
    done
    choice="$(gum choose "${rows[@]}" "Back")" || return 0
    [[ "$choice" == Back || -z "$choice" ]] && return 0
    name="${choice%% — *}"
    while true; do
      clear
      echo "$choice"
      case "$(gum choose "Run" "Show --help" "Back")" in
        "Show --help")
          "${REPO_DIR}/loft-ctl" -s "$name" --help 2>&1 | gum pager || true
          ;;
        Run)
          args="$(gum input --placeholder "arguments (optional)")" || break
          # Word-split on purpose: the operator types a plain argument list.
          # Scripts needing root get sudo's prompt from loft-ctl on this TTY.
          # shellcheck disable=SC2086
          "${REPO_DIR}/loft-ctl" -s "$name" $args
          rc=$?
          if (( rc == 0 )); then
            echo "[exit 0]"
          else
            echo "[FAILED: exit ${rc}]"
          fi
          gum input --placeholder "Enter to return" >/dev/null || true
          break
          ;;
        *) break ;;
      esac
    done
  done
}

# Entries applicable to this host; later tasks append here.
menu_entries() {
  (( ${#SCRIPTS[@]} > 0 )) && echo "Scripts"
  return 0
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
    Scripts) scripts_panel ;;
  esac
done
