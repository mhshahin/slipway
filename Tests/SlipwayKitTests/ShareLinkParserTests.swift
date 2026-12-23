import Foundation
import Testing
@testable import SlipwayKit

@Suite("Share links")
struct ShareLinkParserTests {
    @Test func vlessReality() throws {
        let link = "vless://8f1c0d1e-3b3a-4d0b-9a59-2e3f1d6f7a10@example.com:443?type=tcp&security=reality"
            + "&pbk=Z84J2IelR9ch3k8VtlVhhs5ycBUlXA7wHBWcBrjqnAw&sid=6ba85179e30d4fc2&sni=www.microsoft.com"
            + "&fp=chrome&flow=xtls-rprx-vision#My%20Server%20%F0%9F%87%A9%F0%9F%87%AA"
        let profile = try ShareLinkParser.parse(link)

        #expect(profile.name == "My Server 🇩🇪")
        #expect(profile.host == "example.com")
        #expect(profile.port == 443)
        #expect(profile.credentials == .vless(id: "8f1c0d1e-3b3a-4d0b-9a59-2e3f1d6f7a10", flow: "xtls-rprx-vision", encryption: "none"))
        #expect(profile.transport.network == .tcp)
        guard case .reality(let reality) = profile.security else { Issue.record("expected REALITY"); return }
        #expect(reality.serverName == "www.microsoft.com")
        #expect(reality.shortID == "6ba85179e30d4fc2")
        #expect(profile.shareLink == link)
    }

    @Test func vlessWebSocketWithUnencodedName() throws {
        let profile = try ShareLinkParser.parse(
            "vless://11111111-2222-3333-4444-555555555555@[2001:db8::1]:8443?security=tls&type=ws&path=%2Fws%3Fed%3D2048&host=cdn.example.com&alpn=h2,http/1.1#🇳🇱 Amsterdam"
        )
        #expect(profile.name == "🇳🇱 Amsterdam")
        #expect(profile.host == "2001:db8::1")
        #expect(profile.transport.network == .ws)
        #expect(profile.transport.path == "/ws?ed=2048")
        #expect(profile.transport.host == "cdn.example.com")
        #expect(profile.security == .tls(TLSOptions(alpn: ["h2", "http/1.1"])))
    }

    @Test func vmessBase64JSON() throws {
        let payload = "eyJ2IjogIjIiLCAicHMiOiAiVGVzdCBWTWVzcyIsICJhZGQiOiAidm0uZXhhbXBsZS5jb20iLCAicG9ydCI6ICI4NDQzIiwgImlkIjogImI4MzEzODFkLTYzMjQtNGQ1My1hZDRmLThjZGE0OGIzMDgxMSIsICJhaWQiOiAiMCIsICJzY3kiOiAiYXV0byIsICJuZXQiOiAid3MiLCAidHlwZSI6ICJub25lIiwgImhvc3QiOiAiY2RuLmV4YW1wbGUuY29tIiwgInBhdGgiOiAiL3JheSIsICJ0bHMiOiAidGxzIiwgInNuaSI6ICJ2bS5leGFtcGxlLmNvbSIsICJhbHBuIjogImgyLGh0dHAvMS4xIiwgImZwIjogImNocm9tZSJ9"
        let profile = try ShareLinkParser.parse("vmess://\(payload)")

        #expect(profile.name == "Test VMess")
        #expect(profile.host == "vm.example.com")
        #expect(profile.port == 8443)
        #expect(profile.credentials == .vmess(id: "b831381d-6324-4d53-ad4f-8cda48b30811", cipher: "auto"))
        #expect(profile.transport == Transport(network: .ws, path: "/ray", host: "cdn.example.com"))
        #expect(profile.security == .tls(TLSOptions(serverName: "vm.example.com", alpn: ["h2", "http/1.1"], fingerprint: "chrome")))
    }

    @Test func trojanDefaultsToTLS() throws {
        let profile = try ShareLinkParser.parse("trojan://p%40ss@t.example.com:443?type=grpc&serviceName=tun&sni=t.example.com#Trojan")
        #expect(profile.credentials == .trojan(password: "p@ss"))
        #expect(profile.transport.network == .grpc)
        #expect(profile.transport.serviceName == "tun")
        #expect(profile.security == .tls(TLSOptions(serverName: "t.example.com")))
    }

    @Test func shadowsocksForms() throws {
        let sip002 = try ShareLinkParser.parse("ss://YWVzLTI1Ni1nY206czNjcmV0@203.0.113.7:8388#SS")
        #expect(sip002.credentials == .shadowsocks(method: "aes-256-gcm", password: "s3cret"))
        #expect(sip002.host == "203.0.113.7")

        let plain = try ShareLinkParser.parse("ss://2022-blake3-aes-128-gcm:a2V5%3D@ss.example.com:443/?plugin=#Plain")
        #expect(plain.credentials == .shadowsocks(method: "2022-blake3-aes-128-gcm", password: "a2V5="))
    }

    @Test func rejectsBadInput() {
        #expect(throws: ShareLinkError.unsupportedScheme("hysteria")) { try ShareLinkParser.parse("hysteria://x@h.example.com:443") }
        #expect(throws: ShareLinkError.unsupportedTransport("h2")) {
            try ShareLinkParser.parse("vless://id@h.example.com:443?type=h2")
        }
        #expect(throws: (any Error).self) { try ShareLinkParser.parse("vless://id@bad host:443") }
        #expect(throws: (any Error).self) { try ShareLinkParser.parse("vless://id@h.example.com:70000") }
    }

    @Test func hysteria2PreservesAuthenticationAndTLS() throws {
        let pin = String(repeating: "AB:", count: 31) + "AB"
        let link = "hysteria2://alice:p%40ss+word@[2001:db8::1]:443,5000-6000/?sni=hy.example.com"
            + "&obfs=salamander&obfs-password=obfs%2Bpass&insecure=1&pinSHA256=\(pin)#My%20Hysteria"
        let profile = try ShareLinkParser.parse(link)
        #expect(profile.name == "My Hysteria")
        #expect(profile.host == "2001:db8::1")
        #expect(profile.port == 443)
        #expect(profile.credentials == .hysteria2(.init(
            auth: "alice:p@ss+word", obfuscation: .salamander, obfuscationPassword: "obfs+pass", hoppingPorts: "443,5000-6000"
        )))
        #expect(profile.security == .tls(.init(serverName: "hy.example.com", allowInsecure: true, pinnedPeerCertSHA256: pin)))
        #expect(profile.shareLink == link)
        #expect(try JSONDecoder().decode(ServerProfile.self, from: JSONEncoder().encode(profile)) == profile)
    }

    @Test func hysteria2DefaultsAndValidation() throws {
        let profile = try ShareLinkParser.parse("hy2://h.example.com")
        #expect(profile.port == 443)
        #expect(profile.credentials == .hysteria2(.init()))
        #expect(throws: ShareLinkError.self) { try ShareLinkParser.parse("hy2://auth@h.example.com:5-3") }
        #expect(throws: ValidationError.self) { try ShareLinkParser.parse("hy2://auth@h.example.com?obfs=salamander") }
        #expect(throws: ValidationError.self) { try ShareLinkParser.parse("hy2://auth@h.example.com?mport=443,65536") }
    }

    @Test func fingerprintIgnoresNameAndID() throws {
        var first = try ShareLinkParser.parse("trojan://pw@t.example.com:443#One")
        let second = try ShareLinkParser.parse("trojan://pw@t.example.com:443#Two")
        #expect(first.fingerprint == second.fingerprint)
        first.port = 444
        #expect(first.fingerprint != second.fingerprint)
    }
}

@Suite("Subscriptions")
struct SubscriptionDecoderTests {
    @Test func hysteria2OnlySubscriptionWorksAsPlainTextAndBase64() {
        let link = "hy2://key@example.com#Hysteria"
        let body = Data(link.utf8)
        for input in [body, body.base64EncodedData()] {
            let decoded = SubscriptionDecoder.decode(input)
            #expect(decoded.profiles.map(\.proxyProtocol) == [.hysteria2])
            #expect(decoded.skippedLines == 0)
        }
        #expect(SubscriptionDecoder.scan(body.base64EncodedString()).profiles.map(\.proxyProtocol) == [.hysteria2])
    }

    @Test func editedSubscriptionURLMustBeHTTPWithAHost() {
        #expect(SubscriptionDecoder.subscriptionURL(from: " https://example.com/sub?key=x ")?.query == "key=x")
        #expect(SubscriptionDecoder.subscriptionURL(from: "http://example.com/sub") != nil)
        #expect(SubscriptionDecoder.subscriptionURL(from: "https:///sub") == nil)
        #expect(SubscriptionDecoder.subscriptionURL(from: "hy2://example.com") == nil)
    }

    @Test func base64Body() {
        let body = Data("dmxlc3M6Ly8xMTExMTExMS0yMjIyLTMzMzMtNDQ0NC01NTU1NTU1NTU1NTVAYS5leGFtcGxlLmNvbTo0NDM/c2VjdXJpdHk9dGxzJnR5cGU9d3MmcGF0aD0lMkZ3cyNBCnRyb2phbjovL3B3QGIuZXhhbXBsZS5jb206NDQzI0IKbm90LWEtbGluawo=".utf8)
        let decoded = SubscriptionDecoder.decode(body)
        #expect(decoded.profiles.map(\.name) == ["A", "B"])
        #expect(decoded.skippedLines == 1)
    }

    @Test func clipboardScan() {
        let text = """
        https://provider.example.com/sub/abc123
        trojan://pw@b.example.com:443#B
        garbage
        """
        let result = SubscriptionDecoder.scan(text)
        #expect(result.subscriptionURLs.map(\.absoluteString) == ["https://provider.example.com/sub/abc123"])
        #expect(result.profiles.count == 1)
        #expect(result.failures.count == 1)
    }

    @Test func usageHeader() throws {
        let usage = try #require(SubscriptionUsage(header: "upload=1024; download=2048; total=10737418240; expire=1767225600"))
        #expect(usage.used == 3072)
        #expect(usage.total == 10_737_418_240)
        #expect(usage.expiresAt == Date(timeIntervalSince1970: 1_767_225_600))
        #expect(SubscriptionUsage(header: "nonsense") == nil)
    }

    @Test func coreVersionsSortNumerically() {
        #expect(CoreRelease.sortedDescending(["26.3.27", "26.11.9", "25.12.8", "26.11.10"]) == ["26.11.10", "26.11.9", "26.3.27", "25.12.8"])
        #expect(CoreRelease.isValidTag("v26.11.9"))
        #expect(!CoreRelease.isValidTag("v26.11.9;rm"))
    }

    @Test func geoFileSourceValidation() {
        #expect(throws: Never.self) { try GeoFileSource(name: "my-rules.dat", url: URL(string: "https://example.com/a.dat")!, kind: .domains).validate() }
        #expect(throws: ValidationError.self) { try GeoFileSource(name: "../x.dat", url: URL(string: "https://example.com/a.dat")!, kind: .domains).validate() }
        #expect(throws: ValidationError.self) { try GeoFileSource(name: "geoip.dat", url: URL(string: "https://example.com/a.dat")!, kind: .ips).validate() }
        #expect(throws: ValidationError.self) { try GeoFileSource(name: "a.dat", url: URL(string: "http://example.com/a.dat")!, kind: .ips).validate() }
    }

    @Test func titleHeader() {
        #expect(SubscriptionDecoder.title(fromHeader: "base64:TXkgVlBO") == "My VPN")
        #expect(SubscriptionDecoder.title(fromHeader: "Plain") == "Plain")
    }
}
