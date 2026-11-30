# space-needle

Minisforum MS-01, x86_64, Debian 13 (trixie), wired LAN `192.168.86.28` (DHCP reservation; systemd-networkd matches `enp88s0` by MAC with `ClientIdentifier=mac`). SSH on 22. Secure Boot on (signed shim and GRUB). Primary server. [host.conf](../../hosts/space-needle/host.conf) owns services, storage directories and health URLs. Runs Howlr `server`, Houstn `hub,metrics`, Sputnik `chat,agent`, Mushr, Pawpcorn, Stellarr, Hubbl, Kennl `forge`, Mercurius and Snoot. Its [bootstrap](../../hosts/space-needle/bootstrap) installs the firewall that limits Mercurius's one route out ([model egress](../services/mercurius.md#model-egress)).

## Storage and networking

`/mammoth` is XFS on `/dev/sda1` (confirm the device on new hardware; setup mounts but never formats). Media and Mercurius's documents and wiki live there. The NVMe is one LVM VG (`ubuntu-vg`, named by the original Ubuntu install), ext4 LVs: `/` (`debian-root`, 120 GB, including `/boot`) holds Docker; `/opt` (`opt`, 60 GB) holds app state and every database; `/srv` (`srv`, 5 GB) holds the checkout and its `.env` files; `/home` (`home`, 20 GB). `/home`, `/opt` and `/srv` are separate so another OS install on the same VG can mount them. They and `/mammoth` mount `nofail`, and a Docker drop-in (`RequiresMountsFor`) keeps services from starting without them. The old Ubuntu 24.04 install (`ubuntu-lv`, boot entry `Ubuntu`, SSH on 2002) is the fallback second in `BootOrder` until it is retired ([plans](../../plans/maintenance.md)). A full `/opt` stops Postgres and SQLite apps; grow an LV with `sudo lvextend -r -L +<size> /dev/ubuntu-vg/<lv>` (online; ext4 cannot shrink online). `/mammoth/hubbl` holds the Immich library and, until [OneDrive is retired](../operations/onedrive-migration.md), a staging copy of the imported photos.

[Mushr](../services/mushr.md) provides LAN DNS on `192.168.86.28` plus proxy/tunnel ingress. On the tailnet, space-needle advertises that address as a /32 route for off-LAN household access ([Tailscale](../automation/tailscale.md)); change its flags with `tailscale set`, since `tailscale up` without every existing flag drops the tag and route. Bridge apps join `loft-proxy`; Plex, Music Assistant, Glances, Snoot and dnsmasq use host networking. Only Transmission and slskd share the VPN container's namespace.

[daemon.json](../../daemon.json) sets public upstream DNS for containers. Containers needing loft names set `dns: [192.168.86.28]` explicitly.

## Operations

```bash
cd /srv/the-loft
loft-ctl setup
loft-ctl health
loft-ctl update <service>
```
