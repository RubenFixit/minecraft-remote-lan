#!/usr/bin/env bash
#
# install.sh - install Phantom and a systemd service that makes remote
# Minecraft Bedrock servers show up as LAN games on this network.
#
# Examples:
#   sudo ./install.sh -s https://example.com/servers.txt
#   sudo ./install.sh -f servers.txt
#   sudo ./install.sh -s https://example.com/family.txt -s /mnt/nas/minecraft/servers.txt
#   curl -fsSL <raw install.sh url> | sudo bash -s -- -s <server-list-url>
#
# Running it again updates Phantom and the service. Settings are only changed
# by the options given; with none, the existing settings are kept.

set -euo pipefail

REPO="${PHANTOM_LAN_REPO:-RubenFixit/minecraft-remote-lan}"
REF="${PHANTOM_LAN_REF:-main}"
RAW_BASE="https://raw.githubusercontent.com/$REPO/$REF"

PHANTOM_VERSION="v0.5.4"
INSTALL_DIR="/opt/phantom-lan"
CONFIG_DIR="/etc/phantom-lan"
CONFIG_FILE="$CONFIG_DIR/config"
LIST_DIR="$CONFIG_DIR/servers.d"
SERVICE_NAME="phantom-lan.service"
SERVICE_FILE="/etc/systemd/system/$SERVICE_NAME"

usage() {
  cat <<'EOF'
Usage: install.sh [-s SOURCE]... [-f FILE]... [-v VERSION]

Server list options (each can be repeated and combined; all lists are merged):
  -s SOURCE  URL (http, https, ftp, file://, ...) or absolute path of a server
             list, read on every start. URLs are cached for when a download
             fails. Replaces the sources from a previous install.
  -u URL     same as -s
  -f FILE    copy a local list into /etc/phantom-lan/servers.d/ (every .txt
             file there is read on every start)

Other options:
  -v VER     Phantom release to install (default: v0.5.4)
  -h         show this help

With no server list options, an existing installation keeps its settings.
EOF
  exit "${1:-0}"
}
die() { echo "Error: $*" >&2; exit 1; }

sources=()
copy_files=()
while getopts "s:u:f:v:h" opt; do
  case "$opt" in
    s|u) sources+=("$OPTARG") ;;
    f) copy_files+=("$OPTARG") ;;
    v) PHANTOM_VERSION="$OPTARG" ;;
    h) usage 0 ;;
    *) usage 1 ;;
  esac
done

[[ $EUID -eq 0 ]] || die "run this script as root (sudo)"
command -v curl >/dev/null || die "curl is required (sudo apt install curl)"
command -v systemctl >/dev/null || die "systemd is required"

# Validate server list options before changing anything.
for i in "${!sources[@]}"; do
  src="${sources[$i]}"
  [[ "$src" != *[[:space:]\"\'\\]* ]] || die "server list sources can't contain spaces or quotes: $src"
  if [[ ! "$src" =~ ^[A-Za-z][A-Za-z0-9+.-]*:// ]]; then
    [[ -f "$src" ]] || die "server list file not found: $src"
    sources[$i]="$(cd "$(dirname "$src")" && pwd)/$(basename "$src")"
    if command -v runuser >/dev/null && ! runuser -u nobody -- test -r "${sources[$i]}" 2>/dev/null; then
      echo "Warning: ${sources[$i]} isn't readable by other users; the service may not be able to read it." >&2
    fi
  fi
done
for f in "${copy_files[@]}"; do
  [[ -f "$f" ]] || die "server list file not found: $f"
done
if [[ ${#sources[@]} -eq 0 && ${#copy_files[@]} -eq 0 ]] \
    && ! grep -qs '^SERVER_LIST' "$CONFIG_FILE" \
    && ! compgen -G "$LIST_DIR/*.txt" >/dev/null; then
  die "no server list configured yet; give one with -s or -f (see -h)"
fi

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

mkdir -p "$LIST_DIR"
if [[ ${#sources[@]} -gt 0 ]]; then
  echo "Writing server list sources to $CONFIG_FILE"
  printf 'SERVER_LISTS="%s"\n' "${sources[*]}" > "$CONFIG_FILE"
fi
[[ -f "$CONFIG_FILE" ]] || : > "$CONFIG_FILE"
chmod 0644 "$CONFIG_FILE"
for f in "${copy_files[@]}"; do
  name="$(basename "$f")"
  name="${name%.*}.txt"
  echo "Copying $f to $LIST_DIR/$name"
  install -m 0644 "$f" "$LIST_DIR/$name"
done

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
