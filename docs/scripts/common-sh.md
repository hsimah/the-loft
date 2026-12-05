# common.sh

[common.sh](../../control-plane/common.sh) is sourced by setup and loft-ctl. Sourcing sets `set -euo pipefail` and loads the host's host.conf, so use a subshell for ad-hoc use:

```bash
(cd /srv/the-loft; source control-plane/common.sh; compose_args_for houstn)
```

| Function | Contract |
|---|---|
| `compose_args_for service` | `-f` args for base + host override (word-split; no spaces in paths) |
| `check_containers args service` | Every active Compose service must be running and healthy (if it has a healthcheck); polls 5 s for up to 30 s |
| `containers_json args timeout` | Same check as JSON (`timeout` 0 = single snapshot); returns 1 where `check_containers` fails |
| `probe_url url [warn_only]` | Sets `URL_CODE`/`URL_RESULT`; shared by `check_url` and the JSON endpoint results |
| `service_health_json service args` | Container + endpoint JSON for one service |
| `check_url url tier [warn_only]` | 5 s `curl -k`; 5xx and transport failure fail (warn with `warn_only`), other statuses pass |
| `endpoint_targets service` | Lists `label tier url warn_only` rows; shared by text and JSON checks |
| `check_web_ui service` | Runs the service's labels from host.conf |

URL checks test that the app answers: 401/403/404 pass, 5xx fails (behind Caddy a 502 means the app is down), and certificates are not verified. Inactive profiles are skipped.

host.conf maps `SERVICE_ENDPOINTS[_WARN]` (service → labels) and `HEALTH_URLS[_WARN]` (`label:tier` → URL). Tests: `bash tests/run.sh`.

## JSON schema

`loft-ctl health --json` and `status --json` print one document on stdout (nothing else; compose errors go to stderr) built from the same results as the text output. `health --json` exits as text mode does (1 if any service fails).

```
health: {host, ok, services: [{service, ok, containers: C, endpoints: [E...]}]}
status: {host, services: [{service} + C]}
C = {ok, containers: [{service, name, state, health|null, ok}], missing: [service...], error?}
E = {label, tier, url, http_code, result: "ok"|"warn"|"fail", warn_only}
```

`containers` lists only active (profile-enabled) services; `missing` is expected services with no container. `health` is null without a Docker healthcheck. `http_code` 0 means no response. `result` `warn` is a warn-only endpoint that would otherwise fail and does not affect `ok`. `status` takes one snapshot; `health` waits like text mode. `error` appears (with `ok` false) when active services can't be resolved, or as `"no compose file"` (with empty `containers`/`endpoints`) for a service lacking one.
