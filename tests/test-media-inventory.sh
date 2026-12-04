#!/usr/bin/env bash
# test-media-inventory.sh — run the media inventory against a fixture tree and
# a mocked curl: file table, shared inodes, oversized movies, API dumps, and
# best-effort behaviour when an API or a path fails. No network.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="${ROOT}/control-plane/scripts/media-inventory.sh"
source "${ROOT}/tests/lib/assert.sh"
require jq find awk tar truncate

# ── Fixture ──────────────────────────────────────────────────────────────────
WORK="$(mktemp -d)"
trap 'chmod -R u+rwx "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT
MOCK_BIN="$WORK/bin"
M="$WORK/mammoth"
mkdir -p "$MOCK_BIN" "$M/downloads/complete/radarr/Film (2001)" \
  "$M/downloads/complete/lidarr/Band - Album" \
  "$M/library/movies/Film (2001)" "$M/library/movies/Huge (1999)" \
  "$M/library/music/Band/Album (2010)"

printf 'film' > "$M/downloads/complete/radarr/Film (2001)/film.mkv"
ln "$M/downloads/complete/radarr/Film (2001)/film.mkv" "$M/library/movies/Film (2001)/film.mkv"
printf 'song' > "$M/downloads/complete/lidarr/Band - Album/01.flac"
cp "$M/downloads/complete/lidarr/Band - Album/01.flac" "$M/library/music/Band/Album (2010)/01.flac"
truncate -s 21G "$M/library/movies/Huge (1999)/huge.mkv"
# A stray pre-slskd download outside complete/.
mkdir -p "$M/downloads/soulseek/Band - Album"
printf old > "$M/downloads/soulseek/Band - Album/01.mp3"

# Mock curl: answer by URL, log argv and any @file headers, fail on request.
mock curl '
url="${@: -1}"
printf "%s\n" "$*" >> "$MOCK_LOG/argv"
for a in "$@"; do [[ "$a" == @* ]] && cat "${a#@}" >> "$MOCK_LOG/headers"; done
[[ " $* " == *" -K "* ]] && printf "auth\n" >> "$MOCK_LOG/headers"
case "$url" in
  *"${MOCK_FAIL:-none}"*) exit 22 ;;
  */api/v1/artist) echo "[{\"id\":1},{\"id\":2}]" ;;
  */api/v1/album) echo "[{\"id\":10,\"statistics\":{\"trackCount\":2,\"trackFileCount\":1}}]" ;;
  *trackfile\?artistId=*) echo "[{\"artistId\":${url##*=}}]" ;;
  *unmapped=true) echo "[{\"path\":\"/music/stray.mp3\"}]" ;;
  */api/v1/config/*) echo "{\"writeAudioTags\":\"no\"}" ;;
  */rpc)
    if [[ " $* " == *" -D "* ]]; then
      printf "HTTP/1.1 409 Conflict\r\nX-Transmission-Session-Id: sid123\r\n\r\n"
    else
      echo "{\"arguments\":{\"torrents\":[{\"id\":1,\"name\":\"Film\"}]}}"
    fi ;;
  *) exit 7 ;;
esac'

run_inv() { # case-name [env...]; echoes combined output, status in $rc
  local d="$WORK/case-$1"; shift
  mkdir -p "$d/log"
  out="$(env PATH="$MOCK_BIN:$PATH" HOME="$d" MOCK_LOG="$d/log" \
    MEDIA_ROOT="$M" OUT_DIR="$d/out" LIDARR_API_KEY=secretkey \
    LIDARR_URL=http://lidarr.test TRANSMISSION_URL=http://tx.test/transmission/rpc \
    "$@" bash "$SCRIPT" 2>&1)"
  rc=$?
}

# ── happy path ───────────────────────────────────────────────────────────────
run_inv ok
O="$WORK/case-ok/out"
assert_eq "$rc" "0" "exits 0 when everything is read"
assert_eq "$(head -n1 "$O/files.tsv")" $'inode\tnlink\tsize\tmtime\tpath' "files.tsv header"
assert_eq "$(tail -n +2 "$O/files.tsv" | wc -l | tr -d ' ')" "6" "lists every file, including stray downloads"

ino() { awk -F '\t' -v p="$M/$1" '$5 == p { print $1 "/" $2 }' "$O/files.tsv"; }
assert_eq "$(ino 'library/movies/Film (2001)/film.mkv')" \
  "$(ino 'downloads/complete/radarr/Film (2001)/film.mkv')" "hardlinked pair shares inode"
assert_contains "$(ino 'library/movies/Film (2001)/film.mkv')" "/2" "hardlinked pair has nlink 2"
assert_absent "$(ino 'library/music/Band/Album (2010)/01.flac')" \
  "$(ino 'downloads/complete/lidarr/Band - Album/01.flac' | cut -d/ -f1)/" "copied pair has separate inodes"

S="$(cat "$O/summary.txt")"
assert_contains "$S" "inodes shared by downloads and library: 1" "summary counts shared inodes"
assert_contains "$S" "movies over 20 GB: 1" "summary counts oversized movies"
assert_contains "$S" "library/movies/Huge (1999)/huge.mkv" "summary names the oversized movie"
assert_absent "$S" "film.mkv" "small movie is not oversized"
assert_contains "$S" "downloads/complete/lidarr" "summary splits downloads by app"
assert_contains "$S" "downloads/soulseek" "summary shows stray download dirs"

assert_eq "$(jq -c 'map(.artistId)' "$O/lidarr-trackfiles.json")" "[1,2]" "merges per-artist track files"
assert_eq "$(jq -r '.[0].path' "$O/lidarr-trackfiles-unmapped.json")" "/music/stray.mp3" "saves unmapped files"
assert_file "$O/lidarr-metadataprovider.json" '{"writeAudioTags":"no"}' "saves tag-writing config"
assert_eq "$(jq -r '.[0].name' "$O/transmission.json")" "Film" "saves torrents"
assert_contains "$(cat "$WORK/case-ok/log/argv")" "X-Transmission-Session-Id: sid123" "sends the RPC session id"
assert_contains "$(cat "$WORK/case-ok/log/headers")" "X-Api-Key: secretkey" "sends the Lidarr key as a header"
assert_absent "$(cat "$WORK/case-ok/log/argv")" "secretkey" "keeps the Lidarr key out of argv"
assert_contains "$(tar tzf "$WORK/case-ok/out.tar.gz")" "out/files.tsv" "tarball holds files.tsv"

# ── read-only ────────────────────────────────────────────────────────────────
assert_eq "$(find "$M" -newer "$O/files.tsv" | wc -l | tr -d ' ')" "0" "does not touch the media tree"

# ── Transmission credentials stay out of argv ────────────────────────────────
run_inv auth TRANSMISSION_AUTH=tuser:tpass
assert_eq "$rc" "0" "auth run exits 0"
assert_absent "$(cat "$WORK/case-auth/log/argv")" "tpass" "keeps Transmission password out of argv"
assert_contains "$(cat "$WORK/case-auth/log/headers")" "auth" "passes Transmission credentials via -K"

# ── best-effort APIs ─────────────────────────────────────────────────────────
run_inv nolidarr MOCK_FAIL=/api/v1/album
assert_eq "$rc" "2" "a failed Lidarr fetch exits 2"
assert_contains "$out" "incomplete: lidarr" "reports what is incomplete"
assert_eq "$(tail -n +2 "$WORK/case-nolidarr/out/files.tsv" | wc -l | tr -d ' ')" "6" "files.tsv survives a Lidarr failure"
[[ -s "$WORK/case-nolidarr/out/transmission.json" ]] && ok "Transmission still fetched" \
  || bad "Transmission still fetched" "transmission.json missing"

run_inv notx MOCK_FAIL=/rpc
assert_eq "$rc" "2" "a failed Transmission fetch exits 2"
assert_missing "$WORK/case-notx/out/transmission.json" "drops a partial transmission.json"

run_inv skip LIDARR_URL= TRANSMISSION_URL=
assert_eq "$rc" "0" "empty URLs skip the APIs"
assert_contains "$out" "lidarr: skipped" "says Lidarr was skipped"
assert_eq "$(cat "$WORK/case-skip/log/argv" 2>/dev/null)" "" "skipped APIs make no requests"

# ── extra roots outside MEDIA_ROOT ───────────────────────────────────────────
X="$WORK/elsewhere/old-slsk"
mkdir -p "$X"
ln "$M/library/music/Band/Album (2010)/01.flac" "$X/01.flac"
run_inv extra EXTRA_ROOTS="$X $WORK/absent" LIDARR_URL= TRANSMISSION_URL=
S="$(cat "$WORK/case-extra/out/summary.txt")"
assert_contains "$out" "missing: $WORK/absent" "warns about a missing extra root"
assert_contains "$(cat "$WORK/case-extra/out/files.tsv")" "$X/01.flac" "walks extra roots"
assert_contains "$S" "other:$WORK" "labels extra-root areas"
assert_contains "$S" "inodes shared by downloads and library: 2" "extra roots count as the download side"
rm "$X/01.flac"

# ── unreadable paths ─────────────────────────────────────────────────────────
if [[ "$(id -u)" -ne 0 ]]; then
  mkdir -p "$M/library/music/Locked" && chmod 000 "$M/library/music/Locked"
  run_inv locked LIDARR_URL= TRANSMISSION_URL=
  chmod 755 "$M/library/music/Locked"
  assert_eq "$rc" "2" "unreadable paths exit 2"
  [[ -s "$WORK/case-locked/out/find-errors.txt" ]] && ok "records find errors" \
    || bad "records find errors" "find-errors.txt missing or empty"
  assert_eq "$(tail -n +2 "$WORK/case-locked/out/files.tsv" | wc -l | tr -d ' ')" "6" "still lists readable files"
fi

finish
