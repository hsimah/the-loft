#!/usr/bin/env bash
# media-inventory.sh — read-only snapshot of downloaded media on space-needle
# For working out duplicates, oversized movies and download/library copies
# that could be hardlinks. Changes nothing: it walks the files and reads the
# Lidarr and Transmission APIs, then writes everything to OUT_DIR and a tarball
# to copy back for analysis.
#
#   control-plane/scripts/media-inventory.sh
#
# Outputs (OUT_DIR, default ~/media-inventory-<date>):
#   files.tsv               inode, nlink, size, mtime, path for every file under
#                           downloads, library and EXTRA_ROOTS
#   summary.txt             per-area counts, shared inodes, oversized movies
#   lidarr-*.json           artists, albums, track files (mapped and unmapped),
#                           metadata and media-management config
#   transmission.json       torrent-get: name, downloadDir, status, files
#   find-errors.txt         unreadable paths, if any
#
# Env: MEDIA_ROOT (/mammoth/media), EXTRA_ROOTS (space-separated dirs holding
# stray downloads outside MEDIA_ROOT), OUT_DIR, OVERSIZE_GB (20, movies only),
# LIDARR_URL (empty skips Lidarr), LIDARR_API_KEY (else read from
# LIDARR_CONFIG, with sudo if needed), TRANSMISSION_URL (empty skips),
# TRANSMISSION_AUTH (user:pass, if RPC auth is on). API fetches are
# best-effort: a failure is reported and the rest still runs.
set -euo pipefail

: "${MEDIA_ROOT:=/mammoth/media}"
: "${OUT_DIR:=${HOME}/media-inventory-$(date +%F)}"
: "${OVERSIZE_GB:=20}"
: "${LIDARR_URL=https://lidarr.loft.hsimah.com}"
: "${LIDARR_CONFIG:=/opt/lidarr/config.xml}"
: "${TRANSMISSION_URL=http://localhost:9091/transmission/rpc}"

warn() { printf 'warn: %s\n' "$*" >&2; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }
[[ "$OVERSIZE_GB" =~ ^[0-9]+$ ]] || die "OVERSIZE_GB must be a whole number"
for c in find jq curl awk tar; do
  command -v "$c" > /dev/null || die "$c is not installed"
done

mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"
failures=()

# ── Files ────────────────────────────────────────────────────────────────────
roots=()
for r in "$MEDIA_ROOT/downloads" "$MEDIA_ROOT/library" ${EXTRA_ROOTS:-}; do
  if [[ -d "$r" ]]; then roots+=("$r"); else warn "missing: $r"; fi
done
[[ ${#roots[@]} -gt 0 ]] || die "nothing to walk under $MEDIA_ROOT"

echo "walking ${roots[*]}"
{
  printf 'inode\tnlink\tsize\tmtime\tpath\n'
  # find exits non-zero on unreadable paths; those land in find-errors.txt.
  find "${roots[@]}" -type f -printf '%i\t%n\t%s\t%T@\t%p\n' \
    2> "$OUT_DIR/find-errors.txt" | LC_ALL=C sort -t $'\t' -k5,5 || true
} > "$OUT_DIR/files.tsv"
if [[ -s "$OUT_DIR/find-errors.txt" ]]; then
  warn "$(wc -l < "$OUT_DIR/find-errors.txt") find errors; see find-errors.txt (rerun with sudo?)"
  failures+=(find)
else
  rm -f "$OUT_DIR/find-errors.txt"
fi

# Area = first two path components under MEDIA_ROOT, e.g. library/music, or
# three for downloads (downloads/complete/radarr); outside MEDIA_ROOT, the
# first two of the absolute path.
awk -F '\t' -v root="$MEDIA_ROOT/" -v limit="$((OVERSIZE_GB * 1024 * 1024 * 1024))" '
  NR == 1 { next }
  {
    rel = (index($5, root) == 1) ? substr($5, length(root) + 1) : $5
    n = split(rel, p, "/")
    if (p[1] == "") area = "other:/" p[2] "/" p[3]
    else area = (p[1] == "downloads") ? p[1] "/" p[2] "/" p[3] : p[1] "/" p[2]
    files[area]++; bytes[area] += $3
    side = (p[1] == "library") ? "l" : "d"
    if (index(seen[$1], side) == 0) seen[$1] = seen[$1] side
    if (p[1] == "library" && p[2] == "movies" && $3 > limit)
      big[++nbig] = sprintf("%7.1f GB  %s", $3 / 2^30, rel)
  }
  END {
    printf "%-36s %8s %10s\n", "area", "files", "GB"
    for (a in files) printf "%-36s %8d %10.1f\n", a, files[a], bytes[a] / 2^30 | "sort"
    close("sort")
    for (i in seen) if (seen[i] == "dl" || seen[i] == "ld") shared++
    printf "\ninodes shared by downloads and library: %d\n", shared
    printf "\nmovies over %s GB: %d\n", limit / 2^30, nbig
    for (i = 1; i <= nbig; i++) print big[i] | "sort -rn"
  }' "$OUT_DIR/files.tsv" > "$OUT_DIR/summary.txt"

# ── Lidarr ───────────────────────────────────────────────────────────────────
lidarr_key() {
  [[ -n "${LIDARR_API_KEY:-}" ]] && { printf '%s' "$LIDARR_API_KEY"; return; }
  local read=(sed); [[ -r "$LIDARR_CONFIG" ]] || read=(sudo sed)
  "${read[@]}" -n 's:.*<ApiKey>\(.*\)</ApiKey>.*:\1:p' "$LIDARR_CONFIG"
}

lidarr() { # path > stdout; the header file keeps the key out of argv
  curl -fsS --max-time 300 -H @<(printf 'X-Api-Key: %s\n' "$LIDARR_KEY") \
    -H 'Accept: application/json' "${LIDARR_URL}/api/v1/$1"
}

fetch_lidarr() {
  local o="$OUT_DIR" id
  LIDARR_KEY="$(lidarr_key)" || return 1
  [[ -n "$LIDARR_KEY" ]] || { warn "no Lidarr API key"; return 1; }
  lidarr artist > "$o/lidarr-artists.json" || return 1
  lidarr album > "$o/lidarr-albums.json" || return 1
  lidarr config/metadataprovider > "$o/lidarr-metadataprovider.json" || return 1
  lidarr config/mediamanagement > "$o/lidarr-mediamanagement.json" || return 1
  lidarr 'trackfile?unmapped=true' > "$o/lidarr-trackfiles-unmapped.json" || return 1
  # trackfile needs a filter; one call per artist, merged into one array.
  local tmp; tmp="$(mktemp -d)"
  for id in $(jq -r '.[].id' "$o/lidarr-artists.json"); do
    lidarr "trackfile?artistId=${id}" > "$tmp/$id.json" || { rm -rf "$tmp"; return 1; }
  done
  if compgen -G "$tmp/*.json" > /dev/null; then
    jq -s 'add' "$tmp"/*.json > "$o/lidarr-trackfiles.json"
  else
    echo '[]' > "$o/lidarr-trackfiles.json"
  fi
  rm -rf "$tmp"
  printf 'lidarr: %s artists, %s albums, %s track files, %s unmapped\n' \
    "$(jq length "$o/lidarr-artists.json")" "$(jq length "$o/lidarr-albums.json")" \
    "$(jq length "$o/lidarr-trackfiles.json")" "$(jq length "$o/lidarr-trackfiles-unmapped.json")"
}

if [[ -z "$LIDARR_URL" ]]; then
  echo "lidarr: skipped"
elif ! fetch_lidarr; then
  warn "Lidarr fetch failed; files.tsv is still complete"
  failures+=(lidarr)
fi

# ── Transmission ─────────────────────────────────────────────────────────────
tcurl() { # curl, with Transmission credentials via -K so they stay out of argv
  if [[ -n "${TRANSMISSION_AUTH:-}" ]]; then
    curl -K <(printf 'user = "%s"\n' "$TRANSMISSION_AUTH") "$@"
  else
    curl "$@"
  fi
}

fetch_transmission() {
  local sid body
  # RPC answers the first request 409 with the session id to send back.
  sid="$(tcurl -sS --max-time 30 -o /dev/null -D - "$TRANSMISSION_URL" \
    | tr -d '\r' | sed -n 's/^[Xx]-[Tt]ransmission-[Ss]ession-[Ii]d: *//p')" || return 1
  [[ -n "$sid" ]] || { warn "no Transmission session id (auth?)"; return 1; }
  body='{"method":"torrent-get","arguments":{"fields":["id","name","hashString",
    "downloadDir","status","percentDone","totalSize","addedDate","doneDate",
    "uploadRatio","labels","files"]}}'
  tcurl -fsS --max-time 120 -H "X-Transmission-Session-Id: $sid" \
    -d "$body" "$TRANSMISSION_URL" | jq '.arguments.torrents' \
    > "$OUT_DIR/transmission.json" || return 1
  printf 'transmission: %s torrents\n' "$(jq length "$OUT_DIR/transmission.json")"
}

if [[ -z "$TRANSMISSION_URL" ]]; then
  echo "transmission: skipped"
elif ! fetch_transmission; then
  warn "Transmission fetch failed; files.tsv is still complete"
  rm -f "$OUT_DIR/transmission.json"
  failures+=(transmission)
fi

# ── Bundle ───────────────────────────────────────────────────────────────────
echo
cat "$OUT_DIR/summary.txt"
tarball="${OUT_DIR}.tar.gz"
tar czf "$tarball" -C "$(dirname "$OUT_DIR")" "$(basename "$OUT_DIR")"
printf '\nwrote %s\ncopy it back: scp %s:%s .\n' "$tarball" "$(hostname -s)" "$tarball"
if [[ ${#failures[@]} -gt 0 ]]; then
  warn "incomplete: ${failures[*]}"
  exit 2
fi
