#!/usr/bin/env bash
# test-claude-headless.sh — run rodnik's forced command against a local bare
# repository standing in for Forgejo, with podman stubbed by a fake Claude:
# rework merges the base in (up to date, clean, conflicted), refuses to commit
# leftover conflict markers, treats "nothing to change" as success, finds the
# JSON after prose, and review merges nothing. An epic branch can be the base;
# other bases are refused. qwen/ branches run the local model.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="${ROOT}/services/sputnik/claude-headless/claude-headless-ssh-command"
source "${ROOT}/tests/lib/assert.sh"
require git jq flock base64

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
MOCK_BIN="$WORK/bin"
mkdir -p "$MOCK_BIN"

# podman run ... --volume <workspace>:/workspace:rw ...: save the prompt, let
# $FAKE_CLAUDE edit the workspace, and print what Claude would.
mock podman '
printf "%s\n" "$@" > "$PODMAN_ARGS_LOG"
workspace=""
for argument in "$@"; do
  [[ "$argument" == *:/workspace:r[ow] ]] && workspace="${argument%:/workspace:*}"
done
cat > "$PROMPT_LOG"
result="$(bash "$FAKE_CLAUDE" "$workspace")"
jq -n --arg result "$result" "{is_error: false, result: \$result, session_id: \"s\"}"'

fixture_git() { git -c user.name=tester -c user.email=tester@example.com "$@"; }

new_case() { # name; fresh HOME and Forgejo repository; main has app.txt and notes.txt
  CASE="$WORK/$1"
  export HOME="$CASE/home"
  mkdir -p "$HOME" "$CASE/forgejo/hsimah"
  git config --global url."$CASE/forgejo/".insteadOf "kennl:"
  git init --quiet --bare --initial-branch=main "$CASE/forgejo/hsimah/demo.git"
  SEED="$CASE/seed"
  git clone --quiet "$CASE/forgejo/hsimah/demo.git" "$SEED" 2>/dev/null
  printf 'colour = red\n' > "$SEED/app.txt"
  printf 'notes\n' > "$SEED/notes.txt"
  fixture_git -C "$SEED" add -A
  fixture_git -C "$SEED" commit --quiet -m init
  fixture_git -C "$SEED" push --quiet origin HEAD:main
  fixture_git -C "$SEED" switch --quiet -c claude/issue-1
}

seed_commit() { # branch file content
  fixture_git -C "$SEED" switch --quiet "$1"
  printf '%s\n' "$3" > "$SEED/$2"
  fixture_git -C "$SEED" commit --quiet -am "edit $2 on $1"
  fixture_git -C "$SEED" push --quiet origin "HEAD:$1"
}

fake_claude() { # script body; $1 is the workspace
  FAKE_CLAUDE="$CASE/fake-claude.sh"
  printf '%s\n' "$1" > "$FAKE_CLAUDE"
  export FAKE_CLAUDE PROMPT_LOG="$CASE/prompt.txt" PODMAN_ARGS_LOG="$CASE/podman-args.txt"
}

run_command() { # mode [branch] [base]; output in $out
  local prompt
  prompt="$(printf 'Address the review.' | base64 -w0)"
  out="$(PATH="$MOCK_BIN:$PATH" SSH_ORIGINAL_COMMAND="$1 hsimah/demo ${2:-claude/issue-1} $prompt${3:+ $3}" bash "$SCRIPT" 2>/dev/null)"
}

remote() { git -C "$CASE/forgejo/hsimah/demo.git" "$@"; }
done_json='{"status": "done", "commit_message": "fix: review"}'

# Up to date: no merge, one commit on top.
new_case uptodate
seed_commit claude/issue-1 notes.txt 'branch notes'
fake_claude "printf 'fixed\n' > \"\$1/notes.txt\"; echo '$done_json'"
run_command rework
assert_eq "$(jq -r .outcome <<<"$out")" pushed "up to date: pushed"
assert_eq "$(jq -r .base_merge <<<"$out")" up-to-date "up to date: reported"
assert_eq "$(remote rev-list --count --merges main..claude/issue-1)" 0 "up to date: no merge commit"
assert_absent "$(cat "$PROMPT_LOG")" "conflict" "up to date: no preamble"

# Clean merge: main moved on another file; the merge and the fix are both pushed.
new_case clean
seed_commit claude/issue-1 notes.txt 'branch notes'
seed_commit main app.txt 'colour = blue'
fake_claude "printf 'fixed\n' > \"\$1/notes.txt\"; echo '$done_json'"
run_command rework
assert_eq "$(jq -r .outcome <<<"$out")" pushed "clean merge: pushed"
assert_eq "$(jq -r .base_merge <<<"$out")" merged "clean merge: reported"
assert_eq "$(remote rev-list --count claude/issue-1..main)" 0 "clean merge: branch contains main"
assert_eq "$(remote show claude/issue-1:notes.txt)" fixed "clean merge: fix on top"

# Conflict resolved by Claude: one merge commit carries the resolution and fix.
new_case conflict
seed_commit claude/issue-1 app.txt 'colour = green'
seed_commit main app.txt 'colour = blue'
fake_claude "grep -q '^<<<<<<< ' \"\$1/app.txt\" || exit 1
printf 'colour = blue-green\n' > \"\$1/app.txt\"; echo '$done_json'"
run_command rework
assert_eq "$(jq -r .outcome <<<"$out")" pushed "conflict: pushed"
assert_eq "$(jq -r .base_merge <<<"$out")" conflicted "conflict: reported"
assert_eq "$(jq -c .conflict_files <<<"$out")" '["app.txt"]' "conflict: files listed"
assert_contains "$(cat "$PROMPT_LOG")" "- app.txt" "conflict: preamble names the file"
assert_contains "$(cat "$PROMPT_LOG")" "Address the review." "conflict: original prompt follows"
assert_eq "$(remote rev-list --parents -n1 claude/issue-1 | wc -w)" 3 "conflict: head is a merge commit"
assert_eq "$(remote rev-list --count claude/issue-1..main)" 0 "conflict: branch contains main"
assert_eq "$(remote show claude/issue-1:app.txt)" 'colour = blue-green' "conflict: resolution pushed"
assert_contains "$(remote log -1 --format=%B claude/issue-1)" "resolved conflicts in app.txt" "conflict: commit names it"
assert_eq "$(remote log -1 --format=%an claude/issue-1)" rodnik "conflict: committed as rodnik"

# Conflict left in place: nothing pushed.
new_case unresolved
seed_commit claude/issue-1 app.txt 'colour = green'
seed_commit main app.txt 'colour = blue'
before="$(remote rev-parse claude/issue-1)"
fake_claude "printf 'fixed\n' > \"\$1/notes.txt\"; echo '$done_json'"
run_command rework
assert_eq "$(jq -r .outcome <<<"$out")" unresolved-conflicts "unresolved: refused"
assert_contains "$(jq -r .reason <<<"$out")" "app.txt" "unresolved: names the file"
assert_eq "$(remote rev-parse claude/issue-1)" "$before" "unresolved: branch unchanged"

# Prose before the JSON object still counts.
new_case prose
seed_commit claude/issue-1 notes.txt 'branch notes'
fake_claude "printf 'fixed\n' > \"\$1/notes.txt\"; printf 'All done.\n\n%s\n' '$done_json'"
run_command rework
assert_eq "$(jq -r .outcome <<<"$out")" pushed "prose first: pushed"
assert_eq "$(remote log -1 --format=%s claude/issue-1)" "fix: review" "prose first: commit message kept"

# Nothing to change, branch up to date: nothing pushed, not an error.
new_case nothing
seed_commit claude/issue-1 notes.txt 'branch notes'
before="$(remote rev-parse claude/issue-1)"
fake_claude "echo '$done_json'"
run_command rework
assert_eq "$(jq -r .outcome <<<"$out")" nothing-to-change "nothing: reported"
assert_eq "$(jq -r .is_error <<<"$out")" false "nothing: not an error"
assert_eq "$(jq -r .pushed_commit <<<"$out")" null "nothing: no commit"
assert_eq "$(remote rev-parse claude/issue-1)" "$before" "nothing: branch unchanged"

# Nothing to change, main ahead: the clean merge is still pushed.
new_case nothing-merged
seed_commit claude/issue-1 notes.txt 'branch notes'
seed_commit main app.txt 'colour = blue'
fake_claude "echo '$done_json'"
run_command rework
assert_eq "$(jq -r .outcome <<<"$out")" nothing-to-change "nothing, main ahead: reported"
assert_eq "$(jq -r .pushed_commit <<<"$out")" "$(remote rev-parse claude/issue-1)" "nothing, main ahead: merge pushed"
assert_eq "$(remote rev-list --count claude/issue-1..main)" 0 "nothing, main ahead: branch contains main"

# implement with no edits is still an error.
new_case implement-empty
fake_claude "echo '$done_json'"
run_command implement
assert_eq "$(jq -r .outcome <<<"$out")" no-changes "implement, no edits: no-changes"
assert_missing "$CASE/forgejo/hsimah/demo.git/refs/heads/claude/issue-1" "implement, no edits: no branch"


# Epic base: implement branches from the epic branch, rework merges the epic
# branch in (not main).
new_case epic-base
seed_commit claude/issue-1 notes.txt 'epic notes'
fixture_git -C "$SEED" push --quiet origin claude/issue-1:claude/epic-1
remote update-ref -d refs/heads/claude/issue-1
fake_claude "printf 'sub\n' > \"\$1/sub.txt\"; echo '$done_json'"
run_command implement claude/issue-2 claude/epic-1
assert_eq "$(jq -r .outcome <<<"$out")" pushed "epic implement: pushed"
assert_eq "$(jq -r .base_branch <<<"$out")" claude/epic-1 "epic implement: base reported"
assert_eq "$(remote show claude/issue-2:notes.txt)" 'epic notes' "epic implement: starts from the epic"
fixture_git -C "$SEED" fetch --quiet origin
fixture_git -C "$SEED" switch --quiet -c epic origin/claude/epic-1
seed_commit epic app.txt 'colour = sibling'
fixture_git -C "$SEED" push --quiet origin epic:claude/epic-1
seed_commit main app.txt 'colour = main-only'
fake_claude "printf 'fixed\n' > \"\$1/sub.txt\"; echo '$done_json'"
run_command rework claude/issue-2 claude/epic-1
assert_eq "$(jq -r .base_merge <<<"$out")" merged "epic rework: merged the base"
assert_eq "$(remote show claude/issue-2:app.txt)" 'colour = sibling' "epic rework: picked up the sibling, not main"
run_command rework claude/issue-2 release
assert_contains "$(jq -r .result <<<"$out")" "base must be" "base: non-agent branch refused"
run_command rework claude/issue-2 claude/issue-2
assert_contains "$(jq -r .result <<<"$out")" "base must be" "base: itself refused"
run_command rework claude/issue-2 claude/epic-9
assert_contains "$(jq -r .result <<<"$out")" "does not exist" "base: missing branch refused"
run_command rework claude/issue-2 main
assert_eq "$(jq -r .base_branch <<<"$out")" main "base: default branch named explicitly"

# qwen/ branches run the local model: llama-swap's URL and key, every model
# slot pinned, the longer timeout, no Claude token. Review stays Claude's.
new_case qwen
fake_claude "printf 'local\n' > \"\$1/qwen.txt\"; echo '$done_json'"
run_command implement qwen/issue-1
assert_eq "$(jq -r .outcome <<<"$out")" pushed "qwen implement: pushed"
assert_eq "$(jq -r .model <<<"$out")" qwen3.5-122b "qwen implement: local model"
assert_contains "$(cat "$PODMAN_ARGS_LOG")" "/usr/local/bin/run-pi-in-container" "qwen: pi entrypoint"
assert_eq "$(tail -n 1 "$PODMAN_ARGS_LOG")" "llama-swap/qwen3.5-122b" "qwen: pi model"
assert_contains "$(cat "$PODMAN_ARGS_LOG")" "--secret=llama-swap-api-key,type=env,target=LLAMA_SWAP_API_KEY" "qwen: llama-swap key"
assert_contains "$(cat "$PODMAN_ARGS_LOG")" "pi-models.json:/claude-home/.pi/agent/models.json:ro" "qwen: models.json read-only"
assert_contains "$(cat "$PODMAN_ARGS_LOG")" "/pi-state:/claude-home" "qwen: pi home"
assert_absent "$(cat "$PODMAN_ARGS_LOG")" "claude-state" "qwen: no Claude Code state"
assert_absent "$(cat "$PODMAN_ARGS_LOG")" "ANTHROPIC_" "qwen: no Anthropic settings"
assert_absent "$(cat "$PODMAN_ARGS_LOG")" "claude-code-oauth-token" "qwen: no Claude token"
assert_contains "$(cat "$PODMAN_ARGS_LOG")" "--timeout=10800" "qwen: longer timeout"
fake_claude "echo '{\"verdict\": \"approve\"}'"
run_command review qwen/issue-1
assert_eq "$(jq -r .model <<<"$out")" opus "qwen review: Claude reviews"
assert_contains "$(cat "$PODMAN_ARGS_LOG")" "claude-code-oauth-token" "qwen review: Claude token"
assert_absent "$(cat "$PODMAN_ARGS_LOG")" "run-pi-in-container" "qwen review: Claude Code, not pi"
run_command implement other/issue-1
assert_contains "$(jq -r .result <<<"$out")" "branch must look like" "other prefixes refused"

# Waiting: implement pushes nothing and reports it; rework treats it as needs-human.
new_case waiting
fake_claude "printf 'x\n' > \"\$1/early.txt\"; echo '{\"status\": \"waiting\", \"needs\": [1], \"reason\": \"needs greet.sh\"}'"
run_command implement
assert_eq "$(jq -r .outcome <<<"$out")" waiting "waiting: reported"
assert_eq "$(jq -r .is_error <<<"$out")" false "waiting: not an error"
assert_eq "$(jq -r .reason <<<"$out")" "needs greet.sh" "waiting: reason kept"
assert_missing "$CASE/forgejo/hsimah/demo.git/refs/heads/claude/issue-1" "waiting: nothing pushed"
seed_commit claude/issue-1 notes.txt 'branch notes'
run_command rework
assert_eq "$(jq -r .outcome <<<"$out")" needs-human "waiting in rework: needs-human"
# Review merges nothing, even when main is ahead.
new_case review
seed_commit claude/issue-1 app.txt 'colour = green'
seed_commit main app.txt 'colour = blue'
fake_claude "grep -q '^<<<<<<< ' \"\$1/app.txt\" && exit 1; echo '{\"verdict\": \"approve\"}'"
run_command review
assert_eq "$(jq -r .outcome <<<"$out")" reviewed "review: ran"
assert_eq "$(jq -r .base_merge <<<"$out")" none "review: no merge"

finish
