import Foundation

public enum RouteAction: String, Codable, Sendable, CaseIterable, Identifiable {
    case proxy, direct, block

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .proxy: "Proxy"
        case .direct: "Direct"
        case .block: "Block"
        }
    }

    var outboundTag: String {
        switch self {
        case .proxy: XrayConfigBuilder.Tag.proxy
        case .direct: XrayConfigBuilder.Tag.direct
        case .block: XrayConfigBuilder.Tag.block
        }
    }
}

/// What a custom rule matches. Users type plain text and it is classified here.
public enum RouteMatcher: Codable, Hashable, Sendable {
    /// A domain and all of its subdomains.
    case domain(String)
    /// Exactly this domain (`full:`), not its subdomains.
    case exactDomain(String)
    /// Any domain containing this text (`keyword:`).
    case keyword(String)
    /// A domain pattern where `*` stands for any run of characters, e.g. `api-*.example.com`.
    case wildcard(String)
    case ip(String)
    case geosite(String)
    case geoip(String)
    /// A category from an added geo file: `ext:<file>.dat:<category>`.
    case ext(file: String, category: String)

    public init(parsing rawValue: String) throws {
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !value.isEmpty else { throw ValidationError("Enter a domain, IP, CIDR range, geosite: or geoip: value.") }

        if value.hasPrefix("full:") {
            let domain = String(value.dropFirst(5))
            guard Self.isDomain(domain) else { throw ValidationError("“\(domain)” is not a domain.") }
            self = .exactDomain(domain)
        } else if value.hasPrefix("keyword:") {
            let keyword = String(value.dropFirst(8))
            guard !keyword.isEmpty, keyword.allSatisfy(Self.isDomainCharacter), keyword != "." else {
                throw ValidationError("A keyword may only contain letters, digits, dots and hyphens.")
            }
            self = .keyword(keyword)
        } else if value.contains("*"), !Self.isSubdomainWildcard(value) {
            guard value.allSatisfy({ $0 == "*" || Self.isDomainCharacter($0) }),
                  value.contains(where: { $0 != "*" && $0 != "." }), !value.contains("**")
            else { throw ValidationError("Wildcards may use *, letters, digits, dots and hyphens, for example *.example.* or api-*.example.com.") }
            self = .wildcard(value)
        } else if value.hasPrefix("ext:") {
            let parts = value.dropFirst(4).split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2, parts[0].range(of: "^[a-z0-9][a-z0-9._-]{0,47}\\.dat$", options: .regularExpression) != nil,
                  Self.isCategory(parts[1])
            else { throw ValidationError("Use ext:file.dat:category, for example ext:security.dat:malware.") }
            self = .ext(file: parts[0], category: parts[1])
        } else if value.hasPrefix("geosite:") {
            let category = String(value.dropFirst(8))
            guard Self.isCategory(category) else { throw ValidationError("Invalid geosite category “\(category)”.") }
            self = .geosite(category)
        } else if value.hasPrefix("geoip:") {
            let category = String(value.dropFirst(6))
            guard Self.isCategory(category) else { throw ValidationError("Invalid geoip category “\(category)”.") }
            self = .geoip(category)
        } else if NetworkAddress.isIP(value) || NetworkAddress.isCIDR(value) {
            self = .ip(value)
        } else {
            var domain = value
            if let url = URL(string: value), ["http", "https"].contains(url.scheme), let host = url.host {
                domain = host
            }
            for prefix in ["*.", "."] where domain.hasPrefix(prefix) {
                domain.removeFirst(prefix.count)
            }
            guard Self.isDomain(domain) else {
                throw ValidationError("“\(rawValue)” is not a domain, IP or CIDR range.")
            }
            self = .domain(domain)
        }
    }

    public var displayValue: String {
        switch self {
        case .domain(let value), .ip(let value), .wildcard(let value): value
        case .exactDomain(let value): "full:\(value)"
        case .keyword(let value): "keyword:\(value)"
        case .geosite(let value): "geosite:\(value)"
        case .geoip(let value): "geoip:\(value)"
        case .ext(let file, let category): "ext:\(file):\(category)"
        }
    }

    public var kindName: String {
        switch self {
        case .domain: "Domain"
        case .exactDomain: "Exact"
        case .keyword: "Keyword"
        case .wildcard: "Wildcard"
        case .ip: "IP"
        case .geosite: "Geosite"
        case .geoip: "GeoIP"
        case .ext: "File"
        }
    }

    var usesGeoAssets: Bool {
        switch self {
        case .geosite, .geoip: true
        case .domain, .exactDomain, .keyword, .wildcard, .ip, .ext: false
        }
    }

    func isIPMatcher(extKinds: [String: GeoFileSource.Kind]) -> Bool {
        switch self {
        case .ip, .geoip: true
        case .domain, .exactDomain, .keyword, .wildcard, .geosite: false
        case .ext(let file, _): extKinds[file] == .ips
        }
    }

    var xrayValue: String {
        switch self {
        case .domain(let value): "domain:\(value)"
        case .exactDomain(let value): "full:\(value)"
        case .keyword(let value): "keyword:\(value)"
        case .wildcard(let pattern):
            "regexp:^" + pattern.split(separator: "*", omittingEmptySubsequences: false)
                .map { $0.replacingOccurrences(of: ".", with: "\\.") }
                .joined(separator: ".*") + "$"
        case .ip(let value): value
        case .geosite(let value): "geosite:\(value)"
        case .geoip(let value): "geoip:\(value)"
        case .ext(let file, let category): "ext:\(file):\(category)"
        }
    }

    func validate() throws {
        _ = try RouteMatcher(parsing: displayValue)
    }

    /// A plain-language description of what the rule matches, for the editor.
    public var explanation: String {
        switch self {
        case .domain(let value): "\(value) and all of its subdomains"
        case .exactDomain(let value): "Only \(value), not its subdomains"
        case .keyword(let value): "Any domain containing “\(value)”"
        case .wildcard(let value): "Domains matching \(value) (* matches any characters, including dots)"
        case .ip(let value): value.contains("/") ? "Addresses in \(value)" : "The address \(value)"
        case .geosite(let value): "Domains in the geosite category “\(value)”"
        case .geoip(let value): "Addresses in the geoip category “\(value)”"
        case .ext(let file, let category): "Category “\(category)” from \(file)"
        }
    }

    /// Whether `rawValue` spelled the domain rule `matcher` as `*.example.com` or `.example.com`.
    public static func isWrittenAsWildcard(_ rawValue: String, _ matcher: RouteMatcher) -> Bool {
        guard case .domain = matcher else { return false }
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.hasPrefix("*.") || value.hasPrefix(".")
    }

    /// `*.example.com` and `.example.com` are the usual way to write "example.com and its subdomains".
    private static func isSubdomainWildcard(_ value: String) -> Bool {
        value.hasPrefix("*.") && !value.dropFirst(2).contains("*")
    }

    private static func isDomainCharacter(_ character: Character) -> Bool {
        character.isASCII && (character.isLetter || character.isNumber || character == "." || character == "-" || character == "_")
    }

    private static func isDomain(_ value: String) -> Bool {
        let looksNumeric = value.allSatisfy { $0.isNumber || $0 == "." }
        return NetworkAddress.isHostname(value) && value.contains(".") && !looksNumeric
    }

    private static func isCategory(_ value: String) -> Bool {
        value.range(of: "^[a-z0-9][a-z0-9!@._-]{0,63}$", options: .regularExpression) != nil
    }
}

public struct RouteRule: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var matcher: RouteMatcher
    public var action: RouteAction
    /// The user wrote a domain rule as `*.example.com`. It matches exactly like `example.com`;
    /// this only keeps the list showing it the way it was typed.
    public var writtenAsWildcard: Bool

    public init(id: UUID = UUID(), matcher: RouteMatcher, action: RouteAction, writtenAsWildcard: Bool = false) {
        self.id = id
        self.matcher = matcher
        self.action = action
        self.writtenAsWildcard = writtenAsWildcard
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        matcher = try container.decode(RouteMatcher.self, forKey: .matcher)
        action = try container.decode(RouteAction.self, forKey: .action)
        writtenAsWildcard = try container.decodeIfPresent(Bool.self, forKey: .writtenAsWildcard) ?? false
    }

    /// The rule as shown in the list and editor.
    public var displayValue: String {
        if writtenAsWildcard, case .domain(let domain) = matcher { return "*.\(domain)" }
        return matcher.displayValue
    }
}

public struct RoutingPolicy: Codable, Hashable, Sendable {
    /// Iranian domains and IP ranges go direct (Chocolate4U `geosite:ir`, `geosite:category-ir`, `geoip:ir`).
    public var bypassIran: Bool
    public var blockAds: Bool
    public var blockMalware: Bool
    /// Blocks HTTP/3 (UDP 443). Browsers then fall back to TCP at once, which is faster and
    /// steadier through TCP-based proxies than QUIC carried inside them.
    public var blockQUIC: Bool
    /// Evaluated before the presets, in order.
    public var customRules: [RouteRule]

    public init(bypassIran: Bool = true, blockAds: Bool = true, blockMalware: Bool = true, blockQUIC: Bool = true, customRules: [RouteRule] = []) {
        self.bypassIran = bypassIran
        self.blockAds = blockAds
        self.blockMalware = blockMalware
        self.blockQUIC = blockQUIC
        self.customRules = customRules
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        bypassIran = try container.decodeIfPresent(Bool.self, forKey: .bypassIran) ?? true
        blockAds = try container.decodeIfPresent(Bool.self, forKey: .blockAds) ?? true
        blockMalware = try container.decodeIfPresent(Bool.self, forKey: .blockMalware) ?? true
        blockQUIC = try container.decodeIfPresent(Bool.self, forKey: .blockQUIC) ?? true
        customRules = try container.decodeIfPresent([RouteRule].self, forKey: .customRules) ?? []
    }

    public var needsGeoAssets: Bool {
        bypassIran || blockAds || blockMalware || customRules.contains { $0.matcher.usesGeoAssets }
    }

    public func validate() throws {
        guard customRules.count <= 2000 else { throw ValidationError("Too many routing rules.") }
        for rule in customRules { try rule.matcher.validate() }
    }
}

/// How DNS is resolved while connected. By default queries go through the tunnel, so the local
/// network never sees them; `Route.direct` is the opt-in workaround for servers that break DNS.
public struct DNSPolicy: Codable, Hashable, Sendable {
    public enum Route: String, Codable, CaseIterable, Sendable, Identifiable {
        case tunnel, direct

        public var id: String { rawValue }

        public var displayName: String {
            switch self {
            case .tunnel: "Through the tunnel (recommended)"
            case .direct: "Directly, outside the tunnel"
            }
        }
    }

    public enum Transport: String, Codable, CaseIterable, Sendable, Identifiable {
        case udp, tcp, https

        public var id: String { rawValue }

        public var displayName: String {
            switch self {
            case .udp: "Plain DNS (UDP)"
            case .tcp: "DNS over TCP (recommended)"
            case .https: "DNS over HTTPS"
            }
        }
    }

    public struct Preset: Hashable, Sendable, Identifiable {
        public let name: String
        public let servers: [String]
        public var id: String { name }
    }

    public static let presets: [Preset] = [
        Preset(name: "Cloudflare + Google", servers: ["1.1.1.1", "8.8.8.8"]),
        Preset(name: "Cloudflare", servers: ["1.1.1.1", "1.0.0.1"]),
        Preset(name: "Google", servers: ["8.8.8.8", "8.8.4.4"]),
        Preset(name: "Quad9", servers: ["9.9.9.9", "149.112.112.112"]),
        Preset(name: "AdGuard", servers: ["94.140.14.14", "94.140.15.15"]),
    ]

    public var transport: Transport
    /// Tried in order. IP addresses only, so resolving them never needs DNS.
    public var servers: [String]
    /// Whether Xray sends its lookups through the proxy or straight out of the physical interface.
    public var route: Route

    /// TCP by default: measured through real servers it answered 25 of 25 lookups (about 0.4 s),
    /// while UDP and DoH reuse one long-lived connection through the proxy that goes stale.
    public init(transport: Transport = .tcp, servers: [String] = DNSPolicy.presets[0].servers, route: Route = .tunnel) {
        self.transport = transport
        self.servers = servers
        self.route = route
    }

    private enum CodingKeys: String, CodingKey { case transport, servers, route, dohURL }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let transport = try container.decodeIfPresent(Transport.self, forKey: .transport),
           let servers = try container.decodeIfPresent([String].self, forKey: .servers) {
            let route = try container.decodeIfPresent(Route.self, forKey: .route) ?? .tunnel
            self.init(transport: transport, servers: servers, route: route)
        } else if let legacy = try container.decodeIfPresent(String.self, forKey: .dohURL),
                  let host = URLComponents(string: legacy)?.host, NetworkAddress.isIP(host) {
            self.init(transport: .https, servers: [host])
        } else {
            self.init()
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(transport, forKey: .transport)
        try container.encode(servers, forKey: .servers)
        try container.encode(route, forKey: .route)
    }

    /// Server addresses in Xray's notation.
    public var xrayServers: [String] {
        servers.map { address in
            let host = NetworkAddress.isIPv6(address) ? "[\(address)]" : address
            switch transport {
            case .udp: return address
            case .tcp: return "tcp://\(host):53"
            case .https: return "https://\(host)/dns-query"
            }
        }
    }

    public func validate() throws {
        guard (1...4).contains(servers.count) else { throw ValidationError("Use one to four DNS servers.") }
        for server in servers where !NetworkAddress.isIP(server) {
            throw ValidationError("DNS servers must be IP addresses, like 1.1.1.1.")
        }
    }
}
