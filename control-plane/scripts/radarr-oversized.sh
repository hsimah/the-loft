#!/usr/bin/env bash
# radarr-oversized.sh — delete Radarr movies over 20 GB and their torrents
# Finds Radarr movie files over OVERSIZE_GB and, with --apply, deletes each
# file and its Transmission torrent (with local data), so the movie can be
# grabbed again at a smaller quality. The movie record stays
# in Radarr; nothing is searched. Without --apply it only prints the plan.
#
#   loft-ctl -s radarr-oversized [--apply] [--limit N]
#
# The torrent removed is the one holding a file of the movie file's exact size:
# among the grabs in Radarr's history, else any radarr torrent. Other grabs in
# the history (usually a smaller release Radarr later upgraded from) are kept
# and listed, for a manual import instead of a new download. A torrent with
# more than one file over 1 GiB (a pack) is left alone and reported. --limit N
# acts on only the N largest movies, for a trial run.
#
# Env: OVERSIZE_GB (20), RADARR_URL, RADARR_API_KEY (else read from
# RADARR_CONFIG, with sudo if needed), TRANSMISSION_URL, TRANSMISSION_AUTH
# (user:pass, if RPC auth is on).
set -euo pipefail

: "${OVERSIZE_GB:=20}"
: "${RADARR_URL:=https://radarr.loft.hsimah.com}"
: "${RADARR_CONFIG:=/opt/radarr/config.xml}"
: "${TRANSMISSION_URL:=http://localhost:9091/transmission/rpc}"

die() { printf 'error: %s\n' "$*" >&2; exit 1; }
warn() { printf 'warn: %s\n' "$*" >&2; }
usage="usage: ${0##*/} [--apply] [--limit N]"
apply=0 limit=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --apply) apply=1 ;;
    --limit) [[ "${2:-}" =~ ^[1-9][0-9]*$ ]] || die "$usage"; limit="$2"; shift ;;
    *) die "$usage" ;;
  esac
  shift
done
[[ "$OVERSIZE_GB" =~ ^[0-9]+$ ]] || die "OVERSIZE_GB must be a whole number"
for c in jq curl; do command -v "$c" > /dev/null || die "$c is not installed"; done

if [[ -z "${RADARR_API_KEY:-}" ]]; then
  read_cfg=(sed); [[ -r "$RADARR_CONFIG" ]] || read_cfg=(sudo sed)
  RADARR_API_KEY="$("${read_cfg[@]}" -n 's:.*<ApiKey>\(.*\)</ApiKey>.*:\1:p' "$RADARR_CONFIG")"
fi
[[ -n "$RADARR_API_KEY" ]] || die "no Radarr API key"

radarr() { # method path; the header file keeps the key out of argv
  curl -fsS --max-time 120 -X "$1" -H @<(printf 'X-Api-Key: %s\n' "$RADARR_API_KEY") \
    -H 'Accept: application/json' "${RADARR_URL}/api/v3/$2"
}

tcurl() { # curl, with Transmission credentials via -K so they stay out of argv
  if [[ -n "${TRANSMISSION_AUTH:-}" ]]; then
    curl -K <(printf 'user = "%s"\n' "$TRANSMISSION_AUTH") "$@"
  else
    curl "$@"
  fi
}
# RPC answers the first request 409 with the session id to send back.
sid="$(tcurl -sS --max-time 30 -o /dev/null -D - "$TRANSMISSION_URL" \
  | tr -d '\r' | sed -n 's/^[Xx]-[Tt]ransmission-[Ss]ession-[Ii]d: *//p')"
[[ -n "$sid" ]] || die "no Transmission session id (auth?)"
rpc() { # json-body
  tcurl -fsS --max-time 120 -H "X-Transmission-Session-Id: $sid" -d "$1" "$TRANSMISSION_URL"
}

# ── Plan ─────────────────────────────────────────────────────────────────────
mm="$(radarr GET config/mediamanagement)"
bin="$(jq -r '.recycleBin // ""' <<< "$mm")"
[[ -z "$bin" ]] || warn "Radarr recycle bin is $bin: deleted files land there, not freed, until it is emptied"

movies="$(radarr GET movie | jq -c --argjson lim "$((OVERSIZE_GB * 1024 * 1024 * 1024))" '
  [.[] | select(.hasFile and .movieFile.size > $lim)
   | {id, title, year, monitored, file: .movieFile.id, size: .movieFile.size,
      quality: .movieFile.quality.quality.name}] | sort_by(-.size)')"
[[ "$limit" -eq 0 ]] || movies="$(jq -c --argjson n "$limit" '.[:$n]' <<< "$movies")"
count="$(jq length <<< "$movies")"
torrents="$(rpc '{"method":"torrent-get","arguments":{"fields":["hashString","name","downloadDir","totalSize","files"]}}' \
  | jq -c '.arguments.torrents')"

printf '%s movies over %s GB%s\n\n' "$count" "$OVERSIZE_GB" "$([[ $apply -eq 1 ]] && echo '' || echo ' (dry run; --apply to act)')"
freed=0 done_n=0 failed_n=0 packs=0
while IFS= read -r m; do
  id="$(jq -r .id <<< "$m")"; file="$(jq -r .file <<< "$m")"; size="$(jq -r .size <<< "$m")"
  label="$(jq -r '"\(.title) (\(.year))"' <<< "$m")"
  hashes="$(radarr GET "history/movie?movieId=${id}" | jq -c '[.[] | .downloadId // empty | ascii_downcase] | unique')"
  match="$(jq -c --argjson h "$hashes" --argjson size "$size" '
    def holds: any(.files[]; .length == $size);
    [.[] | select(.hashString | IN($h[]))] as $grabs
    | ($grabs | map(select(holds))) as $own
    | (if ($own | length) > 0 then {method: "history", t: $own}
       else {method: "size", t: [.[] | select((.downloadDir | test("radarr")) and holds)]}
       end)
    | .kept = ($grabs - $own)
    | if (.t | length) == 0 then .method = "none" else . end
    | (.t, .kept) |= map({hash: .hashString, name, totalSize,
                          pack: ([.files[] | select(.length > 1073741824)] | length > 1)})' <<< "$torrents")"
  printf '%7.1f GB  %-14s %-8s %s\n' "$(jq -n "$size / 1073741824")" \
    "$(jq -r .quality <<< "$m")" "$(jq -r .method <<< "$match")" "$label"
  ok=1
  while IFS= read -r t; do
    [[ -n "$t" ]] || continue
    tname="$(jq -r .name <<< "$t")"; hash="$(jq -r .hash <<< "$t")"
    if [[ "$(jq -r .pack <<< "$t")" == true ]]; then
      printf '           pack, left alone: %s\n' "$tname"; packs=$((packs + 1)); continue
    fi
    printf '           torrent: %s\n' "$tname"
    [[ $apply -eq 1 ]] || { freed=$((freed + $(jq -r .totalSize <<< "$t"))); continue; }
    res="$(rpc "$(jq -nc --arg h "$hash" '{method: "torrent-remove", arguments: {ids: [$h], "delete-local-data": true}}')" \
      | jq -r .result)" || res="request failed"
    if [[ "$res" == success ]]; then
      freed=$((freed + $(jq -r .totalSize <<< "$t")))
    else
      warn "$label: torrent-remove: $res"; ok=0
    fi
  done < <(jq -c '.t[]' <<< "$match")
  jq -r '.kept[] | "           older grab kept: \(.name) (\(.totalSize / 1073741824 | floor) GB)"' <<< "$match"
  if [[ $apply -eq 0 ]]; then
    freed=$((freed + size)); continue
  fi
  # Keep the library file if its torrent could not be removed; a rerun retries.
  if [[ $ok -eq 1 ]] && radarr DELETE "moviefile/${file}" > /dev/null; then
    freed=$((freed + size)); done_n=$((done_n + 1))
    [[ "$(radarr GET "movie/${id}" | jq -r .monitored)" == true ]] || warn "$label is unmonitored"
  else
    warn "$label: movie file kept"; failed_n=$((failed_n + 1))
  fi
done < <(jq -c '.[]' <<< "$movies")

printf '\n%s: %.1f TB' "$([[ $apply -eq 1 ]] && echo freed || echo 'would free')" "$(jq -n "$freed / 1099511627776")"
[[ $packs -eq 0 ]] || printf ', %s packs left for review' "$packs"
[[ $apply -eq 0 ]] || printf ', %s deleted, %s failed' "$done_n" "$failed_n"
printf '\n'
[[ $failed_n -eq 0 ]]
