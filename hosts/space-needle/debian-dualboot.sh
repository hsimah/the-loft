#!/usr/bin/env bash
# debian-dualboot.sh — turn the debootstrapped trixie at /mnt/debian into a
# bootable space-needle, from the running Ubuntu. Temporary: delete with #165.
#
#   sudo hosts/space-needle/debian-dualboot.sh
#
# Shares /home, /opt, /srv and /mammoth with Ubuntu; never runs at the same
# time. Copies the host's identity (SSH host keys, Tailscale state, /etc/loft,
# adminhabl's password) so nothing has to be re-enrolled. Ubuntu stays
# first in BootOrder; boot Debian once with `efibootmgr --bootnext`.
set -euo pipefail

T=/mnt/debian
ROOT_LV=/dev/ubuntu-vg/debian-root
ESP_UUID=710E-C3D7
ESP_DISK=/dev/nvme0n1
ESP_PART=1
LAN_MAC=58:47:ca:7c:28:39
SUITE=trixie
MIRROR=https://deb.debian.org/debian

die() { echo "debian-dualboot: $*" >&2; exit 1; }
step() { echo "── $*"; }

[[ "$EUID" -eq 0 ]] || die "run with sudo"
[[ "$(findmnt -n -o SOURCE --mountpoint "$T" || true)" == /dev/mapper/ubuntu--vg-debian--root ]] \
  || die "${ROOT_LV} is not mounted at ${T}"
[[ -x "$T/usr/bin/apt-get" ]] || die "${T} has no debootstrapped system"
mountpoint -q /boot/efi || die "/boot/efi is not mounted"
for m in /home /opt /srv; do
  [[ "$(findmnt -n -o SOURCE --mountpoint "$m" || true)" == "/dev/mapper/ubuntu--vg-${m#/}" ]] \
    || die "${m} is not on its own LV yet"
done

# ── Chroot mounts, undone on exit ────────────────────────────────────────────
MOUNTS=()
bind() { # src dst
  mkdir -p "$2"
  mountpoint -q "$2" || { mount --bind "$1" "$2"; MOUNTS=("$2" "${MOUNTS[@]}"); }
}
cleanup() {
  local m
  rm -f "$T/usr/sbin/policy-rc.d"
  for m in "${MOUNTS[@]}"; do umount -l "$m" || true; done
}
trap cleanup EXIT
for m in /dev /dev/pts /proc /sys /sys/firmware/efi/efivars /run /boot/efi; do bind "$m" "$T$m"; done
# Packages must not start services inside the chroot.
printf '#!/bin/sh\nexit 101\n' > "$T/usr/sbin/policy-rc.d"
chmod 755 "$T/usr/sbin/policy-rc.d"
# DNS inside the chroot until systemd-resolved takes over on first boot.
cp --remove-destination /etc/resolv.conf "$T/etc/resolv.conf.chroot"
ln -sf resolv.conf.chroot "$T/etc/resolv.conf"

in_chroot() { chroot "$T" /usr/bin/env DEBIAN_FRONTEND=noninteractive LANG=C.UTF-8 "$@"; }

# ── Base configuration ───────────────────────────────────────────────────────
step "fstab, hostname, timezone"
# nofail on the shared disks lets the boot reach SSH if one is missing (without
# /home there is no authorized_keys, but password login still works). Docker
# requires the data disks (below), so no service starts against an empty /opt.
cat > "$T/etc/fstab" <<EOF
${ROOT_LV}  /          ext4  errors=remount-ro  0 1
UUID=${ESP_UUID}         /boot/efi  vfat  umask=0077,nofail  0 1
/dev/ubuntu-vg/home         /home      ext4  defaults,nofail    0 2
/dev/ubuntu-vg/opt          /opt       ext4  defaults,nofail    0 2
/dev/ubuntu-vg/srv          /srv       ext4  defaults,nofail    0 2
/dev/sda1                   /mammoth   xfs   defaults,nofail    0 0
EOF
mkdir -p "$T/mammoth"
echo space-needle > "$T/etc/hostname"
cat > "$T/etc/hosts" <<'EOF'
127.0.0.1	localhost
127.0.1.1	space-needle
::1		localhost ip6-localhost ip6-loopback
EOF
ln -sf "$(readlink /etc/localtime)" "$T/etc/localtime"
echo 'LANG=C.UTF-8' > "$T/etc/default/locale"

step "apt sources"
rm -f "$T/etc/apt/sources.list"
cat > "$T/etc/apt/sources.list.d/debian.sources" <<EOF
Types: deb
URIs: ${MIRROR}
Suites: ${SUITE} ${SUITE}-updates
Components: main contrib non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg

Types: deb
URIs: https://security.debian.org/debian-security
Suites: ${SUITE}-security
Components: main contrib non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
EOF

# ── Packages ─────────────────────────────────────────────────────────────────
step "packages"
# Debian's GRUB must never reorder NVRAM boot entries: Ubuntu stays first while
# Debian is on trial. Flip this once Debian is the only OS.
echo 'grub-efi-amd64 grub2/update_nvram boolean false' | in_chroot debconf-set-selections
in_chroot apt-get update -qq
# lvm2 first, so the kernel's initramfs can find the root LV.
in_chroot apt-get install -y -qq lvm2
in_chroot apt-get install -y -qq \
  linux-image-amd64 firmware-misc-nonfree intel-microcode \
  grub-efi-amd64 grub-efi-amd64-signed shim-signed efibootmgr \
  openssh-server sudo systemd-resolved systemd-timesyncd \
  ca-certificates curl gnupg git rsync xfsprogs

step "tailscale"
curl -fsSL "https://pkgs.tailscale.com/stable/debian/${SUITE}.noarmor.gpg" \
  -o "$T/usr/share/keyrings/tailscale-archive-keyring.gpg"
curl -fsSL "https://pkgs.tailscale.com/stable/debian/${SUITE}.tailscale-keyring.list" \
  -o "$T/etc/apt/sources.list.d/tailscale.list"
in_chroot apt-get update -qq
in_chroot apt-get install -y -qq tailscale

# ── Identity ─────────────────────────────────────────────────────────────────
step "adminhabl (UID 1000, Ubuntu's password; home is the shared LV)"
if ! in_chroot id adminhabl > /dev/null 2>&1; then
  in_chroot useradd -u 1000 -U -M -d /home/adminhabl -s /bin/bash adminhabl
fi
in_chroot usermod -aG sudo adminhabl
in_chroot usermod -p "$(getent shadow adminhabl | cut -d: -f2)" adminhabl

step "SSH host keys; port 22"
cp -p /etc/ssh/ssh_host_* "$T/etc/ssh/"
grep -q '^AllowUsers adminhabl$' "$T/etc/ssh/sshd_config" || echo 'AllowUsers adminhabl' >> "$T/etc/ssh/sshd_config"

step "Tailscale state and /etc/loft"
rsync -aHAX --numeric-ids /var/lib/tailscale/ "$T/var/lib/tailscale/"
[[ -d /etc/loft ]] && rsync -aHAX --numeric-ids /etc/loft/ "$T/etc/loft/"

# ── Network ──────────────────────────────────────────────────────────────────
step "network: DHCP on the LAN port, identified by MAC for the router's reservation"
cat > "$T/etc/systemd/network/10-lan.network" <<EOF
[Match]
MACAddress=${LAN_MAC}

[Network]
DHCP=ipv4

[DHCPv4]
ClientIdentifier=mac
EOF
in_chroot systemctl enable systemd-networkd systemd-resolved ssh tailscaled

# ── Docker waits for the shared disks ────────────────────────────────────────
mkdir -p "$T/etc/systemd/system/docker.service.d"
cat > "$T/etc/systemd/system/docker.service.d/10-loft-mounts.conf" <<'EOF'
[Unit]
RequiresMountsFor=/opt /srv /mammoth
EOF

# ── Boot loader ──────────────────────────────────────────────────────────────
step "GRUB into EFI/debian (no NVRAM change from the chroot)"
in_chroot grub-install --target=x86_64-efi --efi-directory=/boot/efi \
  --bootloader-id=debian --uefi-secure-boot --no-nvram
in_chroot update-grub
[[ -f /boot/efi/EFI/debian/shimx64.efi ]] || die "shimx64.efi missing from EFI/debian"

step "boot entry: Debian added, Ubuntu kept first"
entry_of() { efibootmgr | sed -n "s/^Boot\([0-9A-F]\{4\}\)\* $1\b.*/\1/p" | head -1; }
ubuntu="$(entry_of Ubuntu)"
[[ -n "$ubuntu" ]] || die "no Ubuntu boot entry"
debian="$(entry_of debian)"
if [[ -z "$debian" ]]; then
  efibootmgr -q -c -d "$ESP_DISK" -p "$ESP_PART" -L debian -l '\EFI\debian\shimx64.efi'
  debian="$(entry_of debian)"
fi
[[ -n "$debian" ]] || die "could not create the Debian boot entry"
efibootmgr -q -o "${ubuntu},${debian}"

# The chroot's resolv.conf goes; systemd-resolved owns it from first boot.
rm -f "$T/etc/resolv.conf" "$T/etc/resolv.conf.chroot"
ln -s ../run/systemd/resolve/stub-resolv.conf "$T/etc/resolv.conf"

efibootmgr | grep -E '^(BootOrder|Boot'"${ubuntu}"'|Boot'"${debian}"')'
echo "Done. Boot Debian once: sudo efibootmgr --bootnext ${debian} && sudo reboot"
echo "A failed boot falls back to Ubuntu on the next power cycle."
