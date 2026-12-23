import Foundation

public enum CoreLocator {
    /// `XRAY_BIN` wins when set; otherwise the helper's copy, because in-app core switches land there.
    public static var executable: URL? {
        let candidates = (ProcessInfo.processInfo.environment["XRAY_BIN"].map { [URL(fileURLWithPath: $0)] } ?? []) + [
            URL(fileURLWithPath: HelperConstants.installDirectory).appendingPathComponent(HelperConstants.coreExecutableName),
            Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/\(HelperConstants.coreExecutableName)"),
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }
}

/// Measures the real delay of many profiles at once: one unprivileged Xray exposes a SOCKS
/// port per profile, and an HTTPS request is timed through each of them.
public struct LatencyProber: Sendable {
    public enum Measurement: Sendable {
        /// Time to complete one HTTPS request: the delay you feel when opening a page.
        case latency
        /// Download rate of a few megabytes. Some networks throttle bulk data on certain
        /// protocols while small requests still pass, which latency alone can't show.
        case downloadSpeed
    }

    public var batchSize = 48
    public var concurrency = 8
    public var measurement = Measurement.latency

    public init(measurement: Measurement = .latency) {
        self.measurement = measurement
        if measurement == .downloadSpeed { concurrency = 2 }
    }

    /// - Parameters:
    ///   - bindInterface: when connected, the probe binds to the physical interface so results
    ///     aren't measured through the active tunnel.
    ///   - allowAddresses: lets the helper open the kill switch for these server IPs.
    public func run(
        _ profiles: [ServerProfile],
        bindInterface: String?,
        allowAddresses: @escaping @Sendable ([String]) async -> Void,
        report: @escaping @Sendable (UUID, LatencyResult) async -> Void
    ) async {
        guard let core = CoreLocator.executable else {
            for profile in profiles { await report(profile.id, LatencyResult(value: .failed("No core"))) }
            return
        }

        for start in stride(from: 0, to: profiles.count, by: batchSize) {
            guard !Task.isCancelled else { return }
            let batch = Array(profiles[start..<min(start + batchSize, profiles.count)])
            await runBatch(batch, core: core, bindInterface: bindInterface, allowAddresses: allowAddresses, report: report)
        }
    }

    private func runBatch(
        _ profiles: [ServerProfile],
        core: URL,
        bindInterface: String?,
        allowAddresses: @Sendable ([String]) async -> Void,
        report: @escaping @Sendable (UUID, LatencyResult) async -> Void
    ) async {
        let hosts = Set(profiles.map(\.host))
        if bindInterface != nil, hosts.contains(where: { !NetworkAddress.isIP($0) }) {
            // Lets the direct DNS-over-HTTPS lookups through the kill switch.
            await allowAddresses(ServerAddressResolver.resolvers.map(\.address))
        }
        let resolved = await ServerAddressResolver.resolve(hosts, bindInterface: bindInterface)

        var targets: [XrayConfigBuilder.ProbeTarget] = []
        for profile in profiles {
            guard resolved[profile.host]?.isEmpty == false else {
                await report(profile.id, LatencyResult(value: .failed("DNS")))
                continue
            }
            guard let port = try? LocalPorts.free() else { continue }
            targets.append(.init(profile: profile, port: port))
        }
        guard !targets.isEmpty else { return }
        await allowAddresses(Array(Set(resolved.values.flatMap(\.self))))

        // One outbound the selected Xray refuses (for example plaintext VLESS on recent versions)
        // stops the whole config from loading, so test first and drop offenders one by one.
        var config: JSONValue
        while true {
            do {
                config = try XrayConfigBuilder.probeConfig(targets: targets, resolvedHosts: resolved, bindInterface: bindInterface)
            } catch {
                for target in targets { await report(target.profile.id, LatencyResult(value: .failed("Invalid"))) }
                return
            }
            guard let failure = await Self.configError(core: core, config: config) else { break }
            guard let index = Self.failingOutbound(in: failure), targets.indices.contains(index) else {
                for target in targets { await report(target.profile.id, LatencyResult(value: .failed("Refused"))) }
                return
            }
            let reason = failure.contains("prohibited") ? "Needs Xray 26.3" : "Refused"
            await report(targets[index].profile.id, LatencyResult(value: .failed(reason)))
            targets.remove(at: index)
            if targets.isEmpty { return }
        }

        let process: Process
        do {
            process = try Self.launch(core: core, config: config)
        } catch {
            for target in targets { await report(target.profile.id, LatencyResult(value: .failed("No core"))) }
            return
        }
        defer { process.terminate() }

        for _ in 0..<40 where process.isRunning {
            if targets.allSatisfy({ LocalPorts.isAcceptingConnections($0.port) }) { break }
            try? await Task.sleep(for: .milliseconds(100))
        }

        await withTaskGroup(of: Void.self) { group in
            var pending = targets.makeIterator()
            func next() -> Bool {
                guard let target = pending.next() else { return false }
                group.addTask {
                    let result = switch measurement {
                    case .latency: await HTTPProbe.latency(throughSOCKSPort: target.port)
                    case .downloadSpeed: await HTTPProbe.downloadSpeed(throughSOCKSPort: target.port)
                    }
                    await report(target.profile.id, result)
                }
                return true
            }
            for _ in 0..<concurrency where next() {}
            while await group.next() != nil {
                if Task.isCancelled { group.cancelAll(); break }
                _ = next()
            }
        }
    }

    /// Xray's error text when it rejects `config`, nil when the config loads.
    static func configError(core: URL, config: JSONValue) async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = core
                process.arguments = ["run", "-test", "-config", "stdin:"]
                let input = Pipe()
                let output = Pipe()
                process.standardInput = input
                process.standardOutput = output
                process.standardError = output
                do {
                    try process.run()
                    input.fileHandleForWriting.write(try config.encoded())
                    try input.fileHandleForWriting.close()
                } catch {
                    continuation.resume(returning: error.localizedDescription)
                    return
                }
                let log = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                process.waitUntilExit()
                continuation.resume(returning: process.terminationStatus == 0 ? nil : log)
            }
        }
    }

    /// `… failed to build outbound config with tag out-4 > …` → 4.
    static func failingOutbound(in log: String) -> Int? {
        guard let range = log.range(of: "with tag out-[0-9]+", options: .regularExpression) else { return nil }
        return Int(log[range].dropFirst("with tag out-".count))
    }

    private static func launch(core: URL, config: JSONValue) throws -> Process {
        let process = Process()
        process.executableURL = core
        process.arguments = ["run", "-config", "stdin:"]
        process.environment = ["PATH": "/usr/bin:/bin"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let stdin = Pipe()
        process.standardInput = stdin
        try process.run()
        stdin.fileHandleForWriting.write(try config.encoded())
        try? stdin.fileHandleForWriting.close()
        return process
    }
}
