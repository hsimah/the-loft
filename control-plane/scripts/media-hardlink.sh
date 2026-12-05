#!/usr/bin/env bash
# media-hardlink.sh — relink library copies of downloads as hardlinks
# Requires: root
# Replaces library copies of downloaded video with hardlinks to the download,
# so a seeding torrent and its library file share one inode.
# Pairs are a download and a library file of the same size, unique on both
# sides, per app: complete/radarr ↔ library/movies, complete/sonarr ↔
# library/tv, complete/audiobooks ↔ library/audiobooks. Music is left out:
# music downloads are deleted after import, not linked.
#
#   loft-ctl -s media-hardlink [--apply] [--limit N]
#
# Without --apply it lists the pairs and the space linking would free. With
# --apply each pair is compared byte for byte (cmp) and, only if identical,
# the library path is renamed onto a new link to the download; the library's
# old inode is then freed. Pairs that differ, sizes shared by several files,
# and pairs already linked are left alone and counted. Reruns skip what is
# done. --apply reads both files of every pair, so a full run takes hours:
# run it in tmux under nice and best-effort ionice (idle class starves behind
# seeding).
#
# Env: MEDIA_ROOT (/mammoth/media), MIN_MB (50; smaller files are ignored).
set -euo pipefail

: "${MEDIA_ROOT:=/mammoth/media}"
: "${MIN_MB:=50}"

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
[[ "$MIN_MB" =~ ^[0-9]+$ ]] || die "MIN_MB must be a whole number"

gb() { awk -v b="$1" 'BEGIN { printf "%.1f", b / 2^30 }'; }

pairs=() linked=0 ambiguous=0
pair_app() { # download-dir library-dir; appends "size<TAB>nlink<TAB>dl<TAB>lib" to pairs
  local dldir="$MEDIA_ROOT/downloads/complete/$1" libdir="$MEDIA_ROOT/library/$2"
  local size ino nlink path
  local -A dn=() dp=() di=() lc=() lp=() li=() lnk=()
  [[ -d "$dldir" && -d "$libdir" ]] || { warn "skipping $1 ↔ $2: missing directory"; return 0; }
  while IFS=$'\t' read -r -d '' size ino path; do
    dn[$size]=$(( ${dn[$size]:-0} + 1 )); dp[$size]="$path"; di[$size]="$ino"
  done < <(find "$dldir" -type f -size +"${MIN_MB}"M -printf '%s\t%i\t%p\0')
  while IFS=$'\t' read -r -d '' size ino nlink path; do
    lc[$size]=$(( ${lc[$size]:-0} + 1 )); lp[$size]="$path"; li[$size]="$ino"; lnk[$size]="$nlink"
  done < <(find "$libdir" -type f -size +"${MIN_MB}"M -printf '%s\t%i\t%n\t%p\0')
  for size in "${!lp[@]}"; do
    [[ -n "${dp[$size]:-}" ]] || continue
    if [[ "${dn[$size]}" -gt 1 || "${lc[$size]}" -gt 1 ]]; then
      ambiguous=$((ambiguous + 1)); printf 'ambiguous size %s: %s\n' "$size" "${lp[$size]}"; continue
    fi
    if [[ "${di[$size]}" == "${li[$size]}" ]]; then linked=$((linked + 1)); continue; fi
    pairs+=("${size}"$'\t'"${lnk[$size]}"$'\t'"${dp[$size]}"$'\t'"${lp[$size]}")
  done
}

pair_app radarr movies
pair_app sonarr tv
pair_app audiobooks audiobooks

mapfile -t pairs < <(printf '%s\n' "${pairs[@]}" | grep -v '^$' | sort -t $'\t' -k1,1nr || true)
[[ "$limit" -eq 0 || ${#pairs[@]} -le "$limit" ]] || pairs=("${pairs[@]:0:$limit}")

printf '%s pairs to link%s\n\n' "${#pairs[@]}" "$([[ $apply -eq 1 ]] || echo ' (dry run; --apply to act)')"
freed=0 done_n=0 differ=0 failed=0 shared=0
for p in "${pairs[@]}"; do
  IFS=$'\t' read -r size nlink dl lib <<< "$p"
  rel="${lib#"$MEDIA_ROOT"/}"
  if [[ $apply -eq 0 ]]; then
    printf '%7s GB  %s\n' "$(gb "$size")" "$rel"
    if [[ "$nlink" -eq 1 ]]; then freed=$((freed + size)); else shared=$((shared + 1)); fi
    continue
  fi
  # Name the file before cmp, which reads both copies and can take minutes.
  printf '%7s GB  %s: ' "$(gb "$size")" "$rel"
  if ! cmp -s -- "$dl" "$lib"; then
    differ=$((differ + 1)); printf 'differs, kept\n'; continue
  fi
  tmp="$(dirname "$lib")/.$(basename "$lib").loft-link"
  if ln -f -- "$dl" "$tmp" && mv -f -- "$tmp" "$lib"; then
    done_n=$((done_n + 1))
    if [[ "$nlink" -eq 1 ]]; then freed=$((freed + size)); else shared=$((shared + 1)); fi
    printf 'linked\n'
  else
    rm -f -- "$tmp"; failed=$((failed + 1)); printf 'FAILED\n'; warn "failed: $rel"
  fi
done

printf '\n%s: %s GB' "$([[ $apply -eq 1 ]] && echo freed || echo 'would free')" "$(gb "$freed")"
[[ $apply -eq 0 ]] || printf ', %s linked, %s differ, %s failed' "$done_n" "$differ" "$failed"
printf '; %s already linked, %s ambiguous' "$linked" "$ambiguous"
[[ $shared -eq 0 ]] || printf ', %s library files had other links (nothing freed)' "$shared"
printf '\n'
[[ $failed -eq 0 ]]
