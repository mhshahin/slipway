import Foundation
import SlipwayKit

enum HelperPaths {
    static let root = URL(fileURLWithPath: HelperConstants.installDirectory, isDirectory: true)
    /// Symlink to the active version inside `cores`.
    static let core = root.appendingPathComponent(HelperConstants.coreExecutableName)
    static let cores = root.appendingPathComponent("cores", isDirectory: true)
    static let assets = root.appendingPathComponent("assets", isDirectory: true)
    static let state = root.appendingPathComponent("state", isDirectory: true)
    static let stateFile = state.appendingPathComponent("state.json")
    static let downloads = root.appendingPathComponent("downloads", isDirectory: true)
}

/// What must survive a helper crash or reboot so the system can be put back in order.
struct PersistedState: Codable {
    var dnsBackup: DNSOverride.Backup?
    var pfToken: String?
    var killSwitchActive = false
    var allowLAN = false
    /// Optional so state saved by an older helper still decodes; missing means allowed.
    var allowInbound: Bool?
    var serverAddresses: [String] = []
    var corePID: Int32?
    /// A scoped default route Slipway added and must remove again.
    var scopedRoute: ScopedRoute?
    var cachedEndpoints: [String: CachedEndpoint]?

    static func load() -> PersistedState {
        guard let data = try? Data(contentsOf: HelperPaths.stateFile),
              let state = try? JSONDecoder().decode(PersistedState.self, from: data)
        else { return PersistedState() }
        return state
    }

    func save() throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: HelperPaths.state, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(self)
        try data.write(to: HelperPaths.stateFile, options: [.atomic])
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: HelperPaths.stateFile.path)
    }
}

struct CachedEndpoint: Codable, Sendable {
    var addresses: [String]
    var resolvedAt = Date()

    func isFresh(now: Date = Date()) -> Bool {
        let age = now.timeIntervalSince(resolvedAt)
        return age >= 0 && age < 86_400 && !addresses.isEmpty && addresses.allSatisfy(NetworkAddress.isIPv4)
    }
}

/// `route add -ifscope <interface> default <router>`. Xray binds its own sockets to the
/// physical interface; when that interface is the primary one macOS keeps no scoped default
/// route for it, so a bound socket matches the tunnel's unscoped 0/1 and 128/1 routes and
/// fails with "network is unreachable". The scoped route gives bound sockets a way out.
struct ScopedRoute: Codable, Equatable {
    var interface: String
    var router: String

    /// Returns the route if Slipway added it; nil when it already existed or could not be added.
    static func add(
        interface: String, router: String,
        run: TunnelNetwork.Runner = { try await Command.run($0, $1, check: false) }
    ) async -> ScopedRoute? {
        guard PrimaryInterface.isPhysical(interface), NetworkAddress.isIPv4(router) else { return nil }
        let output = try? await run("/sbin/route", ["-n", "add", "-ifscope", interface, "default", router])
        guard let output, RouteCommand.didSucceed(output) else { return nil }
        return ScopedRoute(interface: interface, router: router)
    }

    func remove(run: TunnelNetwork.Runner = { try await Command.run($0, $1, check: false) }) async {
        guard PrimaryInterface.isPhysical(interface), NetworkAddress.isIPv4(router) else { return }
        guard let current = try? await run("/sbin/route", ["-n", "get", "-ifscope", interface, "default"]),
              RouteCommand.field("interface", in: current.stdout) == interface,
              RouteCommand.field("gateway", in: current.stdout) == router else { return }
        _ = try? await run("/sbin/route", ["-n", "delete", "-ifscope", interface, "default", router])
    }
}

enum RouteCommand {
    static func field(_ name: String, in output: String) -> String? {
        output.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            let fields = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            return fields.count == 2 && fields[0] == name ? fields[1] : nil
        }.first
    }

    /// Darwin's route tool can print a routing-socket failure and still exit with zero.
    static func didSucceed(_ output: CommandOutput) -> Bool {
        output.status == 0 && output.stderr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !output.stdout.contains(": File exists")
            && !output.stdout.contains(": not in table")
            && !output.stdout.contains(": Network is unreachable")
    }
}
