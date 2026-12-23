import Foundation
import SlipwayKit

/// Thin wrapper over `pfctl`. pf is enabled with a reference token (`-E`/`-X`) so other
/// software that uses pf keeps working after the kill switch is released.
struct PacketFilter {
    private static let pfctl = "/sbin/pfctl"

    func ensureAnchorIsEvaluated() async throws {
        let rules = try await Command.run(Self.pfctl, ["-s", "rules"], check: false)
        if !rules.stdout.contains("anchor \"com.apple/*\"") {
            try await Command.run(Self.pfctl, ["-f", "/etc/pf.conf"])
        }
    }

    /// Returns the token that keeps pf enabled on our behalf.
    func enable() async throws -> String {
        let output = try await Command.run(Self.pfctl, ["-E"])
        for line in output.combined.split(whereSeparator: \.isNewline) where line.contains("Token") {
            if let token = line.split(separator: ":").last?.trimmingCharacters(in: .whitespaces), !token.isEmpty, token.allSatisfy(\.isNumber) {
                return token
            }
        }
        throw CommandError(command: "pfctl -E", status: 0, output: "no token returned")
    }

    func release(token: String) async {
        guard token.allSatisfy(\.isNumber) else { return }
        _ = try? await Command.run(Self.pfctl, ["-X", token], check: false)
    }

    func load(
        _ mode: PacketFilterRules.Mode, killSwitch: Bool, allowLAN: Bool, allowInbound: Bool, allowedAddresses: [String],
        exposedPorts: [Int] = []
    ) async throws {
        let rules = try PacketFilterRules.render(
            mode: mode, killSwitch: killSwitch, allowLAN: allowLAN, allowInbound: allowInbound,
            allowedAddresses: allowedAddresses, exposedPorts: exposedPorts
        )
        try await Command.run(Self.pfctl, ["-a", PacketFilterRules.anchor, "-f", "-"], input: Data(rules.utf8))
    }

    func replaceAllowedAddresses(_ addresses: [String]) async throws {
        let valid = addresses.filter(NetworkAddress.isIP)
        try await Command.run(Self.pfctl, ["-a", PacketFilterRules.anchor, "-t", PacketFilterRules.allowTable, "-T", "replace"] + valid)
    }

    func flush() async {
        _ = try? await Command.run(Self.pfctl, ["-a", PacketFilterRules.anchor, "-F", "all"], check: false)
    }

    func hasRulesLoaded() async -> Bool {
        let output = try? await Command.run(Self.pfctl, ["-a", PacketFilterRules.anchor, "-s", "rules"], check: false)
        return output?.stdout.contains("block drop out quick all") ?? false
    }
}
