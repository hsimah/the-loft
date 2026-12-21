# the-loft

Fleet configuration for The Loft: shared service definitions, per-host configuration and a setup/control plane. Details are in [`docs/`](docs/README.md). Provision a host with [`loft-ctl setup`](docs/scripts/setup.md); operate it with the rest of [loft-ctl](docs/scripts/loft-ctl.md).

## Fleet

| Host | Hardware | Role |
|------|----------|------|
| [space-needle](docs/hosts/space-needle.md) | Minisforum MS-01 (i9, x86_64) | Trusted infrastructure, media and storage |
| [viking](docs/hosts/viking.md) | Raspberry Pi 3 B+ | Production web host (DMZ) |
| [fjord](docs/hosts/fjord.md) | Raspberry Pi 3 B+ | Bluetooth Snapcast client (monitored) |
| [calavera](docs/hosts/calavera.md) | Surface Pro 2 | Downstairs Snapcast client + touch dashboard |
| [woodstock](docs/hosts/woodstock.md) | Surface Pro (1st gen) | Upstairs Snapcast client + touch dashboard |
| [helarctos](docs/hosts/helarctos.md) | Minisforum MS-S1 MAX (Strix Halo, 128 GB) | Local inference for household services; Forgejo Actions runner |

## Services

| Service | Host | Purpose |
|---------|------|---------|
| artechive | space-needle | Artefact archive at `artefacts.loft.hsimah.com`; deployed from `hsimah-services/artechive`, only the [Mushr route](services/mushr/Caddyfile) lives here |
| [capcom](docs/services/capcom.md) | space-needle | Home Assistant |
| [clog](docs/services/clog.md) | viking | Inventory app — Nginx, PHP-FPM, SQLite |
| [houstn](docs/services/houstn.md) | all (hub on space-needle) | Observability — Beszel, Uptime Kuma, Homepage, Glances |
| [howlr](docs/services/howlr.md) | space-needle (server); calavera, woodstock, fjord (clients) | Music Assistant + Snapcast |
| [hubbl](docs/services/hubbl.md) | space-needle | Immich photo library; the only space-needle service published on the tunnel |
| [kennl](docs/services/kennl.md) | space-needle (forge), helarctos (runner) | Forgejo forge and Actions runner |
| [mercurius](docs/services/mercurius.md) | space-needle | Household wiki and documents — SilverBullet and Paperless-ngx, with a network printer that files into Paperless |
| [mushr](docs/services/mushr.md) | space-needle, viking | Caddy + Cloudflare Tunnel + LAN DNS |
| [pawpcorn](docs/services/pawpcorn.md) | space-needle | Plex |
| [pawst](docs/services/pawst.md) | viking | Blog `hsimah.com` |
| [snoot](docs/services/snoot.md) | all | Beszel agent |
| [sputnik](docs/services/sputnik.md) | space-needle; helarctos (`gpu`) | Open WebUI + n8n on llama-swap models; llama-swap on the iGPU |
| [stellarr](docs/services/stellarr.md) | space-needle | *arr stack, LazyLibrarian, Audiobookshelf; Transmission + slskd behind NordVPN |

## Layout

```
hosts/<hostname>/host.conf          # Per-host manifest (services, storage, health checks, public hostnames)
hosts/<hostname>/overrides/...      # Per-host compose overrides
hosts/<hostname>/bootstrap          # Optional host-specific provisioning, sourced by `loft-ctl setup`
hosts/<hostname>/i3/...             # Optional i3 desktop config (when I3_ENABLED)
services/<name>/docker-compose.yml  # Shared service definition
services/<name>/.env.example        # Secret template
control-plane/                      # Shared scripts; scripts/ holds host scripts run by `loft-ctl -s`
control-plane/loft-tui/             # Rust TUI front end for loft-ctl (in progress; the gum TUI is current)
tailnet/policy.json                 # Tailscale admin console policy (applied by hand)
docs/automation/                    # Proposed household AI services (planning notes)
bashrc.d inputrc.d nanorc.d tmux.d  # Dotfiles installed for adminhabl
loft-ctl                            # Host provisioning (setup) and day-to-day control
```

Services are defined once and customized per host by Compose merge with `hosts/<hostname>/overrides/<service>/docker-compose.override.yml`. Prefer Compose profiles inside an existing service (e.g. houstn's `hub`/`metrics`) over new services.

Images are version-tagged or digest-pinned in Compose. Change the pin in Git, then `loft-ctl update <name>`. Read [upgrades](docs/operations/upgrades.md) before touching stateful services.

Viking runs production. Promote the same GitHub release artifact. See the [application platform](docs/operations/application-platform.md).

## CI

[validate.yml](.forgejo/workflows/validate.yml) runs on Forgejo Actions (kennl) and checks every Compose/override/profile combination, `bash -n` on scripts and manifests, the Rust TUI (fmt, clippy, tests, x86_64 and aarch64 musl builds), the firewall units, JSON syntax, the regression tests in `tests/`, and local doc links (`control-plane/check-docs.sh`). nginx, php-fpm and Caddy configs are validated inside the pinned server images — the space-needle Caddyfile against the `Dockerfile.caddy` build, since stock Caddy rejects its Cloudflare DNS directive. Jobs have no Docker daemon or namespaces, so image builds and `nft --check` are not covered.

Hosts declare intended public hostnames in `PUBLIC_HOSTNAMES`; `tests/test-caddy.sh` checks they are first-level, routed and resolved locally, and that nothing publicly routable is undeclared. That is repository intent — the tunnel's live hostname list is in Cloudflare and must be reconciled separately.
