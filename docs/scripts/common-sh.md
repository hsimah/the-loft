# common.sh

[common.sh](../../control-plane/common.sh) is sourced by setup and loft-ctl. Sourcing sets `set -euo pipefail` and loads the host's host.conf, so use a subshell for ad-hoc use:

```bash
(cd /srv/the-loft; source control-plane/common.sh; compose_args_for houstn)
```

| Function | Contract |
|---|---|
| `compose_args_for service` | `-f` args for base + host override (word-split; no spaces in paths) |
| `check_containers args service` | Every active Compose service must be running and healthy (if it has a healthcheck); polls 5 s for up to 30 s |
| `check_url url tier [warn_only]` | 5 s `curl -k`; 5xx and transport failure fail (warn with `warn_only`), other statuses pass |
| `check_endpoint label [warn_only]` | Runs a label's local/lan/ssl URLs |
| `check_web_ui service` | Runs the service's labels from host.conf |

URL checks test that the app answers: 401/403/404 pass, 5xx fails (behind Caddy a 502 means the app is down), and certificates are not verified. Inactive profiles are skipped.

host.conf maps `SERVICE_ENDPOINTS[_WARN]` (service → labels) and `HEALTH_URLS[_WARN]` (`label:tier` → URL). Tests: `bash tests/run.sh`.
