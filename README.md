# Minecraft Remote LAN

Make remote Minecraft Bedrock servers show up as **LAN games** on your home network, so every device in the house, including consoles (Xbox, Switch, PlayStation), can join them from the Friends tab without adding servers by hand.

It runs [NetherNetProxy](https://github.com/FlowLabsWorks/NetherNetProxy) as a systemd service on any always-on Linux machine on the network, such as a Raspberry Pi. You give it a list of servers, and it announces each one as a LAN world. When someone joins, the proxy hands them over to the real server, so game traffic goes straight to the server rather than through the Pi.

> [!NOTE]
> Bedrock servers on version 1.26.51 or later only use the newer NetherNet network protocol, which the earlier Phantom-based versions of this project can't handle (see [Coming from an older version](#coming-from-an-older-version)). NetherNetProxy supports NetherNet, but it's a young project, and consoles on Minecraft 26.70 and later need some setup on the server side (see [Consoles on Minecraft 26.70 and later](#consoles-on-minecraft-2670-and-later)).

## Quick start

1. Create a server list with one `host:port` per line (see [`servers.example.txt`](servers.example.txt)):

   ```
   mc.example.com:19132    # Survival
   mc.example.com:19134    # Creative
   ```

   The port is each server's `server-port` from `server.properties`.

2. Put the list wherever suits you. Any mix of these works, and all lists are merged:

   | Source | Example | Install option |
   | --- | --- | --- |
   | Web URL (gist, Nextcloud/Dropbox share, your own site, ...) | `https://gist.githubusercontent.com/<user>/<gist-id>/raw/servers.txt` | `-s <url>` |
   | Any other URL curl supports | `ftp://nas.local/minecraft/servers.txt`, `file:///srv/servers.txt` | `-s <url>` |
   | A file on this machine, read in place | `/mnt/nas/minecraft/servers.txt` (a NAS mount, a Syncthing folder, ...) | `-s <path>` |
   | A file copied into the install | `servers.txt` from your current folder | `-f <file>` |

   For a GitHub gist (a secret gist is fine), use the **Raw** link without the revision hash so it always serves the latest version.

3. On the Raspberry Pi (or any Debian/Ubuntu machine with systemd), run the installer with your sources:

   ```
   curl -fsSL https://raw.githubusercontent.com/RubenFixit/minecraft-remote-lan/main/install.sh | sudo bash -s -- -s https://gist.githubusercontent.com/<user>/<gist-id>/raw/servers.txt
   ```

   Or from a clone, combining sources:

   ```
   sudo ./install.sh -s https://example.com/family.txt -s /mnt/nas/minecraft/servers.txt -f my-servers.txt
   ```

The servers should appear under **Friends > LAN Games** within a minute.

### Coming from an older version

The earlier versions of this project used Phantom and stopped working with Bedrock 1.26.51. The installer replaces them. To see which one a machine runs:

```
systemctl status phantom-lan mcbs-forwarder --no-pager
```

- **`phantom-lan.service`**: run the installer without options. Your server lists are carried over.

  ```
  curl -fsSL https://raw.githubusercontent.com/RubenFixit/minecraft-remote-lan/main/install.sh | sudo bash
  ```

- **`mcbs-forwarder.service`** (the first version, in `/opt/phantom`): its server list can't be carried over, so give one. It only listed ports, while the new list needs a `host:port` per line (see [Server list format](#server-list-format)).

  ```
  curl -fsSL https://raw.githubusercontent.com/RubenFixit/minecraft-remote-lan/main/install.sh | sudo bash -s -- -r -s https://example.com/servers.txt
  ```

The installer stops and removes the old service and its files. Then check that the new one runs and reaches your servers:

```
systemctl status nethernet-lan --no-pager
journalctl -u nethernet-lan -n 20 --no-pager
sudo /opt/nethernet-lan/nethernet-proxy -check -config /var/lib/nethernet-lan/config.json
```

The log shows an `announcing` line per server, and `-check` prints `OK` for every server that answers (`FAIL` means it's stopped or unreachable). From then on, `sudo nethernet-lan-update` keeps the machine up to date.

## How it works

| Path | Purpose |
| --- | --- |
| `/opt/nethernet-lan/nethernet-proxy` | NetherNetProxy binary for your CPU (x86_64, ARMv6, ARMv7, ARM64) |
| `/opt/nethernet-lan/nethernet-runner.sh` | Merges the server lists and starts NetherNetProxy with them |
| `/etc/systemd/system/nethernet-lan.service` | Runs the runner on boot as an unprivileged dynamic user |
| `/etc/nethernet-lan/config` | `SERVER_LISTS="<url-or-path> ..."` from the `-s` options |
| `/etc/nethernet-lan/servers.d/*.txt` | Lists copied with `-f`; you can also drop files here yourself |
| `/var/lib/nethernet-lan/cache-*.txt` | Last good copy of each URL |
| `/var/lib/nethernet-lan/config.json` | NetherNetProxy config generated from the merged lists |
| `/opt/nethernet-lan/nethernet-relay.py`, `/etc/nethernet-lan/relays.conf` | Optional signaling relay for servers in containers (see [Consoles on Minecraft 26.70 and later](#consoles-on-minecraft-2670-and-later)) |

- Every source is read **each time the service starts**, so editing a list updates every installation on its next restart or reboot.
- If a URL can't be downloaded or returns something that isn't a valid list, its last good copy is used instead.
- A missing or invalid source is skipped, and the others still load. A server that appears in several lists is announced once.
- One NetherNetProxy process announces every server. It listens for LAN discovery on UDP port 7551. If it exits, the service restarts it after 15 seconds.
- The service runs as an unprivileged user, so local files given with `-s` must be readable by all users (`chmod o+r`). The installer warns you if they aren't.

To change sources later, edit `/etc/nethernet-lan/config` and restart the service, or run `install.sh` again. New `-s` options replace the previous `-s` sources, and `-f` adds to `servers.d`. Add `-r` to remove all existing sources and lists first, so only the lists you give are used.

### Customizing a shared list

To start from someone else's list and change it, download it, edit it, and install your copy in place of the original:

```
curl -fsSL https://example.com/servers.txt -o my-servers.txt
nano my-servers.txt
curl -fsSL https://raw.githubusercontent.com/RubenFixit/minecraft-remote-lan/main/install.sh | sudo bash -s -- -r -f my-servers.txt
```

The installer checks the file and points to the line number of any mistake. Your copy won't receive later changes to the original list. `sudo ./uninstall.sh` removes everything.

### Updating

To update an installation to the latest version of this project, run:

```
sudo nethernet-lan-update
```

It downloads the latest installer from the repository and branch the installation came from and runs it, keeping your server lists, relays and other settings. If nothing has changed, it says so and stops. To install from or switch to another branch or tag, pass `-b <branch>` to `install.sh` or `nethernet-lan-update`; it's remembered for later updates. The source is saved in `/etc/nethernet-lan/install.conf`.

Useful commands:

```
systemctl status nethernet-lan       # is it running?
journalctl -u nethernet-lan -f       # follow the logs
sudo systemctl restart nethernet-lan # pick up changed server lists now
```

## Server list format

```
# Comments and blank lines are ignored
mc.example.com:19132    # Survival
mc.example.com:19134    # Creative
play.example.net        # port defaults to 19132
https://mc.example.org  # behind HTTPS; port defaults to 443
```

A comment at the end of a line is used as the server's name in the logs (`journalctl -u nethernet-lan`). The name in the game's LAN list comes from the server itself.

Every line must be a valid `host`, `host:port` or `https://host[:port]`. A list with any invalid line is skipped as a whole, which protects against a download that returns an error page.

### Consoles on Minecraft 26.70 and later

Consoles on 26.70+ only join a server over HTTPS, with a certificate from a public authority such as Let's Encrypt, issued for the host name they connect to. Without that, joining fails with the error code **Door**, even though the server shows up under LAN Games. PC and mobile still join over plain HTTP.

The Bedrock Dedicated Server only speaks plain HTTP, so put an HTTPS reverse proxy in front of its `server-port` (for example a web server or Cloudron's app proxy, forwarding `https://mc.example.org` to `http://<server>:<server-port>`). List the server as `https://host[:port]` so the proxy queries it over HTTPS and sends players to that address. Game traffic still uses the server's UDP ports directly. To check the setup, `curl https://mc.example.org/v1/join` should return the server's details without a certificate warning.

#### Servers in containers (Docker, Cloudron, ...)

A server in a container only knows its container address (such as `172.18.0.5`), and that's the address it tells players to send game traffic to. Windows still manages to connect, but consoles can't, so the join fails after a while. To fix this, run `nethernet-relay` on the machine in front of your servers. It forwards a server's signaling port and replaces the container address with addresses players can reach. Add a line per server to `/etc/nethernet-lan/relays.conf`:

```
# LISTEN_PORT  UPSTREAM_HOST:PORT  [ADVERTISE_ADDRESS ...]
19522  192.168.0.6:19422
```

Then run `sudo systemctl restart nethernet-relay`, and point the server's HTTPS reverse proxy at the relay (here `http://<this machine>:19522`) instead of at the server. By default the relay advertises the server's host for players on your network and your public address, which it looks up with STUN, for everyone else. List addresses after the server to advertise only those (for example `19522 192.168.0.6:19422 192.168.0.6` for your network only). For players outside your network, forward the server's UDP port to the server on your router, and have them join through the HTTPS host name, so the relay sees their join. The relay needs `python3` and is only started when `relays.conf` lists a relay.

## Other ways to join remote servers

### BedrockTogether

[BedrockTogether](https://bedrocktogether.net/) is an Android and iOS app that makes remote servers show up as LAN games. It's easier to set up, but a phone or tablet running the app has to stay on the local network. Check that your version supports NetherNet servers.

### Adding a server manually

On Windows, Android and iOS you can add a server at the bottom of the **Servers** tab.

Consoles don't allow this, but [BedrockConnect](https://github.com/Pugmatt/BedrockConnect) works around it (NetherNet is supported from version 1.72.0). It has to be set up on each console and account, whereas the LAN option above works for every device on the network.

## Hosting your own Bedrock server

- [MinecraftBedrockServer](https://github.com/TheRemote/MinecraftBedrockServer): install script for Debian/Ubuntu that sets up the server as a systemd service with automatic updates and backups.
- [Legendary-Bedrock-Container](https://github.com/TheRemote/Legendary-Bedrock-Container): the same, as a Docker container.
- [Cloudron](https://cloudron.io) has a one-click Minecraft Bedrock app.

Since 1.26.51, a server uses TCP on its `server-port` to set up connections and UDP for gameplay (the ports in `server-udp-ports`). To let people outside your network join, forward both on your router. See the [server.properties reference](https://minecraft.wiki/w/Server.properties) for ports and game settings.

## Notes

- NetherNetProxy is pinned to v0.2.1. Pass `-v <tag>` to `install.sh` or `nethernet-lan-update` to install a different release; it's remembered for later updates, and `-v default` goes back to the project's choice. Each download is checked against the release's `SHA256SUMS`, and an already installed release isn't downloaded again.
- NetherNetProxy is tied to the Bedrock protocol version it was built for. If LAN games stop working after a Minecraft update, run `sudo nethernet-lan-update` once this project supports a matching NetherNetProxy release, or `sudo nethernet-lan-update -v <newer tag>` to try one yourself.
- Consoles on 26.70+ need the server behind HTTPS; see [Consoles on Minecraft 26.70 and later](#consoles-on-minecraft-2670-and-later).
- NetherNetProxy listens on UDP port 7551, the same port Minecraft uses for LAN games, so don't run Minecraft itself on the same machine.

## License

[MIT](LICENSE)
