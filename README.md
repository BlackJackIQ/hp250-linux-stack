# hp250g6-linux-stack

Reproducible **Arch Linux + GNOME 51 (Wayland)** bare-metal installer and tuned configuration baseline for the **HP 250 G6 (`2XZ15ES#ACB`, board `832E`, Insyde BIOS `F.72`)**.

Ported from the field-tested [`ux581-linux-stack`](https://github.com/BlackJackIQ/ux581-linux-stack) workflow — distilled down to the exact hardware quirks of Apollo Lake / Goldmont with **zero `archinstall` prompts**.

## Hardware Profile & Mandatory Quirks

- **CPU:** Intel Pentium N4200 (`4C/4T`, Apollo Lake / `goldmont`) — **no AVX/AVX2**, so only standard `x86_64` Arch repositories are used (no `x86-64-v3` packages).
- **GPU:** Intel HD Graphics 505 (`8086:5a84`, Broxton Gen9 LP) — `i915` + `intel-media-driver` (`iHD`), `mesa`, `vulkan-intel`.
- **Wi-Fi / Bluetooth:** Intel Dual Band Wireless-AC 3168 (`8086:24fb` / `8087:0aa7`) — firmware (`bxt_dmc_ver1_07.bin`, `iwlwifi-3168-29.ucode`, `ibt-hw-37.8.10-fw-22.50.19.14.f.bseq`) provided by `core/linux-firmware-intel`.
- **Audio:** Intel Apollo Lake HDA (`8086:5a98`, `snd_hda_intel` + `Realtek ALC3227`, `dsp_driver=1`).
- **Touchpad:** `SynPS/2 Synaptics TouchPad` on `i8042/serio1` — PS/2 auxiliary channel is strictly preserved in kernel cmdline.
- **Storage:** SanDisk `SD9SN8W-128G-1006` (`119.2 GiB`, SATA AHCI, GPT).
- **Power:** Runs stationary on AC power (battery removed) — `dconf` defaults disable idle blanking/dimming and AC suspend.
- **Insyde `F.72` UEFI Runtime Quirk:** Kernel logs show firmware page faults inside EFI Runtime Services (`efi_crash_gracefully_on_page_fault`). `systemd-boot` is installed strictly with **`bootctl install --no-variables`** so it boots cleanly from the fallback path `\EFI\BOOT\BOOTX64.EFI` without touching NVRAM.

## Repository Layout

- `installer/hp.sh` — Short interactive Ventoy USB launcher (`Live SSH` / `Full Install` / `Dry-Run`).
- `installer/live-ssh.sh` — Brings up Wi-Fi via `iwd` (if offline), installs `authorized_keys`, enables `sshd` with key-only root login, and prints the LAN IPv4 address.
- `installer/install.sh` — Complete unattended/interactive Arch Linux + GNOME 51 installer with safety guards (refuses non-UEFI or `UX581` DMI), auto-detects the internal SanDisk SATA SSD, partitions GPT (`1G` FAT32 ESP + `ext4 fast_commit`), migrates Live ISO `iwd` Wi-Fi profiles directly into `NetworkManager`, and applies tuned defaults.

## Quick Start (Ventoy + Arch Live ISO)

Copy `installer/` into `/Files/hp250/` on your Ventoy USB drive (and optionally place your own `authorized_keys` and `local.env` there — both are `.gitignore`d):

```bash
# Optional /Files/hp250/local.env
HP250_USER="youruser"
HP250_HOSTNAME="hp250g6"
HP250_TIMEZONE="Europe/Dublin"
HP250_REGDOM="IE"
```

Boot the official Arch Linux ISO on the HP 250 G6 (`F9` Boot Menu -> Ventoy), then run:

```bash
mkdir -p /u && mount -o ro LABEL=UX581_USB /u && bash /u/hp.sh
```

Choose option `1` to enable Wi-Fi + SSH and finish installation remotely from your workstation (`bash /u/Files/hp250/install.sh --yes`), or option `2` to install directly on the laptop.

### Dry-Run Verification

```bash
bash installer/install.sh --dry-run
```

## Tuned Defaults Applied by `install.sh`

- **Filesystem & I/O:** `ext4` with `fast_commit,orphan_file,noatime,lazytime,commit=30,dioread_nolock`; SATA SSD udev rule writes `queue/iostats=0` strictly before `queue/read_ahead_kb=128`, `rq_affinity=2`, `add_random=0`, and AHCI `max_performance`.
- **Memory:** `zram0` (`min(ram / 2, 8192)` MiB, `lz4`), `vm.swappiness=100`, `THP defer+madvise`, `mTHP`, `MGLRU min_ttl_ms=1000`.
- **Network & Time:** `Quad9` DNS-over-TLS (`systemd-resolved`), `BBR + FQ`, Wi-Fi powersave off (`iwlwifi power_save=0`, `iwlmvm power_scheme=1`), IPv6 tempaddr privacy, `chrony` with 5 NTS sources and NetworkManager online/offline dispatcher.
- **Desktop:** Minimal GNOME 51 Wayland, `LIBVA_DRIVER_NAME=iHD`, `adw-gtk3-dark`, `Ubuntu` fonts, `ru`/`us` layouts, GDM autologin, passwordless `sudo`/`polkit` for `wheel`, `journald 64M`, `paccache -rk0` pacman hook.

## Roadmap (1:1 Mirror of `ux581-*` / `linux-ux581gv`)

Naming scheme matches UX581GV: short family prefix `hp250g6-*` for repos/tools, exact SKU revision `linux-hp250g6-2xz15es` for the kernel (`2XZ15ES / Board 832E / Pentium N4200 / Apollo Lake`, without the regional `#ACB` keyboard suffix).

- **`linux-hp250g6-2xz15es`** (`7.4.x`) — Custom kernel builder (`BORE + PREEMPT_LAZY + Clang ThinLTO + AutoFDO + Propeller + CONFIG_RUST=y + -march=goldmont`, embedded `intel-ucode/06-5c-09`, trimmed to the 11 PCI / 3 USB devices)
- **`systemd-hp250g6`** — Trimmed 2-pass GCC PGO native `systemd` (`-march=goldmont`)
- **`hp250g6-efi`** — Minimal `no_std` Rust `BOOTX64.EFI` fallback bootloader (avoids Insyde `F.72` NVRAM/Runtime quirks)
- **`hp250g6-rs`** — Native Rust runtime (`hp250g6-coredump`, `hp250g6-early`, `hp250g6-rt`, `hp250g6-ops`, `target-cpu=goldmont`, PGO + LLVM BOLT)
- **Native userspace** — `-O3 -march=goldmont -falign-functions=32` + PGO + LLVM BOLT packages (no AVX/AVX2)
- **`hp250g6-gnome-shell-51`** — Ported minimal GNOME Shell 51 extensions & PipeWire tuning

## License

MIT License — see [LICENSE](LICENSE).
