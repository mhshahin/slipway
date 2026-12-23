import Foundation

public struct TrafficCounters: Hashable, Sendable {
    public var uplink: Int64
    public var downlink: Int64
    /// Bytes (both directions) that went out through the proxy server.
    public var proxied: Int64
    /// Bytes (both directions) that routing rules sent straight out, bypassing the server.
    public var direct: Int64

    public init(uplink: Int64 = 0, downlink: Int64 = 0, proxied: Int64 = 0, direct: Int64 = 0) {
        self.uplink = uplink
        self.downlink = downlink
        self.proxied = proxied
        self.direct = direct
    }

    /// Reads Xray's expvar output (`/debug/vars`) and sums the proxied and direct outbounds,
    /// which together are everything that went through the tunnel.
    ///
    /// Decodes only `stats.outbound`; the rest of the document (Go memstats and so on) is skipped
    /// instead of being materialized, which keeps the periodic poll cheap.
    public init?(metricsJSON data: Data) {
        guard let vars = try? JSONDecoder().decode(ExpvarDocument.self, from: data) else { return nil }
        let outbounds = vars.stats.outbound ?? [:]
        func counts(_ tag: String) -> (up: Int64, down: Int64) {
            (max(0, outbounds[tag]?.uplink ?? 0), max(0, outbounds[tag]?.downlink ?? 0))
        }
        let proxy = counts(XrayConfigBuilder.Tag.proxy)
        let direct = counts(XrayConfigBuilder.Tag.direct)
        self.init(uplink: proxy.up + direct.up, downlink: proxy.down + direct.down,
                  proxied: proxy.up + proxy.down, direct: direct.up + direct.down)
    }
}

/// The subset of Xray's expvar document Slipway reads.
private struct ExpvarDocument: Decodable {
    struct Stats: Decodable {
        var outbound: [String: Counter]?
    }

    struct Counter: Decodable {
        var uplink: Int64?
        var downlink: Int64?
    }

    var stats: Stats
}

public struct TrafficRateSampler: Sendable {
    private var source: Int?
    private var previous: TrafficCounters?
    private var uptime: TimeInterval?

    public init() {}

    public mutating func sample(_ counters: TrafficCounters, source: Int, uptime: TimeInterval) -> (upload: Double, download: Double) {
        defer { self.source = source; previous = counters; self.uptime = uptime }
        guard self.source == source, let previous, let last = self.uptime,
              uptime > last, uptime - last <= 5,
              counters.uplink >= previous.uplink, counters.downlink >= previous.downlink else { return (0, 0) }
        return (Double(counters.uplink - previous.uplink) / (uptime - last),
                Double(counters.downlink - previous.downlink) / (uptime - last))
    }
}

/// Parses Cloudflare's `/cdn-cgi/trace` body (`ip=…`, `loc=…` lines).
public struct IPTrace: Hashable, Sendable {
    public var ip: String
    public var countryCode: String?

    /// Accepts a Cloudflare trace body or a bare IP address (ipify, icanhazip, ifconfig.me).
    public init?(body: String) {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if NetworkAddress.isIP(trimmed) {
            self.init(ip: trimmed, countryCode: nil)
        } else {
            self.init(traceBody: body)
        }
    }

    public init(ip: String, countryCode: String?) {
        self.ip = ip
        self.countryCode = countryCode
    }

    public init?(traceBody: String) {
        var fields: [String: String] = [:]
        for line in traceBody.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1)
            if parts.count == 2 { fields[String(parts[0])] = String(parts[1]) }
        }
        guard let ip = fields["ip"], NetworkAddress.isIP(ip) else { return nil }
        self.ip = ip
        countryCode = fields["loc"].flatMap { $0.count == 2 && $0 != "XX" ? $0.uppercased() : nil }
    }

    public var flag: String? {
        guard let countryCode else { return nil }
        let scalars = countryCode.unicodeScalars.compactMap { Unicode.Scalar(127_397 + $0.value) }
        return String(String.UnicodeScalarView(scalars))
    }
}
