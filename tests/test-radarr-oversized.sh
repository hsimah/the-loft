#!/usr/bin/env bash
# test-radarr-oversized.sh — run the oversized-movie cleanup against mocked
# Radarr and Transmission APIs: selection, torrent matching, dry run, apply,
# packs and failure handling. No network.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="${ROOT}/control-plane/scripts/radarr-oversized.sh"
source "${ROOT}/tests/lib/assert.sh"
require jq

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
MOCK_BIN="$WORK/bin"
mkdir -p "$MOCK_BIN"
G=1073741824

# Movies 1-4 are oversized: 1 matched by history, 2 by size, 3 in a pack,
# 4 has no torrent and is unmonitored. 5 is small; 6 has no file.
cat > "$WORK/movies.json" <<EOF
[
 {"id":1,"title":"Alpha","year":2001,"monitored":true,"hasFile":true,"movieFile":{"id":11,"size":$((30*G)),"quality":{"quality":{"name":"Remux-2160p"}}}},
 {"id":2,"title":"Bravo","year":2002,"monitored":true,"hasFile":true,"movieFile":{"id":12,"size":$((25*G)),"quality":{"quality":{"name":"Remux-1080p"}}}},
 {"id":3,"title":"Charlie","year":2003,"monitored":true,"hasFile":true,"movieFile":{"id":13,"size":$((22*G)),"quality":{"quality":{"name":"Remux-1080p"}}}},
 {"id":4,"title":"Delta","year":2004,"monitored":false,"hasFile":true,"movieFile":{"id":14,"size":$((21*G)),"quality":{"quality":{"name":"Bluray-1080p"}}}},
 {"id":5,"title":"Echo","year":2005,"monitored":true,"hasFile":true,"movieFile":{"id":15,"size":$((5*G)),"quality":{"quality":{"name":"Bluray-1080p"}}}},
 {"id":6,"title":"Foxtrot","year":2006,"monitored":true,"hasFile":false}
]
EOF
cat > "$WORK/torrents.json" <<EOF
{"arguments":{"torrents":[
 {"hashString":"aaa","name":"Alpha.Remux","downloadDir":"/downloads/complete/radarr","totalSize":$((30*G)),"files":[{"length":$((30*G))}]},
 {"hashString":"bbb","name":"Bravo.Remux","downloadDir":"/downloads/complete/radarr","totalSize":$((25*G)),"files":[{"length":$((25*G))},{"length":100}]},
 {"hashString":"ccc","name":"Charlie.Pack","downloadDir":"/downloads/complete/radarr","totalSize":$((44*G)),"files":[{"length":$((22*G))},{"length":$((22*G))}]},
  {"hashString":"zzz","name":"Alpha.1080p","downloadDir":"/downloads/complete/radarr","totalSize":$((8*G)),"files":[{"length":$((8*G))}]},
 {"hashString":"eee","name":"Echo","downloadDir":"/downloads/complete/radarr","totalSize":$((5*G)),"files":[{"length":$((5*G))}]}
]},"result":"success"}
EOF

mock curl '
url="${@: -1}" method=GET body=""
prev=""
for a in "$@"; do
  [[ "$prev" == -X ]] && method="$a"
  [[ "$prev" == -d ]] && body="$a"
  [[ "$a" == @* ]] && cat "${a#@}" >> "$MOCK_LOG/headers"
  prev="$a"
done
printf "%s\n" "$*" >> "$MOCK_LOG/argv"
case "$url" in
  */rpc)
    if [[ " $* " == *" -D "* ]]; then printf "HTTP/1.1 409\r\nX-Transmission-Session-Id: s1\r\n\r\n"; exit 0; fi
    case "$body" in
      *torrent-get*) cat "$MOCK_DATA/torrents.json" ;;
      *torrent-remove*)
        printf "%s\n" "$body" >> "$MOCK_LOG/removed"
        [[ -n "${MOCK_TX_FAIL:-}" && "$body" == *"$MOCK_TX_FAIL"* ]] \
          && echo "{\"result\":\"permission denied\"}" || echo "{\"result\":\"success\"}" ;;
    esac ;;
  */api/v3/config/mediamanagement) echo "{\"recycleBin\":\"${MOCK_BIN_DIR:-}\"}" ;;
  */api/v3/movie) cat "$MOCK_DATA/movies.json" ;;
  */api/v3/movie/*) jq ".[] | select(.id == ${url##*/})" "$MOCK_DATA/movies.json" ;;
  *history/movie\?movieId=1) echo "[{\"downloadId\":\"AAA\"},{\"downloadId\":\"AAA\"},{\"downloadId\":\"ZZZ\"},{}]" ;;
  *history/movie\?movieId=3) echo "[{\"downloadId\":\"CCC\"}]" ;;
  *history/movie*) echo "[]" ;;
  */api/v3/moviefile/*) [[ "$method" == DELETE ]] && echo "${url##*/}" >> "$MOCK_LOG/deleted"; echo "{}" ;;
  *) exit 7 ;;
esac'

run_ro() { # case-name [args...]; output in $out, status in $rc
  local d="$WORK/case-$1"; shift
  mkdir -p "$d"
  out="$(env PATH="$MOCK_BIN:$PATH" MOCK_LOG="$d" MOCK_DATA="$WORK" RADARR_API_KEY=rkey \
    RADARR_URL=http://radarr.test TRANSMISSION_URL=http://tx.test/transmission/rpc \
    ${ENVS:-} bash "$SCRIPT" "$@" 2>&1)"
  rc=$?
}
log() { cat "$WORK/case-$1/$2" 2>/dev/null || true; }

# ── dry run ──────────────────────────────────────────────────────────────────
run_ro dry
assert_eq "$rc" "0" "dry run exits 0"
assert_contains "$out" "4 movies over 20 GB (dry run" "selects only oversized movies with files"
assert_absent "$out" "Echo" "leaves small movies out"
assert_contains "$out" "history  Alpha (2001)" "matches by history download id"
assert_contains "$out" "size     Bravo (2002)" "falls back to an exact size match"
assert_contains "$out" "older grab kept: Alpha.1080p (8 GB)" "lists an older grab of the same movie"
assert_contains "$out" "pack, left alone: Charlie.Pack" "leaves packs alone"
assert_contains "$out" "none     Delta (2004)" "reports movies with no torrent"
assert_contains "$out" "would free: 0.1 TB, 1 packs left for review" "totals the plan"
assert_eq "$(log dry deleted)$(log dry removed)" "" "dry run changes nothing"
assert_absent "$(log dry argv)" "rkey" "keeps the API key out of argv"
assert_contains "$(log dry headers)" "X-Api-Key: rkey" "sends the API key as a header"
first="$(grep -m1 'GB  ' <<< "$out")"
assert_contains "$first" "Alpha" "orders by size, largest first"

# ── apply ────────────────────────────────────────────────────────────────────
run_ro apply --apply
assert_eq "$rc" "0" "apply exits 0"
assert_eq "$(log apply deleted | sort | tr '\n' ' ')" "11 12 13 14 " "deletes every oversized movie file"
removed="$(log apply removed)"
assert_contains "$removed" '"ids":["aaa"]' "removes the history-matched torrent"
assert_contains "$removed" '"ids":["bbb"]' "removes the size-matched torrent"
assert_contains "$removed" '"delete-local-data":true' "removes torrent data too"
assert_absent "$removed" "ccc" "keeps the pack torrent"
assert_absent "$removed" "eee" "keeps unrelated torrents"
assert_absent "$removed" "zzz" "keeps the older grab"
assert_contains "$out" "Delta (2004) is unmonitored" "warns about unmonitored movies"
assert_contains "$out" "4 deleted, 0 failed" "reports the result"

# ── limit ────────────────────────────────────────────────────────────────────
run_ro limit --apply --limit 1
assert_eq "$(log limit deleted)" "11" "--limit acts on the largest only"
run_ro badlimit --limit 0
assert_fails "$rc" "rejects --limit 0"

# ── failures keep the movie file ─────────────────────────────────────────────
ENVS="MOCK_TX_FAIL=bbb" run_ro txfail --apply
assert_eq "$rc" "1" "a failed torrent removal exits 1"
assert_contains "$out" "Bravo (2002): torrent-remove: permission denied" "reports the RPC error"
assert_absent "$(log txfail deleted)" "12" "keeps the file when its torrent stays"
assert_contains "$out" "3 deleted, 1 failed" "counts the failure"

# ── recycle bin ──────────────────────────────────────────────────────────────
ENVS="MOCK_BIN_DIR=/movies/.bin" run_ro recycle
assert_contains "$out" "recycle bin is /movies/.bin" "warns when deletes go to a recycle bin"

finish
