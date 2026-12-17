#!/usr/bin/env bash
#
# install.sh - install NetherNetProxy and a systemd service that makes remote
# Minecraft Bedrock servers show up as LAN games on this network.
#
# Examples:
#   sudo ./install.sh -s https://example.com/servers.txt
#   sudo ./install.sh -f servers.txt
#   sudo ./install.sh -r -f my-servers.txt      # use only this list from now on
#   sudo ./install.sh -s https://example.com/family.txt -s /mnt/nas/minecraft/servers.txt
#   curl -fsSL <raw install.sh url> | sudo bash -s -- -s <server-list-url>
#   sudo nethernet-lan-update                   # same as install.sh -U
#
# Running it again updates NetherNetProxy and the service. Settings are only
# changed by the options given; with none, the existing settings are kept.
# -U downloads the latest install.sh from the repository and branch this
# installation came from and runs it, so every file is updated.
# Server lists from an older Phantom-based install (phantom-lan.service) are
# carried over, and that service is removed.

set -euo pipefail

DEFAULT_REPO="RubenFixit/minecraft-remote-lan"
DEFAULT_REF="main"

PROXY_REPO="FlowLabsWorks/NetherNetProxy"
DEFAULT_PROXY_VERSION="v0.2.1"
INSTALL_DIR="/opt/nethernet-lan"
CONFIG_DIR="/etc/nethernet-lan"
CONFIG_FILE="$CONFIG_DIR/config"
LIST_DIR="$CONFIG_DIR/servers.d"
SERVICE_NAME="nethernet-lan.service"
SERVICE_FILE="/etc/systemd/system/$SERVICE_NAME"
RELAY_SERVICE="nethernet-relay.service"
RELAY_CONFIG="$CONFIG_DIR/relays.conf"
INSTALL_CONF="$CONFIG_DIR/install.conf"
UPDATE_CMD="/usr/local/sbin/nethernet-lan-update"

OLD_CONFIG_DIR="/etc/phantom-lan"

usage() {
  cat <<'EOF'
Usage: install.sh [-r] [-s SOURCE]... [-f FILE]... [-v VERSION] [-b REF]
       install.sh -U [-v VERSION] [-b REF]

Server list options (each can be repeated and combined; all lists are merged):
  -s SOURCE  URL (http, https, ftp, file://, ...) or absolute path of a server
             list, read on every start. URLs are cached for when a download
             fails. Replaces the sources from a previous install.
  -u URL     same as -s
  -f FILE    copy a local list into /etc/nethernet-lan/servers.d/ (every .txt
             file there is read on every start)
  -r         replace: remove all existing sources and lists in servers.d
             first, so only the lists given now are used

Other options:
  -U         update: download the latest install.sh from this installation's
             repository and branch and run it (also: nethernet-lan-update)
  -b REF     branch or tag to install and update from (default: main);
             remembered for later updates
  -v VER     NetherNetProxy release to install (default: v0.2.1); remembered
             for later updates, "-v default" goes back to the default
  -h         show this help

With no server list options, an existing installation keeps its settings.
EOF
  exit "${1:-0}"
}
die() { echo "Error: $*" >&2; exit 1; }

sources=()
copy_files=()
replace=0
update=0
ref_opt=""
version_opt=""
while getopts "s:u:f:v:b:rUh" opt; do
  case "$opt" in
    s|u) sources+=("$OPTARG") ;;
    f) copy_files+=("$OPTARG") ;;
    v) version_opt="$OPTARG" ;;
    b) ref_opt="$OPTARG" ;;
    r) replace=1 ;;
    U) update=1 ;;
    h) usage 0 ;;
    *) usage 1 ;;
  esac
done

[[ $EUID -eq 0 ]] || die "run this script as root (sudo)"
for cmd in curl tar sha256sum; do
  command -v "$cmd" >/dev/null || die "$cmd is required (sudo apt install $cmd)"
done
command -v systemctl >/dev/null || die "systemd is required"

# Where this installation comes from: the options given, then the
# environment, then what an earlier run saved, then the defaults.
saved() { [[ -r "$INSTALL_CONF" ]] || return 0; sed -n "s/^$1=//p" "$INSTALL_CONF" | tail -n 1; }
REPO="${MC_LAN_REPO:-$(saved REPO)}"; REPO="${REPO:-$DEFAULT_REPO}"
REF="${ref_opt:-${MC_LAN_REF:-$(saved REF)}}"; REF="${REF:-$DEFAULT_REF}"
case "$version_opt" in
  "") proxy_pin="$(saved PROXY_VERSION)" ;;
  default) proxy_pin="" ;;
  *) proxy_pin="$version_opt" ;;
esac
PROXY_VERSION="${proxy_pin:-$DEFAULT_PROXY_VERSION}"
[[ "$REPO" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || die "invalid repository: $REPO"
[[ "$REF" =~ ^[A-Za-z0-9._/-]+$ ]] || die "invalid branch or tag: $REF"
[[ "$PROXY_VERSION" =~ ^[A-Za-z0-9._-]+$ ]] || die "invalid NetherNetProxy version: $PROXY_VERSION"

# Pin downloads to the branch's current commit, so all files come from the
# same version (and not from a stale cache). Falls back to the branch name.
COMMIT="${MC_LAN_COMMIT:-}"
if [[ ! "$COMMIT" =~ ^[0-9a-f]{40}$ ]]; then
  COMMIT=$(curl -fsSL --max-time 10 -H "Accept: application/vnd.github.sha" \
    "https://api.github.com/repos/$REPO/commits/$REF" 2>/dev/null) || COMMIT=""
  [[ "$COMMIT" =~ ^[0-9a-f]{40}$ ]] || COMMIT=""
fi
RAW_BASE="https://raw.githubusercontent.com/$REPO/${COMMIT:-$REF}"

if (( update )); then
  (( ${#sources[@]} + ${#copy_files[@]} + replace == 0 )) \
    || die "-U can't be combined with server list options; run install.sh without -U to change them"
  [[ -f "$SERVICE_FILE" ]] || die "nothing is installed yet; run install.sh with a server list first"
  if [[ -n "$COMMIT" && "$COMMIT" == "$(saved COMMIT)" && -z "$version_opt" ]]; then
    echo "Already up to date: $REPO $REF (${COMMIT:0:7})"
    exit 0
  fi
  echo "Updating from $REPO $REF${COMMIT:+ (${COMMIT:0:7})}"
  update_dir=$(mktemp -d)
  trap 'rm -rf "$update_dir"' EXIT
  curl -fsSL "$RAW_BASE/install.sh" -o "$update_dir/install.sh" \
    || die "could not download install.sh from $RAW_BASE"
  args=(-b "$REF")
  [[ -n "$version_opt" ]] && args+=(-v "$version_opt")
  status=0
  MC_LAN_REPO="$REPO" MC_LAN_COMMIT="$COMMIT" bash "$update_dir/install.sh" "${args[@]}" || status=$?
  exit "$status"
fi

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
(( replace == 0 || ${#sources[@]} + ${#copy_files[@]} > 0 )) \
  || die "-r needs at least one -s or -f list to replace the existing ones with"
for f in "${copy_files[@]}"; do
  [[ -f "$f" ]] || die "server list file not found: $f"
  # Catch editing mistakes now; the service would skip an invalid list.
  n=0; entries=0
  while IFS= read -r line || [[ -n "$line" ]]; do
    n=$((n + 1))
    entry=$(sed -e 's/#.*//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' <<< "$line")
    [[ -n "$entry" ]] || continue
    [[ "$entry" =~ ^(https://)?[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(:[0-9]{1,5})?$ ]] \
      || die "$f line $n isn't a valid host, host:port or https://host:port: $entry"
    entries=$((entries + 1))
  done < <(tr -d '\r' < "$f")
  (( entries > 0 )) || die "$f doesn't list any servers"
done

# An existing configuration, here or from the older Phantom install.
have_config() {
  local dir
  for dir in "$CONFIG_DIR" "$OLD_CONFIG_DIR"; do
    grep -qs '^SERVER_LIST' "$dir/config" && return 0
    compgen -G "$dir/servers.d/*.txt" >/dev/null && return 0
  done
  return 1
}
if [[ ${#sources[@]} -eq 0 && ${#copy_files[@]} -eq 0 ]] && ! have_config; then
  if [[ -f /opt/phantom/phantom_runner.sh ]]; then
    # The first version (mcbs-forwarder.service) kept its list in its own
    # format, so it can't be carried over.
    die "found the first Phantom setup (mcbs-forwarder.service), whose server list can't be carried over; give the list with -s or -f (see -h)"
  fi
  die "no server list configured yet; give one with -s or -f (see -h)"
fi

case "$(uname -m)" in
  x86_64)  proxy_arch="amd64" ;;
  aarch64) proxy_arch="arm64" ;;
  armv7*)  proxy_arch="armv7" ;;
  armv6*)  proxy_arch="armv6" ;;
  *) die "unsupported architecture: $(uname -m)" ;;
esac

# Use the files next to this script when run from a clone, otherwise download
# them from GitHub.
script_dir=""
if [[ -f "${BASH_SOURCE[0]:-}" ]]; then
  script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fi
local_files=0
[[ -n "$script_dir" && -f "$script_dir/nethernet-runner.sh" ]] && local_files=1
fetch_repo_file() {
  local name="$1" dest="$2"
  if [[ -n "$script_dir" && -f "$script_dir/$name" ]]; then
    install -m 0644 "$script_dir/$name" "$dest"
  else
    curl -fsSL "$RAW_BASE/$name" -o "$dest" || die "could not download $name from $RAW_BASE"
  fi
}

# Download and verify NetherNetProxy before touching the running setup,
# unless this release is already installed.
proxy_id="$PROXY_VERSION-linux-$proxy_arch"
proxy_bin=""
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
if [[ -f "$INSTALL_DIR/nethernet-proxy" \
    && "$(cat "$INSTALL_DIR/nethernet-proxy.release" 2>/dev/null)" == "$proxy_id" ]]; then
  echo "NetherNetProxy $PROXY_VERSION is already installed"
else
  asset="nethernet-proxy-$proxy_id.tar.gz"
  release_url="https://github.com/$PROXY_REPO/releases/download/$PROXY_VERSION"
  echo "Downloading NetherNetProxy $PROXY_VERSION ($proxy_arch)"
  curl -fsSL "$release_url/$asset" -o "$work/$asset" \
    || die "could not download $asset from $release_url"
  curl -fsSL "$release_url/SHA256SUMS" -o "$work/SHA256SUMS" \
    || die "could not download SHA256SUMS from $release_url"
  (cd "$work" && sha256sum -c SHA256SUMS --ignore-missing --status) \
    || die "$asset doesn't match the release's SHA256SUMS"
  mkdir "$work/x"
  tar -xzf "$work/$asset" -C "$work/x" || die "could not unpack $asset"
  proxy_bin=$(find "$work/x" -type f -name nethernet-proxy | head -n 1)
  [[ -n "$proxy_bin" ]] || die "no nethernet-proxy binary found in $asset"
fi

# Remove the older services this project replaces. The server lists of
# phantom-lan.service are carried over below unless new ones were given.
for old in phantom-lan.service mcbs-forwarder.service; do
  if systemctl list-unit-files "$old" 2>/dev/null | grep -q "^$old"; then
    echo "Removing old $old"
    systemctl disable --now "$old" 2>/dev/null || true
    rm -f "/lib/systemd/system/$old" "/etc/systemd/system/$old"
  fi
done
# Files of the first version (mcbs-forwarder.service).
if [[ -f /opt/phantom/phantom_runner.sh ]]; then
  echo "Removing old /opt/phantom"
  rm -rf /opt/phantom
fi

mkdir -p "$INSTALL_DIR"
if [[ -n "$proxy_bin" ]]; then
  echo "Installing NetherNetProxy to $INSTALL_DIR"
  install -m 0755 "$proxy_bin" "$INSTALL_DIR/nethernet-proxy.new"
  mv -f "$INSTALL_DIR/nethernet-proxy.new" "$INSTALL_DIR/nethernet-proxy"
  echo "$proxy_id" > "$INSTALL_DIR/nethernet-proxy.release"
fi

fetch_repo_file install.sh "$INSTALL_DIR/install.sh"
chmod 0755 "$INSTALL_DIR/install.sh"
printf '#!/bin/sh\n# Update the Minecraft LAN service (see install.sh -h).\nexec %s -U "$@"\n' \
  "$INSTALL_DIR/install.sh" > "$UPDATE_CMD"
chmod 0755 "$UPDATE_CMD"

fetch_repo_file nethernet-runner.sh "$INSTALL_DIR/nethernet-runner.sh"
chmod 0755 "$INSTALL_DIR/nethernet-runner.sh"
fetch_repo_file nethernet-lan.service "$SERVICE_FILE"
fetch_repo_file nethernet-relay.py "$INSTALL_DIR/nethernet-relay.py"
fetch_repo_file nethernet-relay.service "/etc/systemd/system/$RELAY_SERVICE"

mkdir -p "$LIST_DIR"
if [[ -d "$OLD_CONFIG_DIR" ]]; then
  if (( ! replace )) && [[ ${#sources[@]} -eq 0 && ! -s "$CONFIG_FILE" ]] \
      && grep -qs '^SERVER_LIST' "$OLD_CONFIG_DIR/config"; then
    echo "Carrying over server list sources from $OLD_CONFIG_DIR/config"
    install -m 0644 "$OLD_CONFIG_DIR/config" "$CONFIG_FILE"
  fi
  if (( ! replace )); then
    for f in "$OLD_CONFIG_DIR"/servers.d/*.txt; do
      [[ -e "$f" && ! -e "$LIST_DIR/$(basename "$f")" ]] || continue
      echo "Carrying over $f"
      install -m 0644 "$f" "$LIST_DIR/"
    done
  fi
  rm -rf "$OLD_CONFIG_DIR" /opt/phantom-lan /var/lib/phantom-lan /var/lib/private/phantom-lan
fi
if (( replace )); then
  echo "Removing existing server lists (-r)"
  rm -f "$LIST_DIR"/*.txt
  : > "$CONFIG_FILE"
fi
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
[[ -f "$RELAY_CONFIG" ]] || fetch_repo_file relays.example.conf "$RELAY_CONFIG"

# Remember where this installation came from, for install.sh -U.
installed_commit="$COMMIT"
(( local_files )) && installed_commit="local"
{
  echo "# Written by install.sh and read by install.sh -U (nethernet-lan-update)."
  echo "REPO=$REPO"
  echo "REF=$REF"
  echo "COMMIT=${installed_commit:-unknown}"
  [[ -n "$proxy_pin" ]] && echo "PROXY_VERSION=$proxy_pin"
} > "$INSTALL_CONF"
chmod 0644 "$INSTALL_CONF"

systemctl daemon-reload
systemctl enable "$SERVICE_NAME" >/dev/null
systemctl restart "$SERVICE_NAME"

# The signaling relay is only used where relays.conf lists any.
systemctl enable "$RELAY_SERVICE" >/dev/null
if grep -qsvE '^[[:space:]]*(#|$)' "$RELAY_CONFIG"; then
  command -v python3 >/dev/null || die "python3 is required for the relays in $RELAY_CONFIG (sudo apt install python3)"
  echo "Starting the signaling relays from $RELAY_CONFIG"
  systemctl restart "$RELAY_SERVICE"
  sleep 1
  systemctl is-active --quiet "$RELAY_SERVICE" \
    || echo "Warning: $RELAY_SERVICE did not start. See: journalctl -u $RELAY_SERVICE -n 20" >&2
else
  systemctl stop "$RELAY_SERVICE" 2>/dev/null || true
fi

sleep 3
if systemctl is-active --quiet "$SERVICE_NAME"; then
  echo "Done. The servers should appear under Friends > LAN Games within a minute."
  echo "Check status with: systemctl status $SERVICE_NAME"
  echo "Update later with: sudo nethernet-lan-update (from $REPO $REF)"
else
  echo "The service did not start. See: journalctl -u $SERVICE_NAME -n 50" >&2
  exit 1
fi
