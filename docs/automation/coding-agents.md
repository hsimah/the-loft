# Coding agents

Live: Forgejo ([Kennl](../services/kennl.md)) label events trigger an n8n workflow, which runs a coding agent through user `rodnik` on space-needle: Claude Code for Claude models, [pi](https://github.com/earendil-works/pi) for open models. Claude does the coding; Qwen3.5-122B on helarctos can implement an issue alongside it for comparison (`model:qwen`, D18). Background: [#155](https://github.com/hsimah/the-loft/issues/155).

## Runner

- **Entry:** the [forgejo-agent](../../services/sputnik/workflows/forgejo-agent.md) n8n workflows SSH in as `rodnik` with the key in [n8n_rodnik_ed25519.pub](../../services/sputnik/claude-headless/n8n_rodnik_ed25519.pub). sshd admits `rodnik` only from Docker's private range (`SSH_EXTRA_ALLOW_USERS` in [space-needle's host.conf](../../hosts/space-needle/host.conf)). `rodnik`'s [forced command](../../services/sputnik/claude-headless/claude-headless-ssh-command) accepts only `implement`, `rework` and `review` for a repository and a `claude/*` or `qwen/*` branch.
- **Git on the host:** the forced command clones, checks out, commits and pushes as `rodnik`. Claude edits files only inside the sandbox. `review` pushes nothing. `rework` merges the PR's base (the default branch, or an epic branch) in first and has Claude resolve any conflicts ([conflicts](../../services/sputnik/workflows/forgejo-agent.md#conflicts)); pushes are never forced.
- **Sandbox:** rootless Podman ([Containerfile](../../services/sputnik/claude-headless/Containerfile.claude-headless), holding both harnesses), reaching only the Anthropic API and llama-swap on helarctos, through a tinyproxy allowlist ([hosts](../../services/sputnik/claude-headless/tinyproxy-allowed-hosts)).
- **Models:** Sonnet for `implement` and `rework`, Opus for `review`, each run capped at 30 minutes. `qwen/` branches implement and rework with `qwen3.5-122b` under pi, through llama-swap's OpenAI API ([pi-models.json](../../services/sputnik/claude-headless/pi-models.json)), in the same sandbox with its own home, capped at 3 hours. [run-pi-in-container](../../services/sputnik/claude-headless/run-pi-in-container) turns pi's event stream into Claude Code's result shape, so the workflows treat both alike. Claude Code never runs open models; Opus still reviews them ([models](../../services/sputnik/workflows/forgejo-agent.md#models)). GPU scheduling for these runs is not set up yet: a `qwen` run swaps out `gpt-oss-120b` and waits behind any other large-model request.
- **Epics:** an issue labelled `agent:epic` runs its sub-issues (the issues that block it) in dependency order on one epic branch, merging each after Claude approves, and hands you one PR at the end ([epics](../../services/sputnik/workflows/forgejo-agent.md#epics)).
- **Tests:** the sandbox has no dependencies or network, so the repository's Forgejo Actions on helarctos are the test run. The review waits for them; a failure goes back to rework with the failed step's log instead of to Opus ([CI gate](../../services/sputnik/workflows/forgejo-agent.md#ci-gate)).
- **Provisioning:** [provision-rodnik.sh](../../services/sputnik/claude-headless/provision-rodnik.sh), run as root on space-needle.

## Repositories

Every Forgejo repository is agent-ready; nothing runs until someone puts an agent label on an issue.

- **Trigger:** Forgejo system webhooks (Site Administration → Webhooks), one per [workflow](../../services/sputnik/workflows/forgejo-agent.md), send label and Actions run events from every repository to n8n.
- **Labels and access:** [kennl-agent-ready.sh](../../control-plane/scripts/kennl-agent-ready.sh) copies the `agent:*` and `model:*` labels from the `hsimah-services` org labels (which that org's repositories inherit) to every other repository, and gives `rodnik` write access. Add or change agent labels on the org first. It is idempotent: run `--dry-run --all`, then `--all`, after adding repositories.
- **New repositories:** create them from the `hsimah/template` template repository with **Labels** ticked. Templates do not copy collaborators, so add `rodnik` or re-run the script.

## Rules shared with household work

- Household content (wiki, vault, calendar, mail) goes to local models only, never Claude. Claude Pro is for code.
- Agents get no fleet access, and none to the vault.
