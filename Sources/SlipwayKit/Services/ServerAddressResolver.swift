import Foundation
import Network

/// Resolves proxy server hostnames for delay tests.
///
/// The system resolver alone was unreliable here: while connected it answers through the
/// active proxy (so one slow server made every other server look like a DNS failure), and
/// when disconnected it uses the ISP's lossy UDP DNS. This races the system resolver
/// against DNS-over-HTTPS sent straight out of the physical interface, and falls back to
/// the last addresses that worked.
public enum ServerAddressResolver {
    public struct Resolver: Sendable, Hashable {
        public let address: String
        public let serverName: String
    }

    public static let resolvers: [Resolver] = [
        Resolver(address: "8.8.8.8", serverName: "dns.google"),
        Resolver(address: "1.1.1.1", serverName: "cloudflare-dns.com"),
        // Quad9 is left out: it requires HTTP/2, and these lookups speak HTTP/1.0.
        Resolver(address: "94.140.14.140", serverName: "unfiltered.adguard-dns.com"),
        Resolver(address: "208.67.222.222", serverName: "doh.opendns.com"),
        Resolver(address: "1.0.0.1", serverName: "cloudflare-dns.com"),
    ]

    /// Every host's IPv4 addresses; hosts that could not be resolved map to `[]`.
    public static func resolve(
        _ hosts: Set<String>, bindInterface: String?, timeout: Duration = .seconds(6)
    ) async -> [String: [String]] {
        let interface = await bindInterface.asyncFlatMap { await PhysicalInterface.find(named: $0) }
        let results = await withTaskGroup(of: (String, [String]).self) { group in
            for host in hosts {
                group.addTask { (host, await resolve(host, interface: interface, avoidTunnel: bindInterface != nil, timeout: timeout)) }
            }
            return await group.reduce(into: [String: [String]]()) { $0[$1.0] = $1.1 }
        }
        return results
    }

    /// One direct DNS-over-HTTPS lookup, for diagnostics.
    public static func directLookup(_ host: String, via resolver: Resolver, bindInterface: String?) async throws -> [String] {
        let interface = await bindInterface.asyncFlatMap { await PhysicalInterface.find(named: $0) }
        return try await DoHQuery.lookup(host, via: resolver, interface: interface, avoidTunnel: bindInterface != nil)
    }

    static func resolve(_ host: String, interface: NWInterface?, avoidTunnel: Bool, timeout: Duration) async -> [String] {
        if NetworkAddress.isIPv4(host) { return [host] }
        guard !NetworkAddress.isIPv6(host) else { return [] }

        var lookups: [@Sendable () async -> [String]] = [
            { (try? await HostResolver.resolveIPv4(host, timeout: timeout)) ?? [] },
        ]
        // Staggered so a healthy first resolver answers before the rest are asked.
        for (index, resolver) in resolvers.enumerated() {
            lookups.append {
                try? await Task.sleep(for: .milliseconds(300 * index))
                guard !Task.isCancelled else { return [] }
                return (try? await DoHQuery.lookup(host, via: resolver, interface: interface, avoidTunnel: avoidTunnel)) ?? []
            }
        }
        if avoidTunnel {
            // The ISP may block resolvers outside the tunnel; also ask through the default route.
            for (index, resolver) in resolvers.prefix(2).enumerated() {
                lookups.append {
                    try? await Task.sleep(for: .milliseconds(800 + 300 * index))
                    guard !Task.isCancelled else { return [] }
                    return (try? await DoHQuery.lookup(host, via: resolver, interface: nil, avoidTunnel: false)) ?? []
                }
            }
        }
        let answer = await firstAnswer(of: lookups, timeout: timeout)
        if !answer.isEmpty {
            await AddressCache.shared.store(answer, for: host)
            return answer
        }
        return await AddressCache.shared.addresses(for: host)
    }

    /// The first non-empty result, or `[]` when all fail or the deadline passes.
    private static func firstAnswer(of lookups: [@Sendable () async -> [String]], timeout: Duration) async -> [String] {
        await withTaskGroup(of: [String]?.self) { group in
            for lookup in lookups { group.addTask { await lookup() } }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            var failures = 0
            while let result = await group.next() {
                // nil is the deadline; every lookup failing also ends the race.
                guard let result else { break }
                if !result.isEmpty { group.cancelAll(); return result }
                failures += 1
                if failures == lookups.count { break }
            }
            group.cancelAll()
            return []
        }
    }
}

/// Last addresses that resolved, used when every live lookup fails. Kept on disk so the
/// first test after launch has a fallback too.
actor AddressCache {
    static let shared = AddressCache()
    private struct Entry: Codable { var addresses: [String]; var date: Date }
    private static let maxAge: TimeInterval = 14 * 24 * 3600
    private var entries: [String: Entry]?

    private static var fileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Slipway", isDirectory: true)
            .appendingPathComponent("resolved-hosts.json")
    }

    private func load() -> [String: Entry] {
        if let entries { return entries }
        let loaded = (try? JSONDecoder().decode([String: Entry].self, from: Data(contentsOf: Self.fileURL))) ?? [:]
        entries = loaded
        return loaded
    }

    func store(_ addresses: [String], for host: String) {
        var all = load().filter { Date().timeIntervalSince($0.value.date) < Self.maxAge }
        all[host] = Entry(addresses: addresses, date: Date())
        entries = all
        let url = Self.fileURL
        guard let data = try? JSONEncoder().encode(all) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func addresses(for host: String) -> [String] {
        guard let entry = load()[host], Date().timeIntervalSince(entry.date) < Self.maxAge else { return [] }
        return entry.addresses
    }
}

enum PhysicalInterface {
    /// The `NWInterface` for a BSD name such as `en0`, so connections can be pinned to it.
    static func find(named name: String) async -> NWInterface? {
        await withCheckedContinuation { continuation in
            let monitor = NWPathMonitor()
            let gate = ResumeGate()
            monitor.pathUpdateHandler = { path in
                guard gate.claim() else { return }
                monitor.cancel()
                continuation.resume(returning: path.availableInterfaces.first { $0.name == name })
            }
            monitor.start(queue: .global(qos: .userInitiated))
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                guard gate.claim() else { return }
                monitor.cancel()
                continuation.resume(returning: nil)
            }
        }
    }
}

private extension Optional {
    func asyncFlatMap<T>(_ transform: (Wrapped) async -> T?) async -> T? {
        guard let self else { return nil }
        return await transform(self)
    }
}
