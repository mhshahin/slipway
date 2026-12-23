import Foundation
import SlipwayKit

/// Points every network service at the tunnel's DNS address and restores the previous
/// servers afterwards. The previous values are persisted first, so a crash or power loss
/// is repaired the next time the helper starts.
struct DNSOverride {
    typealias Backup = [String: [String]]

    private static let networksetup = "/usr/sbin/networksetup"

    /// Records the current servers of services not already in `existing`. Our own override
    /// must never end up in the backup, hence the merge.
    func snapshot(merging existing: Backup?) async throws -> Backup {
        var backup = existing ?? [:]
        for service in try await networkServices() where backup[service] == nil {
            backup[service] = try await currentServers(for: service)
        }
        return backup
    }

    func apply(server: String) async throws {
        for service in try await networkServices() {
            try await Command.run(Self.networksetup, ["-setdnsservers", service, server])
        }
        await flushCaches()
    }

    func restore(_ backup: Backup) async {
        let services = Set((try? await networkServices()) ?? [])
        for (service, servers) in backup where services.contains(service) {
            let arguments = servers.isEmpty ? ["Empty"] : servers
            _ = try? await Command.run(Self.networksetup, ["-setdnsservers", service] + arguments, check: false)
        }
        await flushCaches()
    }

    private func networkServices() async throws -> [String] {
        let output = try await Command.run(Self.networksetup, ["-listallnetworkservices"])
        return output.stdout
            .split(whereSeparator: \.isNewline)
            .dropFirst()
            .map(String.init)
            .filter { !$0.hasPrefix("*") && !$0.isEmpty }
    }

    private func currentServers(for service: String) async throws -> [String] {
        let output = try await Command.run(Self.networksetup, ["-getdnsservers", service], check: false)
        return output.stdout
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter(NetworkAddress.isIP)
    }

    private func flushCaches() async {
        _ = try? await Command.run("/usr/bin/dscacheutil", ["-flushcache"], check: false)
        _ = try? await Command.run("/usr/bin/killall", ["-HUP", "mDNSResponder"], check: false)
    }
}
