#!/usr/bin/env bash
# artechive.sh — rebuild artechive's host layout, and check its health
# Requires: root
#
#   loft-ctl -s artechive prep [tag]  clone /srv/artechive or check out [tag] there, then create
#                                     deploy/.env, /opt/artechive, the voyagr deploy key,
#                                     known_hosts and the intake database folder where missing
#   loft-ctl -s artechive status      containers, site and intake /healthz, the intake route,
#                                     token auth, and whether the live voyagr commit is main's head
#
# Artechive's containers are defined in its own repository; this never starts
# or stops them, never overwrites deploy/.env or a key, and never prints a
# secret. Paths come from deploy/.env. docs/services/artechive.md
set -euo pipefail

DIR="${ARTECHIVE_DIR:-/srv/artechive}"
REPO="${ARTECHIVE_REPO:-ssh://git@kennl.loft.hsimah.com:2222/hsimah-services/artechive.git}"
URL="${ARTECHIVE_URL:-https://artefacts.loft.hsimah.com}"
OWNER="${ARTECHIVE_OWNER:-1003:1003}" # littledog:pack-member, the containers' uid:gid
ENV_FILE="${DIR}/deploy/.env"

die() { printf 'error: %s\n' "$*" >&2; exit 1; }
note() { printf '  %s\n' "$*"; }

env_value() { # key — last value in deploy/.env, else in .env.example
  local f
  for f in "$ENV_FILE" "${DIR}/deploy/.env.example"; do
    [[ -r "$f" ]] && grep -q "^$1=" "$f" && { sed -n "s/^$1=//p" "$f" | tail -n 1; return; }
  done
  return 0
}

# Network git runs as the checkout's owner, whose SSH key reaches kennl; sudo
# drops the agent, and root usually has no key there.
as_owner() { # command...
  local u
  u="$(stat -c %U "$DIR")"
  if [[ "$u" == "$(id -un)" ]]; then "$@"; else sudo -H -u "$u" "$@"; fi
}
g() { as_owner git -c safe.directory="$DIR" -C "$DIR" "$@"; }

prep() { # [tag]
  local tag="${1:-}" key kh db data host port pub missing empty v

  if [[ ! -d "${DIR}/.git" ]]; then
    [[ -n "$tag" ]] || die "no checkout at ${DIR}; give the release tag to clone"
    [[ ! -e "$DIR" || -z "$(ls -A "$DIR")" ]] || die "${DIR} exists and is not a git checkout"
    install -d -o "${SUDO_USER:-$(id -un)}" "$DIR"
    as_owner git clone --quiet "$REPO" "$DIR"
  elif [[ -n "$tag" ]]; then
    g fetch --quiet --tags origin
  fi
  if [[ -n "$tag" ]]; then
    [[ -z "$(g status --porcelain --untracked-files=no)" ]] \
      || die "${DIR} has local changes; commit or discard them first"
    g -c advice.detachedHead=false checkout --quiet "refs/tags/${tag}"
  fi
  echo "checkout: ${DIR} at $(g describe --tags --always)"

  if [[ -e "$ENV_FILE" ]]; then
    echo "env:      ${ENV_FILE} kept"
  else
    install -m 600 -o "$(stat -c %U "$DIR")" "${DIR}/deploy/.env.example" "$ENV_FILE"
    echo "env:      ${ENV_FILE} created from .env.example"
  fi
  # Keys a new tag added, and compose's required (${NAME?}) values left empty.
  missing="$(comm -23 <(sed -nE 's/^([A-Z_]+)=.*/\1/p' "${DIR}/deploy/.env.example" | sort -u) \
    <(sed -nE 's/^([A-Z_]+)=.*/\1/p' "$ENV_FILE" | sort -u) | xargs)"
  [[ -z "$missing" ]] || note "add from .env.example: ${missing}"
  empty=""
  for v in $(grep -oE '\$\{[A-Z_]+\?\}' "${DIR}/deploy/compose.yaml" | tr -d '${?}' | sort -u); do
    [[ -n "$(env_value "$v")" ]] || empty+=" $v"
  done
  [[ -z "$empty" ]] || note "fill in:${empty}"

  key="$(env_value VOYAGR_DEPLOY_KEY)"
  kh="$(env_value VOYAGR_KNOWN_HOSTS)"
  db="$(env_value INTAKE_DB_DIR)"
  [[ -n "$key" && -n "$kh" && -n "$db" ]] \
    || die "VOYAGR_DEPLOY_KEY, VOYAGR_KNOWN_HOSTS and INTAKE_DB_DIR must be set in ${ENV_FILE}"

  # /opt/artechive: what the service reads and writes, all littledog's.
  data="$(dirname "$db")"
  [[ -d "$data" ]] || install -d -m 755 -o "${OWNER%:*}" -g "${OWNER#*:}" "$data"
  [[ -d "$(dirname "$key")" ]] || install -d -m 700 -o "${OWNER%:*}" -g "${OWNER#*:}" "$(dirname "$key")"
  if [[ -e "$key" ]]; then
    echo "key:      ${key} kept"
  else
    ssh-keygen -q -t ed25519 -N '' -C artechive-sync -f "$key"
    echo "key:      ${key} created"
    pub="${key}.pub"
  fi
  chown "$OWNER" "$key"
  chmod 600 "$key"
  [[ ! -e "${key}.pub" ]] || chown "$OWNER" "${key}.pub"

  if [[ -s "$kh" ]]; then
    echo "hosts:    ${kh} kept"
  else
    host="$(sed -nE 's#^ssh://([^@/]+@)?([^:/]+).*#\2#p' <<< "$(env_value VOYAGR_REPO)")"
    port="$(sed -nE 's#^ssh://[^/]*:([0-9]+)/.*#\1#p' <<< "$(env_value VOYAGR_REPO)")"
    [[ -n "$host" ]] || die "cannot read a host from VOYAGR_REPO"
    ssh-keyscan -q -p "${port:-22}" "$host" > "${kh}.new"
    [[ -s "${kh}.new" ]] || { rm -f "${kh}.new"; die "ssh-keyscan returned nothing for ${host}:${port:-22}"; }
    install -m 644 -o "${OWNER%:*}" -g "${OWNER#*:}" "${kh}.new" "$kh"
    rm -f "${kh}.new"
    echo "hosts:    ${kh} written for ${host}:${port:-22}"
  fi

  install -d -m 700 -o "${OWNER%:*}" -g "${OWNER#*:}" "$db"
  echo "db:       ${db}"

  if [[ -n "${pub:-}" ]]; then
    echo
    echo "New deploy key; add it to voyagr (Settings → Deploy keys) as read-only:"
    cat "$pub"
  fi
  echo
  echo "Start or update: sudo docker compose -f ${DIR}/deploy/compose.yaml up -d --build"
}

FAILED=0
ok()   { printf '  OK    %-22s %s\n' "$1" "$2"; }
warn() { printf '  WARN  %-22s %s\n' "$1" "$2"; }
fail() { printf '  FAIL  %-22s %s\n' "$1" "$2"; FAILED=1; }

status() {
  local c state body code live head key kh repo branch

  for c in artechive artechive-intake artechive-sync; do
    state="$(docker inspect -f '{{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{end}}' "$c" 2>/dev/null)" \
      || { fail "$c" "no such container"; continue; }
    state="${state% }"
    case "$state" in
      running|"running healthy") ok "$c" "$state" ;;
      "running starting") warn "$c" "$state" ;;
      *) fail "$c" "$state" ;;
    esac
  done

  body="$(curl -fsS --max-time 10 "${URL}/healthz" 2>&1)" || true
  if [[ "$body" == ok ]]; then ok "site /healthz" "${URL}/healthz"
  else fail "site /healthz" "${body:-no answer}"; fi

  # The path Caddy takes: mushr to intake over loft-proxy.
  if body="$(docker exec mushr wget -qO- -T 5 http://artechive-intake:3000/healthz 2>&1)"; then
    ok "intake /healthz" "artechive-intake:3000 from mushr"
  else
    fail "intake /healthz" "${body:-no answer}"
  fi

  # /api/rules is public by design: Markdown proves /api/* reaches intake
  # (nginx would 404). Any other /api route must want a token.
  code="$(curl -s -o /dev/null --max-time 10 -w '%{http_code} %{content_type}' "${URL}/api/rules")" || true
  if [[ "$code" == "200 text/markdown"* ]]; then ok "intake route" "${URL}/api/rules"
  else fail "intake route" "${URL}/api/rules answered ${code:-nothing} (expected 200 text/markdown)"; fi
  code="$(curl -s -o /dev/null --max-time 10 -w '%{http_code}' "${URL}/api/artefacts")" || true
  if [[ "$code" == 401 ]]; then ok "intake auth" "${URL}/api/artefacts wants a token"
  else fail "intake auth" "${URL}/api/artefacts answered ${code:-nothing} without a token (expected 401)"; fi

  body="$(curl -fsS --max-time 10 "${URL}/status.json" 2>/dev/null)" || true
  live="$(jq -r '.id // empty' <<< "$body" 2>/dev/null)" || true
  [[ -n "$live" ]] || { fail "voyagr commit" "no status.json at ${URL}"; return; }
  key="$(env_value VOYAGR_DEPLOY_KEY)"; kh="$(env_value VOYAGR_KNOWN_HOSTS)"
  repo="$(env_value VOYAGR_REPO)"; branch="$(env_value VOYAGR_BRANCH)"
  head="$(GIT_SSH_COMMAND="ssh -i ${key} -o IdentitiesOnly=yes -o BatchMode=yes -o UserKnownHostsFile=${kh}" \
    git ls-remote "$repo" "refs/heads/${branch:-main}" 2>/dev/null | cut -c1-${#live})" || head=""
  if [[ -z "$head" ]]; then
    warn "voyagr commit" "live ${live}; could not read ${branch:-main} with the deploy key"
  elif [[ "$head" == "$live" ]]; then
    ok "voyagr commit" "${live}, published $(jq -r '.published_at' <<< "$body")"
  else
    warn "voyagr commit" "live ${live}, ${branch:-main} is ${head}: not synced yet, or held back (docker logs artechive-sync)"
  fi
}

case "${1:-}" in
  prep) shift; prep "$@" ;;
  status) status; exit "$FAILED" ;;
  *) die "usage: ${0##*/} prep [tag] | status" ;;
esac
