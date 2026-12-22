#!/usr/bin/env bash
# Interactive menu launcher for HP 250 G6 on Ventoy USB (UX581_USB).
set -euo pipefail
export LC_ALL=C

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -f "$SCRIPT_DIR/Files/hp250/install.sh" ]]; then
  HP_DIR="$SCRIPT_DIR/Files/hp250"
else
  HP_DIR="$SCRIPT_DIR"
fi

echo "============================================================"
echo "HP 250 G6 — Arch Linux Setup Launcher"
echo "Directory: $HP_DIR"
echo "============================================================"
echo "1) Enable Wi-Fi + SSH (let workstation agent install remotely)"
echo "2) Full automatic Arch Linux + GNOME 51 install (no archinstall)"
echo "3) Dry-run hardware, disk & network check (no writes)"
echo "4) Exit"
echo "============================================================"
read -r -p "Select [1-4]: " CHOICE

case "$CHOICE" in
  1)
    exec bash "$HP_DIR/live-ssh.sh"
    ;;
  2)
    exec bash "$HP_DIR/install.sh"
    ;;
  3)
    exec bash "$HP_DIR/install.sh" --dry-run
    ;;
  4)
    exit 0
    ;;
  *)
    echo "Invalid choice: $CHOICE" >&2
    exit 1
    ;;
esac
