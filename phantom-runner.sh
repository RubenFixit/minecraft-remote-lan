#!/usr/bin/env bash
#
# phantom-runner.sh - start one Phantom proxy per Minecraft Bedrock server so
# remote servers show up as LAN games on the local network.
#
# Server list sources, in order of preference:
#   1. SERVER_LIST_URL  - downloaded on every start; the last good copy is cached
#   2. cached copy      - used when the download fails (offline, link down, ...)
#   3. SERVER_LIST_FILE - a local list, used when no URL is configured
#
# List format: one server per line as host:port (port defaults to 19132).
# Blank lines and anything after '#' are ignored; a trailing comment such as
# "mc.example.com:19132  # Survival" is shown as the server's name in the logs.

set -uo pipefail

PHANTOM_BIN="${PHANTOM_BIN:-/opt/phantom-lan/phantom}"
SERVER_LIST_URL="${SERVER_LIST_URL:-}"
SERVER_LIST_FILE="${SERVER_LIST_FILE:-/etc/phantom-lan/servers.txt}"
STATE_DIR="${STATE_DIRECTORY:-/var/lib/phantom-lan}"
CACHE_FILE="$STATE_DIR/servers.txt"

log() { echo "phantom-runner: $*" >&2; }

# Print the cleaned entries of a server list, one per line.
clean_list() {
  tr -d '\r' < "$1" | sed -e 's/#.*//' -e 's/[[:space:]]//g' | grep -v '^$'
}

# Succeed only if every entry is a valid host[:port] and there is at least one.
valid_list() {
  local entries entry port
  entries=$(clean_list "$1") || return 1
  [[ -n "$entries" ]] || return 1
  while IFS= read -r entry; do
    [[ "$entry" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(:([0-9]{1,5}))?$ ]] || return 1
    port="${BASH_REMATCH[3]:-19132}"
    (( port >= 1 && port <= 65535 )) || return 1
  done <<< "$entries"
}

list_file=""

if [[ -n "$SERVER_LIST_URL" ]]; then
  mkdir -p "$STATE_DIR"
  tmp=$(mktemp "$STATE_DIR/download.XXXXXX")
  if curl -fsSL --max-time 20 --retry 3 --retry-delay 2 "$SERVER_LIST_URL" -o "$tmp" \
      && valid_list "$tmp"; then
    mv -f "$tmp" "$CACHE_FILE"
    log "downloaded server list from $SERVER_LIST_URL"
  else
    rm -f "$tmp"
    log "could not download a valid server list from $SERVER_LIST_URL"
  fi
  if [[ -s "$CACHE_FILE" ]]; then
    list_file="$CACHE_FILE"
  fi
elif [[ -s "$SERVER_LIST_FILE" ]]; then
  if valid_list "$SERVER_LIST_FILE"; then
    list_file="$SERVER_LIST_FILE"
  else
    log "$SERVER_LIST_FILE contains invalid entries"
  fi
fi

if [[ -z "$list_file" ]]; then
  log "no usable server list (set SERVER_LIST_URL or create $SERVER_LIST_FILE)"
  exit 1
fi

if [[ ! -x "$PHANTOM_BIN" ]]; then
  log "phantom binary not found at $PHANTOM_BIN"
  exit 1
fi

pids=()
stop_all() {
  [[ ${#pids[@]} -gt 0 ]] && kill "${pids[@]}" 2>/dev/null
  wait 2>/dev/null
}
trap 'stop_all; exit 0' TERM INT

while IFS= read -r line; do
  entry=$(sed -e 's/#.*//' -e 's/[[:space:]]//g' <<< "$line")
  [[ -n "$entry" ]] || continue
  [[ "$entry" == *:* ]] || entry="$entry:19132"
  label=""
  if [[ "$line" == *'#'* ]]; then
    label=$(sed -e 's/^[^#]*#[[:space:]]*//' -e 's/[[:space:]]*$//' <<< "$line")
  fi
  log "starting phantom for $entry${label:+ ($label)}"
  "$PHANTOM_BIN" -server "$entry" &
  pids+=("$!")
done < <(tr -d '\r' < "$list_file")

# If any proxy exits, stop the rest and exit non-zero so systemd restarts the
# whole set (which also picks up any changes to the server list).
wait -n
status=$?
log "a phantom process exited with status $status; restarting all"
stop_all
exit 1
