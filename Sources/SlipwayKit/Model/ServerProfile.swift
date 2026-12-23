import Foundation

public enum ProxyProtocol: String, Codable, Sendable, CaseIterable {
    case vless, vmess, trojan, shadowsocks, hysteria2

    public var displayName: String {
        switch self {
        case .vless: "VLESS"
        case .vmess: "VMess"
        case .trojan: "Trojan"
        case .shadowsocks: "Shadowsocks"
        case .hysteria2: "Hysteria2"
        }
    }
}

public enum Credentials: Codable, Hashable, Sendable {
    case vless(id: String, flow: String?, encryption: String)
    case vmess(id: String, cipher: String)
    case trojan(password: String)
    case shadowsocks(method: String, password: String)
    case hysteria2(Hysteria2Options)

    public var proxyProtocol: ProxyProtocol {
        switch self {
        case .vless: .vless
        case .vmess: .vmess
        case .trojan: .trojan
        case .shadowsocks: .shadowsocks
        case .hysteria2: .hysteria2
        }
    }
}

public struct Hysteria2Options: Codable, Hashable, Sendable {
    public enum Obfuscation: String, Codable, Hashable, Sendable, CaseIterable {
        case salamander, gecko
    }

    public var auth: String
    public var obfuscation: Obfuscation?
    public var obfuscationPassword: String?
    public var hoppingPorts: String?

    public init(auth: String = "", obfuscation: Obfuscation? = nil, obfuscationPassword: String? = nil, hoppingPorts: String? = nil) {
        self.auth = auth
        self.obfuscation = obfuscation
        self.obfuscationPassword = obfuscationPassword
        self.hoppingPorts = hoppingPorts
    }

    static func firstPort(in list: String) -> Int? {
        let entries = list.split(separator: ",", omittingEmptySubsequences: false)
        var firstPort: Int?
        for entry in entries {
            let bounds = entry.split(separator: "-", omittingEmptySubsequences: false)
            guard (1...2).contains(bounds.count),
                  let start = Int(bounds[0]), let end = Int(bounds[bounds.count - 1]),
                  (1...65535).contains(start), (start...65535).contains(end),
                  bounds.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } })
            else { return nil }
            if firstPort == nil { firstPort = start }
        }
        return firstPort
    }
}

public struct Transport: Codable, Hashable, Sendable {
    public enum Network: String, Codable, Sendable, CaseIterable {
        case tcp, ws, grpc, httpupgrade, xhttp, kcp, hysteria

        public var displayName: String {
            switch self {
            case .tcp: "TCP"
            case .ws: "WebSocket"
            case .grpc: "gRPC"
            case .httpupgrade: "HTTPUpgrade"
            case .xhttp: "XHTTP"
            case .kcp: "mKCP"
            case .hysteria: "QUIC"
            }
        }
    }

    public var network: Network
    public var path: String?
    public var host: String?
    public var serviceName: String?
    public var mode: String?
    public var headerType: String?
    public var seed: String?

    public init(
        network: Network = .tcp, path: String? = nil, host: String? = nil, serviceName: String? = nil,
        mode: String? = nil, headerType: String? = nil, seed: String? = nil
    ) {
        self.network = network
        self.path = path
        self.host = host
        self.serviceName = serviceName
        self.mode = mode
        self.headerType = headerType
        self.seed = seed
    }
}

public struct TLSOptions: Codable, Hashable, Sendable {
    public var serverName: String?
    public var alpn: [String]
    public var fingerprint: String?
    /// Set by links that ask to skip certificate checks. Xray no longer supports that, and
    /// Slipway always verifies; the flag is kept only to warn the user.
    public var allowInsecure: Bool
    /// `pcs`: SHA-256 of the server certificate, the supported way to trust a self-signed server.
    public var pinnedPeerCertSHA256: String?
    /// `vcn`: verify the certificate against this name instead of the SNI.
    public var verifyPeerCertByName: String?
    public var echConfigList: String?

    public init(
        serverName: String? = nil, alpn: [String] = [], fingerprint: String? = nil, allowInsecure: Bool = false,
        pinnedPeerCertSHA256: String? = nil, verifyPeerCertByName: String? = nil, echConfigList: String? = nil
    ) {
        self.serverName = serverName
        self.alpn = alpn
        self.fingerprint = fingerprint
        self.allowInsecure = allowInsecure
        self.pinnedPeerCertSHA256 = pinnedPeerCertSHA256
        self.verifyPeerCertByName = verifyPeerCertByName
        self.echConfigList = echConfigList
    }
}

public struct RealityOptions: Codable, Hashable, Sendable {
    public var serverName: String?
    public var fingerprint: String
    public var publicKey: String
    public var shortID: String?
    public var spiderX: String?

    public init(serverName: String?, fingerprint: String = "chrome", publicKey: String, shortID: String? = nil, spiderX: String? = nil) {
        self.serverName = serverName
        self.fingerprint = fingerprint
        self.publicKey = publicKey
        self.shortID = shortID
        self.spiderX = spiderX
    }
}

public enum TransportSecurity: Codable, Hashable, Sendable {
    case none
    case tls(TLSOptions)
    case reality(RealityOptions)

    public var displayName: String? {
        switch self {
        case .none: nil
        case .tls: "TLS"
        case .reality: "REALITY"
        }
    }
}

public struct ServerProfile: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var host: String
    public var port: Int
    public var credentials: Credentials
    public var transport: Transport
    public var security: TransportSecurity
    /// The link the profile was imported from, kept so it can be copied back out unchanged.
    public var shareLink: String?

    public init(
        id: UUID = UUID(), name: String, host: String, port: Int, credentials: Credentials,
        transport: Transport = Transport(), security: TransportSecurity = .none, shareLink: String? = nil
    ) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.credentials = credentials
        self.transport = transport
        self.security = security
        self.shareLink = shareLink
    }

    public var proxyProtocol: ProxyProtocol { credentials.proxyProtocol }

    public var summary: String {
        [proxyProtocol.displayName, transport.network.displayName, security.displayName]
            .compactMap(\.self)
            .joined(separator: " · ")
    }

    public var hasInsecureTLS: Bool {
        if case .tls(let options) = security { return options.allowInsecure && options.pinnedPeerCertSHA256 == nil }
        return false
    }

    /// Why the bundled Xray will refuse this profile, if it will.
    public var coreIncompatibility: String? {
        guard case .none = security else { return nil }
        switch credentials {
        case .vless(_, _, let encryption) where encryption == "none":
            return "Xray 26.10.21 and later refuse VLESS without TLS or REALITY to public servers. To use this server, switch to Xray 26.3.27 in Settings → Components."
        case .trojan:
            return "Xray 26.10.21 and later refuse Trojan without TLS to public servers. To use this server, switch to Xray 26.3.27 in Settings → Components."
        default:
            return nil
        }
    }

    /// The same server with the same settings, ignoring name and identity.
    /// Used to keep ping results and the selection when a subscription refreshes.
    public var fingerprint: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let body = try? encoder.encode([AnyEncodable(host), AnyEncodable(port), AnyEncodable(credentials), AnyEncodable(transport), AnyEncodable(security)])
        return body.map { String(decoding: $0, as: UTF8.self) } ?? "\(host):\(port)"
    }
}

private struct AnyEncodable: Encodable {
    let value: any Encodable
    init(_ value: any Encodable) { self.value = value }
    func encode(to encoder: Encoder) throws { try value.encode(to: encoder) }
}
