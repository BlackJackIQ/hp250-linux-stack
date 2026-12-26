[![hp250-linux-stack: a budget laptop, set up from one USB stick](.github/cover.webp)](https://blackjackiq.github.io)

# hp250-linux-stack

Boot an HP 250 G6 from a USB stick and this installer sets up Arch Linux with GNOME, a kernel built for its Pentium processor, and settings that suit a small machine. From power button to desktop services takes 10.8 seconds.

[![CI](https://github.com/BlackJackIQ/hp250-linux-stack/actions/workflows/ci.yml/badge.svg)](https://github.com/BlackJackIQ/hp250-linux-stack/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/BlackJackIQ/hp250-linux-stack)](https://github.com/BlackJackIQ/hp250-linux-stack/releases)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

## Technical overview

Bespoke Arch Linux + GNOME 51 (Wayland) low-level OS stack and unattended bare-metal installer for **HP 250 G6 (`2XZ15ES` / board `832E`, Insyde BIOS `F.72`, Pentium N4200 Apollo Lake, Intel HD 505, `16 GiB`, `128 GB` SanDisk SATA SSD)**.

Symmetric port of [`BlackJackIQ/ux581-linux-stack`](https://github.com/BlackJackIQ/ux581-linux-stack) — tailored strictly to `-march=goldmont` (no AVX/AVX2) with zero `archinstall` prompts. See [CHANGELOG.md](CHANGELOG.md) for release history.

## Components

1. **Unattended Bare-Metal Installer (`installer/`):**
   - `hp.sh` — Interactive Ventoy USB launcher (`Live SSH` / `Full Install` / `Dry-Run`).
   - `live-ssh.sh` — Brings up Wi-Fi via `iwd`, installs `authorized_keys`, enables key-only `sshd`, and prints the LAN IPv4 address.
   - `install.sh` — Partitions GPT (`1G` FAT32 ESP + `ext4 fast_commit,orphan_file`), enforces `bootctl install --no-variables` (Insyde `F.72` NVRAM guard), migrates Live ISO `iwd` profiles to `NetworkManager`, preserves `SynPS/2` / `RMI4` touchpad, and installs tuned defaults.

2. **Custom Linux `7.4.0-1-hp250g6-2xz15es` Kernel Builder (`kernel/`):**
   - Uses `-march=goldmont` (`x86-64-v2`), `BORE`, `PREEMPT_LAZY`, `TEO` cpuidle, embedded `intel-ucode`, trimmed to the exact hardware modules (`hp250g6-modprobed.db`, `hp250g6-config-known-ok.txt`), `tainted=0`.
   - Kernel family keeps the `hp250g6` identifier (`linux-hp250g6-2xz15es`), while userspace tooling/repos/hostname use the shorter `hp250` prefix.

3. **Pure Goldmont 2-Pass GCC PGO `systemd 262.3-3.10` (`systemd/`):**
   - Arch `core/systemd` `PKGBUILD` + Arch device-access groups patch compiled for Goldmont (`-Db_pgo=generate` → live profiling → `-Db_pgo=use`, fallback hostname `hp250`, `-hp250` version tag, `systemd-boot` EFI kept safely on `b_pgo=off`).
   - Verified post-reboot on real `N4200` hardware: `0` failed system/user units, `userdbctl` healthy, `graphical.target` reached in **`2.572s`** userspace (`5.137s` firmware + **`123ms`** loader + `2.977s` kernel + `2.573s` userspace = **`10.811s`** total).

4. **Live Hardware & System Configs (`etc-configs/`):**
   - Exported live configs: `hp250-{backlight-save,early-hw,early-sysctl,hw-tune}.service`, `61-hp250-sata-fast.rules` (`queue/iostats=0` before `queue/read_ahead_kb=128`), `66-hp250-backlight.rules`, `80-hp250-hw.rules` (`RAPL PL1/PL2 15W`), `90-hp250-coredump.conf` (`hp250-coredump`), `99-hp250-net-vm.conf` (`BBR + FQ`, IPv6 privacy), `hp250-mm.conf` (`mTHP`), `hp250-{wifi,audio}.conf`, `90-hp250-zen-policies.hook`, `95-hp250-clean-pkgcache.hook`, and sanitized `hp250-efi.cfg.example` (`PARTUUID=<ROOT-PARTUUID>`).

## Quick Start (Dry-Run & Syntax Check)

```bash
bash installer/install.sh --dry-run
bash -n installer/*.sh kernel/*.sh systemd/PKGBUILD
```

Boot the Arch Linux Live ISO on the HP 250 G6 (`F9` Boot Menu → Ventoy) and launch:

```bash
mkdir -p /u && mount -o ro LABEL=UX581_USB /u && bash /u/hp.sh
```

## Hardware Warning

Engineered specifically for the **HP 250 G6 (`2XZ15ES` / board `832E`, Insyde BIOS `F.72`, Pentium N4200 Apollo Lake)**. Do **not** install `x86-64-v3` (`cachyos-v3`) binaries, do **not** pass `i8042.noaux` (breaks the `SynPS/2` / `RMI4` touchpad), and do **not** write EFI NVRAM variables without `efi=noruntime` and `--no-variables`.

## Related Repositories

- [`BlackJackIQ/hp250-rs`](https://github.com/BlackJackIQ/hp250-rs) — Native Goldmont Rust runtime (`hp250-coredump`, `hp250-early`, `hp250-hw-tune`, `hp250-health`, `hp250-why`).
- [`BlackJackIQ/hp250-efi`](https://github.com/BlackJackIQ/hp250-efi) — Minimal `10.5 KiB` zero-dependency `no_std` Rust UEFI bootloader (`hp250-bootx64.efi`).
- [`BlackJackIQ/hp250-gnome-shell-51`](https://github.com/BlackJackIQ/hp250-gnome-shell-51) — Four single-screen GNOME Shell 51 ESM extensions (`hp250-*@local`).
- [`BlackJackIQ/ux581-linux-stack`](https://github.com/BlackJackIQ/ux581-linux-stack) — Upstream ASUS UX581GV stack.

## License

MIT License — see [LICENSE](LICENSE).
