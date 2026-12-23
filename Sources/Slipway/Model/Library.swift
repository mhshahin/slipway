import Foundation
import SlipwayKit

struct Subscription: Codable, Hashable, Sendable {
    var url: URL
    var lastUpdated: Date?
    var usage: SubscriptionUsage?
    /// From the provider's `profile-update-interval` header, in hours.
    var updateIntervalHours: Int?

    var isInsecure: Bool { url.scheme?.lowercased() != "https" }

    var isStale: Bool {
        guard let lastUpdated else { return true }
        let hours = Double(updateIntervalHours ?? 12)
        return Date().timeIntervalSince(lastUpdated) > hours * 3600
    }
}

struct ProfileGroup: Codable, Hashable, Identifiable, Sendable {
    static let manualID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

    var id: UUID
    var name: String
    var subscription: Subscription?
    private var sourceProfiles: [ServerProfile]
    private var profileOverrides: [UUID: ServerProfile]?

    private enum CodingKeys: String, CodingKey {
        case id, name, subscription, profileOverrides
        case sourceProfiles = "profiles"
    }

    init(id: UUID, name: String, subscription: Subscription?, profiles: [ServerProfile]) {
        self.id = id
        self.name = name
        self.subscription = subscription
        self.sourceProfiles = profiles
    }

    var profiles: [ServerProfile] {
        guard profileOverrides != nil else { return sourceProfiles }
        return sourceProfiles.map(applyingOverride)
    }

    var isManual: Bool { subscription == nil }

    static func manual(_ profiles: [ServerProfile] = []) -> ProfileGroup {
        ProfileGroup(id: manualID, name: "Manual", subscription: nil, profiles: profiles)
    }

    func profile(withID id: UUID) -> ServerProfile? {
        sourceProfiles.first { $0.id == id }.map(applyingOverride)
    }

    mutating func addProfiles(_ profiles: [ServerProfile]) {
        sourceProfiles.append(contentsOf: profiles)
    }

    mutating func replaceProfile(_ profile: ServerProfile) -> Bool {
        guard let index = sourceProfiles.firstIndex(where: { $0.id == profile.id }) else { return false }
        if isManual {
            sourceProfiles[index] = profile
        } else if profile == sourceProfiles[index] {
            removeOverride(for: profile.id)
        } else {
            var override = profile
            override.shareLink = nil
            var overrides = profileOverrides ?? [:]
            overrides[profile.id] = override
            profileOverrides = overrides
        }
        return true
    }

    mutating func removeProfile(_ id: UUID) {
        sourceProfiles.removeAll { $0.id == id }
        removeOverride(for: id)
    }

    mutating func refreshProfiles(_ fetched: [ServerProfile]) {
        // Match provider entries against their original settings, including locally edited servers.
        var pool = Dictionary(grouping: sourceProfiles.reversed(), by: \.fingerprint)
        sourceProfiles = fetched.map { profile in
            guard let match = pool[profile.fingerprint]?.popLast() else { return profile }
            var profile = profile
            profile.id = match.id
            return profile
        }
        if let profileOverrides {
            let ids = Set(sourceProfiles.map(\.id))
            let remaining = profileOverrides.filter { ids.contains($0.key) }
            self.profileOverrides = remaining.isEmpty ? nil : remaining
        }
    }

    private func applyingOverride(to source: ServerProfile) -> ServerProfile {
        guard var edited = profileOverrides?[source.id] else { return source }
        edited.shareLink = source.shareLink
        return edited
    }

    private mutating func removeOverride(for id: UUID) {
        profileOverrides?[id] = nil
        if profileOverrides?.isEmpty == true { profileOverrides = nil }
    }
}

struct Preferences: Codable, Hashable, Sendable {
    var killSwitch = true
    var allowLAN = true
    /// Devices on the local network may connect to this Mac while Full VPN is on.
    var allowInbound = true
    var autoUpdateSubscriptions = true
    var routing = RoutingPolicy()
    var dns = DNSPolicy()
    var localProxy = LocalProxySettings()
    var connectionMode = ConnectionMode.fullVPN
    var coreLogLevel = CoreLogLevel.warning
    var selectedProfileID: UUID?
    var autoConnect = false
    var reconnectOnWake = true
    var monitorHealth = true
    var automaticFailover = false
    var smartSelection = false
    var favouriteProfileIDs: [UUID] = []
    private var dnsSchema = Preferences.currentDNSSchema

    private static let currentDNSSchema = 2

    init() {}

    /// Missing keys fall back to defaults, so settings saved by an older version still load.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Preferences()
        killSwitch = try container.decodeIfPresent(Bool.self, forKey: .killSwitch) ?? defaults.killSwitch
        allowLAN = try container.decodeIfPresent(Bool.self, forKey: .allowLAN) ?? defaults.allowLAN
        allowInbound = try container.decodeIfPresent(Bool.self, forKey: .allowInbound) ?? defaults.allowInbound
        autoUpdateSubscriptions = try container.decodeIfPresent(Bool.self, forKey: .autoUpdateSubscriptions) ?? defaults.autoUpdateSubscriptions
        routing = try container.decodeIfPresent(RoutingPolicy.self, forKey: .routing) ?? defaults.routing
        // Settings saved before DNS over TCP became the default start over with it once.
        let dnsSchema = try container.decodeIfPresent(Int.self, forKey: .dnsSchema) ?? 1
        dns = dnsSchema >= Self.currentDNSSchema
            ? try container.decodeIfPresent(DNSPolicy.self, forKey: .dns) ?? defaults.dns
            : defaults.dns
        localProxy = try container.decodeIfPresent(LocalProxySettings.self, forKey: .localProxy) ?? defaults.localProxy
        connectionMode = try container.decodeIfPresent(ConnectionMode.self, forKey: .connectionMode) ?? defaults.connectionMode
        coreLogLevel = try container.decodeIfPresent(CoreLogLevel.self, forKey: .coreLogLevel) ?? defaults.coreLogLevel
        selectedProfileID = try container.decodeIfPresent(UUID.self, forKey: .selectedProfileID)
        autoConnect = try container.decodeIfPresent(Bool.self, forKey: .autoConnect) ?? defaults.autoConnect
        reconnectOnWake = try container.decodeIfPresent(Bool.self, forKey: .reconnectOnWake) ?? defaults.reconnectOnWake
        monitorHealth = try container.decodeIfPresent(Bool.self, forKey: .monitorHealth) ?? defaults.monitorHealth
        automaticFailover = try container.decodeIfPresent(Bool.self, forKey: .automaticFailover) ?? defaults.automaticFailover
        smartSelection = try container.decodeIfPresent(Bool.self, forKey: .smartSelection) ?? defaults.smartSelection
        favouriteProfileIDs = try container.decodeIfPresent([UUID].self, forKey: .favouriteProfileIDs) ?? []
    }
}

/// Profiles and settings on disk. Both files hold credentials, so they live in a 0700
/// directory with 0600 permissions.
struct LibraryStore: Sendable {
    let directory: URL

    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Slipway", isDirectory: true)
    }

    private var groupsURL: URL { directory.appendingPathComponent("profiles.json") }
    private var preferencesURL: URL { directory.appendingPathComponent("preferences.json") }
    private var performanceURL: URL { directory.appendingPathComponent("performance.json") }

    func loadGroups() -> [ProfileGroup] {
        var groups = (try? load([ProfileGroup].self, from: groupsURL)) ?? []
        if !groups.contains(where: \.isManual) { groups.insert(.manual(), at: 0) }
        return groups
    }

    func loadPreferences() -> Preferences {
        (try? load(Preferences.self, from: preferencesURL)) ?? Preferences()
    }

    func save(groups: [ProfileGroup]) throws { try save(groups, to: groupsURL) }
    func save(preferences: Preferences) throws { try save(preferences, to: preferencesURL) }
    func loadPerformance() -> [UUID: ServerPerformance] {
        (try? load([UUID: ServerPerformance].self, from: performanceURL)) ?? [:]
    }
    func save(performance: [UUID: ServerPerformance]) throws { try save(performance, to: performanceURL) }

    private func load<T: Decodable>(_ type: T.Type, from url: URL) throws -> T {
        try JSONDecoder().decode(type, from: Data(contentsOf: url))
    }

    private func save(_ value: some Encodable, to url: URL) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .deferredToDate
        try encoder.encode(value).write(to: url, options: [.atomic])
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
