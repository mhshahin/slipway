import Foundation
import Testing
@testable import SlipwayKit

@Suite("Routing")
struct RoutingTests {
    @Test(arguments: [
        ("example.com", RouteMatcher.domain("example.com")),
        ("*.Example.com", .domain("example.com")),
        ("https://sub.example.com/path", .domain("sub.example.com")),
        ("1.2.3.4", .ip("1.2.3.4")),
        ("10.0.0.0/8", .ip("10.0.0.0/8")),
        ("2001:db8::/32", .ip("2001:db8::/32")),
        ("geosite:category-ads-all", .geosite("category-ads-all")),
        ("geoip:ir", .geoip("ir")),
        ("full:API.example.com", .exactDomain("api.example.com")),
        ("keyword:tars", .keyword("tars")),
        ("api-*.example.com", .wildcard("api-*.example.com")),
        ("*.example.*", .wildcard("*.example.*")),
        ("*google*", .wildcard("*google*")),
    ])
    func classifiesInput(input: String, expected: RouteMatcher) throws {
        #expect(try RouteMatcher(parsing: input) == expected)
    }

    @Test(arguments: ["", "localhost", "bad domain.com", "1.2.3.4/40", "geosite:", "geoip:bad value",
                          "*", "*.*", "a**b.com", "ex ample*.com", "full:localhost", "keyword:", "keyword:a/b"])
    func rejectsInvalidInput(input: String) {
        #expect(throws: ValidationError.self) { try RouteMatcher(parsing: input) }
    }

    @Test func wildcardRules() throws {
        #expect(RouteMatcher.wildcard("api-*.example.com").xrayValue == #"regexp:^api-.*\.example\.com$"#)
        #expect(RouteMatcher.wildcard("*.example.*").xrayValue == #"regexp:^.*\.example\..*$"#)
        for matcher in [RouteMatcher.wildcard("*google*"), .exactDomain("a.example.com"), .keyword("tars")] {
            #expect(try RouteMatcher(parsing: matcher.displayValue) == matcher)
        }
        let regex = try Regex(String(RouteMatcher.wildcard("api-*.example.com").xrayValue.dropFirst("regexp:".count)))
        #expect("api-eu.example.com".wholeMatch(of: regex) != nil)
        #expect("api.example.com".wholeMatch(of: regex) == nil)
    }

    @Test func subdomainWildcardKeepsItsSpelling() throws {
        let typed = try RouteMatcher(parsing: "*.eca.ir")
        #expect(RouteMatcher.isWrittenAsWildcard("*.eca.ir", typed))
        #expect(RouteMatcher.isWrittenAsWildcard(" .eca.ir", typed))
        #expect(!RouteMatcher.isWrittenAsWildcard("eca.ir", typed))
        #expect(!RouteMatcher.isWrittenAsWildcard("*.example.*", .wildcard("*.example.*")))

        let rule = RouteRule(matcher: typed, action: .direct, writtenAsWildcard: true)
        #expect(rule.displayValue == "*.eca.ir")
        #expect(try RouteMatcher(parsing: rule.displayValue) == rule.matcher)
        #expect(rule.matcher.xrayValue == "domain:eca.ir")
        #expect(RouteRule(matcher: typed, action: .direct).displayValue == "eca.ir")

        let decoded = try JSONDecoder().decode(RouteRule.self, from: JSONEncoder().encode(rule))
        #expect(decoded == rule)
        let old = try JSONDecoder().decode(RouteRule.self, from: Data(
            #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","matcher":{"domain":{"_0":"eca.ir"}},"action":"direct"}"#.utf8))
        #expect(!old.writtenAsWildcard && old.displayValue == "eca.ir")
    }

    @Test func dnsPolicy() throws {
        #expect(DNSPolicy(transport: .udp, servers: ["1.1.1.1"]).xrayServers == ["1.1.1.1"])
        #expect(DNSPolicy(transport: .tcp, servers: ["1.1.1.1"]).xrayServers == ["tcp://1.1.1.1:53"])
        #expect(DNSPolicy(transport: .https, servers: ["2606:4700:4700::1111"]).xrayServers == ["https://[2606:4700:4700::1111]/dns-query"])
        #expect(throws: ValidationError.self) { try DNSPolicy(servers: ["dns.google"]).validate() }
        #expect(throws: ValidationError.self) { try DNSPolicy(servers: []).validate() }

        let legacy = try JSONDecoder().decode(DNSPolicy.self, from: Data(#"{"dohURL":"https://9.9.9.9/dns-query"}"#.utf8))
        #expect(legacy == DNSPolicy(transport: .https, servers: ["9.9.9.9"]))

        let withoutRoute = try JSONDecoder().decode(DNSPolicy.self, from: Data(#"{"transport":"tcp","servers":["9.9.9.9"]}"#.utf8))
        #expect(withoutRoute.route == .tunnel)
        let direct = DNSPolicy(transport: .udp, servers: ["192.168.1.1"], route: .direct)
        #expect(try JSONDecoder().decode(DNSPolicy.self, from: JSONEncoder().encode(direct)) == direct)
        let oldRouting = try JSONDecoder().decode(RoutingPolicy.self, from: Data(#"{"bypassIran":false,"blockAds":true,"blockMalware":true,"customRules":[]}"#.utf8))
        #expect(oldRouting.blockQUIC && !oldRouting.bypassIran)
    }
}

@Suite("Packet filter")
struct PacketFilterTests {
    @Test func tunnelUpAllowsCoreAndTunnel() throws {
        let rules = try PacketFilterRules.render(mode: .tunnelUp(interface: "utun42"), killSwitch: true, allowLAN: false, allowInbound: false, allowedAddresses: ["203.0.113.7", "not-an-ip"])
        #expect(rules.contains("table <slipway_allow> persist { 203.0.113.7 }"))
        #expect(rules.contains("pass quick on utun42 all"))
        #expect(rules.contains("user root"))
        #expect(!rules.contains("not-an-ip"))
        #expect(!rules.contains("192.168.0.0/16"))
        #expect(rules.hasSuffix("block drop out quick all\n"))
        #expect(rules.contains("block drop out quick proto { tcp, udp } from any to any port 53"))
    }

    @Test func blockedModeOnlyAllowsServers() throws {
        let rules = try PacketFilterRules.render(mode: .blocked, killSwitch: true, allowLAN: true, allowInbound: false, allowedAddresses: [])
        #expect(!rules.contains("user root"))
        #expect(!rules.contains("utun"))
        #expect(rules.contains("192.168.0.0/16"))
        let serverPass = try #require(rules.range(of: "to <slipway_allow>"))
        let blockAll = try #require(rules.range(of: "block drop out quick all"))
        #expect(serverPass.lowerBound < blockAll.lowerBound)
        let dnsBlock = try #require(rules.range(of: "port 53"))
        let lanPass = try #require(rules.range(of: "192.168.0.0/16"))
        #expect(dnsBlock.lowerBound < lanPass.lowerBound)
    }

    @Test func withoutKillSwitchOnlyDNSIsBlocked() throws {
        let rules = try PacketFilterRules.render(mode: .tunnelUp(interface: "utun42"), killSwitch: false, allowLAN: true, allowInbound: false, allowedAddresses: [])
        #expect(rules.hasSuffix("block drop out quick proto { tcp, udp } from any to any port 53\n"))
        #expect(!rules.contains("block drop out quick all"))
    }

    @Test func exposedProxyPortsGetInboundState() throws {
        let rules = try PacketFilterRules.render(mode: .blocked, killSwitch: true, allowLAN: false, allowInbound: false, allowedAddresses: [], exposedPorts: [10808, 10809])
        #expect(rules.contains("pass in quick proto { tcp, udp } from any to any port { 10808, 10809 } keep state"))
    }

    @Test func networkAccessKeepsStateFromLocalDevices() throws {
        let rules = try PacketFilterRules.render(mode: .tunnelUp(interface: "utun42"), killSwitch: true, allowLAN: false, allowInbound: true, allowedAddresses: [])
        let inbound = try #require(rules.range(of: "pass in quick from { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16, fc00::/7, fe80::/10 } to any keep state"))
        let blockAll = try #require(rules.range(of: "block drop out quick all"))
        #expect(inbound.lowerBound < blockAll.lowerBound)
        #expect(!rules.contains("block drop in"))
    }

    @Test func noNetworkAccessRefusesNewInboundTCP() throws {
        for killSwitch in [true, false] {
            let rules = try PacketFilterRules.render(
                mode: .tunnelUp(interface: "utun42"), killSwitch: killSwitch, allowLAN: true, allowInbound: false,
                allowedAddresses: [], exposedPorts: [10808]
            )
            let block = try #require(rules.range(of: "block drop in quick proto tcp from any to any flags S/SA"))
            let tunnel = try #require(rules.range(of: "pass quick on utun42 all"))
            let proxy = try #require(rules.range(of: "port { 10808 }"))
            #expect(tunnel.lowerBound < block.lowerBound)
            #expect(proxy.lowerBound < block.lowerBound)
            #expect(!rules.contains("pass in quick from {"))
        }
    }

    @Test func olderSpecsAllowNetworkAccess() throws {
        let spec = TunnelSpec(profile: XrayConfigTests.profile, routing: RoutingPolicy(), dns: DNSPolicy(), killSwitch: true, allowLAN: true)
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(spec)) as! [String: Any]
        json["inboundAccess"] = nil
        let decoded = try JSONDecoder().decode(TunnelSpec.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded.allowInbound)
    }

    @Test func rejectsInterfaceInjection() {
        #expect(throws: ValidationError.self) {
            try PacketFilterRules.render(mode: .tunnelUp(interface: "utun1 all\npass out all"), killSwitch: true, allowLAN: false, allowInbound: false, allowedAddresses: [])
        }
    }
}

@Suite("Xray config")
struct XrayConfigTests {
    static let profile = try! ShareLinkParser.parse(
        "vless://8f1c0d1e-3b3a-4d0b-9a59-2e3f1d6f7a10@example.com:443?type=tcp&security=reality"
            + "&pbk=Z84J2IelR9ch3k8VtlVhhs5ycBUlXA7wHBWcBrjqnAw&sid=6ba85179e30d4fc2&sni=www.microsoft.com&fp=chrome&flow=xtls-rprx-vision#R"
    )

    static func spec(rules: [RouteRule] = []) -> TunnelSpec {
        TunnelSpec(
            profile: profile, routing: RoutingPolicy(customRules: rules), dns: DNSPolicy(), killSwitch: true, allowLAN: false
        )
    }

    static let options = XrayConfigBuilder.TunnelOptions(
        tunInterface: "utun42", serverAddresses: ["203.0.113.7"], metricsPort: 18_080, probePort: 18_081, geoAssetsAvailable: true,
        outboundInterface: "en0"
    )

    @Test func hysteria2UsesQUICWithTLSInTunnelAndProbe() throws {
        let profile = try ShareLinkParser.parse(
            "hy2://auth@h.example.com:443,5000-6000/?insecure=1&obfs=gecko&obfs-password=secret"
        )
        let spec = TunnelSpec(profile: profile, routing: RoutingPolicy(), dns: DNSPolicy(), killSwitch: true, allowLAN: false)
        let tunnel = try XrayConfigBuilder.tunnelConfig(spec: spec, options: Self.options)
        let probe = try XrayConfigBuilder.probeConfig(
            targets: [.init(profile: profile, port: 20_000)], resolvedHosts: ["h.example.com": ["203.0.113.7"]], bindInterface: "en0"
        )

        for config in [tunnel, probe] {
            let outbound = try #require(config["outbounds"]?[0])
            let stream = try #require(outbound["streamSettings"])
            #expect(outbound["protocol"] == "hysteria")
            #expect(outbound["settings"] == ["version": 2, "address": "h.example.com", "port": 443])
            #expect(stream["network"] == "hysteria")
            #expect(stream["hysteriaSettings"] == ["version": 2, "auth": "auth"])
            #expect(stream["tlsSettings"]?["serverName"] == "h.example.com")
            #expect(stream["tlsSettings"]?["allowInsecure"] == nil)
            #expect(stream["finalmask"]?["udp"]?[0]?["settings"]?["packetSize"] == "512-1200")
            #expect(stream["finalmask"]?["udp"]?[1]?["settings"]?["remotePorts"] == "443,5000-6000")
            #expect(stream["sockopt"]?["interface"] == "en0")
        }
    }

    @Test func tunnelConfigShape() throws {
        let config = try XrayConfigBuilder.tunnelConfig(spec: Self.spec(), options: Self.options)

        #expect(config["inbounds"]?[0]?["protocol"] == "tun")
        #expect(config["inbounds"]?[0]?["settings"]?["name"] == "utun42")
        #expect(config["inbounds"]?[0]?["settings"]?["autoSystemRoutingTable"] == nil)
        #expect(config["inbounds"]?[0]?["settings"]?["gateway"] == nil)
        #expect(config["inbounds"]?[0]?["settings"]?["autoOutboundsInterface"] == "en0")
        #expect(config["dns"]?["hosts"]?[XrayConfigBuilder.healthCheckHost] == [.string(XrayConfigBuilder.healthCheckAddress)])
        #expect(config["inbounds"]?[1]?["listen"] == "127.0.0.1")
        #expect(config["outbounds"]?[0]?["tag"] == "proxy")
        #expect(config["dns"]?["hosts"]?["example.com"] == ["203.0.113.7"])
        #expect(config["outbounds"]?[0]?["streamSettings"]?["realitySettings"]?["serverName"] == "www.microsoft.com")
        #expect(config["log"]?["access"] == "none")
        #expect(config["outbounds"]?[0]?["streamSettings"]?["sockopt"]?["interface"] == "en0")
        #expect(config["outbounds"]?[1]?["streamSettings"]?["sockopt"]?["interface"] == "en0")

        let rules = try #require(config["routing"]?["rules"]?.arrayValue)
        #expect(rules.first?["outboundTag"] == "dns-out")
        #expect(rules.last?["outboundTag"] == "proxy")
        #expect(config["routing"]?["domainStrategy"] == "AsIs")
        #expect(rules.contains { $0["network"] == "udp" && $0["port"] == "443" && $0["outboundTag"] == "block" })
        #expect(config["dns"]?["servers"] == ["tcp://1.1.1.1:53", "tcp://8.8.8.8:53"])
    }

    @Test(arguments: [DNSPolicy.Route.tunnel, .direct])
    func dnsRoutePicksTheOutbound(route: DNSPolicy.Route) throws {
        var spec = Self.spec(rules: [RouteRule(matcher: .ip("1.1.1.1"), action: .block)])
        spec.dns = DNSPolicy(route: route)
        spec.localProxy = LocalProxySettings(enabled: true)
        let config = try XrayConfigBuilder.tunnelConfig(
            spec: spec,
            options: .init(tunInterface: "utun9", serverAddresses: ["203.0.113.7"], metricsPort: 1, probePort: 2,
                           geoAssetsAvailable: true, outboundInterface: "en0")
        )
        guard case .array(let rules)? = config["routing"]?["rules"], case .array(let inbounds)? = config["inbounds"] else {
            Issue.record("Unexpected config shape"); return
        }
        func firstRule(for tag: String) -> JSONValue? {
            rules.first { rule in
                guard case .array(let tags)? = rule["inboundTag"] else { return false }
                return tags.contains(.string(tag))
            }
        }
        #expect(firstRule(for: "dns-internal")?["outboundTag"] == (route == .direct ? "direct" : "proxy"))
        #expect(firstRule(for: "probe-in")?["outboundTag"] == "proxy")
        #expect(firstRule(for: "tun-in")?["outboundTag"] == "dns-out")
        #expect(rules.last?["outboundTag"] == "proxy")
        let sniffed = inbounds.compactMap { $0["sniffing"]?["routeOnly"] }
        #expect(sniffed == Array(repeating: .bool(route == .tunnel), count: 3))
    }

    @Test func customRulesComeBeforePresets() throws {
        let custom = RouteRule(matcher: .domain("bank.example.ir"), action: .proxy)
        let config = try XrayConfigBuilder.tunnelConfig(spec: Self.spec(rules: [custom]), options: Self.options)
        let rules = try #require(config["routing"]?["rules"]?.arrayValue)
        let customIndex = try #require(rules.firstIndex { $0["domain"] == ["domain:bank.example.ir"] })
        let iranIndex = try #require(rules.firstIndex { $0["ip"] == ["geoip:ir"] })
        #expect(customIndex < iranIndex)
    }

    @Test func plaintextVLESSIsFlaggedButLeftToXray() throws {
        let plain = try ShareLinkParser.parse("vless://11111111-2222-3333-4444-555555555555@p.example.com:80?type=ws#P")
        #expect(plain.coreIncompatibility != nil)
        let spec = TunnelSpec(profile: plain, routing: RoutingPolicy(), dns: DNSPolicy(), killSwitch: false, allowLAN: false)
        #expect(throws: Never.self) { try spec.validate() }
    }

    @Test func localProxyInboundsAndAuth() throws {
        let proxy = LocalProxySettings(listenAddress: "0.0.0.0", socksPort: 20808, httpPort: 20809, username: "u", password: "p")
        let spec = TunnelSpec(profile: Self.profile, routing: RoutingPolicy(), dns: DNSPolicy(), killSwitch: true, allowLAN: false, localProxy: proxy)
        let config = try XrayConfigBuilder.tunnelConfig(spec: spec, options: Self.options)
        let inbounds = try #require(config["inbounds"]?.arrayValue)
        #expect(inbounds.count == 4)
        #expect(inbounds[2]["port"] == 20808)
        #expect(inbounds[2]["settings"]?["auth"] == "password")
        #expect(inbounds[3]["protocol"] == "http")
        #expect(inbounds[3]["listen"] == "0.0.0.0")

        #expect(throws: ValidationError.self) { try LocalProxySettings(socksPort: 80).validate() }
        #expect(throws: ValidationError.self) { try LocalProxySettings(socksPort: 2000, httpPort: 2000).validate() }
        #expect(throws: ValidationError.self) { try LocalProxySettings(listenAddress: "localhost").validate() }
        #expect(throws: ValidationError.self) { try LocalProxySettings(username: "only-user").validate() }
    }

    @Test func proxyConfigUsesBothLocalPortsWithoutTunnel() throws {
        var spec = Self.spec(rules: [RouteRule(matcher: .domain("work.example"), action: .direct)])
        spec.mode = .proxy
        spec.localProxy = LocalProxySettings(
            enabled: false, listenAddress: "0.0.0.0", socksPort: 20808, httpPort: 20809, username: "u", password: "p"
        )
        var options = Self.options
        options.tunInterface = nil
        options.geoAssetsAvailable = false
        let config = try XrayConfigBuilder.tunnelConfig(spec: spec, options: options)
        let inbounds = try #require(config["inbounds"]?.arrayValue)
        #expect(inbounds.count == 3)
        #expect(inbounds.allSatisfy { $0["listen"] == "127.0.0.1" })
        #expect(!inbounds.contains { $0["protocol"] == "tun" })
        let socks = try #require(inbounds.first { $0["tag"] == .string(XrayConfigBuilder.Tag.socksIn) })
        #expect(socks["port"] == 20808)
        #expect(socks["settings"]?["auth"] == "password")
        let http = try #require(inbounds.first { $0["protocol"] == "http" })
        #expect(http["port"] == 20809)
        #expect(http["settings"]?["accounts"]?[0]?["user"] == "u")
        #expect(config["outbounds"]?[0]?["streamSettings"]?["sockopt"]?["interface"] == nil)
        #expect(config["outbounds"]?[1]?["streamSettings"]?["sockopt"]?["interface"] == nil)
        let rules = try #require(config["routing"]?["rules"]?.arrayValue)
        #expect(rules.contains { $0["domain"]?[0] == "domain:work.example" && $0["outboundTag"] == "direct" })
        #expect(!rules.contains { $0["outboundTag"] == "dns-out" || $0["domain"]?[0] == "full:one.one.one.one" })

        if XrayBinary.path != nil { try XrayBinary.test(config) }
        spec.localProxy.httpPort = 20808
        #expect(throws: ValidationError.self) { try spec.validate() }
    }

    @Test func extRulesUseTheFileKind() throws {
        let rules = [
            RouteRule(matcher: try RouteMatcher(parsing: "ext:security-ip.dat:malware"), action: .block),
            RouteRule(matcher: try RouteMatcher(parsing: "ext:security.dat:phishing"), action: .block),
            RouteRule(matcher: try RouteMatcher(parsing: "ext:missing.dat:x"), action: .block),
        ]
        var options = Self.options
        options.extraGeoFiles = ["security-ip.dat": .ips, "security.dat": .domains]
        let config = try XrayConfigBuilder.tunnelConfig(spec: Self.spec(rules: rules), options: options)
        let all = try #require(config["routing"]?["rules"]?.arrayValue)
        #expect(all.contains { $0["ip"] == ["ext:security-ip.dat:malware"] })
        #expect(all.contains { $0["domain"] == ["ext:security.dat:phishing"] })
        #expect(!all.contains { $0["domain"] == ["ext:missing.dat:x"] || $0["ip"] == ["ext:missing.dat:x"] })
    }

    @Test func insecureFlagIsNeverRendered() throws {
        let profile = try ShareLinkParser.parse("trojan://pw@t.example.com:443?allowInsecure=1#T")
        #expect(profile.hasInsecureTLS)
        let spec = TunnelSpec(profile: profile, routing: RoutingPolicy(), dns: DNSPolicy(), killSwitch: false, allowLAN: false)
        let data = try XrayConfigBuilder.tunnelConfig(spec: spec, options: Self.options).encoded()
        #expect(!String(decoding: data, as: UTF8.self).contains("allowInsecure"))
    }

    @Test func geoRulesDroppedWithoutAssets() throws {
        var options = Self.options
        options.geoAssetsAvailable = false
        let rules = [RouteRule(matcher: .geosite("google"), action: .direct)]
        let data = try XrayConfigBuilder.tunnelConfig(spec: Self.spec(rules: rules), options: options).encoded()
        #expect(!String(decoding: data, as: UTF8.self).contains("geo"))
    }

    /// Feeds rendered configs to a real Xray binary: `XRAY_BIN`, the one fetched by the build scripts, or Homebrew.
    /// The tun inbound is swapped out because creating a utun needs root.
    @Test(.enabled(if: XrayBinary.path != nil)) func xrayAcceptsRenderedConfigs() throws {
        var options = Self.options
        options.geoAssetsAvailable = false

        let profiles = try [
            "vmess://eyJ2IjogIjIiLCAicHMiOiAiVGVzdCBWTWVzcyIsICJhZGQiOiAidm0uZXhhbXBsZS5jb20iLCAicG9ydCI6ICI4NDQzIiwgImlkIjogImI4MzEzODFkLTYzMjQtNGQ1My1hZDRmLThjZGE0OGIzMDgxMSIsICJhaWQiOiAiMCIsICJzY3kiOiAiYXV0byIsICJuZXQiOiAid3MiLCAidHlwZSI6ICJub25lIiwgImhvc3QiOiAiY2RuLmV4YW1wbGUuY29tIiwgInBhdGgiOiAiL3JheSIsICJ0bHMiOiAidGxzIiwgInNuaSI6ICJ2bS5leGFtcGxlLmNvbSIsICJhbHBuIjogImgyLGh0dHAvMS4xIiwgImZwIjogImNocm9tZSJ9",
            "trojan://pw@t.example.com:443?type=grpc&serviceName=tun&mode=multi#T",
            "ss://YWVzLTI1Ni1nY206czNjcmV0@203.0.113.7:8388#SS",
            "hy2://secret@example.com?sni=hy.example.com&obfs=salamander&obfs-password=secret#HY2",
            "vless://11111111-2222-3333-4444-555555555555@x.example.com:443?security=tls&type=xhttp&path=%2Fx&mode=packet-up#X",
            "vless://11111111-2222-3333-4444-555555555555@h.example.com:443?security=tls&type=httpupgrade&path=%2Fu&host=h.example.com#H",
            "vmess://eyJhZGQiOiJrLmV4YW1wbGUuY29tIiwicG9ydCI6ODAsImlkIjoiYjgzMTM4MWQtNjMyNC00ZDUzLWFkNGYtOGNkYTQ4YjMwODExIiwibmV0IjoidGNwIiwidHlwZSI6Imh0dHAiLCJob3N0IjoiYS5jb20sYi5jb20iLCJwYXRoIjoiLyJ9",
            "trojan://pw@q.example.com:443?type=kcp&headerType=wechat-video&seed=s&allowInsecure=1&pcs=e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855#Q",
        ].map(ShareLinkParser.parse) + [Self.profile]

        for profile in profiles {
            let spec = TunnelSpec(profile: profile, routing: RoutingPolicy(), dns: DNSPolicy(), killSwitch: false, allowLAN: false)
            guard case .object(var config) = try XrayConfigBuilder.tunnelConfig(spec: spec, options: options),
                  case .array(var inbounds)? = config["inbounds"]
            else { Issue.record("unexpected shape"); continue }
            inbounds.removeFirst()
            config["inbounds"] = .array(inbounds)
            try XrayBinary.test(JSONValue.object(config))
        }

        let probe = try XrayConfigBuilder.probeConfig(
            targets: profiles.enumerated().map { .init(profile: $1, port: 20_000 + $0) },
            resolvedHosts: ["example.com": ["203.0.113.7"]],
            bindInterface: "en0"
        )
        try XrayBinary.test(probe)
    }

    /// The probe drops outbounds the selected Xray refuses instead of failing the whole batch.
    @Test(.enabled(if: XrayBinary.path != nil)) func probeFindsRefusedOutbound() async throws {
        let plain = try ShareLinkParser.parse("vless://11111111-2222-3333-4444-555555555555@203.0.113.9:80#P")
        let good = Self.profile
        let config = try XrayConfigBuilder.probeConfig(
            targets: [.init(profile: good, port: 20_100), .init(profile: plain, port: 20_101)],
            resolvedHosts: [:], bindInterface: nil
        )
        let error = await LatencyProber.configError(core: URL(fileURLWithPath: try #require(XrayBinary.path)), config: config)
        if let error {
            #expect(LatencyProber.failingOutbound(in: error) == 1)
        }
    }

    @Test(.enabled(if: XrayBinary.path != nil)) func selectedCoreAcceptsTunnelSettings() throws {
        var options = Self.options
        options.geoAssetsAvailable = false
        guard case .object(var config) = try XrayConfigBuilder.tunnelConfig(spec: Self.spec(), options: options),
              case .array(var inbounds)? = config["inbounds"] else { Issue.record("Unexpected config shape"); return }
        inbounds.removeFirst()
        config["inbounds"] = .array(inbounds)
        try XrayBinary.test(.object(config))

        let plain = try ShareLinkParser.parse("vless://11111111-2222-3333-4444-555555555555@203.0.113.9:80#P")
        let probe = try XrayConfigBuilder.probeConfig(targets: [.init(profile: plain, port: 20100)], resolvedHosts: [:], bindInterface: "en0")
        let version = Process()
        version.executableURL = URL(fileURLWithPath: try #require(XrayBinary.path))
        version.arguments = ["version"]
        let output = Pipe()
        version.standardOutput = output
        try version.run()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        version.waitUntilExit()
        if CoreRelease.version(fromVersionOutput: text) == "26.3.27" { try XrayBinary.test(probe) }
    }

    @Test(.enabled(if: XrayBinary.path != nil && ProcessInfo.processInfo.environment["SLIPWAY_NETWORK_TESTS"] == "1"))
    func healthDNSAnswersWithoutUpstream() async throws {
        var options = Self.options
        options.geoAssetsAvailable = false
        options.metricsPort = try LocalPorts.free()
        let dnsPort = try LocalPorts.free()
        guard case .object(var config) = try XrayConfigBuilder.tunnelConfig(spec: Self.spec(), options: options) else {
            Issue.record("Unexpected config shape")
            return
        }
        config["inbounds"] = [[
            "tag": .string(XrayConfigBuilder.Tag.tunIn), "protocol": "dokodemo-door", "listen": "127.0.0.1", "port": .int(dnsPort),
            "settings": ["address": .string(XrayConfigBuilder.tunDNSServer), "port": 53, "network": "tcp,udp"],
        ]]
        guard case .object(var dnsSettings)? = config["dns"] else { Issue.record("Unexpected DNS shape"); return }
        dnsSettings["servers"] = ["tcp://127.0.0.1:1"]
        config["dns"] = .object(dnsSettings)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: try #require(XrayBinary.path))
        process.arguments = ["run", "-config", "stdin:"]
        let input = Pipe()
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }
        input.fileHandleForWriting.write(try JSONValue.object(config).encoded())
        try input.fileHandleForWriting.close()
        for _ in 0..<30 where !LocalPorts.isAcceptingConnections(dnsPort) {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(process.isRunning)
        for transport in ["+notcp", "+tcp"] {
            let dig = Process()
            dig.executableURL = URL(fileURLWithPath: "/usr/bin/dig")
            let healthHost = UUID().uuidString.lowercased() + "." + XrayConfigBuilder.healthCheckHost
            dig.arguments = ["@127.0.0.1", "-p", String(dnsPort), "+short", "+time=2", "+tries=1", transport, healthHost, "A"]
            let output = Pipe()
            dig.standardOutput = output
            dig.standardError = output
            try dig.run()
            let answer = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            dig.waitUntilExit()
            #expect(dig.terminationStatus == 0)
            #expect(answer.trimmingCharacters(in: .whitespacesAndNewlines) == XrayConfigBuilder.healthCheckAddress)
        }
    }
}

enum XrayBinary {
    static let path: String? = {
        let bundled = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../build/vendor/xray").standardized.path
        let candidates = [ProcessInfo.processInfo.environment["XRAY_BIN"], bundled, "/opt/homebrew/bin/xray", "/usr/local/bin/xray"]
        return candidates.compactMap(\.self).first { FileManager.default.isExecutableFile(atPath: $0) }
    }()

    static func test(_ config: JSONValue) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: try #require(path))
        process.arguments = ["run", "-test", "-config", "stdin:"]
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = output
        try process.run()
        input.fileHandleForWriting.write(try config.encoded())
        try input.fileHandleForWriting.close()
        let log = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        #expect(process.terminationStatus == 0, "xray rejected config: \(log)")
    }
}
