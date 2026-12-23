<p align="center">
  <img src="Resources/AppIcon.png" width="128" alt="Slipway icon">
</p>

<h1 align="center">Slipway</h1>

<p align="center">
  <strong>The Mac VPN client that means it when it says Connected.</strong>
</p>

<p align="center">
  <a href="https://github.com/mhshahin/slipway/actions/workflows/ci.yml"><img src="https://github.com/mhshahin/slipway/actions/workflows/ci.yml/badge.svg?branch=main" alt="CI status"></a>
  <a href="https://github.com/mhshahin/slipway/releases/latest"><img src="https://img.shields.io/github/v/release/mhshahin/slipway" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-blue" alt="macOS 14 or later">
  <a href="LICENSE"><img src="https://img.shields.io/github/license/mhshahin/slipway" alt="MIT license"></a>
</p>

<p align="center">
  <a href="https://github.com/mhshahin/slipway/releases/latest"><strong>Download</strong></a> ·
  <a href="#features">Features</a> ·
  <a href="docs/how-it-works.md">How it works</a> ·
  <a href="CONTRIBUTING.md">Contribute</a>
</p>

<p align="center">
  <img src="docs/images/main-window.png" width="900" alt="Slipway's main window: connection status, traffic and IP addresses on the left, server groups with delay and speed results on the right">
</p>

Paste a link, press one button, and your whole Mac is on the tunnel. Slipway runs VLESS, VMess, Trojan, Shadowsocks and Hysteria2 servers on [Xray-core](https://github.com/XTLS/Xray-core), and it checks routes and DNS before it calls you connected. After that it keeps checking, repairs the connection when it breaks, and can hold your traffic back if the tunnel drops.

It's a real Mac app: Swift and SwiftUI, no Electron, no Java, no config files to edit. It's free and open source, and everything it needs comes in one download of about 25 MB.

## Features

**Connection**

- Full VPN for every app on the Mac, including apps that ignore proxy settings
- Proxy mode with local SOCKS5 and HTTP ports, for when you only want some apps on the tunnel
- Health checks that restart a broken connection, and optional failover to your favourite servers
- Launch at login, auto-connect, and recovery after sleep or a network change
- Control from the main window or the menu bar

**Privacy**

- Kill switch built on the macOS firewall that holds until the tunnel is back or you disconnect
- DNS through the tunnel by default over TCP, UDP or HTTPS, with plain DNS leaks blocked
- Direct DNS as an opt-in fallback for servers that break lookups
- Your tunnel IP and real IP side by side, with country flags
- No accounts and no analytics

**Servers**

- Import share links and subscriptions with ⌘V
- Subscription groups that show data usage and expiry
- Delay tests that time a real HTTPS request through each server, not a bare ping
- Download speed tests that expose servers which answer quickly but crawl under load
- Quality ranking from recent reliability, delay and speed
- Sharing by link or QR code

**Routing**

- Your own rules for domains, wildcards, IPs, CIDR ranges, `geosite:` and `geoip:`, each sent to the proxy, direct or blocked
- Presets that send Iranian sites direct and block ads and malware, using the [Chocolate4U](https://github.com/Chocolate4U/Iran-v2ray-rules) lists
- Extra geo files from any HTTPS address
- QUIC blocking, on by default, because browsers are usually steadier over TCP through a proxy

**Under the hood**

- Switch Xray versions inside the app, with downloads checked against their published SHA-256
- Live speed, session totals and memory use
- One-click diagnostics for bug reports

## Install

1. Download the disk image for your Mac from the [latest release](https://github.com/mhshahin/slipway/releases/latest): `arm64` for Apple silicon, `x86_64` for Intel.
2. Open it and drag Slipway to Applications.
3. Slipway is not notarized by Apple, so macOS blocks a downloaded copy. Allow it once in Terminal:

   ```sh
   xattr -dr com.apple.quarantine /Applications/Slipway.app
   ```

4. Open Slipway and click **Install**. macOS asks for your password to set up the network helper.

To check that a download was built by this repository's release workflow, use the [GitHub CLI](https://cli.github.com) on the file you downloaded:

```sh
gh attestation verify Slipway-1.3.0-macOS-arm64.dmg --repo mhshahin/slipway
```

**Updating:** replace the app, then choose **Settings → Components → Reinstall Helper**. The helper only trusts the exact copy of Slipway that installed it.

## Get connected

1. Turn off any other VPN. Slipway won't start Full VPN while another one is active.
2. Copy a share link or subscription URL and press ⌘V in the server list.
3. Click the bolt button to test the servers.
4. Pick one and press the power button.

In Proxy mode, point your apps at SOCKS5 `127.0.0.1:10808` or HTTP `127.0.0.1:10809`. You can change the ports or add a password in **Settings → Proxy**. Proxy mode has no kill switch and leaves system DNS alone.

## Troubleshooting

| Problem | Try this |
| --- | --- |
| Connected, but pages don't load | Reinstall the helper in **Settings → Components**, then try another server. |
| Lookups fail through your server | Set **Settings → Connection → DNS → Send lookups** to **Directly, outside the tunnel**. Your network can then see the names you look up. [Details](docs/how-it-works.md#dns) |
| "Another VPN is active" | Run `scutil --nwi`. The first interface marked "VPN server" belongs to the other VPN. |
| No internet after a crash | Open Slipway and press **Disconnect**. |
| Same, and the app won't open | Run `sudo /Library/PrivilegedHelperTools/app.slipway.helper/SlipwayHelper --cleanup`. It restores DNS and removes the firewall rules. |

Still stuck? [Open an issue](https://github.com/mhshahin/slipway/issues). Remove server addresses you want to keep private, and never post share links or subscription URLs.

## Known limits

- Recent Xray versions refuse VLESS and Trojan without TLS or REALITY to public servers. Slipway marks those servers. Xray 26.3.27, available in **Settings → Components**, still accepts them.
- Servers that only have an IPv6 address are not supported yet.
- mKCP headers and seeds depend on the Xray version, so another transport is a safer choice.

## Security

Full VPN needs root, so a small helper holds that access and the app doesn't. The helper accepts requests only from the user and the exact app that installed it, builds the Xray config itself, and passes your credentials to Xray without writing them to disk as root. Your server list stays on your Mac, in a file only your account can read.

The [security model](docs/how-it-works.md#security-model) covers the details, including what the helper does not protect against.

## Uninstall

Choose **Slipway → Uninstall Slipway…** in the menu bar, or open `Uninstall Slipway.command` from the disk image. Both restore your DNS and firewall settings, then remove the helper, your servers and settings, and the app.

## Contributing

Bug reports and pull requests are welcome. [CONTRIBUTING.md](CONTRIBUTING.md) covers building, testing and the project layout. To build and install from source:

```sh
git clone https://github.com/mhshahin/slipway.git
cd slipway
scripts/dev-install.sh
```

## License

Slipway is [MIT licensed](LICENSE). The app also ships Xray-core (MPL-2.0) and the Chocolate4U geo files (GPL-3.0), both unmodified. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
