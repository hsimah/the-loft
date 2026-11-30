#!/usr/bin/env bash
# test-mercurius-storage.sh — every Mercurius bind is a directory host.conf
# provisions (files on /mammoth, Postgres on /opt) and none creates its source,
# so an unmounted disk stops the group instead of starting an empty archive.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "${ROOT}/tests/lib/assert.sh"

compose="$(cat "${ROOT}/services/mercurius/docker-compose.yml")"
dirs="$(sed -n '/^CONFIG_DIRS=(/,/^)/p; /^MEDIA_DIRS=(/,/^)/p' "${ROOT}/hosts/space-needle/host.conf")"

sources="$(sed -n 's/^ *source: //p' <<< "$compose")"
assert_eq "$(wc -l <<< "$sources")" 10 "ten binds"
assert_eq "$(grep -c 'create_host_path: false' <<< "$compose")" 10 "no bind creates its source"
assert_absent "$(grep -E '^\s+- /' <<< "$compose")" "/" "no short-syntax binds"

while IFS= read -r src; do
  case "$src" in
    /mammoth/mercurius/* | /opt/mercurius/*) ok "bind under /mammoth or /opt: ${src}" ;;
    *) bad "bind under /mammoth or /opt" "$src" ;;
  esac
  grep -qxE "\s*${src}" <<< "$dirs" && ok "host.conf provisions ${src}" || bad "host.conf provisions ${src}" "not in CONFIG_DIRS/MEDIA_DIRS"
done <<< "$sources"

assert_contains "$(grep -x '\s*/opt/mercurius/db' <<< "$dirs")" "/opt/mercurius/db" "Postgres stays on the NVMe"
assert_contains "$compose" "- redis:/data" "Valkey uses a named volume"
assert_contains "$compose" "internal: true" "the group's own network has no route out"

# Nothing still points at the retired LUKS volume.
refs="$(grep -rnE '(^|[[:space:]"(`=:])/mercurius([/[:space:])`"]|$)|mapper/mercurius|mercurius-vault|SERVICE_REQUIRES_MOUNT' \
  "${ROOT}/services" "${ROOT}/hosts" "${ROOT}/control-plane" "${ROOT}/loft-ctl" || true)"
assert_eq "$refs" "" "no references to /mercurius or the vault script"

finish
