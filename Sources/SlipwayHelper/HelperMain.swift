import Foundation
import OSLog
import SlipwayKit

private let logger = Logger(subsystem: "app.slipway.helper", category: "xpc")

struct HelperOptions {
    var ownerUID: uid_t?
    var clientRequirement: String?
    var cleanup = false

    init(arguments: [String]) {
        var iterator = arguments.dropFirst().makeIterator()
        while let argument = iterator.next() {
            switch argument {
            case "--owner-uid": ownerUID = iterator.next().flatMap { uid_t($0) }
            case "--client-requirement": clientRequirement = iterator.next()
            case "--cleanup": cleanup = true
            default: break
            }
        }
    }
}

final class HelperService: NSObject, SlipwayHelperXPC, Sendable {
    private let controller: TunnelController

    init(controller: TunnelController) {
        self.controller = controller
    }

    func handle(_ request: Data, reply: @escaping @Sendable (Data) -> Void) {
        let controller = controller
        Task {
            let response: HelperResponse
            if let decoded = try? JSONDecoder().decode(HelperRequest.self, from: request) {
                response = await controller.handle(decoded)
            } else {
                response = HelperResponse(status: await controller.status(), error: "The helper did not understand the request. Update Slipway.")
            }
            reply((try? JSONEncoder().encode(response)) ?? Data())
        }
    }
}

/// Answers every request with the reason the client was refused, so the app can say what
/// is wrong instead of seeing the connection drop. It exposes no state and performs no action.
final class RejectingService: NSObject, SlipwayHelperXPC, Sendable {
    private let reason: String

    init(reason: String) {
        self.reason = reason
    }

    func handle(_ request: Data, reply: @escaping @Sendable (Data) -> Void) {
        let response = HelperResponse(status: HelperStatus(), error: reason, clientRejected: true)
        reply((try? JSONEncoder().encode(response)) ?? Data())
    }
}

/// Accepts connections only from the user who installed the helper, running the exact
/// app the installer recorded (its designated code requirement).
final class ListenerDelegate: NSObject, NSXPCListenerDelegate, Sendable {
    private let service: HelperService
    private let ownerUID: uid_t
    private let requirement: String

    init(service: HelperService, ownerUID: uid_t, requirement: String) {
        self.service = service
        self.ownerUID = ownerUID
        self.requirement = requirement
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard connection.effectiveUserIdentifier == ownerUID else {
            logger.error("Rejected XPC client with uid \(connection.effectiveUserIdentifier)")
            return false
        }
        let path = PeerValidator.executablePath(of: connection.processIdentifier)
        connection.exportedInterface = NSXPCInterface(with: SlipwayHelperXPC.self)
        switch PeerValidator.validate(connection, requirement: requirement) {
        case .success:
            logger.info("Accepted client \(path, privacy: .public)")
            connection.exportedObject = service
        case .failure(let rejection):
            logger.error("Rejected client \(path, privacy: .public): \(rejection.reason, privacy: .public)")
            connection.exportedObject = RejectingService(reason: rejection.reason)
        }
        connection.resume()
        return true
    }
}

@main
enum HelperMain {
    static func main() async {
        let options = HelperOptions(arguments: CommandLine.arguments)
        guard getuid() == 0 else {
            FileHandle.standardError.write(Data("SlipwayHelper must run as root.\n".utf8))
            exit(1)
        }

        let controller = TunnelController()
        await controller.recover()

        if options.cleanup {
            await controller.shutdown()
            exit(0)
        }

        guard let ownerUID = options.ownerUID, let requirement = options.clientRequirement, !requirement.isEmpty else {
            logger.fault("Missing --owner-uid or --client-requirement")
            exit(78)
        }

        let terminate = DispatchSource.makeSignalSource(signal: SIGTERM, queue: DispatchQueue(label: "app.slipway.helper.signals"))
        signal(SIGTERM, SIG_IGN)
        // Explicitly @Sendable: otherwise Swift 6 infers main-actor isolation from `main()` and
        // traps when the handler runs on the signal queue.
        terminate.setEventHandler { @Sendable in
            Task {
                await controller.shutdown()
                exit(0)
            }
        }
        terminate.resume()

        let monitor = NetworkChangeMonitor { _ in
            Task { await controller.networkChanged() }
        }
        monitor.start()

        let delegate = ListenerDelegate(service: HelperService(controller: controller), ownerUID: ownerUID, requirement: requirement)
        let listener = NSXPCListener(machServiceName: HelperConstants.machServiceName)
        listener.delegate = delegate
        listener.resume()
        logger.info("Slipway helper ready")

        // NSXPCListener holds its delegate weakly. `withExtendedLifetime` around a loop that
        // never returns does not keep it alive in optimized builds, so park everything here.
        LongLived.objects = [listener, delegate, monitor, terminate as AnyObject]
        while true { sleep(.max) }
    }
}

private enum LongLived {
    nonisolated(unsafe) static var objects: [AnyObject] = []
}
