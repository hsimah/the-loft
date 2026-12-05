# forgejo-agent

n8n workflows that run Claude Code on Forgejo issues and pull requests, driven by labels ([coding agents](../../../docs/automation/coding-agents.md)). Each one is a webhook from Forgejo, a gate, an SSH call to `rodnik`'s [forced command](../claude-headless/claude-headless-ssh-command) on space-needle, and label updates through the Forgejo API as `rodnik`.

| Workflow | Webhook path | Trigger | Runs | Then |
|---|---|---|---|---|
| [coding](forgejo-agent-coding.json) | `forgejo-issue-label` | `agent:ready` on an open issue | `implement` on `claude/issue-<n>` | Opens a PR labelled `agent:review` and links it on the issue; on failure, comments and labels the issue `agent:needs-human` |
| [review](forgejo-agent-review.json) | `forgejo-pull-request-label` | `agent:review` on an open PR from a `claude/` branch in the same repository | [CI gate](#ci-gate), then `review` (read-only) | Posts the review; `agent:human` and a review request to you on approve, `agent:changes` on changes, `agent:needs-human` on a bad verdict or at the [round limit](#rounds) |
| [rework](forgejo-agent-rework.json) | `forgejo-pull-request-rework` | `agent:changes` (or `agent:nits`, [nits](#nits)) on an open PR from a `claude/` branch in the same repository, with a `rodnik` review (Claude or CI) or your comments to act on | [CI check](#ci-gate), then `rework` on the PR's branch, after merging its base in ([conflicts](#conflicts)) | Comments the pushed commit and relabels `agent:review`; also `agent:review` when Claude finds nothing to change (a clean merge is still pushed); otherwise `agent:needs-human` |
| [ci](forgejo-agent-ci.json) | `forgejo-action-run` | A finished Actions run on the head commit of a PR at `agent:ci` | nothing | Relabels `agent:review` once a status failed or none is pending |

`agent:working` (issue and rework) and `agent:reviewing` (review) mark a run in progress, and a second event while one is on is ignored. `agent:ci` marks a PR waiting for CI.

## CI gate

Claude cannot run tests in its sandbox; the repository's Forgejo Actions do. Before running Claude, the review workflow waits 20 s for runs to register and reads the combined status of the head commit:

- **No statuses:** reviews, telling Claude no CI ran.
- **Pending:** swaps `agent:review` for `agent:ci` and stops. The ci workflow requeues it when a run finishes; the review workflow also rechecks once after parking, so a run that ends in between is not missed.
- **Failed** (any `failure` or `error`, even with others pending): no Claude run. Fetches the failed step's log of up to three failed jobs (`actions/runs?head_sha`, `runs/{id}/jobs`, `jobs/{id}`, `jobs/{id}/logs?step=N`; Forgejo 16+) and posts the last 120 lines as a `rodnik` review, then sets `agent:changes`. The review counts as a round and is what rework acts on; Claude's own review skips it by its `<!-- agent:ci-failure -->` marker. If the latest `rodnik` review already reported a CI failure on the same commit, rework changed nothing, so the PR goes to `agent:needs-human` instead of looping.
- **Passed:** reviews, with the passed checks in the prompt.

A PR stays at `agent:ci` while the runner is down or a job never finishes. Remove `agent:ci` and add `agent:review` to retry.

Rework reads the head commit's status too, and puts it in the prompt. When the latest `rodnik` review is a CI failure and you have not commented since, it skips Claude: a pass goes straight back to `agent:review`, a run in progress parks at `agent:ci`.

A flaky failure: re-run the job, then add `agent:review` (or `agent:changes`; either reaches review without a Claude rework once CI passes).

## Conflicts

Another PR landing never blocks a branch. Review ignores whether the PR is mergeable; each rework first merges the PR's base (the default branch, or an [epic](#epics) branch) into the agent branch on the host:

- **Clean:** a merge commit, then Claude's change on top.
- **Conflicted:** the markers stay in the working tree and the prompt starts with the conflicted files. Claude resolves them alongside the review feedback, and the host commits one merge commit. If a marker remains, nothing is pushed and the PR goes to `agent:needs-human` (`unresolved-conflicts`).

A merge is not a review round. An approved PR that falls behind: **Update branch** (merge) on the PR; no Claude run. If that reports a conflict, add `agent:changes`; rework resolves it.

## Rounds

A round is a `rodnik` review: Claude's, or a CI failure. Review stops at `agent:needs-human` after 10 rounds without approval. Rounds count only since your latest interaction: any event of yours on the PR timeline (comment, review, label, push) or a comment on the linked issue. Stepping in resets the count; only an unattended loop hits the limit. The limit is `maximumReviewRounds` in the review workflow's first Code node.

## Nits

Claude's review lists nits apart from required changes, under **Nits**, and never blocks on them. Add `agent:nits` (yours only) to have rework address the latest review's nits along with any required changes; the PR then goes back to review. On an approved PR this replaces `agent:human`.

## Gates

- `agent:ready` counts only from `hsimah` on an issue `hsimah` wrote; the timeline is rechecked, so the payload alone cannot trigger a run.
- `agent:review` and `agent:changes` count from `hsimah` or `rodnik`, so the loop runs implement → review → rework → review without you until approve or the round limit.
- Issue text reaches Claude only from issues `hsimah` wrote. Issue comments from `hsimah` and `rodnik` go with it (coding: the issue; rework: the PR's linked issue), so answering an `agent:needs-human` question in a comment and re-adding `agent:ready` retries with the answer. PR comments reach rework only from `hsimah`. Owner and runner logins and the API base URL are constants in each workflow's first Code node.

## Setup

1. Give each repository the nine `agent:*` labels above with [kennl-agent-ready.sh](../../../control-plane/scripts/kennl-agent-ready.sh) ([repositories](../../../docs/automation/coding-agents.md#repositories)); a claim fails if its label is missing.
2. Credentials in n8n, before importing (the exports name them but hold no secrets):
   - `Forgejo webhook (inbound)`: Header Auth that the webhook triggers check. Its value goes in each Forgejo webhook's Authorization header.
   - `Forgejo credential (rodnik)`: Header Auth carrying `rodnik`'s Forgejo API token.
   - `SSH Private Key account`: `rodnik@space-needle` with the private half of [n8n_rodnik_ed25519.pub](../claude-headless/n8n_rodnik_ed25519.pub).
3. Import each file (⋯ → Import from File), reselect the credentials on the nodes, then publish.
4. In Forgejo, add a system webhook (Site Administration → Webhooks) per workflow pointing at its production URL (`https://n8n.loft.hsimah.com/webhook/<path>`), with the Authorization header from step 2, for the custom event **Issue Label** (coding), **Pull Request Label** (review and rework) or **Workflow run events: Success** and **Failure** (ci; not the deprecated action run events). Forgejo refuses private addresses by default, so its `app.ini` `[webhook] ALLOWED_HOST_LIST` must admit n8n.
