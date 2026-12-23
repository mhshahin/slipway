import Foundation

struct CommandError: LocalizedError {
    let command: String
    let status: Int32
    let output: String

    var errorDescription: String? {
        let detail = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(command) failed (\(status))" + (detail.isEmpty ? "" : ": \(detail)")
    }
}

struct CommandOutput: Sendable {
    let status: Int32
    let stdout: String
    let stderr: String

    var combined: String { stdout + stderr }
}

/// Runs system tools without a shell, so arguments are never interpreted.
enum Command {
    @discardableResult
    static func run(_ path: String, _ arguments: [String], input: Data? = nil, check: Bool = true) async throws -> CommandOutput {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "C"]

        let stdout = Pipe()
        let stderr = Pipe()
        let stdin = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        process.standardInput = input == nil ? FileHandle.nullDevice : stdin

        let outBuffer = LockedData()
        let errBuffer = LockedData()
        stdout.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { outBuffer.append(data) }
        }
        stderr.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { errBuffer.append(data) }
        }

        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do {
                try process.run()
                if let input {
                    stdin.fileHandleForWriting.write(input)
                    try? stdin.fileHandleForWriting.close()
                }
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }

        stdout.fileHandleForReading.readabilityHandler = nil
        stderr.fileHandleForReading.readabilityHandler = nil
        outBuffer.append(stdout.fileHandleForReading.readDataToEndOfFile())
        errBuffer.append(stderr.fileHandleForReading.readDataToEndOfFile())

        let output = CommandOutput(status: status, stdout: outBuffer.string, stderr: errBuffer.string)
        if check, status != 0 {
            throw CommandError(command: ([URL(fileURLWithPath: path).lastPathComponent] + arguments.prefix(3)).joined(separator: " "), status: status, output: output.combined)
        }
        return output
    }
}

final class LockedData: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        lock.withLock { data.append(chunk) }
    }

    var string: String { lock.withLock { String(decoding: data, as: UTF8.self) } }
}

/// Keeps the last lines of the core's output in memory instead of writing a log file as root.
final class LogRing: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    private var partial = ""
    private let capacity: Int

    init(capacity: Int = 200) { self.capacity = capacity }

    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        lock.withLock {
            partial += String(decoding: chunk, as: UTF8.self)
            var parts = partial.components(separatedBy: "\n")
            partial = parts.removeLast()
            lines.append(contentsOf: parts.filter { !$0.isEmpty })
            if lines.count > capacity { lines.removeFirst(lines.count - capacity) }
        }
    }

    func tail(_ count: Int) -> [String] { lock.withLock { Array(lines.suffix(count)) } }

    func clear() { lock.withLock { lines.removeAll(); partial = "" } }
}
