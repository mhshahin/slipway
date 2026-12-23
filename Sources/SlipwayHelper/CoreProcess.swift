import Darwin
import Foundation
import SlipwayKit

/// A running Xray instance. The config is passed on stdin so credentials never touch disk.
final class CoreProcess: @unchecked Sendable {
    let log = LogRing(capacity: 2000)
    private let process = Process()
    private let stdin = Pipe()

    var pid: Int32 { process.processIdentifier }
    var isRunning: Bool { process.isRunning }

    init(config: JSONValue, onExit: @escaping @Sendable (Int32) -> Void) throws {
        process.executableURL = HelperPaths.core
        process.arguments = ["run", "-config", "stdin:"]
        process.environment = ["XRAY_LOCATION_ASSET": HelperPaths.assets.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        process.currentDirectoryURL = HelperPaths.root
        process.qualityOfService = .userInitiated

        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        process.standardInput = stdin
        let log = self.log
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { log.append(data) }
        }
        process.terminationHandler = { onExit($0.terminationStatus) }

        let data = try config.encoded()
        try process.run()
        stdin.fileHandleForWriting.write(data)
        try? stdin.fileHandleForWriting.close()
    }

    func terminate() async {
        guard process.isRunning else { return }
        process.terminate()
        for _ in 0..<30 where process.isRunning {
            try? await Task.sleep(for: .milliseconds(100))
        }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }

    var physicalFootprint: UInt64? {
        Self.physicalFootprint(of: pid)
    }

    static func physicalFootprint(of pid: Int32) -> UInt64? {
        var info = rusage_info_v2()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
        }
        return result == 0 ? info.ri_phys_footprint : nil
    }

    /// Stops an Xray left behind by a crashed helper, but only if the PID still belongs to our binary.
    static func killOrphan(pid: Int32) {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return }
        let path = String(nullTerminated: buffer)
        if path == HelperPaths.core.path || path.hasPrefix(HelperPaths.cores.path + "/") { kill(pid, SIGKILL) }
    }
}

enum CoreBinary {
    static func version(at url: URL = HelperPaths.core) async -> String? {
        guard let output = try? await Command.run(url.path, ["version"], check: false), output.status == 0 else { return nil }
        return CoreRelease.version(fromVersionOutput: output.stdout)
    }
}
