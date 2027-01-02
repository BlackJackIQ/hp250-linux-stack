# hp250-linux-stack

Boot an HP 250 G6 from a USB stick, and this installer sets up Arch Linux with GNOME. The repository also has a kernel built for its Pentium processor, and settings that suit a small machine. From power button to desktop services takes 10.8 seconds.

## The installer erases the whole disk

It finds the internal SSD itself, shows what is on it and asks you to type `YES` before it writes anything. With `--yes` it does not ask.

It can set up other 64-bit UEFI laptops as well. There it installs the firmware and video drivers for Intel, AMD and NVIDIA, and leaves out the settings that exist only for the quirks of the HP. I have installed it on the HP only, so a report from another laptop is welcome.

Start with a dry run. It checks the laptop, the disk and the network and changes nothing:

```bash
bash installer/install.sh --dry-run
```

## Install

Copy `installer/` to a USB stick next to the Arch Linux live image, boot the live image (`F9` opens the boot menu on this laptop) and run:

```bash
bash installer/hp.sh
```

The menu can turn on Wi-Fi and SSH, run the full installation, or do the dry run.

## What is inside

- `installer/` partitions the disk, installs Arch Linux with GNOME, carries the Wi-Fi networks over from the live image and sets up the boot menu without touching the firmware settings, because writing them breaks this BIOS.
- `kernel/` builds Linux 7.4 for the Pentium N4200 with only the drivers this laptop has.
- `systemd/` builds `systemd` 262 for the same processor, trained on a run on the laptop itself.
- `etc-configs/` holds the system settings: units, udev rules, sysctl, sound, Wi-Fi and pacman hooks.

Where the 10.8 seconds go: 5.1 s firmware, 0.1 s bootloader, 3.0 s kernel, 2.6 s services.

Version history is in [CHANGELOG.md](CHANGELOG.md).

## Good to know

- The Pentium N4200 has no AVX, so packages built for `x86-64-v3` do not run on it.
- The kernel option `i8042.noaux` switches off the touchpad of this laptop.
- This BIOS (Insyde F.72) needs `efi=noruntime`.

## Related

- [hp250-rs](https://github.com/BlackJackIQ/hp250-rs), the system programs
- [hp250-efi](https://github.com/BlackJackIQ/hp250-efi), the bootloader
- [hp250-gnome-shell-51](https://github.com/BlackJackIQ/hp250-gnome-shell-51), the desktop extensions
- [ux581-linux-stack](https://github.com/BlackJackIQ/ux581-linux-stack), the same work for an ASUS ZenBook Pro Duo

## License

My own files are under [MIT](LICENSE). `systemd/` starts from the Arch Linux package and keeps its licenses, listed in [systemd/README.md](systemd/README.md).

Written together with Claude and tested on the laptop itself.
