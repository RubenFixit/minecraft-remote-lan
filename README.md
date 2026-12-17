# Minecraft Remote LAN

Make remote Minecraft Bedrock servers show up as **LAN games** on your home network, so every device in the house, including consoles (Xbox, Switch, PlayStation), can join them from the Friends tab without adding servers by hand.

It runs [Phantom](https://github.com/jhead/phantom) as a systemd service on any always-on Linux machine on the network, such as a Raspberry Pi. You give it a list of servers, and it starts one Phantom proxy per server.

## Quick start

1. Create a server list with one `host:port` per line (see [`servers.example.txt`](servers.example.txt)):

   ```
   mc.example.com:19132    # Survival
   mc.example.com:19133    # Creative
   ```

2. Host the list somewhere it can be downloaded, such as a [GitHub gist](https://gist.github.com) (a secret gist is fine). Use the gist's **Raw** link without the revision hash so it always serves the latest version:

   ```
   https://gist.githubusercontent.com/<user>/<gist-id>/raw/servers.txt
   ```

3. On the Raspberry Pi (or any Debian/Ubuntu machine with systemd), run:

   ```
   curl -fsSL https://raw.githubusercontent.com/RubenFixit/minecraft-remote-lan/main/install.sh \
     | sudo bash -s -- -u https://gist.githubusercontent.com/<user>/<gist-id>/raw/servers.txt
   ```

The servers should appear under **Friends > LAN Games** within a minute.

To use a local list instead of a URL, clone the repo and run:

```
sudo ./install.sh -f servers.txt
```

## How it works

| Path | Purpose |
| --- | --- |
| `/opt/phantom-lan/phantom` | Phantom binary for your CPU (x86_64, ARMv5–v7, ARM64) |
| `/opt/phantom-lan/phantom-runner.sh` | Reads the server list and starts one Phantom per server |
| `/etc/systemd/system/phantom-lan.service` | Runs the runner on boot as an unprivileged dynamic user |
| `/etc/phantom-lan/config` | `SERVER_LIST_URL=...`, when installed with `-u` |
| `/etc/phantom-lan/servers.txt` | Local server list, when installed with `-f` |
| `/var/lib/phantom-lan/servers.txt` | Last list that downloaded successfully |

- The list is downloaded **every time the service starts**, so updating the gist updates every installation on its next restart or reboot.
- If the download fails or returns something that isn't a valid list, the service uses the last good copy instead.
- If any Phantom process exits, the service restarts them all after 15 seconds.

Useful commands:

```
systemctl status phantom-lan       # is it running?
journalctl -u phantom-lan -f       # follow the logs
sudo systemctl restart phantom-lan # pick up a changed server list now
```

Running `install.sh` again updates Phantom and the service and replaces the settings. `sudo ./uninstall.sh` removes everything.

## Server list format

```
# Comments and blank lines are ignored
mc.example.com:19132    # Survival
mc.example.com:19133    # Creative
play.example.net        # port defaults to 19132
```

A comment at the end of a line is used as the server's name in the logs (`journalctl -u phantom-lan`). The name in the game's LAN list comes from the server itself.

Every line must be a valid `host` or `host:port`. A list with any invalid line is rejected as a whole, which protects against a download that returns an error page.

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
