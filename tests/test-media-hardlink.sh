#!/usr/bin/env bash
# test-media-hardlink.sh — run the download/library hardlinker against a
# fixture tree: pairing by unique size, cmp before linking, skips, dry run,
# --limit, reruns and failure handling.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="${ROOT}/control-plane/scripts/media-hardlink.sh"
source "${ROOT}/tests/lib/assert.sh"
require find cmp head

WORK="$(mktemp -d)"
trap 'chmod -R u+rwx "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT
MiB=1048576

rnd() { head -c "$2" /dev/urandom > "$1"; } # path bytes

build() { # root; one case per pair, sizes distinct unless the case needs a clash
  local M="$1" d l
  d="$M/downloads/complete"; l="$M/library"
  mkdir -p "$d/radarr/Alpha" "$d/radarr/Delta" "$d/radarr/Golf" "$d/radarr/Charlie" \
    "$d/sonarr/Show S01" "$d/sonarr/Echo1" "$d/sonarr/Echo2" "$d/audiobooks/Book" \
    "$d/lidarr/Band" "$l/movies/Alpha (2001)" "$l/movies/Delta (2004)" \
    "$l/movies/Golf (2007)" "$l/movies/Charlie (2003)" "$l/movies/Foxtrot (2006)" \
    "$l/tv/Show/Season 01" "$l/tv/Echo/Season 01" "$l/audiobooks/Author/Book" \
    "$l/music/Band/Album" "$M/elsewhere"
  # Alpha: plain copy, the largest pair.
  rnd "$d/radarr/Alpha/alpha.mkv" $((2 * MiB + 9))
  cp "$d/radarr/Alpha/alpha.mkv" "$l/movies/Alpha (2001)/Alpha (2001).mkv"
  # Show: copy with spaces in the names.
  rnd "$d/sonarr/Show S01/show s01e01.mkv" $((2 * MiB + 8))
  cp "$d/sonarr/Show S01/show s01e01.mkv" "$l/tv/Show/Season 01/Show - S01E01.mkv"
  # Book: audiobook copy.
  rnd "$d/audiobooks/Book/book.m4b" $((2 * MiB + 7))
  cp "$d/audiobooks/Book/book.m4b" "$l/audiobooks/Author/Book/book.m4b"
  # Golf: copy whose library file has another link outside the library.
  rnd "$d/radarr/Golf/golf.mkv" $((2 * MiB + 6))
  cp "$d/radarr/Golf/golf.mkv" "$l/movies/Golf (2007)/Golf (2007).mkv"
  ln "$l/movies/Golf (2007)/Golf (2007).mkv" "$M/elsewhere/golf.mkv"
  # Echo: two downloads share the library file's size.
  rnd "$d/sonarr/Echo1/e.mkv" $((2 * MiB + 5))
  rnd "$d/sonarr/Echo2/e.mkv" $((2 * MiB + 5))
  cp "$d/sonarr/Echo1/e.mkv" "$l/tv/Echo/Season 01/Echo - S01E01.mkv"
  # Delta: same size, different bytes.
  rnd "$d/radarr/Delta/delta.mkv" $((2 * MiB + 4))
  rnd "$l/movies/Delta (2004)/Delta (2004).mkv" $((2 * MiB + 4))
  # Charlie: already linked.
  rnd "$d/radarr/Charlie/charlie.mkv" $((2 * MiB + 3))
  ln "$d/radarr/Charlie/charlie.mkv" "$l/movies/Charlie (2003)/Charlie (2003).mkv"
  # Foxtrot: tiny file pair, under MIN_MB.
  rnd "$d/radarr/Alpha/foxtrot.srt" 100
  cp "$d/radarr/Alpha/foxtrot.srt" "$l/movies/Foxtrot (2006)/Foxtrot (2006).srt"
  # Music is never paired.
  rnd "$d/lidarr/Band/01.flac" $((2 * MiB + 2))
  cp "$d/lidarr/Band/01.flac" "$l/music/Band/Album/01.flac"
}

run_hl() { # root [args...]; output in $out, status in $rc
  local M="$1"; shift
  out="$(MEDIA_ROOT="$M" MIN_MB=1 bash "$SCRIPT" "$@" 2>&1)"
  rc=$?
}
ino() { stat -c %i "$1"; }
same() { [[ "$(ino "$1")" == "$(ino "$2")" ]]; }

# ── dry run ──────────────────────────────────────────────────────────────────
M="$WORK/dry"; build "$M"
before="$(find "$M" -type f -printf '%i %p\n' | sort)"
run_hl "$M"
assert_eq "$rc" "0" "dry run exits 0"
assert_contains "$out" "5 pairs to link (dry run" "pairs unique sizes in video and audiobooks"
assert_contains "$out" "Alpha (2001).mkv" "lists a plain copy"
assert_contains "$out" "Show - S01E01.mkv" "handles spaces in names"
assert_contains "$out" "Delta (2004).mkv" "lists same-size pairs before cmp"
assert_absent "$out" "Foxtrot" "ignores files under MIN_MB"
assert_absent "$out" "01.flac" "never pairs music"
assert_contains "$out" "ambiguous size $((2 * MiB + 5))" "reports a shared size"
assert_contains "$out" "1 already linked, 1 ambiguous" "counts linked and ambiguous"
assert_contains "$out" "1 library files had other links" "flags library files with other links"
assert_contains "$out" "would free: 0.0 GB" "totals the plan"
assert_eq "$(find "$M" -type f -printf '%i %p\n' | sort)" "$before" "dry run changes nothing"
first="$(grep -m1 'GB  ' <<< "$out")"
assert_contains "$first" "Alpha" "largest pair first"

# ── apply ────────────────────────────────────────────────────────────────────
M="$WORK/apply"; build "$M"
d="$M/downloads/complete"; l="$M/library"
sum_before="$(cksum < "$l/movies/Alpha (2001)/Alpha (2001).mkv")"
delta_before="$(cksum < "$l/movies/Delta (2004)/Delta (2004).mkv")"
run_hl "$M" --apply
assert_eq "$rc" "0" "apply exits 0"
same "$d/radarr/Alpha/alpha.mkv" "$l/movies/Alpha (2001)/Alpha (2001).mkv" \
  && ok "links a movie copy" || bad "links a movie copy" "inodes differ"
same "$d/sonarr/Show S01/show s01e01.mkv" "$l/tv/Show/Season 01/Show - S01E01.mkv" \
  && ok "links a TV copy" || bad "links a TV copy" "inodes differ"
same "$d/audiobooks/Book/book.m4b" "$l/audiobooks/Author/Book/book.m4b" \
  && ok "links an audiobook copy" || bad "links an audiobook copy" "inodes differ"
same "$d/radarr/Golf/golf.mkv" "$l/movies/Golf (2007)/Golf (2007).mkv" \
  && ok "links a library file that had other links" || bad "links a library file that had other links" "inodes differ"
assert_eq "$(cksum < "$l/movies/Alpha (2001)/Alpha (2001).mkv")" "$sum_before" "library content unchanged"
assert_eq "$(cksum < "$l/movies/Delta (2004)/Delta (2004).mkv")" "$delta_before" "keeps a pair that differs"
same "$d/radarr/Delta/delta.mkv" "$l/movies/Delta (2004)/Delta (2004).mkv" \
  && bad "does not link a pair that differs" "linked" || ok "does not link a pair that differs"
same "$d/sonarr/Echo1/e.mkv" "$l/tv/Echo/Season 01/Echo - S01E01.mkv" \
  && bad "leaves ambiguous sizes alone" "linked" || ok "leaves ambiguous sizes alone"
same "$d/lidarr/Band/01.flac" "$l/music/Band/Album/01.flac" \
  && bad "leaves music alone" "linked" || ok "leaves music alone"
assert_contains "$out" "library/movies/Delta (2004)/Delta (2004).mkv: differs, kept" "reports the differing pair"
assert_contains "$out" "library/movies/Alpha (2001)/Alpha (2001).mkv: linked" "names each linked file"
assert_contains "$out" "4 linked, 1 differ, 0 failed" "reports the result"
assert_eq "$(find "$M" -name '*.loft-link' | wc -l | tr -d ' ')" "0" "leaves no temp links"

run_hl "$M" --apply
assert_contains "$out" "1 pairs to link" "a rerun only retries the differing pair"
assert_contains "$out" "5 already linked" "a rerun counts the new links"

# ── limit ────────────────────────────────────────────────────────────────────
M="$WORK/limit"; build "$M"
run_hl "$M" --apply --limit 1
assert_contains "$out" "1 linked" "--limit links one pair"
same "$M/downloads/complete/radarr/Alpha/alpha.mkv" "$M/library/movies/Alpha (2001)/Alpha (2001).mkv" \
  && ok "--limit takes the largest" || bad "--limit takes the largest" "Alpha not linked"
run_hl "$M" --limit 0
assert_fails "$rc" "rejects --limit 0"

# ── failure ──────────────────────────────────────────────────────────────────
if [[ "$(id -u)" -ne 0 ]]; then
  M="$WORK/fail"; build "$M"
  chmod 555 "$M/library/movies/Alpha (2001)"
  run_hl "$M" --apply --limit 1
  chmod 755 "$M/library/movies/Alpha (2001)"
  assert_eq "$rc" "1" "a failed link exits 1"
  assert_contains "$out" "failed: library/movies/Alpha (2001)/Alpha (2001).mkv" "reports the failure"
  [[ -f "$M/library/movies/Alpha (2001)/Alpha (2001).mkv" ]] && ok "keeps the library file on failure" \
    || bad "keeps the library file on failure" "missing"
fi

finish
