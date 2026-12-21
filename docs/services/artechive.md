# Artechive — artefact archive

Artechive keeps agent-made artefacts (pages, documents, n8n workflows) at `https://artefacts.loft.hsimah.com`. Its containers are defined in its own repository, [hsimah-services/artechive](https://kennl.loft.hsimah.com/hsimah-services/artechive), not here: `artechive` (nginx, :8080) serves the gallery, `artechive-intake` (:3000) takes submissions over MCP (`/mcp`) and REST (`/api/*`), and `artechive-sync` publishes the artefacts repository, [voyagr](https://kennl.loft.hsimah.com/hsimah-services/voyagr), every few minutes. Intake commits to voyagr as `artechive-bot` and reviews submissions with llama-swap on helarctos.

This repository owns the release tag (`ARTECHIVE_TAG` in space-needle's [host.conf](../../hosts/space-needle/host.conf)), the [Caddy route](../../services/mushr/Caddyfile) (LAN and Tailscale only; never on the tunnel), the host preparation and health script ([artechive.sh](../../control-plane/scripts/artechive.sh)) and this page. Artechive's [deploy guide](https://kennl.loft.hsimah.com/hsimah-services/artechive/src/branch/main/docs/deploy.md) covers connecting agents and the REST client.

Live on space-needle since 2026-12-20.

## Layout

- `/srv/artechive`: checkout of the release tag. `deploy/compose.yaml` (project `artechive`) builds and runs the containers on `loft-proxy`.
- `/srv/artechive/deploy/.env`: settings and secrets (root, 600). Its paths decide where the rest lives.
- `VOYAGR_DEPLOY_KEY` (default `/etc/loft/artechive/voyagr_deploy`, owner 1003, 600) and `VOYAGR_KNOWN_HOSTS`: voyagr's read-only deploy key and kennl's host key, for sync.
- `INTAKE_DB_DIR` (default `/opt/artechive/db`, owner 1003): submission history in SQLite. The published artefacts live in the `voyagr` volume and can be rebuilt from git.

Secrets, all in `deploy/.env` except the key: `FORGEJO_BOT_TOKEN` (`artechive-bot`, `write:repository`), `REVIEW_API_KEY` (helarctos's `LLAMA_SWAP_API_KEY`) and the deploy key. Household content is reviewed by local models only; never add cloud model keys.

## Deploy and update

`loft-ctl` does not run services from other repositories yet, so artechive is not in `SERVICES`; deploys are manual. `loft-ctl -s artechive prep` checks out `ARTECHIVE_TAG` and creates `deploy/.env`, the deploy key, `known_hosts` and the database folder where they are missing. It keeps existing files and lists required values that are empty and keys a new tag added to `.env.example`. Git fetches run as the checkout's owner, whose SSH key must reach kennl.

First time, after `prep`:

1. Add the printed public key to voyagr (Settings → Deploy keys) as **read-only**.
2. Create the Forgejo user `artechive-bot`, add it to voyagr as an **Administrator** collaborator (it reads other users' permissions) and give it a `write:repository` token for `FORGEJO_BOT_TOKEN`.
3. Fill in `deploy/.env`: the token, `REVIEW_API_KEY`, and check `TZ` (default `America/Los_Angeles`).
4. Add an Uptime Kuma HTTP monitor for `https://artefacts.loft.hsimah.com/healthz` (keyword `ok`).

Each person who submits makes their own Forgejo token with only `read:user` for their agent's MCP configuration.

To deploy or update, bump `ARTECHIVE_TAG` through a PR, then on space-needle after the merge:

```bash
cd /srv/the-loft && git pull
loft-ctl -s artechive prep
sudo docker compose -f /srv/artechive/deploy/compose.yaml up -d --build
loft-ctl -s artechive status
```

Roll back by reverting the tag and repeating.

## Health

`loft-ctl -s artechive status` checks the three containers, the site's `/healthz`, intake's `/healthz` from inside Mushr (the path Caddy takes), that `/api/rules` reaches intake (its one unauthenticated route; the rest answer 401 without a token), and that `status.json`'s live commit is voyagr's `main`. A mismatch is only a warning: sync runs every `SYNC_INTERVAL` seconds and holds back a commit that fails validation (`sudo docker logs artechive-sync`).
