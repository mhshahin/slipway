import Foundation

/// Installs or removes the root helper with the standard administrator prompt.
/// The scripts ship inside the app bundle and copy the helper, Xray and the geo files
/// into a root-owned directory, so nothing root runs can be swapped by a user process.
enum HelperInstaller {
    enum InstallerError: LocalizedError {
        case notBundled
        case cancelled
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .notBundled: "Run Slipway from its app bundle (build it with scripts/build-app.sh) to install the helper."
            case .cancelled: "Installation was cancelled."
            case .failed(let output): "The helper could not be installed: \(output)"
            }
        }
    }

    static func install() async throws {
        try await runScript(named: "install-helper", arguments: [Bundle.main.bundlePath, String(getuid())])
    }

    static func uninstall() async throws {
        try await runScript(named: "uninstall-helper", arguments: [])
    }

    private static func runScript(named name: String, arguments: [String]) async throws {
        guard Bundle.main.bundleURL.pathExtension == "app",
              let script = Bundle.main.url(forResource: name, withExtension: "sh")
        else { throw InstallerError.notBundled }

        let command = (["/bin/bash", script.path] + arguments).map(shellQuoted).joined(separator: " ")
        let appleScript = "do shell script \(appleScriptLiteral(command)) with administrator privileges "
            + "with prompt \(appleScriptLiteral("Slipway needs your password to set up its network helper."))"

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", appleScript]
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice

        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }
        guard status == 0 else {
            let output = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            if output.contains("-128") { throw InstallerError.cancelled }
            throw InstallerError.failed(output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    private static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func appleScriptLiteral(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
