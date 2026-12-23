import Foundation

public enum HelperConstants {
    public static let machServiceName = "app.slipway.helper"
    public static let installDirectory = "/Library/PrivilegedHelperTools/app.slipway.helper"
    public static let launchdPlistPath = "/Library/LaunchDaemons/app.slipway.helper.plist"
    public static let helperExecutableName = "SlipwayHelper"
    public static let coreExecutableName = "xray"
    /// Bumped whenever the request or status shapes change, so the app can ask for a reinstall.
    public static let protocolVersion = 9
}

public enum ConnectionMode: String, Codable, CaseIterable, Sendable {
    case fullVPN, proxy

    public var title: String {
        switch self {
        case .fullVPN: "Full VPN"
        case .proxy: "Proxy mode"
        }
    }
}

/// Everything the helper needs to bring a tunnel up. The helper renders the Xray config
/// from this itself; raw Xray JSON never crosses the privilege boundary.
public struct TunnelSpec: Codable, Hashable, Sendable {
    public var profile: ServerProfile
    public var routing: RoutingPolicy
    public var dns: DNSPolicy
    public var killSwitch: Bool
    public var allowLAN: Bool
    /// Whether devices on the local network may connect to this Mac while the tunnel is up.
    /// Optional so specs from older apps decode; missing means allowed.
    public var inboundAccess: Bool?
    public var allowInbound: Bool { inboundAccess ?? true }
    public var localProxy: LocalProxySettings
    public var logLevel: CoreLogLevel
    public var automation: ConnectionAutomation?
    public var mode: ConnectionMode?
    public var connectionMode: ConnectionMode { mode ?? .fullVPN }
    public var usesTunnel: Bool { connectionMode == .fullVPN }
    public var effectiveLocalProxy: LocalProxySettings { usesTunnel ? localProxy : localProxy.loopbackOnly }

    public init(
        profile: ServerProfile, routing: RoutingPolicy, dns: DNSPolicy, killSwitch: Bool, allowLAN: Bool,
        allowInbound: Bool = true,
        localProxy: LocalProxySettings = LocalProxySettings(enabled: false), logLevel: CoreLogLevel = .warning,
        automation: ConnectionAutomation? = nil, mode: ConnectionMode = .fullVPN
    ) {
        self.profile = profile
        self.routing = routing
        self.dns = dns
        self.killSwitch = killSwitch
        self.allowLAN = allowLAN
        self.inboundAccess = allowInbound
        self.localProxy = localProxy
        self.logLevel = logLevel
        self.automation = automation
        self.mode = mode
    }

    /// Whether the selected Xray accepts the server is left to Xray itself, because that
    /// depends on the version the user picked.
    public func validate() throws {
        try profile.validate()
        try routing.validate()
        try dns.validate()
        try effectiveLocalProxy.validate()
        try automation?.validate()
    }
}

public enum CoreLogLevel: String, Codable, CaseIterable, Sendable {
    case warning, info, debug
}

public enum TunnelPhase: String, Codable, Sendable {
    case disconnected
    case connecting
    case connected
    /// The core stopped unexpectedly and is being restarted.
    case reconnecting
    /// The kill switch is holding traffic and no tunnel is running.
    case blocked
}

public struct GeoAssetInfo: Codable, Hashable, Sendable {
    public var name: String
    public var size: Int64
    public var modifiedAt: Date
    public var kind: GeoFileSource.Kind?
    /// Where an added file comes from; nil for the built-in pair.
    public var source: GeoFileSource?

    public init(name: String, size: Int64, modifiedAt: Date, kind: GeoFileSource.Kind? = nil, source: GeoFileSource? = nil) {
        self.name = name
        self.size = size
        self.modifiedAt = modifiedAt
        self.kind = kind
        self.source = source
    }

    public var isBuiltIn: Bool { source == nil }
}

public struct HelperStatus: Codable, Hashable, Sendable {
    public var protocolVersion: Int
    public var phase: TunnelPhase
    public var profileID: UUID?
    public var tunInterface: String?
    public var serverAddresses: [String]
    public var metricsPort: Int?
    public var probePort: Int?
    public var killSwitchEngaged: Bool
    public var connectedSince: Date?
    public var coreMemoryBytes: UInt64?
    public var lastError: String?
    public var geoAssets: [GeoAssetInfo]
    public var coreVersion: String?
    /// Installed Xray versions, newest first.
    public var installedCores: [String]?
    public var recentLog: [String]
    public var health: TunnelHealth?
    public var healthEvents: [TunnelHealth]?
    public var mode: ConnectionMode?

    public init(
        protocolVersion: Int = HelperConstants.protocolVersion, phase: TunnelPhase = .disconnected, profileID: UUID? = nil,
        tunInterface: String? = nil, serverAddresses: [String] = [], metricsPort: Int? = nil, probePort: Int? = nil,
        killSwitchEngaged: Bool = false, connectedSince: Date? = nil, coreMemoryBytes: UInt64? = nil,
        lastError: String? = nil, geoAssets: [GeoAssetInfo] = [], coreVersion: String? = nil, installedCores: [String]? = nil,
        recentLog: [String] = [], health: TunnelHealth? = nil, healthEvents: [TunnelHealth]? = nil,
        mode: ConnectionMode? = nil
    ) {
        self.protocolVersion = protocolVersion
        self.phase = phase
        self.profileID = profileID
        self.tunInterface = tunInterface
        self.serverAddresses = serverAddresses
        self.metricsPort = metricsPort
        self.probePort = probePort
        self.killSwitchEngaged = killSwitchEngaged
        self.connectedSince = connectedSince
        self.coreMemoryBytes = coreMemoryBytes
        self.lastError = lastError
        self.geoAssets = geoAssets
        self.coreVersion = coreVersion
        self.installedCores = installedCores
        self.recentLog = recentLog
        self.health = health
        self.healthEvents = healthEvents
        self.mode = mode
    }
}

public enum HelperRequest: Codable, Sendable {
    case status
    case connect(TunnelSpec)
    case disconnect
    case reconnect
    case configureAutomation(ConnectionAutomation)
    /// Lets the app's latency probe reach these server IPs while the kill switch is on.
    case allowProbeAddresses([String])
    /// Turns access from the local network on or off without reconnecting.
    case setInboundAccess(Bool)
    /// The helper downloads and verifies the geo files itself from a fixed source.
    case updateGeoAssets
    /// Switches to this Xray release (`v26.11.9`), downloading it from XTLS/Xray-core first if needed.
    case useCore(tag: String)
    case removeCore(version: String)
    case addGeoFile(GeoFileSource)
    case removeGeoFile(name: String)
    /// A plain-text report of the firewall, routes, DNS and core log for troubleshooting.
    case diagnostics
}

public struct HelperResponse: Codable, Sendable {
    public var status: HelperStatus
    public var error: String?
    /// The helper refused this copy of the app; `error` says why.
    public var clientRejected: Bool?
    public var diagnostics: String?

    public init(status: HelperStatus, error: String? = nil, clientRejected: Bool? = nil, diagnostics: String? = nil) {
        self.status = status
        self.error = error
        self.clientRejected = clientRejected
        self.diagnostics = diagnostics
    }
}

/// The XPC surface. Requests and replies are JSON so both sides share one Codable schema.
@objc public protocol SlipwayHelperXPC {
    func handle(_ request: Data, reply: @escaping @Sendable (Data) -> Void)
}

public enum CoreRelease {
    public static let releasesAPI = URL(string: "https://api.github.com/repos/XTLS/Xray-core/releases?per_page=30")!
    public static let maximumInstalled = 5

    public static let latestReleaseAPI = URL(string: "https://api.github.com/repos/XTLS/Xray-core/releases/latest")!

    public static var assetName: String {
        #if arch(arm64)
        "Xray-macos-arm64-v8a.zip"
        #else
        "Xray-macos-64.zip"
        #endif
    }

    /// Newest first.
    public static func sortedDescending(_ versions: [String]) -> [String] {
        versions.sorted { $0.compare($1, options: .numeric) == .orderedDescending }
    }

    public static func isValidTag(_ tag: String) -> Bool {
        tag.range(of: "^v[0-9]{1,3}\\.[0-9]{1,3}\\.[0-9]{1,4}$", options: .regularExpression) != nil
    }

    public static func downloadURL(tag: String, file: String) -> URL? {
        guard isValidTag(tag) else { return nil }
        return URL(string: "https://github.com/XTLS/Xray-core/releases/download/\(tag)/\(file)")
    }

    /// Reads the `SHA2-256= <hex>` line from an Xray `.dgst` file.
    public static func sha256(fromDigestFile text: String) -> String? {
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, parts[0].uppercased() == "SHA2-256" || parts[0].uppercased() == "SHA256",
               parts[1].range(of: "^[0-9a-fA-F]{64}$", options: .regularExpression) != nil {
                return parts[1].lowercased()
            }
        }
        return nil
    }

    /// `Xray 26.3.27 (Xray, Penetrates Everything.) …` → `26.3.27`.
    public static func version(fromVersionOutput output: String) -> String? {
        let words = output.split(separator: " ")
        guard words.count >= 2, words[0] == "Xray" else { return nil }
        let version = String(words[1])
        return version.range(of: "^[0-9]+\\.[0-9]+\\.[0-9]+$", options: .regularExpression) != nil ? version : nil
    }
}

public enum GeoAssets {
    public static let names = ["geoip.dat", "geosite.dat"]
    public static let releaseBaseURL = URL(string: "https://github.com/Chocolate4U/Iran-v2ray-rules/releases/latest/download/")!
    public static let maximumSize: Int64 = 96 * 1024 * 1024

    /// Reads the hash from a `<hex>  geoip.dat` checksum file.
    public static func sha256(fromChecksumFile text: String) -> String? {
        guard let first = text.split(whereSeparator: { $0 == " " || $0.isNewline }).first,
              first.range(of: "^[0-9a-fA-F]{64}$", options: .regularExpression) != nil
        else { return nil }
        return first.lowercased()
    }
}
