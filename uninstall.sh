#!/usr/bin/env bash
#
# uninstall.sh - remove the Phantom LAN service and its files.

set -euo pipefail

[[ $EUID -eq 0 ]] || { echo "Error: run this script as root (sudo)" >&2; exit 1; }

systemctl disable --now phantom-lan.service 2>/dev/null || true
rm -f /etc/systemd/system/phantom-lan.service
systemctl daemon-reload
rm -rf /opt/phantom-lan /etc/phantom-lan /var/lib/phantom-lan /var/lib/private/phantom-lan

echo "Phantom LAN service removed."
