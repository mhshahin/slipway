import Foundation

/// Builds share links (vless://, vmess://, trojan://, ss://, hysteria2://) from profiles,
/// in the form `ShareLinkParser` and common clients read.
public enum ShareLinkEncoder {
    /// The link for the profile as it is now. Reuses the imported link while it still
    /// describes the same server and name, so provider-specific extras survive.
    public static func link(for profile: ServerProfile) -> String {
        if let imported = profile.shareLink,
           let parsed = try? ShareLinkParser.parse(imported),
           parsed.fingerprint == profile.fingerprint, parsed.name == profile.name {
            return imported
        }
        return encode(profile)
    }

    /// A fresh link built from the profile's settings, ignoring any imported link.
    public static func encode(_ profile: ServerProfile) -> String {
        switch profile.credentials {
        case .vless(let id, let flow, let encryption):
            var query: [(String, String?)] = [("encryption", encryption), ("flow", flow)]
            query += securityQuery(profile.security)
            query += transportQuery(profile.transport)
            return urlLink("vless", user: id, profile: profile, query: query)
        case .trojan(let password):
            let query = securityQuery(profile.security) + transportQuery(profile.transport)
            return urlLink("trojan", user: password, profile: profile, query: query)
        case .vmess(let id, let cipher):
            return vmessLink(id: id, cipher: cipher, profile: profile)
        case .shadowsocks(let method, let password):
            let userInfo = method.hasPrefix("2022-")
                ? escape(method) + ":" + escape(password)
                : Data("\(method):\(password)".utf8).base64EncodedString()
                    .replacingOccurrences(of: "+", with: "-")
                    .replacingOccurrences(of: "/", with: "_")
                    .replacingOccurrences(of: "=", with: "")
            return "ss://\(userInfo)@\(hostPort(profile))" + fragment(profile.name)
        case .hysteria2(let options):
            var query: [(String, String?)] = []
            if case .tls(let tls) = profile.security {
                query.append(("sni", tls.serverName))
                if tls.allowInsecure { query.append(("insecure", "1")) }
                query.append(("pinSHA256", tls.pinnedPeerCertSHA256))
                query.append(("ech", tls.echConfigList))
            }
            query.append(("obfs", options.obfuscation?.rawValue))
            query.append(("obfs-password", options.obfuscationPassword))
            query.append(("mport", options.hoppingPorts))
            return urlLink("hysteria2", user: options.auth, profile: profile, query: query)
        }
    }

    // MARK: - Parts

    private static func urlLink(_ scheme: String, user: String, profile: ServerProfile, query: [(String, String?)]) -> String {
        let items = query.compactMap { key, value in
            value.flatMap { $0.isEmpty ? nil : "\(key)=\(escape($0))" }
        }
        let userPart = user.isEmpty ? "" : escape(user) + "@"
        let queryPart = items.isEmpty ? "" : "?" + items.joined(separator: "&")
        return "\(scheme)://\(userPart)\(hostPort(profile))\(queryPart)" + fragment(profile.name)
    }

    private static func securityQuery(_ security: TransportSecurity) -> [(String, String?)] {
        switch security {
        case .none:
            return [("security", "none")]
        case .tls(let tls):
            return [
                ("security", "tls"),
                ("sni", tls.serverName),
                ("alpn", tls.alpn.isEmpty ? nil : tls.alpn.joined(separator: ",")),
                ("fp", tls.fingerprint),
                ("allowInsecure", tls.allowInsecure ? "1" : nil),
                ("pcs", tls.pinnedPeerCertSHA256),
                ("vcn", tls.verifyPeerCertByName),
            ]
        case .reality(let reality):
            return [
                ("security", "reality"),
                ("sni", reality.serverName),
                ("fp", reality.fingerprint),
                ("pbk", reality.publicKey),
                ("sid", reality.shortID),
                ("spx", reality.spiderX),
            ]
        }
    }

    private static func transportQuery(_ transport: Transport) -> [(String, String?)] {
        var query: [(String, String?)] = [("type", transport.network.rawValue)]
        switch transport.network {
        case .tcp:
            query += [("headerType", transport.headerType), ("host", transport.host), ("path", transport.path)]
        case .ws, .httpupgrade:
            query += [("host", transport.host), ("path", transport.path)]
        case .xhttp:
            query += [("host", transport.host), ("path", transport.path), ("mode", transport.mode)]
        case .grpc:
            query += [("serviceName", transport.serviceName), ("mode", transport.mode)]
        case .kcp:
            query += [("headerType", transport.headerType), ("seed", transport.seed)]
        case .hysteria:
            break
        }
        return query
    }

    /// The v2rayN-style base64 JSON form.
    private static func vmessLink(id: String, cipher: String, profile: ServerProfile) -> String {
        let transport = profile.transport
        var fields: [String: String] = [
            "v": "2", "ps": profile.name, "add": profile.host, "port": String(profile.port),
            "id": id, "aid": "0", "scy": cipher, "net": transport.network.rawValue,
            "type": transport.headerType ?? "none",
        ]
        fields["host"] = transport.host
        switch transport.network {
        case .grpc: fields["path"] = transport.serviceName
        case .kcp: fields["path"] = transport.seed
        default: fields["path"] = transport.path
        }
        fields["mode"] = transport.mode
        switch profile.security {
        case .none:
            fields["tls"] = ""
        case .tls(let tls):
            fields["tls"] = "tls"
            fields["sni"] = tls.serverName
            fields["alpn"] = tls.alpn.isEmpty ? nil : tls.alpn.joined(separator: ",")
            fields["fp"] = tls.fingerprint
            fields["allowInsecure"] = tls.allowInsecure ? "1" : nil
            fields["pcs"] = tls.pinnedPeerCertSHA256
            fields["vcn"] = tls.verifyPeerCertByName
        case .reality(let reality):
            fields["tls"] = "reality"
            fields["sni"] = reality.serverName
            fields["fp"] = reality.fingerprint
            fields["pbk"] = reality.publicKey
            fields["sid"] = reality.shortID
            fields["spx"] = reality.spiderX
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = (try? encoder.encode(fields)) ?? Data()
        return "vmess://" + data.base64EncodedString()
    }

    private static func hostPort(_ profile: ServerProfile) -> String {
        let host = profile.host.contains(":") ? "[\(profile.host)]" : profile.host
        return "\(host):\(profile.port)"
    }

    private static func fragment(_ name: String) -> String {
        name.isEmpty ? "" : "#" + escape(name)
    }

    private static let unreserved = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    private static func escape(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? value
    }
}
