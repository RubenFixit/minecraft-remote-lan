# Minecraft Remote LAN

Make remote Minecraft Bedrock servers show up as **LAN games** on your home network, so every device in the house, including consoles (Xbox, Switch, PlayStation), can join them from the Friends tab without adding servers by hand.

It runs [Phantom](https://github.com/jhead/phantom) as a systemd service on any always-on Linux machine on the network, such as a Raspberry Pi. You give it a list of servers, and it starts one Phantom proxy per server.

> [!WARNING]
> **Doesn't work with Bedrock servers on version 1.26.51 or later.** Those servers only use the newer NetherNet network protocol, while Phantom only supports the older RakNet protocol. The servers no longer answer Phantom, so they don't appear under LAN Games, and Phantom logs `Server seems to be offline`. Joining by adding the server manually still works. I'm looking into NetherNet-capable alternatives and will update this project when I find one.

## Quick start

1. Create a server list with one `host:port` per line (see [`servers.example.txt`](servers.example.txt)):

   ```
   mc.example.com:19132    # Survival
   mc.example.com:19133    # Creative
   ```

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

## How it works

| Path | Purpose |
| --- | --- |
| `/opt/phantom-lan/phantom` | Phantom binary for your CPU (x86_64, ARMv5–v7, ARM64) |
| `/opt/phantom-lan/phantom-runner.sh` | Merges the server lists and starts one Phantom per server |
| `/etc/systemd/system/phantom-lan.service` | Runs the runner on boot as an unprivileged dynamic user |
| `/etc/phantom-lan/config` | `SERVER_LISTS="<url-or-path> ..."` from the `-s` options |
| `/etc/phantom-lan/servers.d/*.txt` | Lists copied with `-f`; you can also drop files here yourself |
| `/var/lib/phantom-lan/cache-*.txt` | Last good copy of each URL |

- Every source is read **each time the service starts**, so editing a list updates every installation on its next restart or reboot.
- If a URL can't be downloaded or returns something that isn't a valid list, its last good copy is used instead.
- A missing or invalid source is skipped, and the others still load. A server that appears in several lists is started once.
- If any Phantom process exits, the service restarts them all after 15 seconds.
- The service runs as an unprivileged user, so local files given with `-s` must be readable by all users (`chmod o+r`). The installer warns you if they aren't.

To change sources later, edit `/etc/phantom-lan/config` and restart the service, or run `install.sh` again. New `-s` options replace the previous `-s` sources, and `-f` adds to `servers.d`. Add `-r` to remove all existing sources and lists first, so only the lists you give are used.

### Customizing a shared list

To start from someone else's list and change it, download it, edit it, and install your copy in place of the original:

```
curl -fsSL https://example.com/servers.txt -o my-servers.txt
nano my-servers.txt
curl -fsSL https://raw.githubusercontent.com/RubenFixit/minecraft-remote-lan/main/install.sh | sudo bash -s -- -r -f my-servers.txt
```

The installer checks the file and points to the line number of any mistake. Your copy won't receive later changes to the original list. Running `install.sh` with no list options updates Phantom and the service and keeps your settings. `sudo ./uninstall.sh` removes everything.

Useful commands:

```
systemctl status phantom-lan       # is it running?
journalctl -u phantom-lan -f       # follow the logs
sudo systemctl restart phantom-lan # pick up changed server lists now
```

## Server list format

```
# Comments and blank lines are ignored
mc.example.com:19132    # Survival
mc.example.com:19133    # Creative
play.example.net        # port defaults to 19132
```

A comment at the end of a line is used as the server's name in the logs (`journalctl -u phantom-lan`). The name in the game's LAN list comes from the server itself.

Every line must be a valid `host` or `host:port`. A list with any invalid line is skipped as a whole, which protects against a download that returns an error page.

## Other ways to join remote servers

### BedrockTogether

[BedrockTogether](https://bedrocktogether.net/) is an Android and iOS app that does the same thing as Phantom. It's easier to set up, but a phone or tablet running the app has to stay on the local network.

### Adding a server manually

On Windows, Android and iOS you can add a server at the bottom of the **Servers** tab.

Consoles don't allow this, but [BedrockConnect](https://github.com/Pugmatt/BedrockConnect) works around it. It has to be set up on each console and account, whereas the LAN options above work for every device on the network.

## Hosting your own Bedrock server

- [MinecraftBedrockServer](https://github.com/TheRemote/MinecraftBedrockServer): install script for Debian/Ubuntu that sets up the server as a systemd service with automatic updates and backups.
- [Legendary-Bedrock-Container](https://github.com/TheRemote/Legendary-Bedrock-Container): the same, as a Docker container.
- [Cloudron](https://cloudron.io) has a one-click Minecraft Bedrock app.

To let people outside your network join, forward each server's UDP port on your router. See the [server.properties reference](https://minecraft.wiki/w/Server.properties) for ports and game settings.

## Notes

- Phantom's latest release, v0.5.4, dates from 2021. Pass `-v <tag>` to `install.sh` to install a different release.
- Phantom always listens on UDP port 19132 for LAN discovery, so stop any other Phantom setup on the same machine first. The installer removes the older `mcbs-forwarder.service` automatically.

## License

[MIT](LICENSE)
