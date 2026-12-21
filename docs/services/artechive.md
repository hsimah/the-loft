# Artechive — artefact archive

Artechive keeps agent-made artefacts (pages, documents, n8n workflows) at `https://artefacts.loft.hsimah.com`. Its containers are defined in its own repository, [hsimah-services/artechive](https://kennl.loft.hsimah.com/hsimah-services/artechive), not here: `artechive` (nginx, :8080) serves the gallery, `artechive-intake` (:3000) takes submissions over MCP (`/mcp`) and REST (`/api/*`), and `artechive-sync` publishes the artefacts repository, [voyagr](https://kennl.loft.hsimah.com/hsimah-services/voyagr), every five minutes. Intake commits to voyagr as the bot `diggr` and reviews submissions with llama-swap on helarctos. All three run as `littledog:pack-member` (1003:1003) on `loft-proxy`.

This repository owns the [Caddy route](../../services/mushr/Caddyfile) (LAN and Tailscale only; never on the tunnel), the health checks and this page. Artechive's [deploy guide](https://kennl.loft.hsimah.com/hsimah-services/artechive/src/branch/main/docs/deploy.md) is authoritative for setup and covers connecting agents: each person makes their own Forgejo token with only `read:user`.

Live on space-needle since 2026-12-20; `git -C /srv/artechive describe --tags` shows the release.

## Layout

```
/srv/artechive/              artechive at a release tag, owned by adminhabl
  deploy/.env                secrets and settings, mode 600, read by compose
/opt/artechive/              littledog:pack-member
  db/                        intake's submission history (SQLite), mode 700
  ssh/voyagr_deploy          read-only deploy key on voyagr, mode 600
  ssh/known_hosts            kennl's host key
```

voyagr is not checked out on the host; sync clones it into the `voyagr` volume, which can be rebuilt from git. Secrets: `FORGEJO_BOT_TOKEN` (`diggr`; repository access **All**, only `repository` read and write. A token limited to specific repositories drops the bot's admin access on voyagr and every submission fails. diggr is a collaborator only on voyagr, so it reaches nothing else) and `REVIEW_API_KEY` (helarctos's `LLAMA_SWAP_API_KEY`) in `deploy/.env`, and the deploy key. Review uses local models only; never add cloud model keys.

## Update and rollback

`loft-ctl` does not run services from other repositories yet, so artechive is not in `SERVICES` and deploys are manual:

```bash
cd /srv/artechive && git fetch --tags && git checkout <tag>
sudo docker compose -f deploy/compose.yaml up -d --build
loft-ctl -s artechive status
```

Diff `deploy/.env.example` against `deploy/.env` across tags; compose refuses to start with a required variable missing. Roll back by checking out the previous tag and running the same command.

## Rebuilding the host

`loft-ctl -s artechive prep <tag>` reproduces the layout: it clones or checks out the tag, then creates `deploy/.env` from `.env.example`, `/opt/artechive`, the deploy key, `known_hosts` and the database folder where missing. It never overwrites `.env` or a key and never prints a secret; it lists required values still empty and keys a new tag added. Paths come from `deploy/.env`. Git runs as the checkout's owner, whose SSH key must reach kennl. Afterwards, add the printed public key to voyagr as a **read-only** deploy key, create `diggr` as in the deploy guide, fill in `.env` and start it.

## Health

`loft-ctl -s artechive status` checks:

- the three containers are running (and healthy where they have a healthcheck);
- `https://artefacts.loft.hsimah.com/healthz` answers `ok`;
- `artechive-intake:3000/healthz` answers from inside Mushr, the path Caddy takes;
- `/api/rules` answers 200 with Markdown: it is public by design, and nginx would answer 404, so this proves `/api/*` reaches intake;
- `/api/artefacts` answers 401 without a token, so token auth is on;
- `status.json`'s live commit is voyagr's `main`. A mismatch only warns: sync runs every `SYNC_INTERVAL` seconds and holds back a commit that fails validation (`sudo docker logs artechive-sync`).

Uptime Kuma should watch `/healthz` too ([open work](../../plans/maintenance.md)).
