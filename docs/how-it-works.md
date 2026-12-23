# How Slipway works

Design notes for users who want the details and for contributors. For installation and everyday use, see the [README](../README.md).

Slipway is three programs:

| Part | Runs as | Job |
| --- | --- | --- |
| `Slipway.app` | you | The window and menu bar UI, your server list, subscriptions and delay tests. |
| `SlipwayHelper` | root (launchd) | Starts Xray, sets system DNS and loads the kill switch firewall rules. |
| `xray` | root, started by the helper | The tunnel itself, using Xray's `tun` inbound. |

When you connect, the app sends the helper a typed request with the server, your routing settings, the DNS server and the kill switch setting. The helper builds the Xray config itself and passes it to Xray on stdin, so your credentials never touch disk as root. Xray creates a `utun` interface. The helper routes `0.0.0.0/1`, `128.0.0.0/1`, `::/1` and `8000::/1` into it and checks that IPv4, IPv6 and DNS use that interface. This also works with older selectable cores such as 26.3.27, which ignore automatic route settings in the Xray config. Xray's own connections are bound to your Wi-Fi or Ethernet interface, with a scoped route checked separately so they don't loop back into the tunnel.

Slipway shows Connected only after route checks, a local DNS check over both UDP and TCP, and a macOS system resolver check succeed. The DNS check asks for a reserved test name answered inside Xray, so it does not depend on an external site or send a test query to your provider. Your server's internet access is measured separately by the delay test. If setup fails, the helper removes its routes and keeps the kill switch blocked when enabled.

## Connection mode

Choose **Full VPN** or **Proxy mode** above the power button or from the menu bar. If you are already connected, changing mode restarts the connection. The selection is saved for the next launch.

Full VPN sends system traffic through the tunnel and supports the kill switch. Proxy mode listens on `127.0.0.1:10808` for SOCKS5 and `127.0.0.1:10809` for HTTP by default. Configure a proxy in each app you want to proxy. Set different ports or optional credentials in Settings → Proxy. For tools such as curl, use `socks5h://127.0.0.1:10808` to send hostnames through the SOCKS5 proxy.

Proxy mode uses the normal macOS routing for its outbound connections. It leaves system DNS and firewall settings alone, so a work VPN can remain active if its policy allows this traffic. Slipway's routing rules still apply to traffic received by either listener.

## Automation and favourites

In Settings → Automation you can enable launch at login, auto-connect, wake recovery, health monitoring, automatic failover and quality ranking. Launch at login, auto-connect, failover and quality selection start off. Health monitoring and wake recovery start on. macOS may require you to approve the login item in System Settings.

Star servers in the main window to make a fallback group. In Automation you can change their order. Without favourites, Slipway uses the active server's group. Up to 16 alternatives are sent to the helper. Quality selection sorts candidates using recent reliability, smoothed latency and explicit speed tests. Measurements older than a day become neutral, and recently failed servers receive a short cooldown. Low traffic while you are idle does not lower a server's score. The power button respects your selected server; Connect Best Server and automatic startup can choose by quality.

The helper checks a fresh local test hostname through the macOS resolver, then checks upstream DNS and HTTPS through the actual tunnel. It tries www.gstatic.com and cp.cloudflare.com. Those two hosts are reserved for proxied health checks before custom routing rules. Three failed rounds restart the current connection. If another three rounds fail without a successful round, automatic failover can switch servers. Checks run about every 20 seconds after the preceding check finishes, even when the app window is closed. Startup failures also retry with bounded backoff. The retry budget covers the configured fallback group.

Candidate IPv4 addresses are resolved while the connection works and cached in the helper's private state for up to 24 hours per host. This lets recovery reach an alternative even when a failed tunnel has broken DNS. The cache contains hostnames and IP addresses, not server passwords or IDs. Offline periods wait for Wi-Fi or Ethernet. When login happens before networking is ready, the app retains the connection request and retries. Manual Disconnect cancels that request and wake recovery until you connect again or relaunch with auto-connect enabled. Switching servers can interrupt existing connections.

## Traffic readout

The dashboard shows upload and download speed, session byte totals, a 90-second sparkline, and the physical memory used by the app and its Xray core. Slipway reads the byte counters from Xray's existing loopback-only `/debug/vars` endpoint at 127.0.0.1 on a dynamically chosen port; no additional web server is started. Rates come from monotonic time and counter changes, and the baseline resets after a core restart.

Polling only runs while the main window is actually on screen. A closed, minimized, hidden or fully covered window stops traffic and memory sampling, and helper status checks drop from every 2 seconds to every 5. Outbound totals include DNS, tests and local proxy traffic handled by Xray; they are not per-app or whole-Mac totals.

## DNS

The helper points every network service's DNS at a synthetic address captured by the tunnel, `198.18.0.1`. Xray answers these queries by asking `1.1.1.1` and then `8.8.8.8` through the proxy, over TCP by default. TCP opens a fresh connection for each lookup; plain UDP DNS and DNS over HTTPS reuse one long-lived connection through the proxy, and some servers let it go stale, which leaves lookups hanging. You can still pick either in Settings. All three travel inside the tunnel unless you choose direct lookups. The old DNS servers are saved first and restored when you disconnect, and also on the next start if the Mac crashed or lost power.

If DNS through the tunnel doesn't work with your server, set Settings → Connection → DNS → Send lookups to "Directly, outside the tunnel". Xray then queries the chosen DNS servers over Wi-Fi or Ethernet, while your other traffic still uses the tunnel. Your network and the DNS server can see the names you look up, so go back to the tunnel when you can. You can also enter your router's or provider's DNS address as a custom server. Because a network can forge direct answers, Slipway sends the hostname found in HTTP and TLS connections to the proxy server instead of the looked-up address. The trade-off is that IP-based routing rules, such as `geoip:ir`, don't match those connections; domain rules still do. Apps whose traffic carries no readable hostname use the direct answer as it is.

## Kill switch

The helper loads `pf` rules into the `com.apple/slipway` anchor, which the stock `/etc/pf.conf` already reads, so the system ruleset is never rewritten. While the tunnel is up, traffic may leave on the tunnel, and root-owned sockets (Xray) may leave directly. If Xray stops, the rules switch to a stricter set where only the proxy server IPs are reachable. The rules stay in place until you press Disconnect, even if the helper restarts. Local network access is allowed by default and can be turned off. With the kill switch off, Slipway still loads one rule that blocks plain DNS outside the tunnel, so DNS can't leak to your router.

## Delay tests

The app starts its own unprivileged Xray with one SOCKS port per server and times a request to `https://www.gstatic.com/generate_204` through each. While you are connected, the test binds to your physical interface, so the numbers aren't measured through the active tunnel. The helper briefly lets those server IPs through the kill switch.

## Real IP while connected

Requests to `one.one.one.one` always leave directly, so Slipway can show your real IP even with the tunnel up. Your tunnel IP comes from `www.cloudflare.com/cdn-cgi/trace` through the proxy.

## Security model

- The helper only accepts XPC connections from the user who installed it, running the exact app that installed it. The installer records the app's designated code requirement. For an ad-hoc build, that requirement is the app's code hash, so after you rebuild or update Slipway you need to reinstall the helper (the app tells you).
- The helper never runs files from the app bundle. The installer copies the helper, Xray and the geo files into `/Library/PrivilegedHelperTools/app.slipway.helper`, which is owned by root.
- Xray and geo file updates are downloaded by the helper from fixed GitHub URLs and checked against the published SHA-256 sums. The exception is geo files you add yourself: the app passes their HTTPS address, and they are only checked against a SHA-256 sum if you give a checksum address too.
- Servers and settings are stored in `~/Library/Application Support/Slipway` with `0600` permissions.
- Links that ask to skip certificate checks (`allowInsecure=1`) are marked in the list. Slipway still verifies certificates, because current Xray releases removed that option. A self-signed server works only if its link pins the certificate with `pcs=`.
- Any process running as you can ask the helper to connect, disconnect or let a server IP through the kill switch for two minutes. It can also ask the helper to download a geo data file or switch Xray versions. It can't make the helper run code of its choosing or write outside the helper's folder.

## Porting to Windows and Linux

Server profiles, DNS policy and Xray relay rules live in `SlipwayKit`. macOS tunnel routes, DNS changes, firewall rules and privileged IPC live in `SlipwayHelper`. A Windows or Linux version needs its own OS adapter for those operations and a suitable UI. The current package uses Apple frameworks and does not build on those systems yet. Route setup must be verified on each OS rather than inferred from a running core.
