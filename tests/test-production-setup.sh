#!/usr/bin/env bash
# test-production-setup.sh — run setup.sh's real docker-membership section
# with mocked account-management commands.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "${ROOT}/tests/lib/assert.sh"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
MOCK_BIN="$WORK/bin"
mkdir -p "$MOCK_BIN"
mock id      'printf "%s\n" "$MOCK_GROUPS"'
mock gpasswd 'printf "gpasswd %s\n" "$*"; exit "$MOCK_REMOVE_STATUS"'
mock usermod 'printf "usermod %s\n" "$*"'

# From the line after the section's comment up to the next section header.
SECTION="$(sed -n '/^# Ensure docker group memberships;/,/^# ─── 10a\./{//!p}' "${ROOT}/control-plane/setup.sh")"

membership() { # production [groups] [gpasswd-status]; sets out and status
  out="$(PATH="$MOCK_BIN:$PATH" PRODUCTION_ROLE="$1" MOCK_GROUPS="${2-pack-member docker}" \
    MOCK_REMOVE_STATUS="${3:-0}" bash -c "set -euo pipefail
$SECTION" 2>&1)"
  status=$?
}

membership true
assert_eq "$status" 0 "production membership succeeds"
assert_contains "$out" "gpasswd -d littledog docker"   "production removes legacy littledog access"
assert_absent   "$out" "usermod -aG docker littledog"  "production does not re-add littledog"
assert_contains "$out" "usermod -aG docker adminhabl"  "production keeps adminhabl"

membership true pack-member
assert_eq "$status" 0 "production is idempotent without membership"
assert_absent "$out" "gpasswd"   "no removal when littledog is not a member"
assert_absent "$out" "littledog" "littledog untouched when not a member"

membership false
assert_eq "$status" 0 "non-production membership succeeds"
assert_contains "$out" "usermod -aG docker littledog" "non-production adds littledog"
assert_contains "$out" "usermod -aG docker adminhabl" "non-production adds adminhabl"

membership true "pack-member docker" 1
assert_fails "$status" "failed removal stops setup"
assert_absent "$out" "usermod" "nothing runs after a failed removal"

# littledog never keeps the admin group (sudo on Debian, wheel on Fedora).
SUDO_SECTION="$(sed -n '/^# littledog runs containers only/,/^fi$/p' "${ROOT}/control-plane/setup.sh")"
no_sudo() { # groups [admin-group]
  out="$(PATH="$MOCK_BIN:$PATH" MOCK_GROUPS="$1" MOCK_REMOVE_STATUS=0 bash -c "set -euo pipefail
ADMIN_GROUP=${2:-sudo}
warn() { echo \"\$*\"; }
$SUDO_SECTION" 2>&1)"
  status=$?
}
no_sudo "littledog sudo docker pack-member"
assert_eq "$status" 0 "sudo removal succeeds"
assert_contains "$out" "gpasswd -d littledog sudo" "setup removes littledog from sudo"
no_sudo "littledog docker pack-member"
assert_eq "$status" 0 "sudo removal is idempotent"
assert_absent "$out" "gpasswd" "no removal when littledog lacks sudo"
no_sudo "littledog wheel docker pack-member" wheel
assert_contains "$out" "gpasswd -d littledog wheel" "setup removes littledog from wheel on Fedora"
no_sudo "littledog sudo docker pack-member" wheel
assert_absent "$out" "gpasswd" "Fedora leaves a non-admin sudo group alone"

# Scheduled jobs run from the repo through loft-ctl -s, not /usr/local/bin copies.
for f in control-plane/setup.sh control-plane/loft-dac.service control-plane/loft-dashboard-power.service \
  hosts/fjord/bootstrap hosts/calavera/i3/config; do
  assert_absent "$(grep -v "^ *rm -f" "${ROOT}/$f")" "/usr/local/bin/loft-" "$f runs no installed loft-* copy"
done
setup="$(cat "${ROOT}/control-plane/setup.sh")"
assert_contains "$setup" "loft-ctl -s wifi-watchdog" "wifi-watchdog cron uses loft-ctl -s"
assert_contains "$setup" "loft-ctl -s backup" "backup units use loft-ctl -s"
assert_contains "$setup" "rm -f /usr/local/bin/loft-" "setup removes old installed copies"
assert_absent "$(cat "${ROOT}/hosts/calavera/bootstrap")" "/usr/local/bin/loft-dac" "calavera bootstrap installs no script copies"
assert_absent "$(cat "${ROOT}/hosts/calavera/bootstrap")" "/usr/local/bin/loft-keyboard" "calavera bootstrap installs no keyboard copy"

finish
