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

# Same condition `loft-ctl deploy` accepts: Viking with the app in SERVICES.
can_deploy() {
  [[ "$HOST_NAME" == viking && " ${SERVICES[*]} " == *" $1 "* ]]
}

# health_rows — stdin: `loft-ctl health --json`; stdout: TSV rows
# service, check, tier, URL, result. Failures first, then warn, then ok.
health_rows() {
  jq -r '
    [ .services[] | .service as $s
      | (if .error then {s: $s, c: "compose", t: "-", u: "-", r: "fail"} else empty end),
        ((.containers | if type == "object" then . else {} end) as $c
          | ($c.error // empty | {s: $s, c: "containers", t: "-", u: "-", r: "fail"}),
            (($c.containers // [])[] | {s: $s, t: "-", u: "-",
              c: (.name + (if .ok then "" else " [" + .state + (if .health then "/" + .health else "" end) + "]" end)),
              r: (if .ok then "ok" else "fail" end)}),
            (($c.missing // [])[] | {s: $s, c: ., t: "-", u: "-", r: "missing"})),
        (.endpoints[] | {s: $s, t: .tier, u: .url, r: .result,
          c: (.label + (if .warn_only then " (warn-only)" else "" end))})
    ]
    | sort_by([(.r | if . == "ok" then 2 elif . == "warn" then 1 else 0 end), .s])
    | .[] | [.s, .c, .t, .u, (if .r == "warn" then "warn (warn-only)" else .r end)] | @tsv'
}

# view_logs service — recent compose logs in a pager.
view_logs() {
  local service="$1" base override args=() sudo_cmd=()
  base="${REPO_DIR}/services/${service}/docker-compose.yml"
  override="${REPO_DIR}/hosts/${HOST_NAME}/overrides/${service}/docker-compose.override.yml"
  [[ -f "$base" ]] || return 0
  args=(-f "$base")
  [[ -f "$override" ]] && args+=(-f "$override")
  (( EUID == 0 )) || sudo -n true 2>/dev/null || sudo -v || return 0
  (( EUID == 0 )) || sudo_cmd=(sudo)
  "${sudo_cmd[@]}" docker compose "${args[@]}" logs --no-color --tail 200 2>&1 | gum pager
}

health_view() {
  local picked=() sudo_cmd=() choice out rc rows row svc result
  choice="$(gum choose --no-limit --header "Services (none selected = all)" "${SERVICES[@]}")" || return 0
  [[ -z "$choice" ]] || mapfile -t picked <<< "$choice"
  (( EUID == 0 )) || sudo_cmd=(sudo)
  # Prompt for the password before the spinner takes over the TTY; also primes view_logs.
  (( EUID == 0 )) || sudo -v || return 0
  out="$(mktemp)"
  gum spin --title "Waiting for containers and endpoints..." -- \
    bash -c '"${@:2}" > "$1"' _ "$out" "${sudo_cmd[@]}" "${REPO_DIR}/loft-ctl" health --json "${picked[@]}"
  rc=$?
  if ! jq -e . "$out" &>/dev/null; then
    gum style --foreground 1 "health --json produced no result (exit ${rc})"
    rm -f "$out"
    gum input --placeholder "Enter to continue" > /dev/null || true
    return 0
  fi
  rows="$(health_rows < "$out")"
  rm -f "$out"
  if (( rc == 0 )); then
    gum style --foreground 2 "Health: passed"
  else
    gum style --foreground 1 "Health: FAILED (exit ${rc})"
  fi
  [[ -n "$rows" ]] || return 0
  # Enter on a failing row opens that service's logs; Esc returns.
  while row="$(gum table --separator $'\t' --height 20 \
    --columns service,check,tier,URL,result <<< "$rows")" && [[ -n "$row" ]]; do
    svc="${row%%[$'\t',]*}"
    result="${row##*[$'\t',]}"
    [[ "$result" == ok || "$result" == "warn (warn-only)" ]] || view_logs "$svc"
  done
}

# Entries applicable to this host.
menu_entries() {
  echo "Services: start / stop / restart / rebuild / update"
  echo "Refresh"
  if can_deploy clog || can_deploy pawst; then
    echo "Deploy"
  fi
  echo "Health"
  echo "Logs"
  [[ " ${SCRIPTS[*]:-} " == *" llama-swap "* ]] && echo "llama-swap"
  (( ${#SCRIPTS[@]} > 0 )) && echo "Scripts"
  echo "Update"
  echo "Fetch"
}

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
  dashboard || true
  entries=()
  while IFS= read -r e; do
    [[ -n "$e" ]] && entries+=("$e")
  done < <(menu_entries)
  entries+=("Quit")
  choice="$(gum choose "${entries[@]}")" || exit 0
  case "$choice" in
    Logs) logs_menu ;;
    Deploy) deploy_menu ;;
    Update) do_update ;;
    Fetch) do_fetch ;;
    Health) health_view ;;
    Quit|"") exit 0 ;;
    Services*) service_action ;;
    Scripts) scripts_panel ;;
    llama-swap) llama_swap_panel ;;
  esac
done
