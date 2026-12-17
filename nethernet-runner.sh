#!/usr/bin/env bash
#
# nethernet-runner.sh - merge the configured server lists and run NetherNetProxy
# so remote Minecraft Bedrock servers show up as LAN games on the local network.
#
# Server lists are merged from every configured source:
#   SERVER_LISTS        whitespace-separated list of sources, each either
#                         - a URL (http, https, ftp, file://, ...), downloaded on
#                           every start; the last good copy is cached and used
#                           when a download fails
#                         - an absolute path, read in place on every start
#   SERVER_LIST_DIR     every *.txt file in this directory
#                       (default: /etc/nethernet-lan/servers.d)
#
# List format: one server per line as host:port (port defaults to 19132), or
# https://host:port for a server behind a TLS proxy (port defaults to 443).
# Minecraft 26.70+ consoles only join servers over HTTPS.
# Blank lines and anything after '#' are ignored; a trailing comment such as
# "mc.example.com:19132  # Survival" is used as the server's name in the logs.
# A source with any invalid line is skipped as a whole. Servers listed in more
# than one source are announced once.
#
# The port is the server's server-port (the TCP port NetherNet signals on).
# One NetherNetProxy process announces every server; it listens for LAN
# discovery on UDP 7551 (override with PROXY_BIND, e.g. ":7551").

set -uo pipefail

PROXY_BIN="${PROXY_BIN:-/opt/nethernet-lan/nethernet-proxy}"
PROXY_BIND="${PROXY_BIND:-:7551}"
SERVER_LISTS="${SERVER_LISTS:-}"
SERVER_LIST_DIR="${SERVER_LIST_DIR:-/etc/nethernet-lan/servers.d}"
STATE_DIR="${STATE_DIRECTORY:-/var/lib/nethernet-lan}"

# Older single-source settings are still honoured.
[[ -n "${SERVER_LIST_URL:-}" ]] && SERVER_LISTS+=" $SERVER_LIST_URL"
[[ -n "${SERVER_LIST_FILE:-}" ]] && SERVER_LISTS+=" $SERVER_LIST_FILE"

log() { echo "nethernet-runner: $*" >&2; }

# Print the server entry of one list line (empty for blank/comment lines).
entry_of() { sed -e 's/#.*//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' <<< "$1"; }

# Print the trailing-comment label of one list line, if any.
label_of() {
  [[ "$1" == *'#'* ]] || return 0
  sed -e 's/^[^#]*#[[:space:]]*//' -e 's/[[:space:]]*$//' <<< "$1"
}

# Print the host of a merged "[https://]host:port" entry.
host_of() { local h="${1#https://}"; echo "${h%:*}"; }

# Print a string as a JSON string literal.
json_str() {
  local s
  s=$(printf '%s' "$1" | tr -d '\000-\037' | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g')
  printf '"%s"' "$s"
}

# Succeed only if every entry is a valid host[:port] and there is at least one.
valid_list() {
  local line entry port count=0
  while IFS= read -r line; do
    entry=$(entry_of "$line")
    [[ -n "$entry" ]] || continue
    [[ "$entry" =~ ^(https://)?[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(:([0-9]{1,5}))?$ ]] || return 1
    port="${BASH_REMATCH[4]:-19132}"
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
    default_port=19132
    [[ "$entry" == https://* ]] && default_port=443
    [[ "${entry#https://}" == *:* ]] || entry="$entry:$default_port"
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

if [[ ! -x "$PROXY_BIN" ]]; then
  log "NetherNetProxy binary not found at $PROXY_BIN"
  exit 1
fi

# Write the proxy's config with one world per server.
mkdir -p "$STATE_DIR"
config="$STATE_DIR/config.json"
{
  printf '{\n  "bind": %s,\n  "host": %s,\n  "worlds": [\n' \
    "$(json_str "$PROXY_BIND")" "$(json_str "$(host_of "${order[0]}")")"
  sep=""
  for entry in "${order[@]}"; do
    port="${entry##*:}" label="${labels[$entry]}" https=false
    [[ "$entry" == https://* ]] && https=true
    log "announcing $entry${label:+ ($label)}"
    printf '%s    { "name": %s, "host": %s, "port": %d, "https": %s }' \
      "$sep" "$(json_str "${label:-$entry}")" "$(json_str "$(host_of "$entry")")" "$port" "$https"
    sep=$',\n'
  done
  printf '\n  ]\n}\n'
} > "$config.tmp" && mv -f "$config.tmp" "$config"

# Hand over to the proxy. If it exits, systemd restarts the service, which
# also picks up any changes to the server lists.
exec "$PROXY_BIN" -config "$config" ${PROXY_ARGS:-}
