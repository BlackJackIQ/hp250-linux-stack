#!/usr/bin/env bash
# Enable Wi-Fi (if offline) and SSH access on Arch Linux Live ISO for HP 250 G6.
set -euo pipefail
export LC_ALL=C

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PUBKEY="$SCRIPT_DIR/authorized_keys"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --ssh-pubkey)
      [[ $# -ge 2 ]] || { echo "ERROR: --ssh-pubkey requires a path" >&2; exit 2; }
      PUBKEY="$2"
      shift 2
      ;;
    -h|--help)
      echo "Usage: $0 [--ssh-pubkey /path/to/authorized_keys]"
      exit 0
      ;;
    *)
      echo "ERROR: unknown argument: $1" >&2
      exit 2
      ;;
  esac
done

if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
  echo "ERROR: run as root." >&2
  exit 1
fi

if [[ ! -s "$PUBKEY" ]]; then
  echo "ERROR: SSH public key file not found or empty: $PUBKEY" >&2
  echo "Pass --ssh-pubkey /path/to/key.pub or place authorized_keys next to this script." >&2
  exit 1
fi

has_lan_ip() {
  local ips
  ips="$(ip -4 -o addr show scope global 2>/dev/null || true)"
  [[ -n "$ips" ]]
}

has_internet() {
  ip route get 1.1.1.1 >/dev/null 2>&1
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
  if ! command -v iwctl >/dev/null 2>&1; then
    echo "ERROR: iwctl is not available; connect to Ethernet or Wi-Fi manually." >&2
    exit 1
  fi
  local iface ssid pass i
  iface="$(find_wifi_iface || true)"
  if [[ -z "$iface" ]]; then
    echo "ERROR: no wireless interface detected." >&2
    exit 1
  fi
  echo "Scanning Wi-Fi on $iface..."
  iwctl station "$iface" scan || true
  sleep 2
  iwctl station "$iface" get-networks || true
  echo ""
  read -r -p "Wi-Fi SSID: " ssid
  if [[ -z "$ssid" ]]; then
    echo "ERROR: empty SSID." >&2
    exit 1
  fi
  read -r -s -p "Wi-Fi passphrase (leave empty for open network): " pass
  echo ""
  if [[ -n "$pass" ]]; then
    iwctl --passphrase "$pass" station "$iface" connect "$ssid"
  else
    iwctl station "$iface" connect "$ssid"
  fi
  echo "Waiting for IPv4 address..."
  for ((i = 0; i < 20; i++)); do
    if has_lan_ip; then
      return 0
    fi
    sleep 1
  done
  echo "ERROR: Wi-Fi connected or attempted, but no IPv4 address received after 20s." >&2
  exit 1
}

if ! has_lan_ip || ! has_internet; then
  echo "No active network route detected. Starting Wi-Fi setup..."
  connect_wifi_iwd
fi

install -d -m 700 /root/.ssh
install -m 600 "$PUBKEY" /root/.ssh/authorized_keys
install -d -m 755 /etc/ssh/sshd_config.d
cat > /etc/ssh/sshd_config.d/99-hp250-live.conf <<'EOF'
PubkeyAuthentication yes
PermitRootLogin prohibit-password
EOF

systemctl restart sshd

echo ""
echo "============================================================"
echo "SSH IS READY ON ARCH LIVE ISO"
echo "============================================================"
ip -4 -br addr show scope global
echo "------------------------------------------------------------"
echo "Connect from workstation as: root@<IP_ABOVE>"
echo "Installer directory:         $SCRIPT_DIR"
echo "Run installer remotely:      bash \"$SCRIPT_DIR/install.sh\" --yes"
echo "============================================================"
