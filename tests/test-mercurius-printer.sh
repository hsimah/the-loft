#!/usr/bin/env bash
# test-mercurius-printer.sh — the printer's Compose and CUPS settings keep it on
# the LAN, and its backend maps each Paperless answer to the right CUPS exit
# code. The backend runs against a mocked curl. No network or Docker.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PRINTER="${ROOT}/services/mercurius/printer"
source "${ROOT}/tests/lib/assert.sh"

# ── Compose and cupsd.conf ─────────────────────────────────────────────────
printer_service="$(sed -n '/^  printer:/,/^  [a-z-]*:$/p' "${ROOT}/services/mercurius/docker-compose.yml")"
assert_contains "$printer_service" "profiles: [printer]" "printer is opt-in by profile"
assert_contains "$printer_service" "container_name: mercurius-printer" "container takes the bundle prefix"
assert_contains "$printer_service" "network_mode: host" "host networking for mDNS"
assert_absent "$printer_service" "ports:" "no published ports"
assert_contains "$printer_service" "pull_policy: build" "local image is built, never pulled"
assert_contains "$printer_service" "PAPERLESS_URL: https://paperless.\${LOFT_DOMAIN?}" "reaches Paperless through Caddy"
assert_contains "$printer_service" "- 192.168.86.28" "resolves the loft name through Mushr, not daemon.json's public DNS"
assert_contains "$printer_service" "PRINTER_LAN_SUBNET: 192.168.86.0/24" "prints from the main LAN only"
assert_contains "$printer_service" "- ALL" "drops every capability it does not add back"

cupsd="$(cat "${PRINTER}/cupsd.conf.template")"
assert_absent "$cupsd" "@LOCAL" "no @LOCAL, which covers tailscale0 and Docker bridges"
assert_absent "$cupsd" "Listen *" "no wildcard listener"
assert_contains "$cupsd" "Listen @PRINTER_LAN_ADDRESS@:631" "listens on the LAN address"
assert_contains "$cupsd" "WebInterface No" "web interface off"
assert_contains "$cupsd" "PreserveJobFiles No" "uploaded job files are deleted"

dockerfile="$(cat "${PRINTER}/Dockerfile")"
assert_contains "$dockerfile" "RUN create-paperless-queue.sh" "queue is created at build, before cupsd loads spooled jobs"
grep -qE '^FROM debian:trixie-[0-9]{8}-slim$' <<< "$dockerfile" && ok "base image pinned to a dated trixie tag" \
  || bad "base image pinned to a dated trixie tag" "$(grep '^FROM' <<< "$dockerfile")"
assert_contains "$(cat "${PRINTER}/entrypoint.sh")" "-H resume" "jobs held for retry are resumed after a recreate"
assert_contains "$(cat "${PRINTER}/entrypoint.sh")" '== "scheduler is running"' "waits on lpstat -r's output, since it always exits 0"

# ── Backend ────────────────────────────────────────────────────────────────
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin"

# The backend reads a fixed path under /etc/cups; point a copy at the work dir.
sed "s|/etc/cups/paperless-backend.conf|${WORK}/backend.conf|" "${PRINTER}/paperless-backend" > "$WORK/backend"
cat > "$WORK/backend.conf" <<'EOF'
PAPERLESS_URL=https://paperless.example
PAPERLESS_API_TOKEN=secret-token
PAPERLESS_TAG_IDS=' 4, 7 '
EOF
printf '%%PDF-1.4 test\n' > "$WORK/job.pdf"

# Mock curl: record argv and the header file, write a body, print MOCK_STATUS.
# MOCK_STATUS=000 imitates a connection failure.
cat > "$WORK/bin/curl" <<'MOCK'
#!/bin/bash
printf '%s\n' "$@" > "$MOCK_DIR/argv"
prev=""
for a in "$@"; do
  [[ "$prev" == --header ]] && cat "${a#@}" > "$MOCK_DIR/header"
  [[ "$prev" == --output ]] && printf '"task-1"' > "$a"
  prev="$a"
done
printf '%s' "$MOCK_STATUS"
[[ "$MOCK_STATUS" == 000 ]] && exit 7
exit 0
MOCK
chmod +x "$WORK/bin/curl"

run_backend() { # status title
  MOCK_DIR="$WORK" MOCK_STATUS="$1" PATH="$WORK/bin:$PATH" \
    bash "$WORK/backend" 42 alice "$2" 1 "" "$WORK/job.pdf" 2>/dev/null
}

run_backend 200 "Electric bill"; assert_eq "$?" 0 "2xx: job done"
MOCK_DIR="$WORK" MOCK_STATUS=200 PATH="$WORK/bin:$PATH" bash "$WORK/backend" 42 alice "Logged" 1 "" "$WORK/job.pdf" 2> "$WORK/stderr"
assert_contains "$(cat "$WORK/stderr")" "NOTICE: Uploaded 'Logged'" "success is logged at a level CUPS shows"
run_backend 503 "x"; assert_eq "$?" 6 "5xx: retry"
run_backend 429 "x"; assert_eq "$?" 6 "429: retry"
run_backend 000 "x"; assert_eq "$?" 6 "unreachable: retry"
run_backend 401 "x"; assert_eq "$?" 4 "401: stop the queue"
run_backend 403 "x"; assert_eq "$?" 4 "403: stop the queue"
run_backend 400 "x"; assert_eq "$?" 5 "other 4xx: cancel the job"

run_backend 200 "@/etc/passwd <x>"
argv="$(cat "$WORK/argv")"
assert_contains "$argv" "title=@/etc/passwd <x>" "title is sent as text"
assert_contains "$argv" "--form-string" "client-controlled fields use --form-string"
assert_contains "$argv" "filename=etc_passwd _x.pdf" "unsafe filename characters replaced"
assert_contains "$argv" "tags=4" "first tag ID sent"
assert_contains "$argv" "tags=7" "second tag ID sent"
assert_absent "$argv" "secret-token" "token not on the command line"
assert_file "$WORK/header" "Authorization: Token secret-token" "token sent from the header file"
assert_contains "$argv" "https://paperless.example/api/documents/post_document/" "posts to post_document"

run_backend 200 ""
assert_contains "$(cat "$WORK/argv")" "title=Printed document 42" "empty title falls back to the job ID"

MOCK_DIR="$WORK" MOCK_STATUS=200 PATH="$WORK/bin:$PATH" bash "$WORK/backend" > "$WORK/discovery"
assert_contains "$(cat "$WORK/discovery")" 'direct paperless:/' "no arguments: announces the device"

finish
