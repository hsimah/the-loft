#!/usr/bin/env bash
# llama-swap.sh — llama-swap status, unload and request logs (helarctos)
#
#   loft-ctl -s llama-swap status          loaded models and whether each is busy
#   loft-ctl -s llama-swap busy <model>    exit 0 if the model is processing, 1 if idle
#   loft-ctl -s llama-swap unload [model]  unload one model, or all without a name
#   loft-ctl -s llama-swap logs            tail request logs (Ctrl-C to stop)
#
# The bearer key comes from LLAMA_SWAP_API_KEY in services/sputnik/.env.
# LLAMA_SWAP_URL overrides http://localhost:8080.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
URL="${LLAMA_SWAP_URL:-http://localhost:8080}"
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

[[ "$(hostname)" == helarctos ]] || die "runs on helarctos only"
env_file="${REPO_DIR}/services/sputnik/.env"
[[ -r "$env_file" ]] || die "cannot read ${env_file}"
KEY="$(sed -n 's/^LLAMA_SWAP_API_KEY=//p' "$env_file" | tail -n 1)"
[[ -n "$KEY" ]] || die "LLAMA_SWAP_API_KEY is empty in ${env_file}"

api() { # curl args... path; the header file keeps the key out of argv
  local path="${!#}"
  set -- "${@:1:$#-1}"
  curl -fsS -H @<(printf 'Authorization: Bearer %s\n' "$KEY") "$@" "${URL}${path}"
}

running() { api /running | jq -r '.running[]?.model'; }

is_busy() { # model
  api "/upstream/$1/slots" | jq -e 'any(.[]?; .is_processing == true)' > /dev/null
}

case "${1:-}" in
  status)
    mapfile -t models < <(running)
    [[ ${#models[@]} -gt 0 ]] || { echo "no models loaded"; exit 0; }
    for m in "${models[@]}"; do
      if is_busy "$m"; then printf '%s\tbusy\n' "$m"; else printf '%s\tidle\n' "$m"; fi
    done
    ;;
  busy)
    [[ -n "${2:-}" ]] || die "usage: ${0##*/} busy <model>"
    is_busy "$2"
    ;;
  unload)
    if [[ -n "${2:-}" ]]; then
      api -X POST "/api/models/unload/$2" > /dev/null
    else
      api /unload > /dev/null
    fi
    ;;
  logs)
    api -N /logs/stream
    ;;
  *)
    die "usage: ${0##*/} status | busy <model> | unload [model] | logs"
    ;;
esac
