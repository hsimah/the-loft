#!/usr/bin/env bash
# kennl-github-mirrors.sh — make every GitHub push mirror on Forgejo push over
# SSH as soon as commits land (docs/services/kennl.md).
#
#   control-plane/scripts/kennl-github-mirrors.sh [--dry-run] (--all | OWNER/REPO...)
#
# Forgejo cannot switch an existing mirror to SSH, so a mirror that is not
# already SSH with sync-on-commit is replaced: create the SSH mirror (Forgejo
# generates its key), add that public key to the GitHub repository as a
# deploy key with write access, sync, and delete the old mirror only once the
# new one has pushed without error. A failure leaves the old mirror in place.
# The new mirror keeps the old one's interval and branch filter. Safe to re-run:
# a mirror that is already SSH with sync-on-commit only gets its deploy key
# checked.
#
# --all covers every repository the token can see, except pull mirrors and
# archived ones; repositories without a GitHub push mirror are skipped. The
# Forgejo token (Settings → Applications; read/write repository, read
# organization and user; an admin token sees every repository) comes from
# KENNL_TOKEN or a prompt; KENNL_URL overrides the URL. GitHub calls use `gh`,
# signed in as an account that administers the mirrored repositories.
set -euo pipefail
shopt -s inherit_errexit

URL="${KENNL_URL:-https://kennl.loft.hsimah.com}"
KEY_TITLE='kennl push mirror'
die() { printf 'error: %s\n' "$*" >&2; exit 1; }
usage="usage: ${0##*/} [--dry-run] (--all | OWNER/REPO...)"

dry=false
[[ "${1:-}" == --dry-run ]] && { dry=true; shift; }
[[ $# -ge 1 ]] || die "$usage"
all=false
[[ "$1" == --all ]] && { all=true; shift; [[ $# -eq 0 ]] || die "$usage"; }

for cmd in curl jq gh; do command -v "$cmd" > /dev/null || die "$cmd not found"; done
gh auth status > /dev/null 2>&1 || die 'gh is not signed in (gh auth login)'

if [[ -z "${KENNL_TOKEN:-}" ]]; then
  read -rsp 'Forgejo API token: ' KENNL_TOKEN < /dev/tty
  echo >&2
fi

api() { # path [curl args...]; the header file keeps the token out of argv
  local path="$1"; shift
  curl -fsS -H @<(printf 'Authorization: token %s\n' "$KENNL_TOKEN") \
    -H 'Accept: application/json' "$@" "${URL}/api/v1/${path}"
}
paged() { # path [jq filter for the array in each page] → one JSON array
  # Pages go to jq on stdin: a repository list is too big for an argument.
  local path="$1" filter="${2:-.}" page=1 batch pages='' sep='?'
  [[ "$path" == *\?* ]] && sep='&'
  while :; do
    batch="$(api "${path}${sep}limit=50&page=${page}")" || die "GET ${path} failed (token scopes?)"
    batch="$(jq -c "$filter" <<< "$batch")"
    pages+="${batch}"$'\n'
    [[ "$(jq length <<< "$batch")" -eq 50 ]] || break
    page=$((page + 1))
  done
  jq -cs 'add // []' <<< "$pages"
}

# https://github.com/O/R(.git), git@github.com:O/R(.git) or
# ssh://(git@)github.com/O/R(.git) → O/R; nothing for other hosts. Forgejo
# reports SSH mirrors without the user: ssh://github.com/O/R.git.
github_repo() {
  sed -nE 's#^(https://([^@/]+@)?github\.com/|git@github\.com:|ssh://([^@/]+@)?github\.com(:22)?/)([^/]+/[^/]+)$#\5#p' <<< "$1" | sed 's/\.git$//'
}

# Remove a deleted mirror's key from the GitHub repository, if it is there.
remove_deploy_key() { # github_repo public_key
  local body id
  body="$(awk '{print $1" "$2}' <<< "$2")"
  id="$(gh api --paginate "repos/$1/keys" \
    | jq -rs --arg k "$body" 'add // [] | map(select((.key | split(" ")[:2] | join(" ")) == $k)) | first // empty | .id')"
  [[ -n "$id" ]] || return 0
  gh api -X DELETE "repos/$1/keys/${id}" > /dev/null
  echo "   removed its deploy key from github.com/$1"
}

# Give the mirror's key write access to the GitHub repository, unless it already has it.
ensure_deploy_key() { # github_repo public_key
  local gh_repo="$1" key="$2" body existing
  body="$(awk '{print $1" "$2}' <<< "$key")"
  existing="$(gh api --paginate "repos/${gh_repo}/keys" \
    | jq -rs --arg k "$body" 'add // [] | map(select((.key | split(" ")[:2] | join(" ")) == $k)) | first // empty | .read_only')"
  case "$existing" in
    false) echo "   deploy key present (write)" ;;
    true)  die "${gh_repo}: the mirror key is a read-only deploy key; delete it on GitHub and re-run" ;;
    *)
      echo "   adding deploy key to github.com/${gh_repo}"
      $dry || gh api -X POST "repos/${gh_repo}/keys" -f title="$KEY_TITLE" -f key="$body" -F read_only=false > /dev/null
      ;;
  esac
}

if $all; then
  # Filter after paging: a page short of mirrors would end paging early.
  # Not a process substitution: a failure there would not stop the script.
  repos_json="$(paged repos/search '[.data[] | {full_name, mirror, archived}]')"
  mapfile -t repos < <(jq -r '.[] | select((.mirror or .archived) | not) | .full_name' <<< "$repos_json")
  [[ ${#repos[@]} -gt 0 ]] || die 'no repositories found (token scopes?)'
else
  repos=("$@")
fi

# An SSH mirror with sync on commit and a key; anything else is replaced.
is_ssh='(.remote_address | startswith("http") | not) and .sync_on_commit and ((.public_key // "") != "")'

# Wait for a mirror's first push: last_update set, or an error.
pushed() { # repo remote_name; prints the error, if any
  local status i
  for i in {1..12}; do
    status="$(api "repos/$1/push_mirrors/$2")"
    if [[ -n "$(jq -r '.last_error // ""' <<< "$status")" ]]; then
      jq -r .last_error <<< "$status"; return 1
    fi
    [[ "$(jq -r '.last_update // ""' <<< "$status")" =~ ^[1-9] ]] && return 0
    sleep 5
  done
  echo 'no push after 60s'; return 1
}

$dry && echo '(dry run: nothing is changed)'
failed=0
for repo in "${repos[@]}"; do
  [[ "$repo" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*/[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || die "not OWNER/REPO: $repo"
  mirrors="$(api "repos/${repo}/push_mirrors")" || die "GET ${repo} push mirrors failed (token scopes?)"
  # Tag each mirror with its GitHub repository; drop the rest.
  mirrors="$(while IFS= read -r m; do
    jq -c --arg g "$(github_repo "$(jq -r .remote_address <<< "$m")")" '. + {gh: $g}' <<< "$m"
  done < <(jq -c '.[]' <<< "$mirrors") | jq -cs 'map(select(.gh != ""))')"

  while IFS= read -r gh_repo; do
    group="$(jq -c --arg g "$gh_repo" 'map(select(.gh == $g))' <<< "$mirrors")"
    ssh_mirror="$(jq -c "map(select(${is_ssh})) | first // empty" <<< "$group")"
    mapfile -t old < <(jq -r --arg keep "$(jq -r '.remote_name // ""' <<< "${ssh_mirror:-{\}}")" \
      'map(select(.remote_name != $keep)) | .[].remote_name' <<< "$group")
    echo "== ${repo} → github.com/${gh_repo}"

    if [[ -z "$ssh_mirror" ]]; then
      if $dry; then
        echo "   would create an SSH mirror, add its deploy key and delete: ${old[*]}"
        continue
      fi
      template="$(jq -c 'first' <<< "$group")"
      create="$(jq -cn --arg a "git@github.com:${gh_repo}.git" --argjson m "$template" \
        '{remote_address: $a, use_ssh: true, sync_on_commit: true,
          interval: $m.interval, branch_filter: ($m.branch_filter // "")}')"
      ssh_mirror="$(api "repos/${repo}/push_mirrors" -X POST -H 'Content-Type: application/json' --data "$create")" \
        || die "${repo}: creating the SSH mirror failed"
      [[ -n "$(jq -r '.public_key // ""' <<< "$ssh_mirror")" ]] \
        || die "${repo}: Forgejo returned no public key for $(jq -r .remote_name <<< "$ssh_mirror")"
      echo "   created $(jq -r .remote_name <<< "$ssh_mirror")"
    else
      echo "   SSH mirror $(jq -r .remote_name <<< "$ssh_mirror") exists"
    fi
    name="$(jq -r .remote_name <<< "$ssh_mirror")"
    ensure_deploy_key "$gh_repo" "$(jq -r .public_key <<< "$ssh_mirror")"

    [[ ${#old[@]} -gt 0 ]] || continue
    if $dry; then
      echo "   would delete after a clean push: ${old[*]}"
      continue
    fi
    # Queues a push of every mirror of the repository.
    api "repos/${repo}/push_mirrors-sync" -X POST > /dev/null || true
    if ! err="$(pushed "$repo" "$name")"; then
      printf '   %s did not push (%s); kept %s\n' "$name" "$err" "${old[*]}" >&2
      failed=$((failed + 1))
      continue
    fi
    for o in "${old[@]}"; do
      api "repos/${repo}/push_mirrors/${o}" -X DELETE > /dev/null
      echo "   pushed; deleted ${o}"
      # A duplicate SSH mirror (an earlier failed run) has a deploy key too.
      key="$(jq -r --arg o "$o" 'map(select(.remote_name == $o)) | first | .public_key // ""' <<< "$group")"
      [[ -z "$key" ]] || remove_deploy_key "$gh_repo" "$key"
    done
  done < <(jq -r 'map(.gh) | unique | .[]' <<< "$mirrors")
done

[[ "$failed" -eq 0 ]] || die "${failed} mirror(s) failed; their old mirrors are still in place"
