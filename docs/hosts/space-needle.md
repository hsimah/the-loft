# space-needle

Minisforum MS-01, x86_64, Ubuntu 24.04, wired LAN `192.168.86.28`. Primary server. [host.conf](../../hosts/space-needle/host.conf) owns services, storage directories and health URLs. Runs Howlr `server`, Houstn `hub,metrics`, Sputnik `chat,agent`, Mushr, Pawpcorn, Stellarr, Hubbl, Kennl `forge`, Mercurius and Snoot. Its [bootstrap](../../hosts/space-needle/bootstrap) installs the firewall that limits Mercurius's one route out ([model egress](../services/mercurius.md#model-egress)).

## Storage and networking

`/mammoth` is XFS on `/dev/sda1` (confirm the device on new hardware; setup mounts but never formats). Media and Mercurius's documents and wiki live there. The NVMe is one LVM VG (`ubuntu-vg`), ext4 LVs: `/` (`ubuntu-lv`, 300 GB) holds Docker; `/opt` (`opt`, 60 GB) holds app state and every database; `/srv` (`srv`, 5 GB) holds the checkout and its `.env` files; `/home` (`home`, 20 GB). `/home`, `/opt` and `/srv` are separate so another OS install on the same VG can mount them. A full `/opt` stops Postgres and SQLite apps; grow an LV with `sudo lvextend -r -L +<size> /dev/ubuntu-vg/<lv>` (online; ext4 cannot shrink online). `/mammoth/hubbl` holds the Immich library and, until [OneDrive is retired](../operations/onedrive-migration.md), a staging copy of the imported photos.

[Mushr](../services/mushr.md) provides LAN DNS on `192.168.86.28` plus proxy/tunnel ingress. On the tailnet, space-needle advertises that address as a /32 route for off-LAN household access ([Tailscale](../automation/tailscale.md)); change its flags with `tailscale set`, since `tailscale up` without every existing flag drops the tag and route. Bridge apps join `loft-proxy`; Plex, Music Assistant, Glances, Snoot and dnsmasq use host networking. Only Transmission and slskd share the VPN container's namespace.

[daemon.json](../../daemon.json) sets public upstream DNS for containers. Containers needing loft names set `dns: [192.168.86.28]` explicitly.

## Operations

```bash
cd /srv/the-loft
loft-ctl setup
loft-ctl health
loft-ctl update <service>
```
