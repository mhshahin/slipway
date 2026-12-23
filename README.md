<p align="center"><img src="Resources/AppIcon.png" width="128" alt="Slipway icon"></p>

# Slipway

Slipway is a small macOS VPN client for VLESS, VMess, Trojan, Shadowsocks and Hysteria2 servers. It runs [Xray-core](https://github.com/XTLS/Xray-core) in TUN mode, so all apps use the tunnel, including the ones that ignore proxy settings.

It is written in Swift and SwiftUI and needs macOS 14 or later.

## Features

- One power button to connect and disconnect, plus a menu bar icon.
- Switch between a system-wide VPN and a SOCKS5 proxy for individual apps.
- Continuous tunnel health checks, automatic recovery, and optional failover across an ordered group of favourite servers.
- Optional launch at login, auto-connect when the app opens, and recovery after sleep or network changes.
- Server quality ranking based on recent successful checks, delay and explicit download measurements.
- Hover hints appear after about 200 ms without taking keyboard focus.
- A kill switch. If the tunnel drops, the firewall blocks all traffic until the tunnel is back or you disconnect.
- DNS leak protection. While connected, every DNS query goes through the tunnel by default, over TCP, plain DNS or DNS over HTTPS. If a server breaks DNS, you can opt in to direct lookups. Apps that query other DNS servers directly get caught and answered the same way.
- A real delay test. Slipway times an HTTPS request through each server instead of pinging the server's TCP port, so the number matches what you get once connected. The active connection is re-measured every minute, and you can click the ping on the main screen to measure it right away. A download speed test (the gauge button on each group, or right-click a server) shows throttling that a delay test can't: on some networks small requests pass while bulk data on certain protocols crawls.
- Upload and download speed and totals.
- Your tunnel IP and your real IP, with country flags.
- Each subscription has its own group with traffic usage, expiry and a refresh button. Open the group's **…** menu and choose **Edit Subscription** to change its name or URL. Servers you add by hand go in the "Manual" group.
- Import from the clipboard, or paste links and subscription URLs.
- Browsers' HTTP/3 (QUIC) is blocked by default, so they use TCP, which is faster and steadier through most proxies.
- Routing with the [Chocolate4U](https://github.com/Chocolate4U/Iran-v2ray-rules) geo files: Iranian sites go direct, and ads and malware are blocked. You can turn each preset off.
- Your own rules: send any domain, IP, CIDR range, `geosite:` or `geoip:` category through the proxy, direct, or block it.
- Xray and the geo files come inside the app. In Settings → Components you can switch Xray versions (up to five are kept, newest first, the newest marked "latest"), update the geo files, and add more geo files by URL or from Chocolate4U's extra lists. Downloads are checked against their published SHA-256 sums.
- A SOCKS5 proxy (port 10808) and an HTTP proxy (port 10809) while connected, for apps that want a proxy. They listen on 127.0.0.1 by default. You can change the ports, share them on your network (for example 0.0.0.0), and require a username and password.
- The Xray version in use and the memory use of the app and the core are shown at the bottom of the main screen.

## Install

1. Open `Slipway-<version>.dmg` and drag Slipway to Applications.
2. Open Slipway. The first time, it asks for your password to install its network helper. This happens once.
3. Copy a share link or subscription URL and press ⌘V in the server list. Slipway accepts both `hysteria2://` and `hy2://` links.
4. Click the bolt button to test every server, pick a fast one, and press the power button.

Turn off any other VPN first (for example v2rayN's TUN mode or a VPN in System Settings). Two VPNs at once fight over the routes, so Slipway won't connect while another one is active.

Builds without a Developer ID signature are blocked by Gatekeeper when downloaded. If macOS says the app is damaged or can't be checked, run this once after copying it:

```sh
xattr -dr com.apple.quarantine /Applications/Slipway.app
```

## How it works

Slipway is three programs:

| Part | Runs as | Job |
| --- | --- | --- |
| `Slipway.app` | you | The window and menu bar UI, your server list, subscriptions and delay tests. |
| `SlipwayHelper` | root (launchd) | Starts Xray, sets system DNS and loads the kill switch firewall rules. |
| `xray` | root, started by the helper | The tunnel itself, using Xray's `tun` inbound. |

When you connect, the app sends the helper a typed request with the server, your routing settings, the DNS server and the kill switch setting. The helper builds the Xray config itself and passes it to Xray on stdin, so your credentials never touch disk as root. Xray creates a `utun` interface. The helper routes `0.0.0.0/1`, `128.0.0.0/1`, `::/1` and `8000::/1` into it and checks that IPv4, IPv6 and DNS use that interface. This also works with older selectable cores such as 26.3.27, which ignore automatic route settings in the Xray config. Xray's own connections are bound to your Wi-Fi or Ethernet interface, with a scoped route checked separately so they don't loop back into the tunnel.

Slipway shows Connected only after route checks, a local DNS check over both UDP and TCP, and a macOS system resolver check succeed. The DNS check asks for a reserved test name answered inside Xray, so it does not depend on an external site or send a test query to your provider. Your server's internet access is measured separately by the delay test. If setup fails, the helper removes its routes and keeps the kill switch blocked when enabled.

### Connection mode

Choose **Full VPN** or **Proxy mode** above the power button or from the menu bar. If you are already connected, changing mode restarts the connection. The selection is saved for the next launch.

Full VPN sends system traffic through the tunnel and supports the kill switch. Proxy mode listens on `127.0.0.1:10808` for SOCKS5 and `127.0.0.1:10809` for HTTP by default. Configure a proxy in each app you want to proxy. Set different ports or optional credentials in Settings → Proxy. For tools such as curl, use `socks5h://127.0.0.1:10808` to send hostnames through the SOCKS5 proxy.

Proxy mode uses the normal macOS routing for its outbound connections. It leaves system DNS and firewall settings alone, so a work VPN can remain active if its policy allows this traffic. Slipway's routing rules still apply to traffic received by either listener.

### Automation and favourites

In Settings → Automation you can enable launch at login, auto-connect, wake recovery, health monitoring, automatic failover and quality ranking. Launch at login, auto-connect, failover and quality selection start off. Health monitoring and wake recovery start on. macOS may require you to approve the login item in System Settings.

Star servers in the main window to make a fallback group. In Automation you can change their order. Without favourites, Slipway uses the active server's group. Up to 16 alternatives are sent to the helper. Quality selection sorts candidates using recent reliability, smoothed latency and explicit speed tests. Measurements older than a day become neutral, and recently failed servers receive a short cooldown. Low traffic while you are idle does not lower a server's score. The power button respects your selected server; Connect Best Server and automatic startup can choose by quality.

The helper checks a fresh local test hostname through the macOS resolver, then checks upstream DNS and HTTPS through the actual tunnel. It tries www.gstatic.com and cp.cloudflare.com. Those two hosts are reserved for proxied health checks before custom routing rules. Three failed rounds restart the current connection. If another three rounds fail without a successful round, automatic failover can switch servers. Checks run about every 20 seconds after the preceding check finishes, even when the app window is closed. Startup failures also retry with bounded backoff. The retry budget covers the configured fallback group.

Candidate IPv4 addresses are resolved while the connection works and cached in the helper's private state for up to 24 hours per host. This lets recovery reach an alternative even when a failed tunnel has broken DNS. The cache contains hostnames and IP addresses, not server passwords or IDs. Offline periods wait for Wi-Fi or Ethernet. When login happens before networking is ready, the app retains the connection request and retries. Manual Disconnect cancels that request and wake recovery until you connect again or relaunch with auto-connect enabled. Switching servers can interrupt existing connections.

### Traffic readout

The dashboard shows upload and download speed, session byte totals, a 90-second sparkline, and the physical memory used by the app and its Xray core. Slipway reads the byte counters from Xray's existing loopback-only `/debug/vars` endpoint at 127.0.0.1 on a dynamically chosen port; no additional web server is started. Rates come from monotonic time and counter changes, and the baseline resets after a core restart.

Polling only runs while the main window is actually on screen. A closed, minimized, hidden or fully covered window stops traffic and memory sampling, and helper status checks drop from every 2 seconds to every 5. Outbound totals include DNS, tests and local proxy traffic handled by Xray; they are not per-app or whole-Mac totals.

### DNS

The helper points every network service's DNS at a synthetic address captured by the tunnel, `198.18.0.1`. Xray answers these queries by asking `1.1.1.1` and then `8.8.8.8` through the proxy, over TCP by default. TCP opens a fresh connection for each lookup; plain UDP DNS and DNS over HTTPS reuse one long-lived connection through the proxy, and some servers let it go stale, which leaves lookups hanging. You can still pick either in Settings. All three travel inside the tunnel unless you choose direct lookups. The old DNS servers are saved first and restored when you disconnect, and also on the next start if the Mac crashed or lost power.

If DNS through the tunnel doesn't work with your server, set Settings → Connection → DNS → Send lookups to "Directly, outside the tunnel". Xray then queries the chosen DNS servers over Wi-Fi or Ethernet, while your other traffic still uses the tunnel. Your network and the DNS server can see the names you look up, so go back to the tunnel when you can. You can also enter your router's or provider's DNS address as a custom server. Because a network can forge direct answers, Slipway sends the hostname found in HTTP and TLS connections to the proxy server instead of the looked-up address. The trade-off is that IP-based routing rules, such as `geoip:ir`, don't match those connections; domain rules still do. Apps whose traffic carries no readable hostname use the direct answer as it is.

### Kill switch

The helper loads `pf` rules into the `com.apple/slipway` anchor, which the stock `/etc/pf.conf` already reads, so the system ruleset is never rewritten. While the tunnel is up, traffic may leave on the tunnel, and root-owned sockets (Xray) may leave directly. If Xray stops, the rules switch to a stricter set where only the proxy server IPs are reachable. The rules stay in place until you press Disconnect, even if the helper restarts. Local network access is allowed by default and can be turned off. With the kill switch off, Slipway still loads one rule that blocks plain DNS outside the tunnel, so DNS can't leak to your router.

### Delay tests

The app starts its own unprivileged Xray with one SOCKS port per server and times a request to `https://www.gstatic.com/generate_204` through each. While you are connected, the test binds to your physical interface, so the numbers aren't measured through the active tunnel. The helper briefly lets those server IPs through the kill switch.

### Real IP while connected

Requests to `one.one.one.one` always leave directly, so Slipway can show your real IP even with the tunnel up. Your tunnel IP comes from `www.cloudflare.com/cdn-cgi/trace` through the proxy.

## Security notes

- The helper only accepts XPC connections from the user who installed it, running the exact app that installed it. The installer records the app's designated code requirement. For an ad-hoc build, that requirement is the app's code hash, so after you rebuild or update Slipway you need to reinstall the helper (the app tells you).
- The helper never runs files from the app bundle. The installer copies the helper, Xray and the geo files into `/Library/PrivilegedHelperTools/app.slipway.helper`, which is owned by root.
- Xray and geo file updates are downloaded by the helper from fixed GitHub URLs and checked against the published SHA-256 sums. The app can only ask for an update; it can't pass a URL or a file.
- Servers and settings are stored in `~/Library/Application Support/Slipway` with `0600` permissions.
- Links that ask to skip certificate checks (`allowInsecure=1`) are marked in the list. Slipway still verifies certificates, because current Xray releases removed that option. A self-signed server works only if its link pins the certificate with `pcs=`.
- Any process running as you can ask the helper to connect, disconnect or let a server IP through the kill switch for two minutes. It can't make the helper run code or write files.

## Limits

- Recent Xray versions refuse VLESS and Trojan without TLS or REALITY to public servers. Slipway marks those servers with a warning. To use them, pick an older Xray in Settings → Components (26.3.27 accepts them), or ask your provider for a TLS or REALITY config.
- Legacy mKCP headers and seeds are not verified across selectable cores. Version 26.3.27 rejects the old header/seed settings, while 26.11.9 accepts the JSON but drops those fields. Use another transport for those profiles.
- Servers with only an IPv6 address are not supported yet.
- Slipway is not a Network Extension. A Network Extension build needs Xcode and a paid Apple developer account; the root helper works without either.

## Build from source

You need macOS 14 or later and a Swift 6 toolchain (Xcode or the Command Line Tools).

```sh
scripts/dev-install.sh        # build, copy to /Applications and reinstall the helper (asks for sudo)
scripts/build-app.sh          # build/Slipway.app, with Xray and the geo files inside
scripts/make-dmg.sh           # build/Slipway-<version>-macOS-<architecture>.dmg
VERSION=1.2.0 scripts/make-dmg.sh
```

`make-dmg.sh` builds a fresh app by default, packages an architecture-labelled DMG, verifies it, and writes a SHA-256 file beside it. Builds made on Apple Silicon contain arm64 binaries; they are not universal Intel builds.

`build-app.sh` downloads the pinned Xray release and checks its SHA-256, then downloads the latest geo files and checks them too. To sign with a Developer ID, set `SIGN_IDENTITY="Developer ID Application: …"`; otherwise the app is signed ad hoc.

Run the tests. The config tests also feed every generated config to the real Xray binary.

```sh
scripts/test.sh
SLIPWAY_NETWORK_TESTS=1 scripts/test.sh   # also checks local UDP/TCP DNS with a running Xray
```

Build scripts keep Swift and Clang caches inside `build/`. If the build runs inside a restricted environment that prevents SwiftPM from starting its own sandbox, set `SLIPWAY_DISABLE_BUILD_SANDBOX=1`. The host environment's restrictions still apply.

`slipwayctl` checks a subscription or a single link from the terminal, without the app or the helper:

```sh
swift build --product slipwayctl
XRAY_BIN=build/vendor/xray .build/debug/slipwayctl sub 'https://provider.example/sub/…'
XRAY_BIN=build/vendor/xray .build/debug/slipwayctl ping 'vless://…'
```

To redraw the icon from `Resources/AppIcon.svg`, run `scripts/make-icon.sh` (needs `brew install librsvg`).

### Project layout

```
Sources/SlipwayKit      Link parsing, subscriptions, routing, Xray configs, pf rules, delay tests
Sources/Slipway         The SwiftUI app
Sources/SlipwayHelper   The root helper
Sources/slipwayctl      Command-line checks
Tests/SlipwayKitTests   Unit tests
Resources               Info.plist, icon, helper install scripts
scripts                 Build, fetch and packaging scripts
```

### Future Windows and Linux versions

Server profiles, DNS policy and Xray relay rules live in `SlipwayKit`. macOS tunnel routes, DNS changes, firewall rules and privileged IPC live in `SlipwayHelper`. A Windows or Linux version needs its own OS adapter for those operations and a suitable UI. The current package uses Apple frameworks and does not build on those systems yet. Route setup must be verified on each OS rather than inferred from a running core.

## Troubleshooting

If you have no internet after a crash, open Slipway and press Disconnect. If the app won't start, run `sudo /Library/PrivilegedHelperTools/app.slipway.helper/SlipwayHelper --cleanup`. It restores DNS and removes the firewall rules.

To remove everything, choose Slipway → Uninstall Slipway… in the menu bar, open `Uninstall Slipway.command` from the DMG, or run `scripts/uninstall.sh`. Each one removes the helper (after putting DNS and the firewall back), your servers and settings, and the app.

If Slipway connects but pages do not load, make sure the app and helper were both updated. Settings → Components → Reinstall Helper installs the helper from the running app. Copy Diagnostics includes the actual TUN route, DNS and HTTPS results as well as the local proxy results.

If Slipway says another VPN is active, check `scutil --nwi`. The interface listed first with "VPN server" belongs to the other VPN.

If `swift build` fails with "Invalid manifest" and an undefined `Package.__allocating_init` symbol, your Command Line Tools install has an old `PackageDescription.private.swiftinterface` left over. The build scripts work around it. Reinstalling the Command Line Tools fixes it for good.

## License

MIT. Xray-core (MPL-2.0) and the Chocolate4U geo files (GPL-3.0) ship unmodified inside the app; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
