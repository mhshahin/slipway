import Foundation

/// A geo data file Xray can use in rules as `ext:<name>:<category>`.
public struct GeoFileSource: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case domains, ips

        public var displayName: String { self == .domains ? "Domains (geosite)" : "IPs (geoip)" }
    }

    public var name: String
    public var url: URL
    /// A `<sha256>  <file>` file published next to `url`. Without it only TLS protects the download.
    public var checksumURL: URL?
    public var kind: Kind

    public var id: String { name }

    public init(name: String, url: URL, checksumURL: URL? = nil, kind: Kind) {
        self.name = name
        self.url = url
        self.checksumURL = checksumURL
        self.kind = kind
    }

    public func validate() throws {
        guard name.range(of: "^[A-Za-z0-9][A-Za-z0-9._-]{0,47}\\.dat$", options: .regularExpression) != nil else {
            throw ValidationError("Geo file names look like my-rules.dat (letters, digits, dot, dash, underscore).")
        }
        guard !GeoAssets.names.contains(name) else { throw ValidationError("\(name) is built in; pick another name.") }
        for link in [url] + (checksumURL.map { [$0] } ?? []) {
            guard link.scheme?.lowercased() == "https", let host = link.host, NetworkAddress.isHost(host) else {
                throw ValidationError("Geo file links must be https:// URLs.")
            }
        }
    }

    /// Extra files from the same Chocolate4U release, each with a published checksum.
    public static let chocolatePresets: [GeoFileSource] = [
        ("security.dat", Kind.domains), ("security-ip.dat", .ips), ("geosite-lite.dat", .domains),
        ("geoip-lite.dat", .ips), ("geoip-services.dat", .ips),
    ].map { name, kind in
        GeoFileSource(
            name: name,
            url: GeoAssets.releaseBaseURL.appendingPathComponent(name),
            checksumURL: GeoAssets.releaseBaseURL.appendingPathComponent("\(name).sha256sum"),
            kind: kind
        )
    }
}

/// SOCKS5 and HTTP proxy ports offered while the tunnel is up, for apps that want a proxy.
public struct LocalProxySettings: Codable, Hashable, Sendable {
    public var enabled: Bool
    public var listenAddress: String
    public var socksPort: Int
    public var httpPort: Int
    public var username: String
    public var password: String

    public init(enabled: Bool = true, listenAddress: String = "127.0.0.1", socksPort: Int = 10808, httpPort: Int = 10809, username: String = "", password: String = "") {
        self.enabled = enabled
        self.listenAddress = listenAddress
        self.socksPort = socksPort
        self.httpPort = httpPort
        self.username = username
        self.password = password
    }

    public var isLoopback: Bool { ["127.0.0.1", "::1"].contains(listenAddress) }
    public var requiresAuth: Bool { !username.isEmpty && !password.isEmpty }

    public var loopbackOnly: Self {
        var settings = self
        settings.enabled = true
        settings.listenAddress = "127.0.0.1"
        return settings
    }

    /// Address apps on this Mac should use.
    public var displayHost: String {
        switch listenAddress {
        case "0.0.0.0": "127.0.0.1"
        case "::": "::1"
        default: listenAddress
        }
    }

    public func validate() throws {
        guard enabled else { return }
        guard NetworkAddress.isIP(listenAddress) else { throw ValidationError("The proxy listen address must be an IP, like 127.0.0.1 or 0.0.0.0.") }
        for port in [socksPort, httpPort] where !(1024...65535).contains(port) {
            throw ValidationError("Proxy ports must be between 1024 and 65535.")
        }
        guard socksPort != httpPort else { throw ValidationError("The SOCKS and HTTP ports must differ.") }
        guard username.isEmpty == password.isEmpty else { throw ValidationError("Set both a proxy username and password, or neither.") }
        for value in [username, password] where value.containsControlCharacters || value.utf8.count > 128 || value.contains(":") {
            throw ValidationError("The proxy username and password can't contain colons or control characters.")
        }
    }
}
