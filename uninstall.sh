#!/usr/bin/env bash
#
# uninstall.sh - remove the NetherNet LAN service and its files, along with
# anything left from the older Phantom-based version.

set -euo pipefail

[[ $EUID -eq 0 ]] || { echo "Error: run this script as root (sudo)" >&2; exit 1; }

for unit in nethernet-lan.service nethernet-relay.service phantom-lan.service; do
  systemctl disable --now "$unit" 2>/dev/null || true
  rm -f "/etc/systemd/system/$unit"
done
systemctl daemon-reload
rm -f /usr/local/sbin/nethernet-lan-update
for name in nethernet-lan phantom-lan; do
  rm -rf "/opt/$name" "/etc/$name" "/var/lib/$name" "/var/lib/private/$name"
done

echo "Minecraft LAN service removed."
