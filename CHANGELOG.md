# Changelog

## Unreleased — 2026-12-23
- Installer: it now works on other laptops too. Anything that is not an HP 250 G6 gets the full firmware set and the video drivers for Intel, AMD and NVIDIA, without the settings made for the HP.
- README: plain words, and a clear warning that the installer erases the whole disk.
- `systemd/README.md` lists where those files come from and their licenses.
- Installer: the target disk is refused if it holds the installer, the Live ISO (also through Ventoy) or any mounted filesystem.
- Installer: Bluetooth `AutoEnable=false` is written to `main.conf`, because `bluetoothd` does not read `main.conf.d`.
- Installer: passwordless setups no longer lock the screen with no way to unlock it.

## v7.4.0-1 — 2026-12-22
- Consolidated repo naming from `hp250g6-*` to `hp250-*` (`linux-hp250g6-2xz15es` retained for the kernel family).
- Added pure Goldmont 2-pass GCC PGO `systemd 262.3-3.10` (`systemd/`, `-hp250` version tag, fallback hostname `hp250`).
- Exported live `/etc` baseline into `etc-configs/` (units, udev rules, sysctl, pacman hooks, Zen policies, and sanitized `hp250-efi.cfg.example`).
- Live post-reboot verification on HP 250 G6 (`2XZ15ES#ACB` / board `832E`, `hostname=hp250`, `tainted=0`, `0/0` failed units): `5.137s` firmware + `123ms` loader + `2.977s` kernel + `2.573s` userspace = **`10.811s`** (`graphical.target` **`2.572s`**).
- Expanded GitHub Actions CI to validate `systemd/PKGBUILD`, systemd units, pacman hooks, udev rules, sysctls, sanitized `hp250-efi.cfg.example`, and patches.
