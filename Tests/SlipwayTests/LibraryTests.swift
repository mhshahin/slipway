import Foundation
import Testing
@testable import Slipway
@testable import SlipwayKit

@Suite("Saved library")
struct LibraryTests {
    @Test func olderPreferencesKeepSafeStartupDefaults() throws {
        let preferences = try JSONDecoder().decode(Preferences.self, from: Data("{}".utf8))
        #expect(!preferences.autoConnect)
        #expect(!preferences.automaticFailover)
        #expect(preferences.monitorHealth && preferences.reconnectOnWake)
        #expect(preferences.favouriteProfileIDs.isEmpty)
        #expect(preferences.connectionMode == .fullVPN)
    }

    @Test func persistsQualityAndFavouriteOrder() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryStore(directory: directory)
        let a = UUID(), b = UUID()
        var preferences = Preferences()
        preferences.favouriteProfileIDs = [b, a]
        preferences.autoConnect = true
        preferences.automaticFailover = true
        preferences.connectionMode = .proxy
        try store.save(preferences: preferences)
        #expect(store.loadPreferences() == preferences)
        var performance = ServerPerformance()
        performance.record(success: true, latency: 123)
        try store.save(performance: [a: performance])
        #expect(store.loadPerformance()[a] == performance)
        let attributes = try FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent("performance.json").path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }

    @Test func editedProfilesAndGroupOrderSurviveReloadAndRefresh() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryStore(directory: directory)
        let source = try ShareLinkParser.parse("trojan://example-password@sub.example.com:443#Provider")
        let standalone = try ShareLinkParser.parse("trojan://example-password@manual.example.com:443#Manual")
        let subscription = Subscription(url: try #require(URL(string: "https://example.com/sub")))
        var group = ProfileGroup(id: UUID(), name: "Provider", subscription: subscription, profiles: [source])
        var manual = ProfileGroup.manual([standalone])

        var edited = source
        edited.name = "My server"
        edited.host = "edited.example.com"
        let editedSubscription = group.replaceProfile(edited)
        var editedStandalone = standalone
        editedStandalone.port = 8443
        let editedManual = manual.replaceProfile(editedStandalone)
        #expect(editedSubscription && editedManual)

        try store.save(groups: [group, manual])
        let loaded = store.loadGroups()
        #expect(loaded.map(\.id) == [group.id, manual.id])
        #expect(loaded.flatMap(\.profiles) == [edited, editedStandalone])

        var refreshed = try #require(loaded.first)
        let renamed = try ShareLinkParser.parse("trojan://example-password@sub.example.com:443#Renamed")
        refreshed.refreshProfiles([renamed])
        edited.shareLink = renamed.shareLink
        #expect(refreshed.profiles == [edited])

        refreshed.removeProfile(source.id)
        refreshed.refreshProfiles([renamed])
        #expect(refreshed.profiles == [renamed])
    }

    @Test func loadsLegacyGroupsAndAddsManualGroup() throws {
        let data = Data("""
        [{"id":"00000000-0000-0000-0000-000000000002","name":"Old subscription",
          "subscription":{"url":"https://example.com/sub"},"profiles":[]}]
        """.utf8)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try data.write(to: directory.appendingPathComponent("profiles.json"))

        let groups = LibraryStore(directory: directory).loadGroups()
        #expect(groups.map(\.name) == ["Manual", "Old subscription"])
    }

    @MainActor
    @Test func subscriptionEditsPersistOnlyAfterReplacementFetchSucceeds() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryStore(directory: directory)
        let oldURL = try #require(URL(string: "https://example.com/original"))
        let newURL = try #require(URL(string: "https://example.com/replacement"))
        let duplicateURL = try #require(URL(string: "https://example.com/duplicate"))
        let original = try ShareLinkParser.parse("trojan://password@server.example.com:443#Original")
        let refreshed = try ShareLinkParser.parse("trojan://password@server.example.com:443#Refreshed")
        let added = try ShareLinkParser.parse("hy2://password@server.example.com#Hysteria2")
        let group = ProfileGroup(id: UUID(), name: "Original", subscription: .init(url: oldURL), profiles: [original])
        let other = ProfileGroup(id: UUID(), name: "Other", subscription: .init(url: duplicateURL), profiles: [])
        try store.save(groups: [.manual(), group, other])
        var requested: [URL] = []
        let model = AppModel(store: store, fetchSubscription: { url in
            requested.append(url)
            guard url == newURL else { throw ValidationError("Provider unavailable.") }
            return FetchedSubscription(profiles: [refreshed, added], title: "Provider title", updateIntervalHours: 6, skipped: 0)
        }, startMonitoring: false)

        try await model.updateSubscription(group.id, name: "Renamed", urlText: oldURL.absoluteString)
        #expect(requested.isEmpty)
        let renamed = try #require(store.loadGroups().first { $0.id == group.id })
        #expect(renamed.name == "Renamed")
        #expect(renamed.profiles == [original])

        let invalidURL = try #require(URL(string: "https://example.com/unavailable"))
        for url in [duplicateURL, invalidURL] {
            await #expect(throws: ValidationError.self) {
                try await model.updateSubscription(group.id, name: "Unsaved", urlText: url.absoluteString)
            }
            #expect(requested == (url == duplicateURL ? [] : [invalidURL]))
            #expect(model.groups.first { $0.id == group.id } == renamed)
            #expect(store.loadGroups().first { $0.id == group.id } == renamed)
        }

        try await model.updateSubscription(group.id, name: " My subscription ", urlText: newURL.absoluteString)
        let saved = try #require(store.loadGroups().first { $0.id == group.id })
        #expect(saved.name == "My subscription")
        #expect(saved.subscription?.url == newURL)
        #expect(saved.subscription?.lastUpdated != nil)
        #expect(saved.subscription?.updateIntervalHours == 6)
        #expect(saved.profiles.map(\.id) == [original.id, added.id])
        #expect(model.groups == store.loadGroups())
    }

    @Test func editorRoundTripsSupportedProfilesAndValidatesPort() throws {
        let vless = "vless://example-user@server.example.com:443?type=xhttp&path=%2Ft&host=edge.example.com&mode=stream-one&security=reality&pbk=abcdefghijklmnopqrstuvwxyz&sid=deadbeef#VLESS"
        let vmessPayload = Data("""
        {"add":"server.example.com","port":443,"id":"example-user","ps":"VMess","net":"grpc",
         "path":"proxy","mode":"multi","tls":"tls","sni":"edge.example.com","alpn":"h2,http/1.1"}
        """.utf8).base64EncodedString()
        let trojan = "trojan://example-password@server.example.com:443?type=kcp&seed=example-seed&headerType=wechat-video#Trojan"
        let shadowsocks = "ss://aes-256-gcm:example-password@server.example.com:443#Shadowsocks"
        let hysteria = "hy2://example-password@server.example.com:443,5000-6000?sni=edge.example.com&obfs=salamander&obfs-password=secret#Hysteria2"
        for link in [vless, "vmess://\(vmessPayload)", trojan, shadowsocks, hysteria] {
            let profile = try ShareLinkParser.parse(link)
            var draft = ServerProfileDraft(profile)
            #expect(try draft.profile() == profile)
            draft.port = "65536"
            #expect(throws: ValidationError.self) { try draft.profile() }
        }
    }
}
