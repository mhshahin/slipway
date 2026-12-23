import Foundation
import SlipwayKit

enum HelperError: LocalizedError {
    case notInstalled
    case unreachable(String)
    case rejected(String)
    case clientRejected(String)

    var errorDescription: String? {
        switch self {
        case .notInstalled: "The Slipway helper is not installed."
        case .unreachable(let reason): "Could not reach the Slipway helper: \(reason)"
        case .rejected(let message): message
        case .clientRejected(let reason): "The helper refused this copy of Slipway: \(reason)"
        }
    }
}

/// Talks to the privileged helper over XPC. The connection is created lazily and
/// recreated after the helper restarts or is reinstalled.
final class HelperClient: @unchecked Sendable {
    private let lock = NSLock()
    private var connection: NSXPCConnection?

    var isInstalled: Bool { FileManager.default.fileExists(atPath: HelperConstants.launchdPlistPath) }

    func send(_ request: HelperRequest, timeout: Duration = .seconds(60)) async throws -> HelperStatus {
        try await exchange(request, timeout: timeout).status
    }

    func exchange(_ request: HelperRequest, timeout: Duration = .seconds(60)) async throws -> HelperResponse {
        guard isInstalled else { throw HelperError.notInstalled }
        let payload = try JSONEncoder().encode(request)

        let reply: Data = try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask { try await self.call(payload) }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw HelperError.unreachable("timed out")
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }

        let response = try JSONDecoder().decode(HelperResponse.self, from: reply)
        if response.clientRejected == true { throw HelperError.clientRejected(response.error ?? "unknown reason") }
        if let error = response.error { throw HelperError.rejected(error) }
        return response
    }

    private func call(_ payload: Data) async throws -> Data {
        let connection = currentConnection()
        let once = ResumeOnce<Data>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                once.attach(continuation)
                let proxy = connection.remoteObjectProxyWithErrorHandler { error in
                    once.resume(throwing: HelperError.unreachable(error.localizedDescription))
                }
                guard let helper = proxy as? SlipwayHelperXPC else {
                    once.resume(throwing: HelperError.unreachable("unexpected proxy"))
                    return
                }
                helper.handle(payload) { once.resume(returning: $0) }
            }
        } onCancel: {
            once.resume(throwing: CancellationError())
        }
    }

    func reset() {
        lock.withLock {
            connection?.invalidate()
            connection = nil
        }
    }

    private func currentConnection() -> NSXPCConnection {
        lock.withLock {
            if let connection { return connection }
            let connection = NSXPCConnection(machServiceName: HelperConstants.machServiceName, options: .privileged)
            connection.remoteObjectInterface = NSXPCInterface(with: SlipwayHelperXPC.self)
            connection.invalidationHandler = { [weak self] in self?.dropConnection() }
            connection.interruptionHandler = { [weak self] in self?.dropConnection() }
            connection.resume()
            self.connection = connection
            return connection
        }
    }

    private func dropConnection() {
        lock.withLock { connection = nil }
    }
}

/// Resumes a continuation exactly once, whether the reply, an XPC error or cancellation comes first.
private final class ResumeOnce<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    private var earlyResult: Result<T, Error>?
    private var finished = false

    func attach(_ continuation: CheckedContinuation<T, Error>) {
        let pending: Result<T, Error>? = lock.withLock {
            if let earlyResult { return earlyResult }
            self.continuation = continuation
            return nil
        }
        if let pending { continuation.resume(with: pending) }
    }

    func resume(returning value: T) { finish(.success(value)) }
    func resume(throwing error: Error) { finish(.failure(error)) }

    private func finish(_ result: Result<T, Error>) {
        let continuation: CheckedContinuation<T, Error>? = lock.withLock {
            guard !finished else { return nil }
            finished = true
            guard let continuation = self.continuation else {
                earlyResult = result
                return nil
            }
            self.continuation = nil
            return continuation
        }
        continuation?.resume(with: result)
    }
}
