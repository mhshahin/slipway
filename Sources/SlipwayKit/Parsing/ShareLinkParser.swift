import Foundation

public enum ShareLinkError: LocalizedError, Equatable, Sendable {
    case unsupportedScheme(String)
    case malformed(String)
    case unsupportedTransport(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedScheme(let scheme): "Links starting with “\(scheme)://” are not supported."
        case .malformed(let reason): "The link is malformed: \(reason)."
        case .unsupportedTransport(let name): "The “\(name)” transport is not supported by Xray anymore."
        }
    }
}

/// Parses supported proxy share links into profiles.
public enum ShareLinkParser {
    public static let supportedSchemes: Set<String> = ["vless", "vmess", "trojan", "ss", "hysteria2", "hy2"]

    public static func isShareLink(_ text: String) -> Bool {
        guard let scheme = text.split(separator: ":", maxSplits: 1).first?.lowercased() else { return false }
        return supportedSchemes.contains(scheme) && text.contains("://")
    }

    public static func parse(_ rawLink: String) throws -> ServerProfile {
        let link = rawLink.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let separator = link.range(of: "://") else { throw ShareLinkError.malformed("missing scheme") }
        let scheme = link[..<separator.lowerBound].lowercased()

        var profile: ServerProfile
        switch scheme {
        case "vless": profile = try parseVLESS(link)
        case "vmess": profile = try parseVMess(link)
        case "trojan": profile = try parseTrojan(link)
        case "ss": profile = try parseShadowsocks(link)
        case "hysteria2", "hy2": profile = try parseHysteria2(link, after: separator.upperBound)
        default: throw ShareLinkError.unsupportedScheme(scheme)
        }
        profile.shareLink = link
        if profile.name.trimmingCharacters(in: .whitespaces).isEmpty {
            profile.name = "\(profile.host):\(profile.port)"
        }
        try profile.validate()
        return profile
    }

    // MARK: - URL-style links

    private struct URLParts {
        let user: String
        let host: String
        let port: Int
        let query: [String: String]
        let name: String
    }

    private static func urlParts(_ link: String, hysteria2: Bool = false) throws -> URLParts {
        var address = link
        var name = ""
        if let hash = link.firstIndex(of: "#") {
            let rawName = String(link[link.index(after: hash)...])
            name = rawName.removingPercentEncoding ?? rawName
            address = String(link[..<hash])
        }
        guard let components = URLComponents(string: address, encodingInvalidCharacters: true) else {
            throw ShareLinkError.malformed("not a valid URL")
        }
        var user = components.user ?? ""
        if hysteria2 {
            if let password = components.password { user += ":" + password }
        } else if user.isEmpty {
            throw ShareLinkError.malformed("missing user ID")
        }
        guard var host = components.host, !host.isEmpty else { throw ShareLinkError.malformed("missing host") }
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        guard let port = components.port ?? (hysteria2 ? 443 : nil) else { throw ShareLinkError.malformed("missing port") }

        var query: [String: String] = [:]
        for item in components.queryItems ?? [] {
            if let value = item.value { query[item.name] = value }
        }
        return URLParts(user: user, host: host, port: port, query: query, name: name)
    }

    private static func parseVLESS(_ link: String) throws -> ServerProfile {
        let parts = try urlParts(link)
        let query = parts.query
        return ServerProfile(
            name: parts.name,
            host: parts.host,
            port: parts.port,
            credentials: .vless(id: parts.user, flow: query["flow"].nonEmpty, encryption: query["encryption"].nonEmpty ?? "none"),
            transport: try transport(from: query),
            security: try security(from: query, defaultSecurity: "none", fallbackServerName: nil)
        )
    }

    private static func parseTrojan(_ link: String) throws -> ServerProfile {
        let parts = try urlParts(link)
        return ServerProfile(
            name: parts.name,
            host: parts.host,
            port: parts.port,
            credentials: .trojan(password: parts.user),
            transport: try transport(from: parts.query),
            security: try security(from: parts.query, defaultSecurity: "tls", fallbackServerName: nil)
        )
    }

    private static func parseHysteria2(_ link: String, after schemeEnd: String.Index) throws -> ServerProfile {
        let authorityEnd = link[schemeEnd...].firstIndex { "/?#".contains($0) } ?? link.endIndex
        let authority = link[schemeEnd..<authorityEnd]
        let endpointStart = authority.lastIndex(of: "@").map { link.index(after: $0) } ?? schemeEnd
        let endpoint = link[endpointStart..<authorityEnd]
        var normalized = link
        var hoppingPorts: String?
        if let colon = endpoint.lastIndex(of: ":"), endpoint.lastIndex(of: "]").map({ $0 < colon }) ?? true {
            let portStart = link.index(after: colon)
            let ports = String(link[portStart..<authorityEnd])
            guard let first = Hysteria2Options.firstPort(in: ports) else {
                throw ShareLinkError.malformed("invalid Hysteria2 port list")
            }
            if ports.contains(",") || ports.contains("-") {
                hoppingPorts = ports
                normalized.replaceSubrange(portStart..<authorityEnd, with: String(first))
            }
        }
        let parts = try urlParts(normalized, hysteria2: true)
        let query = parts.query
        var options = Hysteria2Options(
            auth: parts.user, obfuscationPassword: query["obfs-password"].nonEmpty,
            hoppingPorts: hoppingPorts ?? query["mport"].nonEmpty
        )
        if let rawObfuscation = query["obfs"].nonEmpty {
            guard let obfuscation = Hysteria2Options.Obfuscation(rawValue: rawObfuscation.lowercased()) else {
                throw ShareLinkError.malformed("unsupported Hysteria2 obfuscation")
            }
            options.obfuscation = obfuscation
        }
        return ServerProfile(
            name: parts.name, host: parts.host, port: parts.port,
            credentials: .hysteria2(options), transport: Transport(network: .hysteria),
            security: .tls(TLSOptions(
                serverName: query["sni"].nonEmpty ?? query["peer"].nonEmpty,
                allowInsecure: ["1", "true"].contains(query["insecure"]?.lowercased() ?? query["allowInsecure"]?.lowercased() ?? ""),
                pinnedPeerCertSHA256: query["pinSHA256"].nonEmpty ?? query["pcs"].nonEmpty,
                echConfigList: query["ech"].nonEmpty
            ))
        )
    }

    private static func transport(from query: [String: String]) throws -> Transport {
        let network = try network(named: query["type"] ?? "tcp")
        var transport = Transport(network: network)
        switch network {
        case .tcp:
            transport.headerType = query["headerType"].nonEmpty.flatMap { $0 == "none" ? nil : $0 }
            transport.path = query["path"].nonEmpty
            transport.host = query["host"].nonEmpty
        case .ws, .httpupgrade:
            transport.path = query["path"].nonEmpty ?? "/"
            transport.host = query["host"].nonEmpty
        case .xhttp:
            transport.path = query["path"].nonEmpty ?? "/"
            transport.host = query["host"].nonEmpty
            transport.mode = query["mode"].nonEmpty
        case .grpc:
            transport.serviceName = query["serviceName"].nonEmpty ?? query["path"].nonEmpty
            transport.mode = query["mode"].nonEmpty
        case .kcp:
            transport.headerType = query["headerType"].nonEmpty
            transport.seed = query["seed"].nonEmpty ?? query["path"].nonEmpty
        case .hysteria:
            throw ShareLinkError.malformed("Hysteria transport requires a Hysteria2 link")
        }
        return transport
    }

    static func network(named rawName: String) throws -> Transport.Network {
        switch rawName.lowercased() {
        case "", "tcp", "raw": return .tcp
        case "ws", "websocket": return .ws
        case "grpc", "gun": return .grpc
        case "httpupgrade": return .httpupgrade
        case "xhttp", "splithttp": return .xhttp
        case "kcp", "mkcp": return .kcp
        case let other where ["h2", "http", "quic"].contains(other): throw ShareLinkError.unsupportedTransport(other)
        case let other: throw ShareLinkError.malformed("unknown transport “\(other)”")
        }
    }

    private static func security(
        from query: [String: String], defaultSecurity: String, fallbackServerName: String?
    ) throws -> TransportSecurity {
        let serverName = query["sni"].nonEmpty ?? query["peer"].nonEmpty ?? fallbackServerName
        let fingerprint = query["fp"].nonEmpty
        switch (query["security"].nonEmpty ?? defaultSecurity).lowercased() {
        case "none", "":
            return .none
        case "tls", "xtls":
            return .tls(TLSOptions(
                serverName: serverName,
                alpn: query["alpn"].map(splitList) ?? [],
                fingerprint: fingerprint,
                allowInsecure: ["1", "true"].contains(query["allowInsecure"]?.lowercased() ?? query["insecure"]?.lowercased() ?? ""),
                pinnedPeerCertSHA256: query["pcs"].nonEmpty,
                verifyPeerCertByName: query["vcn"].nonEmpty
            ))
        case "reality":
            guard let publicKey = query["pbk"].nonEmpty else { throw ShareLinkError.malformed("REALITY link without public key") }
            return .reality(RealityOptions(
                serverName: serverName,
                fingerprint: fingerprint ?? "chrome",
                publicKey: publicKey,
                shortID: query["sid"].nonEmpty,
                spiderX: query["spx"].nonEmpty
            ))
        case let other:
            throw ShareLinkError.malformed("unknown security “\(other)”")
        }
    }

    // MARK: - VMess

    private static func parseVMess(_ link: String) throws -> ServerProfile {
        let payload = String(link.dropFirst("vmess://".count)).components(separatedBy: "#")[0]
        guard let data = Base64.decode(payload),
              let json = try? JSONDecoder().decode(JSONValue.self, from: data),
              case .object(let fields) = json
        else { throw ShareLinkError.malformed("VMess payload is not base64 JSON") }

        func string(_ key: String) -> String? {
            switch fields[key] {
            case .string(let value): value.nonEmpty
            case .int(let value): String(value)
            default: nil
            }
        }

        guard let host = string("add") else { throw ShareLinkError.malformed("missing host") }
        guard let port = string("port").flatMap(Int.init) else { throw ShareLinkError.malformed("missing port") }
        guard let id = string("id") else { throw ShareLinkError.malformed("missing user ID") }

        var query: [String: String] = ["type": string("net") ?? "tcp"]
        query["headerType"] = string("type")
        query["host"] = string("host")
        query["path"] = string("path")
        query["serviceName"] = string("path")
        query["mode"] = string("mode")
        query["security"] = string("tls") ?? "none"
        query["sni"] = string("sni")
        query["alpn"] = string("alpn")
        query["fp"] = string("fp")
        query["allowInsecure"] = string("allowInsecure")
        query["pcs"] = string("pcs")
        query["vcn"] = string("vcn")
        query["pbk"] = string("pbk")
        query["sid"] = string("sid")
        query["spx"] = string("spx")
        if query["type"] == "grpc" { query["path"] = nil }

        return ServerProfile(
            name: string("ps") ?? "",
            host: host,
            port: port,
            credentials: .vmess(id: id, cipher: string("scy") ?? "auto"),
            transport: try transport(from: query.compactMapValues(\.self)),
            security: try security(from: query.compactMapValues(\.self), defaultSecurity: "none", fallbackServerName: nil)
        )
    }

    // MARK: - Shadowsocks (SIP002 and the legacy all-base64 form)

    private static func parseShadowsocks(_ link: String) throws -> ServerProfile {
        var body = String(link.dropFirst("ss://".count))
        var name = ""
        if let hash = body.firstIndex(of: "#") {
            name = String(body[body.index(after: hash)...]).removingPercentEncoding ?? ""
            body = String(body[..<hash])
        }
        if let queryStart = body.firstIndex(of: "?") { body = String(body[..<queryStart]) }
        if body.hasSuffix("/") { body.removeLast() }

        let userInfo: String
        let hostPort: String
        if let at = body.lastIndex(of: "@") {
            let rawUser = String(body[..<at])
            hostPort = String(body[body.index(after: at)...])
            if let decoded = Base64.decode(rawUser).flatMap({ String(data: $0, encoding: .utf8) }), decoded.contains(":") {
                userInfo = decoded
            } else {
                userInfo = rawUser.removingPercentEncoding ?? rawUser
            }
        } else {
            guard let decoded = Base64.decode(body).flatMap({ String(data: $0, encoding: .utf8) }),
                  let at = decoded.lastIndex(of: "@")
            else { throw ShareLinkError.malformed("Shadowsocks payload is not valid") }
            userInfo = String(decoded[..<at])
            hostPort = String(decoded[decoded.index(after: at)...])
        }

        guard let colon = userInfo.firstIndex(of: ":") else { throw ShareLinkError.malformed("missing cipher or password") }
        let method = String(userInfo[..<colon]).lowercased()
        let password = String(userInfo[userInfo.index(after: colon)...])

        guard let components = URLComponents(string: "ss://\(hostPort)"), var host = components.host, let port = components.port else {
            throw ShareLinkError.malformed("missing host or port")
        }
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }

        return ServerProfile(
            name: name,
            host: host,
            port: port,
            credentials: .shadowsocks(method: method, password: password)
        )
    }

    private static func splitList(_ value: String) -> [String] {
        value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

enum Base64 {
    /// Decodes standard or URL-safe base64, with or without padding.
    static func decode(_ text: String) -> Data? {
        var normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
            .filter { !$0.isWhitespace }
        let remainder = normalized.count % 4
        if remainder == 1 { return nil }
        if remainder > 0 { normalized += String(repeating: "=", count: 4 - remainder) }
        return Data(base64Encoded: normalized)
    }
}

extension Optional where Wrapped == String {
    var nonEmpty: String? {
        guard let self, !self.isEmpty else { return nil }
        return self
    }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
