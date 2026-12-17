#!/usr/bin/env bash
#
# phantom-runner.sh - start one Phantom proxy per Minecraft Bedrock server so
# remote servers show up as LAN games on the local network.
#
# Server lists are merged from every configured source:
#   SERVER_LISTS        whitespace-separated list of sources, each either
#                         - a URL (http, https, ftp, file://, ...), downloaded on
#                           every start; the last good copy is cached and used
#                           when a download fails
#                         - an absolute path, read in place on every start
#   SERVER_LIST_DIR     every *.txt file in this directory
#                       (default: /etc/phantom-lan/servers.d)
#
# List format: one server per line as host:port (port defaults to 19132).
# Blank lines and anything after '#' are ignored; a trailing comment such as
# "mc.example.com:19132  # Survival" is shown as the server's name in the logs.
# A source with any invalid line is skipped as a whole. Servers listed in more
# than one source are started once.

set -uo pipefail

PHANTOM_BIN="${PHANTOM_BIN:-/opt/phantom-lan/phantom}"
SERVER_LISTS="${SERVER_LISTS:-}"
SERVER_LIST_DIR="${SERVER_LIST_DIR:-/etc/phantom-lan/servers.d}"
STATE_DIR="${STATE_DIRECTORY:-/var/lib/phantom-lan}"

# Older single-source settings are still honoured.
[[ -n "${SERVER_LIST_URL:-}" ]] && SERVER_LISTS+=" $SERVER_LIST_URL"
[[ -n "${SERVER_LIST_FILE:-}" ]] && SERVER_LISTS+=" $SERVER_LIST_FILE"

log() { echo "phantom-runner: $*" >&2; }

# Print the server entry of one list line (empty for blank/comment lines).
entry_of() { sed -e 's/#.*//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' <<< "$1"; }

# Print the trailing-comment label of one list line, if any.
label_of() {
  [[ "$1" == *'#'* ]] || return 0
  sed -e 's/^[^#]*#[[:space:]]*//' -e 's/[[:space:]]*$//' <<< "$1"
}

# Succeed only if every entry is a valid host[:port] and there is at least one.
valid_list() {
  local line entry port count=0
  while IFS= read -r line; do
    entry=$(entry_of "$line")
    [[ -n "$entry" ]] || continue
    [[ "$entry" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(:([0-9]{1,5}))?$ ]] || return 1
    port="${BASH_REMATCH[3]:-19132}"
    (( 10#$port >= 1 && 10#$port <= 65535 )) || return 1
    count=$((count + 1))
  done < <(tr -d '\r' < "$1")
  (( count > 0 ))
}

# Print the local file to read for a source, downloading URLs first.
resolve_source() {
  local src="$1" cache tmp
  if [[ "$src" =~ ^[A-Za-z][A-Za-z0-9+.-]*:// ]]; then
    mkdir -p "$STATE_DIR"
    cache="$STATE_DIR/cache-$(printf '%s' "$src" | sha256sum | cut -c1-16).txt"
    tmp=$(mktemp "$STATE_DIR/download.XXXXXX")
    if curl -fsSL --max-time 20 --retry 3 --retry-delay 2 "$src" -o "$tmp" 2>/dev/null \
        && valid_list "$tmp"; then
      mv -f "$tmp" "$cache"
      log "downloaded $src"
    else
      rm -f "$tmp"
      if [[ -s "$cache" ]]; then
        log "could not download a valid list from $src; using the last good copy"
      else
        log "could not download a valid list from $src; skipping it"
        return 1
      fi
    fi
    echo "$cache"
  elif [[ -r "$src" && -f "$src" ]]; then
    if valid_list "$src"; then
      echo "$src"
    else
      log "$src contains invalid entries; skipping it"
      return 1
    fi
  else
    log "$src is missing or not readable; skipping it"
    return 1
  fi
}

sources=()
read -r -a sources <<< "$SERVER_LISTS"
if [[ -d "$SERVER_LIST_DIR" ]]; then
  for f in "$SERVER_LIST_DIR"/*.txt; do
    [[ -e "$f" ]] && sources+=("$f")
  done
fi

if [[ ${#sources[@]} -eq 0 ]]; then
  log "no server lists configured (set SERVER_LISTS or add a .txt file to $SERVER_LIST_DIR)"
  exit 1
fi

# Merge all sources; the first label seen for a server wins.
declare -A labels=()
order=()
for src in "${sources[@]}"; do
  file=$(resolve_source "$src") || continue
  while IFS= read -r line; do
    entry=$(entry_of "$line")
    [[ -n "$entry" ]] || continue
    [[ "$entry" == *:* ]] || entry="$entry:19132"
    if [[ -z "${labels[$entry]+set}" ]]; then
      labels[$entry]=$(label_of "$line")
      order+=("$entry")
    fi
  done < <(tr -d '\r' < "$file")
done

if [[ ${#order[@]} -eq 0 ]]; then
  log "no usable servers in any list"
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

for entry in "${order[@]}"; do
  label="${labels[$entry]}"
  log "starting phantom for $entry${label:+ ($label)}"
  "$PHANTOM_BIN" -server "$entry" &
  pids+=("$!")
done

# If any proxy exits, stop the rest and exit non-zero so systemd restarts the
# whole set (which also picks up any changes to the server lists).
wait -n
status=$?
log "a phantom process exited with status $status; restarting all"
stop_all
exit 1
