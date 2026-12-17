#!/usr/bin/env python3
"""nethernet-relay.py - HTTP relay for Bedrock servers' NetherNet signaling.

A Bedrock Dedicated Server running in a container only knows its container
addresses, so the ICE candidates in its SDP answers point at addresses players
can't reach. Windows clients still get in, but consoles don't. This relay sits
between an HTTPS reverse proxy and the server's signaling port (server-port)
and rewrites the server's host candidates to addresses players can reach.

usage: nethernet-relay.py CONFIG

CONFIG has one relay per line (blank lines and '#' comments are ignored):

    LISTEN_PORT  UPSTREAM_HOST:PORT  [ADVERTISE_ADDRESS ...]

    19522  192.168.0.6:19422                      # LAN players only
    19544  192.168.0.6:19444  192.168.0.6 mc.example.com

ADVERTISE_ADDRESS is an IPv4 address or a host name (resolved on every join).
It defaults to UPSTREAM_HOST. Game traffic keeps going to the server's own UDP
port, so that port must be reachable on every advertised address (forward it
on the router for a public address).
"""
import http.server
import ipaddress
import re
import socket
import sys
import threading
import urllib.error
import urllib.request

HOST_RE = re.compile(r"^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$")
SKIP_REQUEST_HEADERS = {"host", "content-length", "connection", "transfer-encoding",
                        "accept-encoding", "keep-alive", "upgrade", "te"}
SKIP_RESPONSE_HEADERS = {"content-length", "connection", "transfer-encoding",
                         "content-encoding", "keep-alive", "date", "server"}


def log(msg):
    print(f"nethernet-relay: {msg}", file=sys.stderr, flush=True)


def resolve_ipv4(name):
    """Return the IPv4 address for an address or host name, or None."""
    try:
        return str(ipaddress.IPv4Address(name))
    except ValueError:
        pass
    try:
        return socket.getaddrinfo(name, None, socket.AF_INET)[0][4][0]
    except OSError as err:
        log(f"could not resolve {name}: {err}")
        return None


def rewrite_sdp(sdp, addresses):
    """Point the host candidates and connection line of an SDP at addresses.

    Each IPv4 host candidate is repeated once per address (with a distinct
    foundation and a slightly lower priority for each extra one). IPv6 host
    candidates are dropped, as only IPv4 addresses are advertised. Other
    candidate types (srflx, relay) are left alone. Returns (sdp, count) where
    count is the number of host candidates rewritten.
    """
    out, count = [], 0
    for line in sdp.splitlines(keepends=True):
        body = line.rstrip("\r\n")
        ending = line[len(body):]
        parts = body.split(" ")
        if body.startswith("a=candidate:") and len(parts) >= 8 and parts[6] == "typ" \
                and parts[7] == "host":
            if ":" in parts[4]:
                continue  # IPv6 host candidate
            count += 1
            for i, address in enumerate(addresses):
                new = list(parts)
                new[4] = address
                if i:
                    new[0] = f"{parts[0]}{i}"
                    new[3] = str(max(int(parts[3]) - i, 1)) if parts[3].isdigit() else parts[3]
                out.append(" ".join(new) + ending)
        elif body.startswith("c=IN IP"):
            out.append(f"c=IN IP4 {addresses[0]}{ending}")
        else:
            out.append(line)
    return "".join(out), count


def make_handler(upstream, advertise):
    class Handler(http.server.BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"
        server_version = "nethernet-relay"

        def log_message(self, fmt, *args):
            log(f"{self.server.server_address[1]}: {fmt % args}")

        def forward(self):
            length = int(self.headers.get("Content-Length") or 0)
            body = self.rfile.read(length) if length else None
            req = urllib.request.Request(upstream + self.path, data=body, method=self.command)
            for key, value in self.headers.items():
                if key.lower() not in SKIP_REQUEST_HEADERS:
                    req.add_header(key, value)
            try:
                with urllib.request.urlopen(req, timeout=15) as resp:
                    status, headers, data = resp.status, resp.headers, resp.read()
            except urllib.error.HTTPError as err:
                status, headers, data = err.code, err.headers, err.read()
            except OSError as err:
                self.log_message("upstream %s unreachable: %s", upstream, err)
                self.send_error(502, "upstream unreachable")
                return
            if b"a=candidate" in data:
                addresses = [a for a in (resolve_ipv4(n) for n in advertise) if a]
                if addresses:
                    text, count = rewrite_sdp(data.decode("utf-8", "replace"), addresses)
                    data = text.encode("utf-8")
                    self.log_message("%s %s: advertised %s for %d host candidate(s)",
                                     self.command, self.path, ", ".join(addresses), count)
                else:
                    self.log_message("no advertise address resolved; answer passed through")
            self.send_response(status)
            for key, value in headers.items():
                if key.lower() not in SKIP_RESPONSE_HEADERS:
                    self.send_header(key, value)
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        do_GET = do_POST = do_PUT = do_DELETE = do_PATCH = do_OPTIONS = forward

    return Handler


def parse_config(path):
    relays, seen = [], set()
    with open(path, encoding="utf-8") as f:
        for n, raw in enumerate(f, 1):
            fields = raw.split("#", 1)[0].split()
            if not fields:
                continue
            try:
                if len(fields) < 2:
                    raise ValueError("expected LISTEN_PORT UPSTREAM_HOST:PORT [ADVERTISE ...]")
                listen = int(fields[0])
                host, _, port = fields[1].rpartition(":")
                if not (1 <= listen <= 65535 and HOST_RE.match(host) and port.isdigit()
                        and 1 <= int(port) <= 65535):
                    raise ValueError(f"invalid port or upstream: {' '.join(fields[:2])}")
                if listen in seen:
                    raise ValueError(f"port {listen} is used twice")
                advertise = fields[2:] or [host]
                for name in advertise:
                    if not HOST_RE.match(name):
                        raise ValueError(f"invalid advertise address: {name}")
            except ValueError as err:
                raise SystemExit(f"nethernet-relay: {path} line {n}: {err}")
            seen.add(listen)
            relays.append((listen, f"http://{host}:{port}", advertise))
    return relays


def main():
    if len(sys.argv) != 2:
        raise SystemExit(__doc__)
    relays = parse_config(sys.argv[1])
    if not relays:
        log(f"no relays configured in {sys.argv[1]}; nothing to do")
        return
    servers = []
    for listen, upstream, advertise in relays:
        server = http.server.ThreadingHTTPServer(("", listen), make_handler(upstream, advertise))
        server.daemon_threads = True
        servers.append(server)
        log(f"listening on :{listen} for {upstream}, advertising {' '.join(advertise)}")
    threads = [threading.Thread(target=s.serve_forever, daemon=True) for s in servers]
    for t in threads:
        t.start()
    for t in threads:
        t.join()


if __name__ == "__main__":
    main()
