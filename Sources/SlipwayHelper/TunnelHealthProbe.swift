import Foundation
import SlipwayKit

struct TunnelHealthProbe {
    var run: TunnelNetwork.Runner = { try await Command.run($0, $1, check: false) }
    var resolve: TunnelNetwork.Resolver = { try await HostResolver.resolveIPv4($0, timeout: .seconds(3)) }

    private let endpoints = [
        ("www.gstatic.com", "https://www.gstatic.com/generate_204", 204),
        ("cp.cloudflare.com", "https://cp.cloudflare.com/generate_204", 204),
    ]

    func check(socksPort: Int, profileID: UUID) async -> TunnelHealth {
        for (_, url, status) in endpoints {
            guard !Task.isCancelled else { break }
            let output = try? await run("/usr/bin/curl", [
                "-q", "--noproxy", "", "--socks5-hostname", "127.0.0.1:\(socksPort)",
                "--connect-timeout", "3", "--max-time", "6", "--max-filesize", "16384",
                "--silent", "--show-error", "--output", "/dev/null", "--write-out", "%{http_code} %{time_total}", url,
            ])
            if let latency = latency(output, expectedStatus: status) {
                return TunnelHealth(profileID: profileID, state: .healthy, dnsOK: true, httpsOK: true,
                                    latencyMilliseconds: latency, message: "HTTPS through SOCKS5 is working.")
            }
        }
        return TunnelHealth(profileID: profileID, state: .degraded, message: "HTTPS through SOCKS5 failed on both test sites.")
    }

    func check(interface: String, profileID: UUID, dnsRoute: DNSPolicy.Route = .tunnel) async -> TunnelHealth {
        let systemAnswer = try? await resolve(UUID().uuidString.lowercased() + "." + XrayConfigBuilder.healthCheckHost)
        guard !Task.isCancelled else {
            return TunnelHealth(profileID: profileID, state: .checking, message: "Check cancelled.")
        }
        guard systemAnswer == [XrayConfigBuilder.healthCheckAddress] else {
            return TunnelHealth(profileID: profileID, state: .degraded, message: "macOS is not resolving names through the tunnel.")
        }
        var dnsOK = false
        for (host, url, expectedStatus) in endpoints {
            guard !Task.isCancelled else { break }
            let dns = try? await run("/usr/bin/dig", [
                "@" + XrayConfigBuilder.tunDNSServer, "+short", "+time=2", "+tries=1", host, "A",
            ])
            guard let address = dns?.stdout.split(whereSeparator: \.isNewline).map(String.init).first(where: NetworkAddress.isIPv4) else { continue }
            dnsOK = true
            guard !Task.isCancelled else { break }
            let output = try? await run("/usr/bin/curl", [
                "-q", "--noproxy", "*", "--interface", interface, "-4", "--connect-timeout", "3", "--max-time", "6",
                "--max-filesize", "16384", "--silent", "--show-error", "--output", "/dev/null",
                "--resolve", "\(host):443:\(address)", "--write-out", "%{http_code} %{time_total}", url,
            ])
            if let latency = latency(output, expectedStatus: expectedStatus) {
                return TunnelHealth(profileID: profileID, state: .healthy, dnsOK: true, httpsOK: true,
                                    latencyMilliseconds: latency, message: dnsRoute == .direct
                                        ? "Direct DNS and HTTPS through the tunnel are working."
                                        : "DNS and HTTPS through the tunnel are working.")
            }
        }
        let dnsFailure = dnsRoute == .direct
            ? "Direct DNS is not answering. Try other servers in Settings → Connection."
            : "DNS through the tunnel is not answering. You can switch to direct DNS in Settings → Connection."
        return TunnelHealth(profileID: profileID, state: .degraded, dnsOK: dnsOK,
                            message: dnsOK ? "DNS works, but HTTPS through the relay failed on both test sites." : dnsFailure)
    }

    private func latency(_ output: CommandOutput?, expectedStatus: Int) -> Int? {
        guard let output, output.status == 0 else { return nil }
        let fields = output.stdout.split(whereSeparator: \.isWhitespace)
        guard fields.count == 2, Int(fields[0]) == expectedStatus,
              let seconds = Double(fields[1]), seconds.isFinite, seconds >= 0, seconds < 60 else { return nil }
        return max(1, Int(seconds * 1000))
    }
}
