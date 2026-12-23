import Foundation
import Testing
@testable import SlipwayKit

@Suite("Share link export")
struct ShareLinkEncoderTests {
    static let profiles: [ServerProfile] = [
        ServerProfile(
            name: "Reality 🇩🇪 #1", host: "example.com", port: 443,
            credentials: .vless(id: "8f1c0d1e-3b3a-4d0b-9a59-2e3f1d6f7a10", flow: "xtls-rprx-vision", encryption: "none"),
            security: .reality(RealityOptions(serverName: "www.microsoft.com", publicKey: "Z84J2IelR9ch3k8VtlVhhs5ycBUlXA7wHBWcBrjqnAw", shortID: "6b", spiderX: "/"))
        ),
        ServerProfile(
            name: "WS v6", host: "2001:db8::1", port: 8443,
            credentials: .vless(id: "11111111-2222-3333-4444-555555555555", flow: nil, encryption: "none"),
            transport: Transport(network: .ws, path: "/ws?ed=2048", host: "cdn.example.com"),
            security: .tls(TLSOptions(serverName: "cdn.example.com", alpn: ["h2", "http/1.1"], fingerprint: "chrome", pinnedPeerCertSHA256: "ab:cd"))
        ),
        ServerProfile(
            name: "XHTTP", host: "x.example.com", port: 443,
            credentials: .vless(id: "11111111-2222-3333-4444-555555555555", flow: nil, encryption: "none"),
            transport: Transport(network: .xhttp, path: "/x", host: "x.example.com", mode: "packet-up"),
            security: .tls(TLSOptions(serverName: "x.example.com"))
        ),
        ServerProfile(
            name: "Plain", host: "203.0.113.5", port: 80,
            credentials: .vless(id: "11111111-2222-3333-4444-555555555555", flow: nil, encryption: "none")
        ),
        ServerProfile(
            name: "VMess gRPC", host: "v.example.com", port: 443,
            credentials: .vmess(id: "11111111-2222-3333-4444-555555555555", cipher: "auto"),
            transport: Transport(network: .grpc, serviceName: "svc", mode: "multi"),
            security: .tls(TLSOptions(serverName: "v.example.com", alpn: ["h2"], allowInsecure: true))
        ),
        ServerProfile(
            name: "VMess TCP http", host: "v.example.com", port: 80,
            credentials: .vmess(id: "11111111-2222-3333-4444-555555555555", cipher: "aes-128-gcm"),
            transport: Transport(network: .tcp, path: "/", host: "a.com", headerType: "http")
        ),
        ServerProfile(
            name: "VMess kcp", host: "v.example.com", port: 80,
            credentials: .vmess(id: "11111111-2222-3333-4444-555555555555", cipher: "auto"),
            transport: Transport(network: .kcp, headerType: "wechat-video", seed: "s33d")
        ),
        ServerProfile(
            name: "Trojan p@ss", host: "t.example.com", port: 443,
            credentials: .trojan(password: "p@ss:w/rd"),
            transport: Transport(network: .grpc, serviceName: "tun"),
            security: .tls(TLSOptions(serverName: "t.example.com"))
        ),
        ServerProfile(
            name: "Trojan plain", host: "t.example.com", port: 8080,
            credentials: .trojan(password: "pw")
        ),
        ServerProfile(
            name: "SS", host: "203.0.113.7", port: 8388,
            credentials: .shadowsocks(method: "aes-256-gcm", password: "s3cr?t")
        ),
        ServerProfile(
            name: "SS 2022", host: "ss.example.com", port: 443,
            credentials: .shadowsocks(method: "2022-blake3-aes-128-gcm", password: "a2V5+/=")
        ),
        ServerProfile(
            name: "HY2", host: "h.example.com", port: 443,
            credentials: .hysteria2(Hysteria2Options(auth: "user:pass", obfuscation: .salamander, obfuscationPassword: "ob", hoppingPorts: "443,5000-6000")),
            transport: Transport(network: .hysteria),
            security: .tls(TLSOptions(serverName: "sni.example.com", pinnedPeerCertSHA256: "2d711642b726b04401627ca9fbac32f5c8530fb1903cc4db02258717921a4881"))
        ),
    ]

    @Test(arguments: profiles)
    func roundTrip(_ profile: ServerProfile) throws {
        let link = ShareLinkEncoder.encode(profile)
        let parsed = try ShareLinkParser.parse(link)
        #expect(parsed.fingerprint == profile.fingerprint, "\(link)")
        #expect(parsed.name == profile.name, "\(link)")
    }

    @Test func reusesImportedLinkUntilEdited() throws {
        let imported = "vless://8f1c0d1e-3b3a-4d0b-9a59-2e3f1d6f7a10@example.com:443?type=tcp&security=reality"
            + "&pbk=Z84J2IelR9ch3k8VtlVhhs5ycBUlXA7wHBWcBrjqnAw&sid=6b&fp=chrome&extra=kept#One"
        var profile = try ShareLinkParser.parse(imported)
        #expect(ShareLinkEncoder.link(for: profile) == imported)

        profile.port = 8443
        let edited = ShareLinkEncoder.link(for: profile)
        #expect(edited != imported)
        #expect(try ShareLinkParser.parse(edited).port == 8443)

        profile.port = 443
        profile.name = "Renamed"
        #expect(try ShareLinkParser.parse(ShareLinkEncoder.link(for: profile)).name == "Renamed")
    }
}
