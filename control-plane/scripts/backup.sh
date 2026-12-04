#!/usr/bin/env bash
# backup.sh — encrypted off-site backups: restic to Google Drive through rclone.
# Requires: root
#
#   loft-backup init               # create the restic repository (once)
#   loft-backup backup [job...]    # nightly; default: every job in BACKUP_JOBS
#   loft-backup check              # weekly: prune, verify, and flag stale jobs
#
# Installed by setup.sh to /usr/local/bin/loft-backup and run by systemd timers.
# Configuration comes from /etc/default/loft-backup (BACKUP_* — from host.conf).
# One repository, <remote>/open, holds every job.
#   docs/operations/backups.md
set -uo pipefail

# Timers run with a minimal PATH; restic and rclone may be in /usr/local/bin.
PATH="${PATH}:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

: "${BACKUP_REMOTE:=}"
: "${BACKUP_JOBS:=mercurius forgejo}"
: "${BACKUP_RCLONE_CONFIG:=/etc/loft/rclone/gdrive.conf}"
: "${BACKUP_PASSWORD_FILE:=/etc/loft/restic/open.pass}"
: "${BACKUP_STATE_DIR:=/var/lib/loft/backup}"
: "${BACKUP_NTFY_URL:=}"
: "${BACKUP_PUSH_FILE:=/etc/loft/backup-push}"
: "${BACKUP_CHECK_SUBSET:=5%}"
: "${BACKUP_MAX_AGE_DAYS:=3}"
: "${BACKUP_HOST:=$(hostname)}"
: "${BACKUP_REQUIRE_ROOT:=1}"

: "${MERCURIUS_DIR:=/mammoth/mercurius}"
: "${FORGEJO_CONFIG_DIR:=/opt/kennl/forgejo/data/custom/conf}"

# Staging is plaintext on the root disk, removed after every run.
STAGE_DIR="${BACKUP_STATE_DIR}/stage"
CACHE_DIR="${BACKUP_STATE_DIR}/cache"
LOCK_FILE="${BACKUP_STATE_DIR}/backup.lock"

log() { echo "[$(date -Is)] $*"; }
die() { log "ERROR: $*"; exit 1; }

notify() { # message
  [[ -n "$BACKUP_NTFY_URL" ]] || return 0
  curl -fsS -m 20 -H "Title: Backup failed on ${BACKUP_HOST}" -H "Priority: high" \
    -H "Tags: warning" -d "$1" "$BACKUP_NTFY_URL" > /dev/null 2>&1 \
    || log "could not reach ntfy at ${BACKUP_NTFY_URL}"
}

# Report a job to its Uptime Kuma push monitor, which Homepage's Backups tile
# reads. BACKUP_PUSH_FILE holds one "<job> <push URL>" per line (the URLs carry
# tokens, so the file stays out of the repo).
push() { # job up|down
  local url
  [[ -r "$BACKUP_PUSH_FILE" ]] || return 0
  url="$(awk -v j="$1" '$1 == j { print $2; exit }' "$BACKUP_PUSH_FILE")"
  [[ -n "$url" ]] || return 0
  curl -fsS -m 20 "${url}?status=${2}&msg=$([[ "$2" == up ]] && echo OK || echo FAILED)" > /dev/null 2>&1 \
    || log "could not reach Uptime Kuma for ${1}"
}

is_job() { [[ "$1" == mercurius || "$1" == forgejo ]]; }

# rs <restic args...>
rs() {
  RESTIC_REPOSITORY="rclone:${BACKUP_REMOTE}/open" \
    RESTIC_PASSWORD_FILE="$BACKUP_PASSWORD_FILE" \
    RESTIC_CACHE_DIR="$CACHE_DIR" \
    RCLONE_CONFIG="$BACKUP_RCLONE_CONFIG" \
    restic "$@"
}

# Run a command with stdout to a file; the file is kept only if it succeeds
# and is not empty, so a failed dump can never be backed up as if it were whole.
dump_to() { # file command...
  local out="$1"
  shift
  if "$@" > "${out}.partial" && [[ -s "${out}.partial" ]]; then
    mv "${out}.partial" "$out"
  else
    rm -f "${out}.partial"
    return 1
  fi
}

# Daily/weekly/monthly as in the backups plan; Mercurius also keeps every year.
forget() { # job
  local keep=(--keep-daily 7 --keep-weekly 4 --keep-monthly 12)
  [[ "$1" == mercurius ]] && keep+=(--keep-yearly unlimited)
  rs forget --tag "$1" --group-by host,tags "${keep[@]}"
}

# A fresh staging folder for one job.
stage() { # job
  install -d -m 700 "$STAGE_DIR" || return 1
  rm -rf "${STAGE_DIR:?}/$1"
  install -d -m 700 "${STAGE_DIR}/$1"
}

# ── Jobs ─────────────────────────────────────────────────────────────────────

job_mercurius() {
  local rc=0 dir="${STAGE_DIR}/mercurius"
  # An empty wiki folder means the data is gone (or /mammoth is not mounted);
  # a snapshot of it would only push good snapshots out of retention.
  [[ -n "$(ls -A "${MERCURIUS_DIR}/silverbullet" 2> /dev/null)" ]] \
    || { log "mercurius: ${MERCURIUS_DIR}/silverbullet is missing or empty"; return 1; }
  stage mercurius || return 1

  # Exporter output is portable across Paperless versions; -d keeps the export
  # directory an exact copy of the archive, so it is only ever this job's.
  log "mercurius: exporting documents"
  docker exec paperless document_exporter /usr/src/paperless/export -c -d --no-progress-bar \
    && docker inspect --format '{{.Config.Image}}' paperless > "${dir}/paperless-image.txt" \
    && log "mercurius: dumping Postgres" \
    && dump_to "${dir}/paperless.dump" \
      docker exec mercurius-db sh -c 'pg_dump -U "$POSTGRES_USER" -Fc "$POSTGRES_DB"' \
    || rc=1

  # The importer wants the Paperless version that exported; the snapshot says
  # which. The wiki folder is copied live, its .git (the page revisions) included.
  if [[ "$rc" -eq 0 ]]; then
    log "mercurius: backing up"
    rs backup --host "$BACKUP_HOST" --tag mercurius \
      "${MERCURIUS_DIR}/paperless/export" "$dir" "${MERCURIUS_DIR}/silverbullet" || rc=1
    [[ "$rc" -eq 0 ]] && { forget mercurius || rc=1; }
  fi
  rm -rf "${dir:?}"
  return "$rc"
}

job_forgejo() {
  local rc=0 dir="${STAGE_DIR}/forgejo"
  stage forgejo || return 1

  log "forgejo: dumping"
  dump_to "${dir}/forgejo-dump.tar" \
    docker exec forgejo forgejo dump --file - --type tar \
    && dump_to "${dir}/forgejo-db.dump" \
      docker exec kennl-db sh -c 'pg_dump -U "$POSTGRES_USER" -Fc "$POSTGRES_DB"' \
    && cp -p "${FORGEJO_CONFIG_DIR}/app.ini" "${dir}/app.ini" \
    || rc=1

  if [[ "$rc" -eq 0 ]]; then
    log "forgejo: backing up"
    rs backup --host "$BACKUP_HOST" --tag forgejo "$dir" || rc=1
    [[ "$rc" -eq 0 ]] && { forget forgejo || rc=1; }
  fi
  rm -rf "${dir:?}"
  return "$rc"
}

# ── Commands ─────────────────────────────────────────────────────────────────

mark_success() { date -Is > "${BACKUP_STATE_DIR}/last-success.$1"; }

run_backup() {
  local jobs=("$@") job failed=()
  [[ ${#jobs[@]} -gt 0 ]] || read -r -a jobs <<< "$BACKUP_JOBS"

  for job in "${jobs[@]}"; do
    is_job "$job" || die "unknown job: ${job}"
  done

  for job in "${jobs[@]}"; do
    if "job_${job}"; then
      mark_success "$job"; log "${job}: done"; push "$job" up
    else
      log "${job}: FAILED"; failed+=("$job"); push "$job" down
    fi
  done

  if [[ ${#failed[@]} -gt 0 ]]; then
    notify "Backup failed: ${failed[*]}. See: journalctl -u loft-backup"
    return 1
  fi
}

run_check() {
  local job rc=0 failed=0 stale=() last

  for job in $BACKUP_JOBS; do
    is_job "$job" || die "unknown job: ${job}"
  done

  log "pruning and checking"
  rs prune && rs check --read-data-subset "$BACKUP_CHECK_SUBSET" || { log "repository: FAILED"; failed=1; }

  # A job that has failed for days leaves no recent snapshot. Say so here.
  for job in $BACKUP_JOBS; do
    last="${BACKUP_STATE_DIR}/last-success.${job}"
    if [[ ! -f "$last" ]] || [[ -n "$(find "$last" -mtime "+${BACKUP_MAX_AGE_DAYS}" 2> /dev/null)" ]]; then
      log "${job}: no successful backup in ${BACKUP_MAX_AGE_DAYS} days"
      stale+=("$job")
    fi
  done

  if [[ "$failed" -eq 1 ]]; then
    notify "Repository check failed. See: journalctl -u loft-backup-check"
    rc=1
  fi
  if [[ ${#stale[@]} -gt 0 ]]; then
    notify "No recent backup for: ${stale[*]}"
    rc=1
  fi
  # Stale jobs report through their own monitors lapsing; "check" reports the
  # repository itself.
  if [[ "$failed" -eq 1 ]]; then push check down; else push check up; fi
  return "$rc"
}

run_init() {
  [[ -s "$BACKUP_PASSWORD_FILE" ]] || die "no password file at ${BACKUP_PASSWORD_FILE}"
  if rs cat config > /dev/null 2>&1; then
    log "repository already exists"
  else
    rs init || die "could not initialise rclone:${BACKUP_REMOTE}/open"
  fi
}

# ── Main ─────────────────────────────────────────────────────────────────────

cmd="${1:-}"
shift || true
case "$cmd" in
  init | backup | check) ;;
  *) die "usage: loft-backup init | backup [job...] | check" ;;
esac

[[ "$BACKUP_REQUIRE_ROOT" != 1 || "$EUID" -eq 0 ]] || die "run with sudo"
[[ -n "$BACKUP_REMOTE" ]] || die "BACKUP_REMOTE is unset"
[[ -r "$BACKUP_RCLONE_CONFIG" ]] \
  || die "no rclone config at ${BACKUP_RCLONE_CONFIG} (see docs/operations/backups.md)"
for tool in restic flock docker; do
  command -v "$tool" > /dev/null || die "${tool} is not installed"
done

install -d -m 700 "$BACKUP_STATE_DIR" "$CACHE_DIR" || die "cannot create ${BACKUP_STATE_DIR}"

# One run at a time: the weekly prune must not overlap a backup.
exec 9> "$LOCK_FILE"
if ! flock -n 9; then
  log "another loft-backup run is in progress; exiting"
  exit 0
fi

"run_${cmd}" "$@"
