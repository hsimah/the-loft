# calavera

Surface Pro 2, x86_64, Debian 13, 8 GB RAM, touchscreen and powered dock. LAN `192.168.86.35`. Downstairs Snapcast client and Music Assistant touch dashboard. [host.conf](../../hosts/calavera/host.conf) runs Howlr client, Snoot and Houstn metrics; [bootstrap](../../hosts/calavera/bootstrap) owns the desktop.

## Audio

Output is the dock's USB DAC (`CONEXANT CNXT Audio`, ALSA card `Audio`). The dock's 3.5 mm jack does not work under Linux.

```bash
COMPOSE_PROFILES=client
SNAPSERVER_HOST=192.168.86.28
SOUND_DEVICE=plughw:Audio,0
HOST_ID=calavera
```

MA player `ma_calavera` is in Downstairs and All. If the DAC is missing, check **dock power** first — the tablet battery keeps the computer up while dock USB is off.

`loft-dac` (from `AUDIO_*` in host.conf) runs whenever udev sees the card: it disables USB runtime suspend on the DAC (suspend between streams causes a pop or clipped start) and sets the hardware volume to `AUDIO_VOLUME`, since the card otherwise powers up at ~50%. Change the level in host.conf and rerun setup.

```bash
cat /proc/asound/cards
sudo docker logs howlr-snapclient --tail 50
journalctl -u loft-dac
sudo speaker-test -D plughw:Audio,0 -c 2 -t wav -l 2   # with howlr stopped
```

## Desktop and display power

lightdm autologs `rodnik` (video/input/audio only; no sudo/Docker) into i3, which runs `loft-dashboard`: Firefox ESR kiosk on `I3_DASHBOARD_URL` in a restart loop, with service workers off so every start loads the server's current MA frontend (MA UI settings live in the profile's localStorage, per host). `I3_DPI=125` ≈ 130% scale. onboard is the touch keyboard: auto-shown over AT-SPI when a text field takes focus, floating across the bottom of the fullscreen kiosk. `force-to-top` makes it override-redirect, so i3 never manages it: it stays above fullscreen and a tap never makes it the active window, which would deactivate Firefox and close MA's search sheet after one key. i3 docks cannot be used: they are hidden behind fullscreen windows. MA search highlights its top result with `aria-activedescendant`, which Firefox reports as focus leaving the field; setup applies [onboard-active-descendant.patch](../../control-plane/onboard-active-descendant.patch) so onboard keeps the field active (a Debian onboard upgrade reverts it until setup reruns). [loft-keyboard](../../control-plane/scripts/keyboard.sh) applies its settings and selects the Loft layout (digits, letters, Shift with double-tap caps lock, Backspace, Space) and theme from [hosts/calavera/i3/onboard](../../hosts/calavera/i3/onboard). Chromium 150.x crashed here, hence Firefox. Config: [hosts/calavera/i3](../../hosts/calavera/i3).

Bootstrap sets the GRUB background from [grub-background.png](../../hosts/calavera/grub-background.png) (each host sharing this bootstrap ships its own; `GRUB_COLOR_*` in host.conf recolours the menu for light images), masks sleep, ignores the lid, removes auto-rotation and installs [loft-dashboard-power](../../control-plane/scripts/dashboard-power.sh). It watches Snapserver's JSON-RPC over TCP (`192.168.86.28:1705`; MA's own WebSocket gave no events), seeding state from `Server.GetStatus` on connect and reconnecting if an hour of silence and a ping go unanswered (a Snapserver restart can leave a half-open socket; restart the unit to recover sooner), and wakes the screen when a stream in `I3_POWER_GROUPS` plays, blanking after 600 s idle with nothing playing. Stream IDs were read from Snapweb events; recheck them after changing MA groups.

```bash
systemctl status loft-dashboard-power lightdm
journalctl -u loft-dashboard-power --since '10 min ago'
```

Screen never wakes: compare live stream IDs with `/etc/default/loft-dashboard-power`. Never blanks: check playing state and whether input keeps resetting idle; the journal logs `xprintidle`/`xset` failures. Rerun setup after changing URL/DPI or scripts.

## Wi-Fi

Marvell USB adapter `wlx501ac51167c0` under NetworkManager; udev disables USB autosuspend for vendor 1286. Firmware crashes need a **module reload** (`mwifiex_usb`), not just a NetworkManager restart, so the watchdog runs every 2 minutes with `WIFI_FW_MODULE` set explicitly (sysfs discovery returns `usbcore`). Cron needs `/sbin` and `/usr/sbin` on PATH. The watchdog only acts when the interface has no IPv4.

The bootstrap locks the connection to `WIFI_BSSID` in host.conf. Without the lock, NetworkManager runs a background scan every 5 minutes because it sees two BSSIDs, the mesh node's 2.4 and 5 GHz radios. Each scan holds traffic for about 4 s, and Snapclient logs `Not enough frames`, `Time sync request failed` and a reconnect, about 303 s apart. The lock takes effect on the next activation (`sudo nmcli connection up <name>`). If the node is replaced, Wi-Fi will not reconnect until `WIFI_BSSID` is updated or cleared with `sudo nmcli connection modify <name> 802-11-wireless.bssid ''`.

```bash
journalctl -t loft-wifi-watchdog --since '1 day ago'
sudo sh -c '. /etc/default/loft-wifi-watchdog && /usr/local/bin/loft-wifi-watchdog'
```

Setup copies the watchdog to `/usr/local/bin`; rerun setup after changing it.

## Reimage

Reimaging erases the disk and interrupts Downstairs audio.

1. Debian 13 amd64 installer with firmware. Attach Type Cover and dock; hold Volume Down + Power to boot USB.
2. Hostname `calavera`, user `adminhabl`, empty root password, SSH server + standard utilities only (setup installs i3/lightdm).
3. Set up key SSH, install git, clone to `/srv/the-loft` per [fresh host](../scripts/setup.md#fresh-host).
4. Create Howlr (as above), Houstn (`COMPOSE_PROFILES=metrics`) and Snoot (new Beszel system) `.env` files.
5. `/srv/the-loft/loft-ctl setup`, reboot, and verify SSH/sudo, kiosk, audio, metrics and screen wake/blank.
