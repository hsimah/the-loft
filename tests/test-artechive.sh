#!/usr/bin/env bash
# test-artechive.sh — artechive.sh against a fixture service repository: prep
# clones and checks out a given tag, seeds deploy/.env once, creates the key,
# known_hosts and database folder only where missing, reports keys a new tag
# adds and refuses local changes; status passes, fails and warns from stubbed
# docker and curl answers.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="${ROOT}/control-plane/scripts/artechive.sh"
source "${ROOT}/tests/lib/assert.sh"
require git ssh-keygen jq stat

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
MOCK_BIN="$WORK/bin"
mkdir -p "$MOCK_BIN"
export GIT_CONFIG_GLOBAL="$WORK/gitconfig" GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t \
  GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
git config --global init.defaultBranch main

# voyagr: a local repository the status check reads main from.
VOYAGR="$WORK/voyagr"
git init -q "$VOYAGR" && git -C "$VOYAGR" commit -q --allow-empty -m one
VOYAGR_HEAD="$(git -C "$VOYAGR" rev-parse HEAD)"

# The service repository with two tags; v2 adds a variable.
UP="$WORK/upstream"
mkdir -p "$UP/deploy"
git init -q "$UP"
cat > "$UP/deploy/compose.yaml" <<'EOF'
services:
  intake:
    environment:
      VOYAGR_REPO: ${VOYAGR_REPO?}
      FORGEJO_BOT_TOKEN: ${FORGEJO_BOT_TOKEN?}
      REVIEW_API_KEY: ${REVIEW_API_KEY?}
      TZ: ${TZ:-America/Los_Angeles}
EOF
cat > "$UP/deploy/.env.example" <<EOF
VOYAGR_REPO=ssh://git@kennl.example:2222/hsimah-services/voyagr.git
VOYAGR_BRANCH=main
VOYAGR_DEPLOY_KEY=$WORK/opt/artechive/ssh/voyagr_deploy
VOYAGR_KNOWN_HOSTS=$WORK/opt/artechive/ssh/known_hosts
FORGEJO_BOT_TOKEN=
REVIEW_API_KEY=
INTAKE_DB_DIR=$WORK/opt/artechive/db
TZ=America/Los_Angeles
EOF
git -C "$UP" add -A && git -C "$UP" commit -q -m v1 && git -C "$UP" tag v1
echo "NEW_SETTING=1" >> "$UP/deploy/.env.example"
git -C "$UP" commit -q -am v2 && git -C "$UP" tag v2

mock ssh-keyscan 'echo "$*" > "$WORK/keyscan.args"; echo "[kennl.example]:2222 ssh-ed25519 AAAAfixture"'
export WORK

DIR="$WORK/srv/artechive"

run() { # subcommand [args]
  env -u SUDO_USER PATH="$MOCK_BIN:$PATH" ARTECHIVE_DIR="$DIR" ARTECHIVE_REPO="$UP" \
    ARTECHIVE_URL=https://artefacts.test ARTECHIVE_OWNER="$(id -u):$(id -g)" \
    bash "$SCRIPT" "$@" 2>&1
}

# ── prep ─────────────────────────────────────────────────────────────────────
out="$(run prep)"; status=$?
assert_fails "$status" "prep without a checkout needs a tag"
assert_contains "$out" "give the release tag" "the missing tag is named"

out="$(run prep v1)"; status=$?
assert_eq "$status" 0 "first prep succeeds"
assert_eq "$(git -C "$DIR" describe --tags)" v1 "first prep checks out the given tag"
assert_eq "$(stat -c %a "$DIR/deploy/.env")" 600 "deploy/.env is created mode 600"
assert_contains "$out" "fill in: FORGEJO_BOT_TOKEN REVIEW_API_KEY" "empty required values are listed"
assert_absent "$out" "VOYAGR_REPO" "required values that are set are not listed"
assert_eq "$(stat -c %a "$WORK/opt/artechive")" 755 "the data folder is created mode 755"
assert_eq "$(stat -c %a "$WORK/opt/artechive/ssh")" 700 "the key folder is created mode 700"
assert_eq "$(stat -c %a "$WORK/opt/artechive/ssh/voyagr_deploy")" 600 "the deploy key is mode 600"
assert_contains "$out" "$(cat "$WORK/opt/artechive/ssh/voyagr_deploy.pub")" "a new public key is printed"
assert_eq "$(cat "$WORK/keyscan.args")" "-q -p 2222 kennl.example" "known_hosts scans voyagr's host and port"
assert_contains "$(cat "$WORK/opt/artechive/ssh/known_hosts")" "AAAAfixture" "known_hosts holds the scan"
assert_eq "$(stat -c %a "$WORK/opt/artechive/db")" 700 "the intake database folder is created mode 700"

key_before="$(cat "$WORK/opt/artechive/ssh/voyagr_deploy")"
sed -i 's/^FORGEJO_BOT_TOKEN=$/FORGEJO_BOT_TOKEN=secret-token/; s/^REVIEW_API_KEY=$/REVIEW_API_KEY=secret-key/' "$DIR/deploy/.env"
rm -f "$WORK/keyscan.args"
out="$(run prep)"; status=$?
assert_eq "$status" 0 "a rerun without a tag succeeds"
assert_eq "$(git -C "$DIR" describe --tags)" v1 "a rerun without a tag keeps the checkout"
assert_eq "$(cat "$WORK/opt/artechive/ssh/voyagr_deploy")" "$key_before" "a rerun keeps the deploy key"
assert_contains "$(cat "$DIR/deploy/.env")" "FORGEJO_BOT_TOKEN=secret-token" "a rerun keeps deploy/.env"
assert_absent "$out" "fill in" "nothing to fill in once the values are set"
assert_absent "$out" "secret-" "no secret is printed"
assert_absent "$out" "ssh-ed25519" "no public key is printed for a kept key"
assert_missing "$WORK/keyscan.args" "a kept known_hosts is not rescanned"

out="$(run prep v2)"; status=$?
assert_eq "$status" 0 "prep moves to a new tag"
assert_eq "$(git -C "$DIR" describe --tags)" v2 "the new tag is checked out"
assert_contains "$out" "add from .env.example: NEW_SETTING" "keys the new tag adds are listed"

echo "# local edit" >> "$DIR/deploy/compose.yaml"
out="$(run prep v1)"; status=$?
assert_fails "$status" "prep refuses a checkout with local changes"
assert_contains "$out" "local changes" "the refusal says why"
git -C "$DIR" checkout -q -- deploy/compose.yaml

# ── status ───────────────────────────────────────────────────────────────────
sed -i "s#^VOYAGR_REPO=.*#VOYAGR_REPO=$VOYAGR#" "$DIR/deploy/.env"
mock docker '
case "$1" in
  inspect) [[ "${!#}" == artechive-intake ]] && echo "running ${INTAKE:-healthy}" || echo "running healthy" ;;
  exec) echo "{\"ok\":true}" ;;
esac'
mock curl '
url="${!#}"
case "$url" in
  */healthz) echo ok ;;
  */api/rules) printf "200 text/markdown; charset=utf-8" ;;
  */api/artefacts) printf "${AUTH:-401}" ;;
  */status.json) printf "{\"id\":\"%s\",\"published_at\":\"2026-12-21T00:01:19Z\",\"artefacts\":2}" "${LIVE}" ;;
esac'

out="$(LIVE="${VOYAGR_HEAD:0:12}" run status)"; status=$?
assert_eq "$status" 0 "status passes when everything answers"
assert_contains "$out" "OK    voyagr commit          ${VOYAGR_HEAD:0:12}" "the live commit matches main"
assert_absent "$out" "FAIL" "no check fails"
assert_contains "$out" "OK    intake auth" "/api/artefacts wants a token"

out="$(LIVE="${VOYAGR_HEAD:0:12}" INTAKE=unhealthy run status)"; status=$?
assert_fails "$status" "an unhealthy intake fails status"
assert_contains "$out" "FAIL  artechive-intake       running unhealthy" "the unhealthy container is named"

out="$(LIVE="${VOYAGR_HEAD:0:12}" AUTH=200 run status)"; status=$?
assert_fails "$status" "an /api route open without a token fails status"
assert_contains "$out" "FAIL  intake auth" "the open route is named"

out="$(LIVE=0123456789ab run status)"; status=$?
assert_eq "$status" 0 "a stale publish warns without failing"
assert_contains "$out" "WARN  voyagr commit" "a stale publish is a warning"

finish
