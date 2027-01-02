#!/usr/bin/env bash
# Reproducible unattended/interactive Arch Linux + GNOME 51 installer for HP 250 G6
# (Intel Pentium N4200 / Apollo Lake / HD 505 / AC 3168 / SynPS/2 / Insyde F.72).
# Replaces archinstall with deterministic partitioning, Insyde NVRAM guard (--no-variables),
# Wi-Fi handoff from iwd -> NetworkManager, and tuned bare-metal defaults.
set -euo pipefail
export LC_ALL=C

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -f "$SCRIPT_DIR/local.env" ]]; then
  # shellcheck source=/dev/null
  source "$SCRIPT_DIR/local.env"
fi

TARGET_DISK=""
HP250_USER="${HP250_USER:-arch}"
HP250_HOSTNAME="${HP250_HOSTNAME:-hp250}"
HP250_TIMEZONE="${HP250_TIMEZONE:-Europe/Dublin}"
HP250_REGDOM="${HP250_REGDOM:-IE}"
SSH_PUBKEY=""
if [[ -f "$SCRIPT_DIR/authorized_keys" ]]; then
  SSH_PUBKEY="$SCRIPT_DIR/authorized_keys"
fi
AUTO_YES="no"
DRY_RUN="no"

usage() {
  cat <<'EOF'
Usage: install.sh [options]
  --disk /dev/sdX        Target block device (auto-detected if omitted)
  --user <name>          Admin username (default: local.env HP250_USER or "arch")
  --hostname <name>      System hostname (default: local.env HP250_HOSTNAME or "hp250")
  --timezone <tz>        Timezone (default: Europe/Dublin)
  --regdom <cc>          Wi-Fi regulatory domain ISO code (default: IE)
  --ssh-pubkey <path>    Public key file for authorized_keys (default: ./authorized_keys)
  --yes                  Skip destructive disk confirmation prompt (for SSH runs)
  --dry-run              Validate hardware, target disk, and network without writing
  -h, --help             Show this help
Environment:
  HP250_PASSWORD         Optional password for the created user (passed via stdin to chpasswd)
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --disk)
      [[ $# -ge 2 ]] || { echo "ERROR: --disk requires a device path" >&2; exit 2; }
      TARGET_DISK="$2"
      shift 2
      ;;
    --user)
      [[ $# -ge 2 ]] || { echo "ERROR: --user requires a value" >&2; exit 2; }
      HP250_USER="$2"
      shift 2
      ;;
    --hostname)
      [[ $# -ge 2 ]] || { echo "ERROR: --hostname requires a value" >&2; exit 2; }
      HP250_HOSTNAME="$2"
      shift 2
      ;;
    --timezone)
      [[ $# -ge 2 ]] || { echo "ERROR: --timezone requires a value" >&2; exit 2; }
      HP250_TIMEZONE="$2"
      shift 2
      ;;
    --regdom)
      [[ $# -ge 2 ]] || { echo "ERROR: --regdom requires a value" >&2; exit 2; }
      HP250_REGDOM="$2"
      shift 2
      ;;
    --ssh-pubkey)
      [[ $# -ge 2 ]] || { echo "ERROR: --ssh-pubkey requires a path" >&2; exit 2; }
      SSH_PUBKEY="$2"
      shift 2
      ;;
    --yes)
      AUTO_YES="yes"
      shift
      ;;
    --dry-run)
      DRY_RUN="yes"
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "ERROR: unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ "$DRY_RUN" == "no" ]]; then
  exec > >(tee -a /tmp/hp250-install.log) 2>&1
fi

log() {
  printf '[hp250-install] %s\n' "$*"
}

die() {
  printf '[hp250-install] ERROR: %s\n' "$*" >&2
  exit 1
}

if [[ "$DRY_RUN" == "no" && "${EUID:-$(id -u)}" -ne 0 ]]; then
  die "run as root."
fi

if [[ ! -d /sys/firmware/efi ]]; then
  die "system is not booted in UEFI mode (/sys/firmware/efi missing)."
fi

PRODUCT_NAME="unknown"
if [[ -r /sys/class/dmi/id/product_name ]]; then
  PRODUCT_NAME="$(< /sys/class/dmi/id/product_name)"
fi
log "Detected hardware: $PRODUCT_NAME"

# Hard safety guard against running on the main UX581GV workstation.
if [[ "$PRODUCT_NAME" == *UX581* ]]; then
  die "refusing to run on ASUS UX581 hardware ($PRODUCT_NAME)."
fi

# Any 64-bit UEFI machine will do. What exists only for the quirks of this one model
# (its firmware, touchpad and sound driver) is left out on the others.
IS_HP250="no"
if [[ "$PRODUCT_NAME" == *"HP 250 G6"* ]]; then
  IS_HP250="yes"
else
  log "'$PRODUCT_NAME' is not an HP 250 G6: full firmware set, no model-specific settings."
fi

if [[ ! "$HP250_USER" =~ ^[a-z_][a-z0-9_-]*$ ]]; then
  die "invalid username: $HP250_USER"
fi

if [[ ! "$HP250_HOSTNAME" =~ ^[a-zA-Z0-9][a-zA-Z0-9-]*$ ]]; then
  die "invalid hostname: $HP250_HOSTNAME"
fi

if [[ -n "$SSH_PUBKEY" && ! -s "$SSH_PUBKEY" ]]; then
  die "SSH public key file not found or empty: $SSH_PUBKEY"
fi

# True if the disk holds the installer, the Live ISO, or any filesystem mounted outside /mnt.
# findmnt has no PKNAME column; `lsblk -s` walks up to the disk, also through /dev/mapper/ventoy.
disk_in_use() {
  local disk path src chain mounts mp
  disk="$(readlink -f "$1")"
  for path in "$SCRIPT_DIR" /run/archiso/bootmnt; do
    [[ -d "$path" ]] || continue
    src="$(findmnt -nvo SOURCE -T "$path")" || die "cannot determine which device holds $path."
    [[ "$src" == /dev/* ]] || continue
    chain="$(lsblk -nlspo NAME "$src")" || die "cannot determine which disk holds $path ($src)."
    if grep -xF -- "$disk" <<< "$chain" >/dev/null; then
      return 0
    fi
  done
  mounts="$(lsblk -nlo MOUNTPOINTS "$disk")" || die "cannot read mount points of $disk."
  while IFS= read -r mp; do
    if [[ -n "$mp" && "$mp" != /mnt && "$mp" != /mnt/* ]]; then
      return 0
    fi
  done <<< "$mounts"
  return 1
}

detect_target_disk() {
  local line dev type rm tran model
  local -a candidates=()
  local -a preferred=()
  while IFS= read -r line; do
    read -r dev type <<< "$line"
    [[ "$type" == "disk" ]] || continue
    rm="$(lsblk -dno RM "$dev" 2>/dev/null || true)"
    tran="$(lsblk -dno TRAN "$dev" 2>/dev/null || true)"
    model="$(lsblk -dno MODEL "$dev" 2>/dev/null || true)"
    [[ "$rm" == "0" ]] || continue
    [[ "$tran" == "sata" || "$tran" == "nvme" ]] || continue
    if disk_in_use "$dev"; then
      continue
    fi
    candidates+=("$dev")
    if [[ "$model" == *SD9SN8W* ]]; then
      preferred+=("$dev")
    fi
  done < <(lsblk -dnpo NAME,TYPE)

  if [[ "${#preferred[@]}" -eq 1 ]]; then
    printf '%s\n' "${preferred[0]}"
    return 0
  fi
  if [[ "${#candidates[@]}" -eq 1 ]]; then
    printf '%s\n' "${candidates[0]}"
    return 0
  fi

  echo "Available block devices:" >&2
  lsblk -o NAME,SIZE,TYPE,RM,TRAN,MODEL,FSTYPE,LABEL,MOUNTPOINTS >&2
  die "could not uniquely auto-detect target disk (found ${#candidates[@]} candidates). Pass --disk /dev/sdX."
}

if [[ -z "$TARGET_DISK" ]]; then
  TARGET_DISK="$(detect_target_disk)"
fi

if [[ ! -b "$TARGET_DISK" ]]; then
  die "target disk is not a block device: $TARGET_DISK"
fi

# Guard against wiping the disk hosting the installer itself.
if disk_in_use "$TARGET_DISK"; then
  die "refusing to wipe $TARGET_DISK: it hosts this installer or has mounted filesystems."
fi

TARGET_MODEL="$(lsblk -dno MODEL "$TARGET_DISK" 2>/dev/null || true)"
TARGET_SIZE="$(lsblk -dno SIZE "$TARGET_DISK" 2>/dev/null || true)"

check_network() {
  curl -fsS --max-time 8 https://geo.mirror.pkgbuild.com/iso/latest/sha256sums.txt >/dev/null 2>&1
}

find_wifi_iface() {
  local dev
  for dev in /sys/class/net/*/wireless; do
    if [[ -d "$dev" ]]; then
      basename "$(dirname "$dev")"
      return 0
    fi
  done
  return 1
}

connect_wifi_iwd() {
  command -v iwctl >/dev/null 2>&1 || die "no internet and iwctl is unavailable."
  local iface ssid pass i
  iface="$(find_wifi_iface || true)"
  [[ -n "$iface" ]] || die "no wireless interface detected."
  log "Scanning Wi-Fi on $iface..."
  iwctl station "$iface" scan || true
  sleep 2
  iwctl station "$iface" get-networks || true
  echo ""
  read -r -p "Wi-Fi SSID: " ssid
  [[ -n "$ssid" ]] || die "empty SSID."
  read -r -s -p "Wi-Fi passphrase (leave empty for open network): " pass
  echo ""
  if [[ -n "$pass" ]]; then
    iwctl --passphrase "$pass" station "$iface" connect "$ssid"
  else
    iwctl station "$iface" connect "$ssid"
  fi
  for ((i = 0; i < 20; i++)); do
    if check_network; then
      return 0
    fi
    sleep 1
  done
  die "internet still unreachable after Wi-Fi connect."
}

if [[ "$DRY_RUN" == "yes" ]]; then
  net_status="offline"
  if check_network; then
    net_status="online"
  fi
  echo "=== INSTALL DRY RUN ==="
  echo "Hardware:    $PRODUCT_NAME"
  echo "Target disk: $TARGET_DISK ($TARGET_SIZE, ${TARGET_MODEL:-unknown})"
  echo "User:        $HP250_USER"
  echo "Hostname:    $HP250_HOSTNAME"
  echo "Timezone:    $HP250_TIMEZONE"
  echo "Regdom:      $HP250_REGDOM"
  echo "SSH pubkey:  ${SSH_PUBKEY:-none (PasswordAuthentication will stay enabled)}"
  echo "Bootloader:  systemd-boot"
  echo "HP 250 G6:   $IS_HP250 (settings for this model)"
  echo "Network:     $net_status"
  exit 0
fi

echo ""
log "Target disk plan (ALL DATA ON $TARGET_DISK WILL BE ERASED):"
lsblk -o NAME,SIZE,MODEL,TRAN,RM,FSTYPE,LABEL,MOUNTPOINTS "$TARGET_DISK"
echo "  User:       $HP250_USER"
echo "  Hostname:   $HP250_HOSTNAME"
echo "  Timezone:   $HP250_TIMEZONE"
echo "  Regdom:     $HP250_REGDOM"
echo "  SSH pubkey: ${SSH_PUBKEY:-none}"
echo ""

if [[ "$AUTO_YES" == "no" ]]; then
  read -r -p "Type YES to wipe $TARGET_DISK and install Arch Linux: " confirm
  [[ "$confirm" == "YES" ]] || die "aborted by user."
fi

if ! check_network; then
  log "No internet access detected; starting interactive Wi-Fi setup..."
  connect_wifi_iwd
fi
log "Network connectivity verified."
timedatectl set-ntp true || true

# Clean up any leftover mount on /mnt before partitioning.
if mountpoint -q /mnt/boot; then
  umount /mnt/boot
fi
if mountpoint -q /mnt; then
  umount -R /mnt
fi

log "Partitioning $TARGET_DISK (GPT: 1G ESP + ext4 root)..."
wipefs -af "$TARGET_DISK"
sgdisk --zap-all "$TARGET_DISK"
sgdisk \
  -n 1:0:+1G -t 1:ef00 -c 1:HP250_ESP \
  -n 2:0:0   -t 2:8300 -c 2:hp250-root \
  "$TARGET_DISK"
partprobe "$TARGET_DISK"
udevadm settle

if [[ "$TARGET_DISK" == *nvme* || "$TARGET_DISK" == *mmcblk* ]]; then
  ESP_PART="${TARGET_DISK}p1"
  ROOT_PART="${TARGET_DISK}p2"
else
  ESP_PART="${TARGET_DISK}1"
  ROOT_PART="${TARGET_DISK}2"
fi
[[ -b "$ESP_PART" && -b "$ROOT_PART" ]] || die "expected partitions not found: $ESP_PART $ROOT_PART"

log "Formatting $ESP_PART (FAT32) and $ROOT_PART (ext4 fast_commit)..."
mkfs.fat -F 32 -n HP250_ESP "$ESP_PART"
mkfs.ext4 -F -L hp250-root -O fast_commit,orphan_file -b 4096 -I 256 "$ROOT_PART"

log "Mounting target filesystems..."
mount -o noatime,lazytime,commit=30,dioread_nolock "$ROOT_PART" /mnt
mkdir -p /mnt/boot
mount -o fmask=0077,dmask=0077 "$ESP_PART" /mnt/boot

# Speed up downloads on Live ISO pacman.
sed -i -E 's/^#?ParallelDownloads.*/ParallelDownloads = 8/; s/^#Color$/Color/' /etc/pacman.conf

# Standard x86_64 Arch packages only (Pentium N4200 / Goldmont has no AVX/AVX2).
PACKAGES=(
  base linux mkinitcpio lz4
  dosfstools e2fsprogs sudo openssh networkmanager chrony wireless-regdb
  zram-generator pacman-contrib git base-devel ripgrep jaq python
  mesa libva-utils
  pipewire pipewire-alsa pipewire-pulse pipewire-jack wireplumber gst-plugin-pipewire
  gst-plugins-good gst-plugins-bad gst-libav rtkit
  bluez bluez-utils
  gdm gnome-shell gnome-session gnome-settings-daemon gnome-control-center
  gnome-keyring xdg-desktop-portal-gnome xdg-user-dirs-gtk
  nautilus gvfs gvfs-mtp ptyxis loupe papers gnome-text-editor
  gnome-calculator gnome-disk-utility resources gnome-backgrounds
  adw-gtk-theme wl-clipboard noto-fonts noto-fonts-cjk noto-fonts-emoji
  ttf-ubuntu-font-family terminus-font telegram-desktop
)

if [[ "$IS_HP250" == "yes" ]]; then
  PACKAGES+=(linux-firmware-intel intel-ucode vulkan-intel intel-media-driver)
else
  PACKAGES+=(
    linux-firmware sof-firmware intel-ucode amd-ucode
    vulkan-intel vulkan-radeon vulkan-nouveau intel-media-driver
  )
fi

log "Installing base Arch Linux + GNOME 51 via pacstrap..."
pacstrap -K /mnt "${PACKAGES[@]}"

ROOT_UUID="$(blkid -s UUID -o value "$ROOT_PART")"
ROOT_PARTUUID="$(blkid -s PARTUUID -o value "$ROOT_PART")"
ESP_UUID="$(blkid -s UUID -o value "$ESP_PART")"
[[ -n "$ROOT_UUID" && -n "$ROOT_PARTUUID" && -n "$ESP_UUID" ]] || die "failed to read partition UUIDs."

log "Writing /etc/fstab..."
cat > /mnt/etc/fstab <<EOF
# /dev/sda2 (hp250-root)
UUID=$ROOT_UUID / ext4 rw,noatime,lazytime,commit=30,dioread_nolock,errors=remount-ro 0 1
# /dev/sda1 (HP250_ESP)
UUID=$ESP_UUID /boot vfat rw,relatime,fmask=0077,dmask=0077,codepage=437,iocharset=ascii,shortname=mixed,utf8,errors=remount-ro 0 2
EOF

log "Configuring locale, timezone, hostname, and pacman..."
ln -sf "/usr/share/zoneinfo/$HP250_TIMEZONE" /mnt/etc/localtime
sed -i -E 's/^#(en_US\.UTF-8 UTF-8)/\1/; s/^#(ru_RU\.UTF-8 UTF-8)/\1/' /mnt/etc/locale.gen
cat > /mnt/etc/locale.conf <<'EOF'
LANG=ru_RU.UTF-8
LANGUAGE=ru_RU:ru
EOF
cat > /mnt/etc/vconsole.conf <<'EOF'
KEYMAP=ru
FONT=ter-116b
XKBLAYOUT=ru,us
XKBVARIANT=,
EOF
printf '%s\n' "$HP250_HOSTNAME" > /mnt/etc/hostname
cat > /mnt/etc/hosts <<EOF
127.0.0.1 localhost
::1       localhost
127.0.1.1 ${HP250_HOSTNAME}.localdomain ${HP250_HOSTNAME}
EOF
install -d -m 755 /mnt/etc/conf.d
printf 'WIRELESS_REGDOM="%s"\n' "$HP250_REGDOM" > /mnt/etc/conf.d/wireless-regdom
sed -i -E 's/^#?ParallelDownloads.*/ParallelDownloads = 8/; s/^#Color$/Color/' /mnt/etc/pacman.conf

log "Configuring mkinitcpio..."
IS_HP250="$IS_HP250" python3 - <<'PY'
import os, pathlib, re

p = pathlib.Path("/mnt/etc/mkinitcpio.conf")
text = p.read_text(encoding="utf-8")
if os.environ["IS_HP250"] == "yes":
    text = re.sub(r"^MODULES=\(.*\)$", "MODULES=(i915)", text, flags=re.M)
text = re.sub(
    r"^HOOKS=\(.*\)$",
    "HOOKS=(base udev autodetect microcode modconf kms keyboard keymap consolefont block filesystems fsck)",
    text,
    flags=re.M,
)
if re.search(r'^#?COMPRESSION=".*"$', text, flags=re.M):
    text = re.sub(r'^#?COMPRESSION=".*"$', 'COMPRESSION="lz4"', text, flags=re.M)
else:
    text += '\nCOMPRESSION="lz4"\n'
p.write_text(text, encoding="utf-8")
PY

[[ "$IS_HP250" == "no" ]] || grep -q '^MODULES=(i915)' /mnt/etc/mkinitcpio.conf || die "mkinitcpio MODULES check failed"
grep -q '^COMPRESSION="lz4"' /mnt/etc/mkinitcpio.conf || die "mkinitcpio COMPRESSION check failed"

if [[ "$IS_HP250" == "yes" ]]; then
  log "Installing systemd-boot without NVRAM writes (Insyde F.72 guard)..."
  arch-chroot /mnt bootctl install --no-variables
else
  log "Installing systemd-boot..."
  arch-chroot /mnt bootctl install
fi
install -d -m 755 /mnt/boot/loader/entries
cat > /mnt/boot/loader/loader.conf <<'EOF'
default arch.conf
timeout 0
console-mode max
editor no
EOF
if [[ "$IS_HP250" == "yes" ]]; then
  BOOT_TITLE="Arch Linux (HP 250 G6)"
  # Preserve PS/2 auxiliary channel: HP 250 G6 touchpad is SynPS/2 on i8042/serio1.
  # efi=noruntime prevents Insyde F.72 EFI Runtime Services page faults/taint.
  BOOT_OPTIONS="iommu=pt efi=noruntime psmouse.synaptics_intertouch=1 quiet loglevel=2 nowatchdog zswap.enabled=0 cpuidle.governor=teo init_on_alloc=0 init_on_free=0 audit=0 tsc=reliable clocksource=tsc"
else
  BOOT_TITLE="Arch Linux"
  BOOT_OPTIONS="quiet loglevel=3 zswap.enabled=0"
fi
cat > /mnt/boot/loader/entries/arch.conf <<EOF
title   ${BOOT_TITLE}
linux   /vmlinuz-linux
initrd  /initramfs-linux.img
options root=PARTUUID=${ROOT_PARTUUID} ro rootwait rootfstype=ext4 ${BOOT_OPTIONS}
EOF

log "Applying system settings..."
install -d -m 755 \
  /mnt/etc/systemd/resolved.conf.d \
  /mnt/etc/NetworkManager/conf.d \
  /mnt/etc/NetworkManager/dispatcher.d \
  /mnt/etc/NetworkManager/system-connections \
  /mnt/etc/sysctl.d \
  /mnt/etc/tmpfiles.d \
  /mnt/etc/udev/rules.d \
  /mnt/etc/modprobe.d \
  /mnt/etc/systemd/journald.conf.d \
  /mnt/etc/systemd/system.conf.d \
  /mnt/etc/systemd/user.conf.d \
  /mnt/etc/pacman.d/hooks \
  /mnt/etc/dconf/profile \
  /mnt/etc/dconf/db/local.d \
  /mnt/etc/polkit-1/rules.d \
  /mnt/etc/gdm \
  /mnt/etc/ssh/sshd_config.d

cat > /mnt/etc/systemd/resolved.conf.d/quad9.conf <<'EOF'
[Resolve]
DNS=9.9.9.9#dns.quad9.net 149.112.112.112#dns.quad9.net 2620:fe::fe#dns.quad9.net 2620:fe::9#dns.quad9.net
DNSOverTLS=yes
DNSSEC=false
Domains=~.
MulticastDNS=no
LLMNR=no
FallbackDNS=
EOF
ln -sf ../run/systemd/resolve/stub-resolv.conf /mnt/etc/resolv.conf

cat > /mnt/etc/NetworkManager/conf.d/10-dns.conf <<'EOF'
[main]
dns=none
rc-manager=unmanaged
systemd-resolved=false
EOF

cat > /mnt/etc/NetworkManager/conf.d/20-wifi-powersave.conf <<'EOF'
[connection]
wifi.powersave = 2
EOF

cat > /mnt/etc/NetworkManager/conf.d/30-hp250-privacy.conf <<'EOF'
[device]
wifi.scan-rand-mac-address=yes

[connection]
wifi.cloned-mac-address=stable
ipv6.ip6-privacy=2
EOF

cat > /mnt/etc/chrony.conf <<'EOF'
server time.cloudflare.com iburst nts offline
server nts.netnod.se iburst nts offline
server ptbtime1.ptb.de iburst nts offline
server ptbtime2.ptb.de iburst nts offline
server ntppool1.time.nl iburst nts offline

minsources 3
driftfile /var/lib/chrony/drift
ntsdumpdir /var/lib/chrony
makestep 1.0 3
rtcsync
leapsectz right/UTC
cmdport 0
EOF

cat > /mnt/etc/NetworkManager/dispatcher.d/20-chrony-online <<'EOF'
#!/bin/sh
IFACE="$1"
ACTION="$2"
[ "$IFACE" = "lo" ] && exit 0
case "$ACTION" in
  up|dhcp4-change|dhcp6-change)
    /usr/bin/chronyc online >/dev/null 2>&1 || true
    ;;
  down)
    if ! /usr/bin/nmcli -t -f STATE general 2>/dev/null | grep -q '^connected'; then
      /usr/bin/chronyc offline >/dev/null 2>&1 || true
    fi
    ;;
esac
exit 0
EOF
chmod 755 /mnt/etc/NetworkManager/dispatcher.d/20-chrony-online

cat > /mnt/etc/systemd/zram-generator.conf <<'EOF'
[zram0]
zram-size = min(ram / 2, 8192)
compression-algorithm = lz4
EOF

cat > /mnt/etc/sysctl.d/99-hp250-net-vm.conf <<'EOF'
-net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
net.ipv4.tcp_fastopen = 3
net.ipv4.tcp_slow_start_after_idle = 0
net.ipv4.tcp_mtu_probing = 1
net.ipv6.conf.all.use_tempaddr = 2
net.ipv6.conf.default.use_tempaddr = 2
net.ipv4.conf.all.rp_filter = 2
net.ipv4.conf.default.rp_filter = 2
net.ipv4.conf.all.accept_redirects = 0
net.ipv4.conf.default.accept_redirects = 0
net.ipv6.conf.all.accept_redirects = 0
net.ipv6.conf.default.accept_redirects = 0
net.ipv4.conf.all.send_redirects = 0
net.ipv4.conf.default.send_redirects = 0

vm.swappiness = 100
vm.vfs_cache_pressure = 50
vm.dirty_background_bytes = 33554432
vm.dirty_bytes = 134217728
vm.watermark_boost_factor = 0
vm.compaction_proactiveness = 0
kernel.timer_migration = 0
fs.inotify.max_user_watches = 524288
EOF

cat > /mnt/etc/tmpfiles.d/hp250-mm.conf <<'EOF'
w! /sys/kernel/mm/transparent_hugepage/defrag - - - - defer+madvise
w! /sys/kernel/mm/transparent_hugepage/khugepaged/max_ptes_none - - - - 0
w! /sys/kernel/mm/transparent_hugepage/hugepages-64kB/enabled - - - - inherit
w! /sys/kernel/mm/transparent_hugepage/shmem_enabled - - - - within_size
w! /sys/kernel/mm/transparent_hugepage/hugepages-128kB/enabled - - - - madvise
w! /sys/kernel/mm/transparent_hugepage/hugepages-256kB/enabled - - - - madvise
w! /sys/kernel/mm/transparent_hugepage/hugepages-512kB/enabled - - - - madvise
w! /sys/kernel/mm/lru_gen/min_ttl_ms - - - - 1000
EOF

# On Linux 6.x/7.x queue/iostats=0 must be written strictly BEFORE queue/read_ahead_kb.
cat > /mnt/etc/udev/rules.d/61-hp250-sata-fast.rules <<'EOF'
ACTION=="add|change", KERNEL=="sd[a-z]", ATTR{queue/rotational}=="0", ATTR{queue/iostats}="0", ATTR{queue/read_ahead_kb}="128", ATTR{queue/rq_affinity}="2", ATTR{queue/add_random}="0"
ACTION=="add", SUBSYSTEM=="scsi_host", KERNEL=="host*", ATTR{link_power_management_policy}="max_performance"
EOF

cat > /mnt/etc/modprobe.d/nowatchdog.conf <<'EOF'
blacklist iTCO_wdt
blacklist iTCO_vendor_support
blacklist sp5100_tco
blacklist wdat_wdt
EOF

if [[ "$IS_HP250" == "yes" ]]; then
cat > /mnt/etc/modprobe.d/hp250-wifi.conf <<'EOF'
options iwlwifi power_save=0
options iwlmvm power_scheme=1
EOF

cat > /mnt/etc/modprobe.d/hp250-audio.conf <<'EOF'
options snd-intel-dspcfg dsp_driver=1
options snd_hda_intel power_save=0
EOF
fi

cat > /mnt/etc/systemd/journald.conf.d/10-hp250-size.conf <<'EOF'
[Journal]
Storage=persistent
SystemMaxUse=64M
EOF

cat > /mnt/etc/systemd/system.conf.d/10-shutdown.conf <<'EOF'
[Manager]
DefaultTimeoutStopSec=3s
EOF
cat > /mnt/etc/systemd/user.conf.d/10-shutdown.conf <<'EOF'
[Manager]
DefaultTimeoutStopSec=3s
EOF

cat > /mnt/etc/pacman.d/hooks/95-hp250-clean-pkgcache.hook <<'EOF'
[Trigger]
Operation = Install
Operation = Upgrade
Type = Package
Target = *

[Action]
Description = Cleaning pacman package cache (keep 0 old versions)...
When = PostTransaction
Exec = /usr/bin/paccache -rk0
EOF

# bluetoothd reads only main.conf (no main.conf.d drop-ins).
sed -i -E 's/^#?AutoEnable=.*/AutoEnable=false/' /mnt/etc/bluetooth/main.conf
grep -q '^AutoEnable=false$' /mnt/etc/bluetooth/main.conf || die "bluetooth AutoEnable check failed"

cat > /mnt/etc/environment <<'EOF'
LIBVA_DRIVER_NAME=iHD
MOZ_ENABLE_WAYLAND=1
ELECTRON_OZONE_PLATFORM_HINT=auto
QT_QPA_PLATFORM=wayland
LANGUAGE=ru_RU:ru
EOF

cat > /mnt/etc/dconf/profile/user <<'EOF'
user-db:user
system-db:local
EOF

cat > /mnt/etc/dconf/db/local.d/01-hp250-defaults <<'EOF'
[org/gnome/desktop/session]
idle-delay=uint32 0

[org/gnome/settings-daemon/plugins/power]
idle-dim=false
sleep-inactive-ac-type='nothing'

[org/gnome/desktop/interface]
color-scheme='prefer-dark'
gtk-theme='adw-gtk3-dark'
font-name='Ubuntu 11'
monospace-font-name='Ubuntu Mono 11'
clock-show-weekday=true

[org/gnome/desktop/input-sources]
sources=[('xkb', 'us'), ('xkb', 'ru')]
EOF

log "Creating user '$HP250_USER' with passwordless sudo, polkit, and GDM autologin..."
arch-chroot /mnt useradd -m -G wheel,audio,video,input -s /bin/bash "$HP250_USER"

PASSWORD_SET="no"
if [[ -n "${HP250_PASSWORD:-}" ]]; then
  printf '%s:%s\n' "$HP250_USER" "$HP250_PASSWORD" | arch-chroot /mnt chpasswd
  PASSWORD_SET="yes"
elif [[ "$AUTO_YES" == "no" ]]; then
  log "Set login password for $HP250_USER (used for tty/SSH fallback):"
  arch-chroot /mnt passwd "$HP250_USER"
  PASSWORD_SET="yes"
else
  # Allow SSH PubkeyAuthentication with UsePAM yes while disabling password login.
  arch-chroot /mnt usermod -p '*' "$HP250_USER"
  # No password can unlock the session, so do not let GNOME lock it (Win+L, lid close).
  cat > /mnt/etc/dconf/db/local.d/02-hp250-no-password <<'EOF'
[org/gnome/desktop/screensaver]
lock-enabled=false

[org/gnome/desktop/lockdown]
disable-lock-screen=true
EOF
fi

printf '%%wheel ALL=(ALL:ALL) NOPASSWD: ALL\n' > /mnt/etc/sudoers.d/10-wheel-nopasswd
chmod 440 /mnt/etc/sudoers.d/10-wheel-nopasswd
arch-chroot /mnt visudo -cf /etc/sudoers.d/10-wheel-nopasswd

cat > /mnt/etc/polkit-1/rules.d/49-nopasswd_global.rules <<'EOF'
polkit.addRule(function(action, subject) {
    if (subject.isInGroup("wheel")) {
        return polkit.Result.YES;
    }
});
EOF

cat > /mnt/etc/gdm/custom.conf <<EOF
[daemon]
AutomaticLoginEnable=True
AutomaticLogin=${HP250_USER}
EOF

if [[ -n "$SSH_PUBKEY" ]]; then
  log "Installing SSH authorized_keys and locking sshd to key auth..."
  install -d -m 700 "/mnt/home/$HP250_USER/.ssh" /mnt/root/.ssh
  install -m 600 "$SSH_PUBKEY" "/mnt/home/$HP250_USER/.ssh/authorized_keys"
  install -m 600 "$SSH_PUBKEY" /mnt/root/.ssh/authorized_keys
  arch-chroot /mnt chown -R "${HP250_USER}:${HP250_USER}" "/home/${HP250_USER}/.ssh"
  cat > /mnt/etc/ssh/sshd_config.d/10-hp250-lan.conf <<'EOF'
PubkeyAuthentication yes
PasswordAuthentication no
PermitRootLogin prohibit-password
EOF
else
  cat > /mnt/etc/ssh/sshd_config.d/10-hp250-lan.conf <<'EOF'
PubkeyAuthentication yes
PasswordAuthentication yes
PermitRootLogin no
EOF
fi

log "Migrating Live ISO iwd Wi-Fi profiles (if any) to NetworkManager..."
python3 - <<'PY'
import configparser, os, pathlib, re, uuid

iwd_dir = pathlib.Path("/var/lib/iwd")
nm_dir = pathlib.Path("/mnt/etc/NetworkManager/system-connections")
if not iwd_dir.is_dir():
    print("  No /var/lib/iwd directory found; skipping.")
    raise SystemExit(0)

count = 0
for psk_file in sorted(iwd_dir.glob("*.psk")):
    stem = psk_file.stem
    if stem.startswith("="):
        try:
            ssid = bytes.fromhex(stem[1:]).decode("utf-8")
        except ValueError:
            print(f"  Skipping unreadable hex SSID file: {psk_file.name}")
            continue
    else:
        ssid = stem

    cp = configparser.RawConfigParser()
    cp.optionxform = str
    cp.read(psk_file, encoding="utf-8")
    if not cp.has_section("Security"):
        continue
    sec = cp["Security"]
    psk = sec.get("Passphrase") or sec.get("PreSharedKey")
    if not psk:
        continue

    safe = re.sub(r"[^A-Za-z0-9._-]+", "_", ssid).strip("_") or "wifi"
    conn_id = ssid.replace("\n", " ").replace("\r", " ")
    out_path = nm_dir / f"{safe}.nmconnection"
    content = (
        "[connection]\n"
        f"id={conn_id}\n"
        f"uuid={uuid.uuid4()}\n"
        "type=wifi\n"
        "autoconnect=true\n\n"
        "[wifi]\n"
        "mode=infrastructure\n"
        f"ssid={conn_id}\n\n"
        "[wifi-security]\n"
        "key-mgmt=wpa-psk\n"
        f"psk={psk}\n\n"
        "[ipv4]\n"
        "method=auto\n"
        "ignore-auto-dns=true\n\n"
        "[ipv6]\n"
        "method=auto\n"
        "ignore-auto-dns=true\n"
    )
    out_path.write_text(content, encoding="utf-8")
    os.chmod(out_path, 0o600)
    count += 1
    print(f"  Migrated Wi-Fi profile: {conn_id}")

if count == 0:
    print("  No iwd .psk profiles found to migrate.")
PY

log "Generating locales, dconf database, initramfs, and enabling services..."
arch-chroot /mnt locale-gen
arch-chroot /mnt dconf update
arch-chroot /mnt mkinitcpio -P
arch-chroot /mnt systemctl enable \
  NetworkManager \
  systemd-resolved \
  chronyd \
  sshd \
  gdm \
  fstrim.timer \
  bluetooth

log "Verifying installed boot artifacts..."
for required in \
  /mnt/boot/EFI/BOOT/BOOTX64.EFI \
  /mnt/boot/loader/entries/arch.conf \
  /mnt/boot/initramfs-linux.img \
  /mnt/etc/fstab \
  /mnt/etc/ssh/sshd_config.d/10-hp250-lan.conf; do
  [[ -s "$required" ]] || die "verification failed: missing $required"
done

sync

echo ""
echo "============================================================"
echo "ARCH LINUX + GNOME 51 INSTALL COMPLETE"
echo "============================================================"
echo "Target disk: $TARGET_DISK (ESP: $ESP_PART, Root: $ROOT_PART)"
echo "User:        $HP250_USER (GDM autologin, passwordless sudo)"
echo "Hostname:    $HP250_HOSTNAME"
if [[ "$PASSWORD_SET" == "no" ]]; then
  echo "Note:        No password set (key-only SSH + GDM autologin)."
  echo "             Screen lock is disabled. To set a password and enable the lock:"
  echo "             sudo passwd $HP250_USER && sudo rm /etc/dconf/db/local.d/02-hp250-no-password && sudo dconf update"
fi
echo "Bootloader:  systemd-boot, /boot/EFI/BOOT/BOOTX64.EFI"
echo "Log file:    /tmp/hp250-install.log"
echo "Next step:   reboot (remove the USB flash drive after shutdown)"
echo "============================================================"
