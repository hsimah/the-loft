# Houstn — monitoring and dashboard

[Compose](../../services/houstn/docker-compose.yml) profiles: `hub` (Beszel, Uptime Kuma, Homepage) on space-needle only; `metrics` (host-network Glances on 61208) on every host except lady-grey. Space-needle uses `hub,metrics`. Viking's override runs Glances only. Beszel agents are [Snoot](snoot.md).

## Configuration

- [.env.example](../../services/houstn/.env.example): profiles and `HOMEPAGE_VAR_*` widget credentials.
- Beszel: `/opt/houstn/beszel/data`. Uptime Kuma: `/opt/houstn/uptime/data` (2.x; no rollback to 1.x data).
- Homepage: [homepage-config](../../services/houstn/homepage-config), bind-mounted from the repo.
- Glances: [glances.conf](../../services/houstn/glances.conf). The space-needle override adds `/mammoth` and the remote host mappings (Viking maps to its Tailscale IP).

The Fleet row shows CPU, memory and deployed commit per host from Glances. The commit marker is written by Git hooks on checkout/merge, not by container deploys.

## Alerts

Both apps push to phones through [Capcom](capcom.md)'s Mobile App notify actions (`notify.mobile_app_judge_ito`); ntfy replaces this once deployed. If Capcom is down, no alerts arrive. Configured in each app's UI, not in Git:

- **Uptime Kuma:** a Home Assistant notification, default-enabled on all monitors, to `https://capcom.loft.hsimah.com` with the `uptime-kuma` long-lived token (Hamish's profile → Security).
- **Beszel:** a Shoutrrr URL, `generic://host.docker.internal:8123/api/webhook/<id>?disabletls=yes&template=json`, posting to the Capcom automation **Beszel alert** (webhook trigger, `local_only`; the id is in the automation). The alerts' owner must have the Beszel `admin` role: since 0.19 the hub drops webhooks to private addresses for other users. Alerts: disk above 85% for 10 min on space-needle, status on space-needle, helarctos and Viking. None on lady-grey, which is not always on.

Test the Beszel path on space-needle by POSTing `{"title":…,"message":…}` to `http://localhost:8123/api/webhook/<id>`: HA returns 200 for any id, so only the phone push proves it.

## Operations

```bash
loft-ctl rebuild houstn
loft-ctl health houstn
```

Missing Glances data: host's metrics profile, reachability, Homepage host mapping. Broken widget: inspect its actual API request; a healthy container doesn't mean valid credentials.
