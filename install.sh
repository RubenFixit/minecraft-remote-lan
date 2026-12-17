#!/usr/bin/env bash
#
# install.sh - install Phantom and a systemd service that makes remote
# Minecraft Bedrock servers show up as LAN games on this network.
#
# Usage:
#   sudo ./install.sh -u <server-list-url>     # list downloaded on every start
#   sudo ./install.sh -f <servers.txt>         # use a local list
#   curl -fsSL <raw install.sh url> | sudo bash -s -- -u <server-list-url>
#
# Options:
#   -u URL   URL of a server list (one host:port per line)
#   -f FILE  local server list to copy to /etc/phantom-lan/servers.txt
#   -v VER   Phantom release to install (default: v0.5.4)
#
# Running it again updates Phantom and the service and replaces the settings.

set -euo pipefail

REPO="${PHANTOM_LAN_REPO:-RubenFixit/minecraft-remote-lan}"
REF="${PHANTOM_LAN_REF:-main}"
RAW_BASE="https://raw.githubusercontent.com/$REPO/$REF"

PHANTOM_VERSION="v0.5.4"
INSTALL_DIR="/opt/phantom-lan"
CONFIG_DIR="/etc/phantom-lan"
SERVICE_NAME="phantom-lan.service"
SERVICE_FILE="/etc/systemd/system/$SERVICE_NAME"

usage() {
  cat <<'EOF'
Usage: install.sh -u <server-list-url> | -f <servers.txt> [-v <phantom-version>]
  -u URL   URL of a server list (one host:port per line), downloaded on every start
  -f FILE  local server list, copied to /etc/phantom-lan/servers.txt
  -v VER   Phantom release to install (default: v0.5.4)
EOF
  exit "${1:-0}"
}
die() { echo "Error: $*" >&2; exit 1; }

list_url=""
list_file=""
while getopts "u:f:v:h" opt; do
  case "$opt" in
    u) list_url="$OPTARG" ;;
    f) list_file="$OPTARG" ;;
    v) PHANTOM_VERSION="$OPTARG" ;;
    h) usage 0 ;;
    *) usage 1 ;;
  esac
done

[[ $EUID -eq 0 ]] || die "run this script as root (sudo)"
[[ -n "$list_url" || -n "$list_file" ]] || die "give a server list with -u URL or -f FILE (see -h)"
[[ -z "$list_url" || -z "$list_file" ]] || die "use either -u or -f, not both"
[[ -z "$list_file" || -s "$list_file" ]] || die "server list file not found: $list_file"
command -v curl >/dev/null || die "curl is required (sudo apt install curl)"
command -v systemctl >/dev/null || die "systemd is required"

case "$(uname -m)" in
  x86_64)  phantom_asset="phantom-linux" ;;
  armv5*)  phantom_asset="phantom-linux-arm5" ;;
  armv6*)  phantom_asset="phantom-linux-arm6" ;;
  armv7*)  phantom_asset="phantom-linux-arm7" ;;
  aarch64) phantom_asset="phantom-linux-arm8" ;;
  *) die "unsupported architecture: $(uname -m)" ;;
esac

# Use the files next to this script when run from a clone, otherwise download
# them from GitHub.
script_dir=""
if [[ -f "${BASH_SOURCE[0]:-}" ]]; then
  script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fi
fetch_repo_file() {
  local name="$1" dest="$2"
  if [[ -n "$script_dir" && -f "$script_dir/$name" ]]; then
    install -m 0644 "$script_dir/$name" "$dest"
  else
    curl -fsSL "$RAW_BASE/$name" -o "$dest" || die "could not download $name from $RAW_BASE"
  fi
}

# Remove the older single-host service this project replaces, if present;
# both would compete for UDP port 19132.
for old in mcbs-forwarder.service; do
  if systemctl list-unit-files "$old" 2>/dev/null | grep -q "^$old"; then
    echo "Removing old $old"
    systemctl disable --now "$old" 2>/dev/null || true
    rm -f "/lib/systemd/system/$old" "/etc/systemd/system/$old"
  fi
done

echo "Installing Phantom $PHANTOM_VERSION ($phantom_asset) to $INSTALL_DIR"
mkdir -p "$INSTALL_DIR"
curl -fsSL "https://github.com/jhead/phantom/releases/download/$PHANTOM_VERSION/$phantom_asset" \
  -o "$INSTALL_DIR/phantom.new" || die "could not download Phantom $PHANTOM_VERSION"
chmod 0755 "$INSTALL_DIR/phantom.new"
mv -f "$INSTALL_DIR/phantom.new" "$INSTALL_DIR/phantom"

fetch_repo_file phantom-runner.sh "$INSTALL_DIR/phantom-runner.sh"
chmod 0755 "$INSTALL_DIR/phantom-runner.sh"
fetch_repo_file phantom-lan.service "$SERVICE_FILE"

echo "Writing settings to $CONFIG_DIR"
mkdir -p "$CONFIG_DIR"
if [[ -n "$list_url" ]]; then
  printf 'SERVER_LIST_URL=%s\n' "$list_url" > "$CONFIG_DIR/config"
else
  install -m 0644 "$list_file" "$CONFIG_DIR/servers.txt"
  : > "$CONFIG_DIR/config"
fi
chmod 0644 "$CONFIG_DIR/config"

systemctl daemon-reload
systemctl enable "$SERVICE_NAME" >/dev/null
systemctl restart "$SERVICE_NAME"

sleep 3
if systemctl is-active --quiet "$SERVICE_NAME"; then
  echo "Done. The servers should appear under Friends > LAN Games within a minute."
  echo "Check status with: systemctl status $SERVICE_NAME"
else
  echo "The service did not start. See: journalctl -u $SERVICE_NAME -n 50" >&2
  exit 1
fi
