import Foundation

public enum XrayConfigBuilder {
    public enum Tag {
        public static let proxy = "proxy"
        public static let direct = "direct"
        public static let block = "block"
        public static let dnsOut = "dns-out"
        public static let tunIn = "tun-in"
        public static let probeIn = "probe-in"
        public static let dnsInternal = "dns-internal"
        public static let socksIn = "socks-in"
        public static let httpIn = "http-in"
    }

    /// Synthetic DNS destination captured by the helper's tunnel routes.
    public static let tunDNSServer = "198.18.0.1"
    public static let healthCheckHost = "slipway-health.test"
    public static let healthCheckAddress = "192.0.2.1"
    public static let healthCheckHosts = ["www.gstatic.com", "cp.cloudflare.com"]
    /// Requests to these hosts always leave directly, which is how the real IP is shown while
    /// connected. Several, because some networks block one or another.
    public static let realIPCheckHosts = ["one.one.one.one", "api.ipify.org", "icanhazip.com", "ifconfig.me"]
    public static let tunRoutes = ["0.0.0.0/1", "128.0.0.0/1", "::/1", "8000::/1"]

    public struct TunnelOptions: Sendable {
        public var tunInterface: String?
        public var serverAddresses: [String]
        public var metricsPort: Int
        public var probePort: Int
        public var geoAssetsAvailable: Bool
        /// The physical interface (`en0`) Xray's own connections must leave on. Set explicitly
        /// because any per-outbound `sockopt` may take precedence over `autoOutboundsInterface`.
        public var outboundInterface: String?
        /// Kinds of the added geo files that exist on disk, so `ext:` rules land in the right field.
        public var extraGeoFiles: [String: GeoFileSource.Kind]

        public init(
            tunInterface: String?, serverAddresses: [String], metricsPort: Int, probePort: Int, geoAssetsAvailable: Bool,
            outboundInterface: String? = nil, extraGeoFiles: [String: GeoFileSource.Kind] = [:]
        ) {
            self.tunInterface = tunInterface
            self.serverAddresses = serverAddresses
            self.metricsPort = metricsPort
            self.probePort = probePort
            self.geoAssetsAvailable = geoAssetsAvailable
            self.outboundInterface = outboundInterface
            self.extraGeoFiles = extraGeoFiles
        }
    }

    // MARK: - Tunnel

    public static func tunnelConfig(spec: TunnelSpec, options: TunnelOptions) throws -> JSONValue {
        try spec.validate()
        let profile = spec.profile

        var hosts: [String: JSONValue] = spec.usesTunnel
            ? [healthCheckHost: [.string(healthCheckAddress)], "domain:" + healthCheckHost: [.string(healthCheckAddress)]]
            : [:]
        if !NetworkAddress.isIP(profile.host), !options.serverAddresses.isEmpty {
            hosts[profile.host] = .array(options.serverAddresses.map(JSONValue.string))
        }

        let probeInbound: JSONValue = [
            "tag": .string(Tag.probeIn),
            "listen": "127.0.0.1",
            "port": .int(options.probePort),
            "protocol": "socks",
            "settings": ["auth": "noauth", "udp": false],
        ]
        let sniffing = sniffing(dnsRoute: spec.dns.route)
        var inbounds = [probeInbound] + localProxyInbounds(spec.effectiveLocalProxy, sniffing: sniffing)
        let outboundInterface = spec.usesTunnel ? options.outboundInterface : nil
        var outbounds: [JSONValue] = [
            try outbound(for: profile, tag: Tag.proxy, resolveWithBuiltInDNS: true, bindInterface: outboundInterface),
            directOutbound(bindInterface: outboundInterface),
            ["tag": .string(Tag.block), "protocol": "blackhole"],
        ]
        if spec.usesTunnel {
            guard let interface = options.tunInterface else { throw ValidationError("A TUN interface is required for Full VPN.") }
            inbounds.insert(tunInbound(interface: interface, outboundInterface: outboundInterface, sniffing: sniffing), at: 0)
            outbounds.append(["tag": .string(Tag.dnsOut), "protocol": "dns"])
        }

        return [
            "log": ["loglevel": .string(spec.logLevel.rawValue), "access": "none", "dnsLog": false],
            "dns": [
                "tag": .string(Tag.dnsInternal),
                "hosts": .object(hosts),
                "servers": .array(spec.dns.xrayServers.map(JSONValue.string)),
                "queryStrategy": "UseIPv4",
            ],
            "inbounds": .array(inbounds),
            "outbounds": .array(outbounds),
            "routing": [
                "domainStrategy": "AsIs",
                "rules": .array(routingRules(spec.routing, geoAssetsAvailable: options.geoAssetsAvailable,
                                            extraGeoFiles: options.extraGeoFiles, usesTunnel: spec.usesTunnel, dnsRoute: spec.dns.route)),
            ],
            "stats": [:],
            "policy": ["system": ["statsOutboundUplink": true, "statsOutboundDownlink": true,
                                   "statsInboundUplink": true, "statsInboundDownlink": true]],
            "metrics": ["tag": "metrics", "listen": .string("127.0.0.1:\(options.metricsPort)")],
        ]
    }

    private static func tunInbound(interface: String, outboundInterface: String?, sniffing: JSONValue) -> JSONValue {
        [
            "tag": .string(Tag.tunIn),
            "protocol": "tun",
            "port": 0,
            "settings": [
                "name": .string(interface),
                "mtu": 1500,
                // The helper owns macOS routes. Older selectable cores silently ignore
                // autoSystemRoutingTable and gateway, leaving browsers outside the tunnel.
                "autoOutboundsInterface": outboundInterface.map(JSONValue.string) ?? "auto",
            ],
            "sniffing": sniffing,
        ]
    }

    /// Normally the sniffed hostname only picks the route. Direct DNS answers may be forged by the
    /// local network, so there it also replaces the destination and the proxy server resolves the
    /// name again. The cost is that IP rules no longer see an address for those connections.
    static func sniffing(dnsRoute: DNSPolicy.Route) -> JSONValue {
        ["enabled": true, "destOverride": ["http", "tls", "quic"], "routeOnly": .bool(dnsRoute == .tunnel)]
    }

    private static func socksInbound(_ settings: LocalProxySettings, address: String, sniffing: JSONValue) -> JSONValue {
        var socks: [String: JSONValue] = ["udp": true, "auth": settings.requiresAuth ? "password" : "noauth"]
        if settings.requiresAuth { socks["accounts"] = [["user": .string(settings.username), "pass": .string(settings.password)]] }
        return ["tag": .string(Tag.socksIn), "listen": .string(address), "port": .int(settings.socksPort),
                "protocol": "socks", "settings": .object(socks), "sniffing": sniffing]
    }

    static func localProxyInbounds(_ settings: LocalProxySettings, sniffing: JSONValue) -> [JSONValue] {
        guard settings.enabled else { return [] }
        var http: [String: JSONValue] = [:]
        if settings.requiresAuth {
            http["accounts"] = [["user": .string(settings.username), "pass": .string(settings.password)]]
        }
        return [
            socksInbound(settings, address: settings.listenAddress, sniffing: sniffing),
            ["tag": .string(Tag.httpIn), "listen": .string(settings.listenAddress), "port": .int(settings.httpPort),
             "protocol": "http", "settings": .object(http), "sniffing": sniffing],
        ]
    }

    static func routingRules(_ policy: RoutingPolicy, geoAssetsAvailable: Bool, extraGeoFiles: [String: GeoFileSource.Kind] = [:],
                             usesTunnel: Bool = true, dnsRoute: DNSPolicy.Route = .tunnel) -> [JSONValue] {
        func rule(_ field: String, _ values: [String], _ outbound: String) -> JSONValue {
            [field: .array(values.map(JSONValue.string)), "outboundTag": .string(outbound)]
        }

        var rules: [JSONValue] = [
            ["inboundTag": [.string(Tag.probeIn)], "outboundTag": .string(Tag.proxy)],
            ["inboundTag": [.string(Tag.dnsInternal)], "outboundTag": .string(dnsRoute == .direct ? Tag.direct : Tag.proxy)],
        ]
        if usesTunnel {
            rules.insert(["inboundTag": [.string(Tag.tunIn)], "port": "53", "outboundTag": .string(Tag.dnsOut)], at: 0)
            rules.append(rule("domain", healthCheckHosts.map { "full:\($0)" }, Tag.proxy))
            rules.append(rule("domain", realIPCheckHosts.map { "full:\($0)" }, Tag.direct))
        }
        if policy.blockQUIC {
            rules.append(["network": "udp", "port": "443", "outboundTag": .string(Tag.block)])
        }

        for custom in policy.customRules where geoAssetsAvailable || !custom.matcher.usesGeoAssets {
            if case .ext(let file, _) = custom.matcher, extraGeoFiles[file] == nil { continue }
            let field = custom.matcher.isIPMatcher(extKinds: extraGeoFiles) ? "ip" : "domain"
            rules.append(rule(field, [custom.matcher.xrayValue], custom.action.outboundTag))
        }

        if geoAssetsAvailable {
            if policy.blockMalware {
                rules.append(rule("domain", ["geosite:malware", "geosite:phishing", "geosite:cryptominers"], Tag.block))
                rules.append(rule("ip", ["geoip:malware", "geoip:phishing"], Tag.block))
            }
            if policy.blockAds {
                rules.append(rule("domain", ["geosite:category-ads-all"], Tag.block))
            }
            rules.append(rule("ip", ["geoip:private"], Tag.direct))
            if policy.bypassIran {
                rules.append(rule("domain", ["geosite:ir", "geosite:category-ir"], Tag.direct))
                rules.append(rule("ip", ["geoip:ir"], Tag.direct))
            }
        } else {
            rules.append(rule("ip", PacketFilterRules.localNetworks, Tag.direct))
        }

        rules.append(["network": "tcp,udp", "outboundTag": .string(Tag.proxy)])
        return rules
    }

    // MARK: - Latency probe

    public struct ProbeTarget: Sendable {
        public var profile: ServerProfile
        public var port: Int
        public init(profile: ServerProfile, port: Int) {
            self.profile = profile
            self.port = port
        }
    }

    /// One unprivileged Xray serving a SOCKS inbound per profile, each wired to that profile's outbound.
    public static func probeConfig(targets: [ProbeTarget], resolvedHosts: [String: [String]], bindInterface: String?) throws -> JSONValue {
        var inbounds: [JSONValue] = []
        var outbounds: [JSONValue] = []
        var rules: [JSONValue] = []
        for (index, target) in targets.enumerated() {
            try target.profile.validate()
            let inTag = "in-\(index)"
            let outTag = "out-\(index)"
            inbounds.append([
                "tag": .string(inTag), "listen": "127.0.0.1", "port": .int(target.port),
                "protocol": "socks", "settings": ["auth": "noauth", "udp": false],
            ])
            outbounds.append(try outbound(for: target.profile, tag: outTag, resolveWithBuiltInDNS: true, bindInterface: bindInterface))
            rules.append(["inboundTag": [.string(inTag)], "outboundTag": .string(outTag)])
        }
        outbounds.append(["tag": "block", "protocol": "blackhole"])

        let hosts = resolvedHosts.filter { !$0.value.isEmpty }.mapValues { JSONValue.array($0.map(JSONValue.string)) }
        return [
            "log": ["loglevel": "error", "access": "none"],
            "dns": ["hosts": .object(hosts), "queryStrategy": "UseIPv4"],
            "inbounds": .array(inbounds),
            "outbounds": .array(outbounds),
            "routing": ["rules": .array(rules)],
        ]
    }

    // MARK: - Outbound

    static func directOutbound(bindInterface: String?) -> JSONValue {
        var sockopt: [String: JSONValue] = ["domainStrategy": "UseIPv4"]
        sockopt.set("interface", bindInterface)
        return ["tag": .string(Tag.direct), "protocol": "freedom", "streamSettings": ["sockopt": .object(sockopt)]]
    }

    static func outbound(
        for profile: ServerProfile, tag: String, resolveWithBuiltInDNS: Bool, bindInterface: String? = nil
    ) throws -> JSONValue {
        let address = JSONValue.string(profile.host)
        let port = JSONValue.int(profile.port)
        let settings: JSONValue
        switch profile.credentials {
        case .vless(let id, let flow, let encryption):
            var user: [String: JSONValue] = ["id": .string(id), "encryption": .string(encryption)]
            user.set("flow", flow)
            settings = ["vnext": [["address": address, "port": port, "users": [.object(user)]]]]
        case .vmess(let id, let cipher):
            settings = ["vnext": [["address": address, "port": port, "users": [["id": .string(id), "security": .string(cipher)]]]]]
        case .trojan(let password):
            settings = ["servers": [["address": address, "port": port, "password": .string(password)]]]
        case .shadowsocks(let method, let password):
            settings = ["servers": [["address": address, "port": port, "method": .string(method), "password": .string(password)]]]
        case .hysteria2:
            settings = ["version": 2, "address": address, "port": port]
        }

        var stream = streamSettings(for: profile)
        var sockopt: [String: JSONValue] = [:]
        if resolveWithBuiltInDNS { sockopt["domainStrategy"] = "UseIPv4" }
        sockopt.set("interface", bindInterface)
        if !sockopt.isEmpty { stream["sockopt"] = .object(sockopt) }

        return [
            "tag": .string(tag),
            "protocol": .string(profile.proxyProtocol == .hysteria2 ? "hysteria" : profile.proxyProtocol.rawValue),
            "settings": settings,
            "streamSettings": .object(stream),
        ]
    }

    static func streamSettings(for profile: ServerProfile) -> [String: JSONValue] {
        let transport = profile.transport
        var stream: [String: JSONValue] = ["network": .string(transport.network.rawValue)]

        switch transport.network {
        case .tcp:
            if transport.headerType == "http" {
                let hosts = (transport.host ?? "").split(separator: ",").map { JSONValue.string(String($0)) }
                var request: [String: JSONValue] = ["path": [.string(transport.path ?? "/")]]
                if !hosts.isEmpty { request["headers"] = ["Host": .array(hosts)] }
                stream["tcpSettings"] = ["header": ["type": "http", "request": .object(request)]]
            }
        case .ws:
            var ws: [String: JSONValue] = ["path": .string(transport.path ?? "/")]
            ws.set("host", transport.host)
            stream["wsSettings"] = .object(ws)
        case .httpupgrade:
            var upgrade: [String: JSONValue] = ["path": .string(transport.path ?? "/")]
            upgrade.set("host", transport.host)
            stream["httpupgradeSettings"] = .object(upgrade)
        case .xhttp:
            var xhttp: [String: JSONValue] = ["path": .string(transport.path ?? "/"), "mode": .string(transport.mode ?? "auto")]
            xhttp.set("host", transport.host)
            stream["xhttpSettings"] = .object(xhttp)
        case .grpc:
            stream["grpcSettings"] = ["serviceName": .string(transport.serviceName ?? ""), "multiMode": .bool(transport.mode == "multi")]
        case .kcp:
            var kcp: [String: JSONValue] = ["header": ["type": .string(transport.headerType ?? "none")]]
            kcp.set("seed", transport.seed)
            stream["kcpSettings"] = .object(kcp)
        case .hysteria:
            if case .hysteria2(let options) = profile.credentials {
                stream["hysteriaSettings"] = ["version": 2, "auth": .string(options.auth)]
                var masks: [JSONValue] = []
                if let obfuscation = options.obfuscation, let password = options.obfuscationPassword {
                    var settings: [String: JSONValue] = ["password": .string(password)]
                    if obfuscation == .gecko { settings["packetSize"] = "512-1200" }
                    masks.append(["type": "salamander", "settings": .object(settings)])
                }
                if let ports = options.hoppingPorts {
                    masks.append(["type": "udphop", "settings": ["mode": "intervallocal,intervalremote", "remotePorts": .string(ports)]])
                }
                if !masks.isEmpty { stream["finalmask"] = ["udp": .array(masks)] }
            }
        }

        switch profile.security {
        case .none:
            stream["security"] = "none"
        case .tls(let options):
            stream["security"] = "tls"
            var tls: [String: JSONValue] = [:]
            let defaultName = profile.proxyProtocol == .hysteria2
                ? profile.host : transport.host.flatMap { NetworkAddress.isHostname($0) ? $0 : nil }
            tls.set("serverName", options.serverName ?? defaultName)
            tls.set("fingerprint", options.fingerprint)
            if !options.alpn.isEmpty { tls["alpn"] = .array(options.alpn.map(JSONValue.string)) }
            tls.set("pinnedPeerCertSha256", options.pinnedPeerCertSHA256)
            tls.set("verifyPeerCertByName", options.verifyPeerCertByName)
            tls.set("echConfigList", options.echConfigList)
            stream["tlsSettings"] = .object(tls)
        case .reality(let options):
            stream["security"] = "reality"
            var reality: [String: JSONValue] = [
                "fingerprint": .string(options.fingerprint),
                "publicKey": .string(options.publicKey),
            ]
            reality.set("serverName", options.serverName)
            reality.set("shortId", options.shortID)
            reality.set("spiderX", options.spiderX)
            stream["realitySettings"] = .object(reality)
        }
        return stream
    }
}
