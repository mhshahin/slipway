import Foundation

public struct ValidationError: LocalizedError, Hashable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public enum NetworkAddress {
    public static func isIPv4(_ value: String) -> Bool {
        var address = in_addr()
        return value.withCString { inet_pton(AF_INET, $0, &address) } == 1
    }

    public static func isIPv6(_ value: String) -> Bool {
        var address = in6_addr()
        return value.withCString { inet_pton(AF_INET6, $0, &address) } == 1
    }

    public static func isIP(_ value: String) -> Bool { isIPv4(value) || isIPv6(value) }

    public static func isCIDR(_ value: String) -> Bool {
        let parts = value.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let prefix = Int(parts[1]) else { return false }
        let address = String(parts[0])
        if isIPv4(address) { return (0...32).contains(prefix) }
        if isIPv6(address) { return (0...128).contains(prefix) }
        return false
    }

    /// RFC 1123 host names, plus a leading `*.`-free form only. Underscores are tolerated
    /// because some providers use them in labels.
    public static func isHostname(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= 253 else { return false }
        let labels = value.split(separator: ".", omittingEmptySubsequences: false)
        return labels.allSatisfy { label in
            guard (1...63).contains(label.utf8.count), label.first != "-", label.last != "-" else { return false }
            return label.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_") }
        }
    }

    public static func isHost(_ value: String) -> Bool { isIP(value) || isHostname(value) }
}

extension String {
    var containsControlCharacters: Bool {
        unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }
}

extension ServerProfile {
    public func validate() throws {
        guard NetworkAddress.isHost(host) else { throw ValidationError("Invalid server address “\(host)”.") }
        guard (1...65535).contains(port) else { throw ValidationError("Invalid port \(port).") }

        let secrets: [String]
        switch credentials {
        case .vless(let id, let flow, let encryption):
            secrets = [id, flow ?? "", encryption]
        case .vmess(let id, let cipher):
            secrets = [id, cipher]
        case .trojan(let password):
            secrets = [password]
        case .shadowsocks(let method, let password):
            secrets = [method, password]
        case .hysteria2(let options):
            guard transport.network == .hysteria, case .tls = security else {
                throw ValidationError("Hysteria2 requires QUIC and TLS.")
            }
            if let ports = options.hoppingPorts, ports.utf8.count > 2048 || Hysteria2Options.firstPort(in: ports) == nil {
                throw ValidationError("Invalid Hysteria2 port list.")
            }
            if options.obfuscation != nil && (options.obfuscationPassword ?? "").isEmpty {
                throw ValidationError("Enter a Hysteria2 obfuscation password.")
            }
            secrets = [options.auth, options.obfuscationPassword ?? ""]
        }
        if proxyProtocol != .hysteria2 {
            guard transport.network != .hysteria else { throw ValidationError("QUIC requires Hysteria2.") }
            guard let first = secrets.first, !first.isEmpty else { throw ValidationError("Missing user ID or password.") }
        }

        let fields = secrets + [name, transport.path, transport.host, transport.serviceName, transport.mode, transport.headerType, transport.seed]
            .compactMap(\.self)
        if fields.contains(where: { $0.containsControlCharacters || $0.utf8.count > 2048 }) {
            throw ValidationError("The configuration contains invalid characters.")
        }

        switch security {
        case .none:
            break
        case .tls(let options):
            if let serverName = options.serverName, !NetworkAddress.isHost(serverName) {
                throw ValidationError("Invalid TLS server name “\(serverName)”.")
            }
            if let name = options.verifyPeerCertByName, !NetworkAddress.isHost(name) {
                throw ValidationError("Invalid certificate name “\(name)”.")
            }
            if let pin = options.pinnedPeerCertSHA256, pin.range(of: "^[A-Za-z0-9+/=:,_-]{1,512}$", options: .regularExpression) == nil {
                throw ValidationError("Invalid certificate pin.")
            }
            if proxyProtocol == .hysteria2, let pin = options.pinnedPeerCertSHA256,
               pin.replacingOccurrences(of: ":", with: "").range(of: "^[0-9a-fA-F]{64}$", options: .regularExpression) == nil {
                throw ValidationError("Hysteria2 requires a hexadecimal SHA-256 certificate pin.")
            }
            if let ech = options.echConfigList, ech.utf8.count > 8192 || Data(base64Encoded: ech) == nil {
                throw ValidationError("Invalid ECH configuration.")
            }
        case .reality(let options):
            guard !options.publicKey.isEmpty, options.publicKey.range(of: "^[A-Za-z0-9_-]{20,64}$", options: .regularExpression) != nil else {
                throw ValidationError("Invalid REALITY public key.")
            }
            if let shortID = options.shortID, shortID.range(of: "^[0-9a-fA-F]{0,16}$", options: .regularExpression) == nil {
                throw ValidationError("Invalid REALITY short ID.")
            }
        }
    }
}
