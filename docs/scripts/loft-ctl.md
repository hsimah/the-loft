# loft-ctl

[loft-ctl](../../loft-ctl) manages services declared in `hosts/$(hostname)/host.conf`. The [bashrc.d](../../bashrc.d) alias works from any directory.

| Command | Behavior |
|---|---|
| `start <services> / --all` | Compose `up -d` |
| `stop <services> / --all` | Compose `down` (volumes kept) |
| `restart <services> / --all` | `stop`, then `start`; no pull or build. A failed stop skips the start |
| `rebuild <services> / --all` | `pull` (skipping local builds) and `build` while running, then `down`, `up -d`; **no health check** |
| `health [--json] [services]` | Container and URL checks ([contract](common-sh.md)); `--json` prints [one JSON document](common-sh.md#json-schema) instead of text, same exit code |
| `status [--json] [services]` | One container snapshot, no waiting: state, health, missing expected containers. Exits 0 unless a compose file is missing; read `.ok` for state |
| `update <services> / --all` | Git fetch + fast-forward (`--branch`, default `main`; `--no-pull` skips), rebuild, health |
| `setup` | [Provision this host](setup.md); elevates with sudo; no arguments |
| `deploy clog [--plan] [version]` | Latest or given [Clog](../services/clog.md#deploy-and-update) release on Viking |
| `deploy pawst <site> [tag]` | Latest or given [Pawst](../services/pawst.md#deploy-and-roll-back) release on Viking |
| (none) | Opens the [TUI](#tui) on a TTY; without one, prints usage |
| `-s [name [args...]]` | Run a [host script](#host-scripts); no name lists this host's scripts |

`--all` means this host's manifest, not the fleet. There is no `reload`; use the app's own (e.g. Caddy in [Mushr](../services/mushr.md)).

## Limits

- A failed pull or build stops the rebuild and leaves the group running.
- Removing a service from `SERVICES` doesn't stop it; stop it first.
- On Viking, start/restart/rebuild/update require `/etc/loft/dmz-ready`. Precise production rollouts use merged Compose directly; see the [application platform](../operations/application-platform.md#adding-an-application).
- Run as `adminhabl` (in the Docker group). Only `setup`, `deploy` and `-s` scripts marked `# Requires: root` escalate with sudo.

## Host scripts

`loft-ctl -s|--script <name> [args...]` runs [control-plane/scripts/](../../control-plane/scripts)`<name>.sh` with the arguments unchanged and returns its exit code (`--help` reaches the script). Only names in the host's `SCRIPTS` array in host.conf run; anything else is refused with the host's list. Service parsing and the dmz-ready gate do not apply. `loft-ctl -s` with no name lists the host's scripts; the alias completes names.

Header format, read by the list and the elevation check:

- Line 2: `# <name>.sh — <one-line description>`.
- Optional `# Requires: root` within the first 20 lines: when the caller is not root, `-s` elevates with sudo, as `deploy` does.

Cron entries, systemd units and the kiosk i3 config run `/srv/the-loft/loft-ctl -s <name>`, so a pull or checkout changes them at once. Nothing is installed in `/usr/local/bin`; setup removes the old `loft-*` copies. The path makes no git calls, so root needs no `safe.directory`. Kiosk hosts need `/srv/the-loft` traversable by `rodnik`. `BACKUP_JOBS` from the environment file survives host.conf's array of the same name.

## TUI

Bare `loft-ctl` on a TTY runs [loft-tui.sh](../../control-plane/loft-tui.sh), a [gum](https://github.com/charmbracelet/gum) menu that loops until Quit (exit 0). The header shows host, branch, short SHA and, on the production role, dmz-ready state. Entries appear only when they apply to the host. Without a TTY, bare `loft-ctl` prints usage; `-h` always does. Without gum the TUI exits 1 and points to `loft-ctl setup`.

The **Scripts** entry (hosts with a non-empty `SCRIPTS`) lists only that host's scripts with their descriptions and schedule. Scheduled means a systemd service with a matching `.timer`, or an `/etc/cron.d/loft-*` entry, running `loft-ctl -s <name>`; a service without a timer shows as `systemd service <unit>: <state>`, not scheduled. The last run is the timer's last trigger, or for cron the last line of the entry's log redirect, falling back to the last `CRON` line for it in the journal or `/var/log/syslog`; "not readable" if none is accessible. Picking a script offers Run (optional arguments typed in a prompt) and Show `--help`. Run goes through `loft-ctl -s`, so root scripts prompt for sudo on the TTY; output streams, then `[FAILED: exit N]` shows on failure and Enter returns to the menu.
