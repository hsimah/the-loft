#!/usr/bin/env bash
# test-loft-ctl.sh — loft-ctl start/stop/restart/rebuild must report failure when
# docker compose fails (set -e is off inside functions called with ||).
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "${ROOT}/tests/lib/assert.sh"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
LC="$WORK/lc"
mkdir -p "$LC/control-plane" "$LC/hosts/test-host" "$LC/services/web"
cp "${ROOT}/loft-ctl" "$LC/loft-ctl"
cp "${ROOT}/control-plane/common.sh" "$LC/control-plane/"
printf 'HOST_NAME=test-host\nSERVICES=(web)\ndeclare -A SERVICE_ENDPOINTS=() SERVICE_ENDPOINTS_WARN=()\n' > "$LC/hosts/test-host/host.conf"
touch "$LC/services/web/docker-compose.yml"

MOCK_BIN="$WORK/bin"
mkdir -p "$MOCK_BIN"
mock hostname 'printf test-host'
# Compose fails for the subcommand named in FAIL_ON ("up" or "down").
mock docker 'case " $* " in *" $FAIL_ON "*) echo "Address already in use" >&2; exit 1 ;; esac; exit 0'

run() { # args...; sets out and status
  out="$(PATH="$MOCK_BIN:$PATH" bash "$LC/loft-ctl" "$@" 2>&1)"
  status=$?
}

FAIL_ON=none run start web
assert_eq "$status" 0 "start succeeds when compose succeeds"
assert_contains "$out" "Started web." "start reports success"

export FAIL_ON=up
run start web
assert_fails "$status" "start exits non-zero when compose up fails"
assert_absent "$out" "Started web." "start does not claim success"
assert_absent "$out" "all operations succeeded" "summary does not claim success"

run rebuild web
assert_fails "$status" "rebuild exits non-zero when compose up fails"
assert_absent "$out" "Rebuilt web." "rebuild does not claim success"

# A failed pull or build stops the rebuild before the running service is taken down.
mock docker "echo \"\$*\" >> '$WORK/calls'; "'case " $* " in *" $FAIL_ON "*) echo "pull access denied" >&2; exit 1 ;; esac; exit 0'
for step in pull build; do
  : > "$WORK/calls"
  FAIL_ON=$step run rebuild web
  assert_fails "$status" "rebuild exits non-zero when compose $step fails"
  assert_contains "$out" "still running" "rebuild reports the $step failure"
  assert_absent "$(cat "$WORK/calls")" " down" "rebuild does not stop the service after a failed $step"
done

: > "$WORK/calls"
FAIL_ON=none run rebuild web
assert_eq "$status" 0 "rebuild succeeds when compose succeeds"
assert_eq "$(grep -oE ' (pull|build|down|up)( |$)' "$WORK/calls" | tr -d ' ' | paste -sd' ')" "pull build down up" \
  "rebuild pulls and builds before down"
assert_contains "$(cat "$WORK/calls")" "pull --ignore-buildable" "rebuild skips pulling local builds"
mock docker 'case " $* " in *" $FAIL_ON "*) echo "Address already in use" >&2; exit 1 ;; esac; exit 0'

export FAIL_ON=down
run stop web
assert_fails "$status" "stop exits non-zero when compose down fails"
assert_absent "$out" "Stopped web." "stop does not claim success"

# restart is stop then start; a failed stop skips the start.
mock docker "echo \"\$*\" >> '$WORK/calls'; "'case " $* " in *" $FAIL_ON "*) echo "Address already in use" >&2; exit 1 ;; esac; exit 0'
: > "$WORK/calls"
FAIL_ON=none run restart web
assert_eq "$status" 0 "restart succeeds when compose succeeds"
assert_eq "$(grep -oE ' (down|up)( |$)' "$WORK/calls" | tr -d ' ' | paste -sd' ')" "down up" "restart runs down then up"
assert_contains "$out" "Started web." "restart reports the start"

: > "$WORK/calls"
FAIL_ON=down run restart web
assert_fails "$status" "restart exits non-zero when compose down fails"
assert_absent "$(cat "$WORK/calls")" " up" "restart does not start after a failed stop"

FAIL_ON=up run restart web
assert_fails "$status" "restart exits non-zero when compose up fails"
assert_absent "$out" "all operations succeeded" "restart summary does not claim success"

# setup hands off to the repo's setup.sh (which elevates itself).
printf 'echo "setup ran"\n' > "$LC/control-plane/setup.sh"
run setup
assert_eq "$status" 0 "setup succeeds"
assert_contains "$out" "setup ran" "setup runs setup.sh"
run setup web
assert_fails "$status" "setup rejects arguments"
assert_absent "$out" "setup ran" "rejected setup does not provision"


# -s runs a script listed in SCRIPTS: arguments unchanged, exit code returned,
# no service parsing or dmz-ready gate.
mkdir -p "$LC/control-plane/scripts"
printf 'SCRIPTS=(echoer rooted)\nPRODUCTION_ROLE=true\n' >> "$LC/hosts/test-host/host.conf"
printf '#!/usr/bin/env bash\n# echoer.sh — echo the arguments\nprintf "args:%%s\\n" "$*"\nexit "${EXIT:-0}"\n' > "$LC/control-plane/scripts/echoer.sh"
printf '#!/usr/bin/env bash\n# rooted.sh — needs root\n# Requires: root\necho "rooted ran"\n' > "$LC/control-plane/scripts/rooted.sh"
printf '#!/usr/bin/env bash\n# other.sh — not on this host\necho "other ran"\n' > "$LC/control-plane/scripts/other.sh"

run -s echoer a "b c" --flag --help
assert_eq "$status" 0 "-s runs a listed script despite the dmz-ready gate"
assert_contains "$out" "args:a b c --flag --help" "-s passes arguments through (including --help)"
EXIT=7 run --script echoer
assert_eq "$status" 7 "--script returns the script's exit code"

run -s
assert_eq "$status" 0 "-s lists scripts"
assert_contains "$out" "echoer" "list names a script"
assert_contains "$out" "echo the arguments" "list shows the header description"
assert_absent "$out" "other" "list omits scripts not in SCRIPTS"

run -s other
assert_fails "$status" "-s refuses a script not in this host's SCRIPTS"
assert_absent "$out" "other ran" "refused script does not run"
assert_contains "$out" "echoer" "refusal lists available scripts"
run -s nope
assert_fails "$status" "-s refuses an unknown script"
assert_contains "$out" "Available scripts" "unknown script gets the list"

# Root scripts elevate with sudo when the caller is not root.
mock sudo 'echo "sudo: $*"; exit 0'
if [[ $EUID -ne 0 ]]; then
  run -s rooted x
  assert_contains "$out" "sudo: bash $LC/control-plane/scripts/rooted.sh x" "root script elevates with sudo"
  run -s echoer
  assert_absent "$out" "sudo:" "non-root script does not elevate"
fi

run
assert_eq "$status" 0 "bare loft-ctl without a TTY exits 0"
assert_contains "$out" "Usage: loft-ctl <command>" "bare loft-ctl without a TTY prints usage"

# status/health --json: JSON only on stdout, exit codes as in text mode.
mock docker 'case " $* " in
  *" config --services "*) echo web ;;
  *" ps --all --format "*) echo "web|web-1|running|" ;;
esac; exit 0'
mock curl 'printf 200'
run status --json
assert_eq "$status" 0 "status --json exits 0"
jq -e '.services[0] | .service == "web" and .ok and .containers[0].state == "running"' <<< "$out" > /dev/null
assert_eq "$?" 0 "status --json is valid JSON"
run health --json
assert_eq "$status" 0 "health --json passes when healthy"
jq -e '.ok and .services[0].service == "web"' <<< "$out" > /dev/null
assert_eq "$?" 0 "health --json is valid JSON"
mock docker 'case " $* " in
  *" config --services "*) printf "web\ndb\n" ;;
  *" ps --all --format "*) echo "web|web-1|running|" ;;
esac; exit 0'
run health --json
assert_eq "$status" 1 "health --json exits 1 on a missing container"
jq -e '.ok == false' <<< "$out" > /dev/null
assert_eq "$?" 0 "failing health --json is valid JSON"
run status --json
assert_eq "$status" 0 "status --json exits 0 with a missing container"
jq -e '.services[0].missing == ["db"]' <<< "$out" > /dev/null
assert_eq "$?" 0 "status --json lists the missing container"
run start --json web
assert_fails "$status" "--json is rejected outside status and health"

finish
