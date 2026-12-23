import Foundation
import Network

/// One DNS-over-HTTPS A-record lookup over a fresh TLS connection to a resolver's IP.
/// HTTP/1.0 keeps the response simple: no chunking, body ends when the server closes.
enum DoHQuery {
    static func lookup(
        _ host: String, via resolver: ServerAddressResolver.Resolver, interface: NWInterface?, avoidTunnel: Bool,
        timeout: Duration = .seconds(5)
    ) async throws -> [String] {
        let id = UInt16.random(in: 0...UInt16.max)
        let query = try DNSMessage.query(host, id: id)
        let encoded = query.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let request = "GET /dns-query?dns=\(encoded) HTTP/1.0\r\nHost: \(resolver.serverName)\r\n"
            + "Accept: application/dns-message\r\nUser-Agent: Slipway\r\n\r\n"
        let response = try await exchange(Data(request.utf8), with: resolver, interface: interface, avoidTunnel: avoidTunnel, timeout: timeout)
        guard let split = response.firstRange(of: Data("\r\n\r\n".utf8)) else { throw DNSMessage.Failure.malformed }
        let head = String(decoding: response[..<split.lowerBound], as: UTF8.self)
        guard head.hasPrefix("HTTP/1.") , head.split(separator: " ").dropFirst().first == "200" else {
            throw DNSMessage.Failure.malformed
        }
        return try DNSMessage.addresses(in: Data(response[split.upperBound...]), id: id)
    }

    private static func exchange(
        _ request: Data, with resolver: ServerAddressResolver.Resolver, interface: NWInterface?, avoidTunnel: Bool,
        timeout: Duration
    ) async throws -> Data {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, resolver.serverName)
        let parameters = NWParameters(tls: tls)
        if let interface {
            parameters.requiredInterface = interface
        } else if avoidTunnel {
            parameters.prohibitedInterfaceTypes = [.other]
        }
        let exchange = Exchange(
            connection: NWConnection(host: NWEndpoint.Host(resolver.address), port: 443, using: parameters),
            request: request
        )
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                exchange.start(timeout: timeout, continuation: continuation)
            }
        } onCancel: {
            exchange.cancel()
        }
    }

    /// Connection state lives on one serial queue; every callback runs there.
    private final class Exchange: @unchecked Sendable {
        private let connection: NWConnection
        private let request: Data
        private let queue = DispatchQueue(label: "app.slipway.doh")
        private var buffer = Data()
        private var continuation: CheckedContinuation<Data, Error>?

        init(connection: NWConnection, request: Data) {
            self.connection = connection
            self.request = request
        }

        func start(timeout: Duration, continuation: CheckedContinuation<Data, Error>) {
            queue.async { [self] in
                self.continuation = continuation
                connection.stateUpdateHandler = { [self] state in
                    switch state {
                    case .ready:
                        connection.send(content: request, completion: .contentProcessed { [self] error in
                            if let error { finish(.failure(error)) } else { receive() }
                        })
                    case .failed(let error), .waiting(let error): finish(.failure(error))
                    case .cancelled: finish(.failure(CancellationError()))
                    default: break
                    }
                }
                connection.start(queue: queue)
                let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
                queue.asyncAfter(deadline: .now() + seconds) { [self] in finish(.failure(DNSMessage.Failure.timedOut)) }
            }
        }

        func cancel() {
            queue.async { [self] in finish(.failure(CancellationError())) }
        }

        private func receive() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, isComplete, error in
                if let data { buffer.append(data) }
                if buffer.count > 65536 { finish(.failure(DNSMessage.Failure.malformed)) }
                else if isComplete { finish(.success(buffer)) }
                else if let error { finish(.failure(error)) }
                else { receive() }
            }
        }

        private func finish(_ result: Result<Data, Error>) {
            guard let continuation else { return }
            self.continuation = nil
            connection.stateUpdateHandler = nil
            connection.cancel()
            continuation.resume(with: result)
        }
    }
}

/// Just enough of RFC 1035 to ask for A records and read them back.
enum DNSMessage {
    enum Failure: Error { case malformed, timedOut, badName }

    static func query(_ host: String, id: UInt16) throws -> Data {
        var data = Data([UInt8(id >> 8), UInt8(id & 0xFF), 0x01, 0x00, 0, 1, 0, 0, 0, 0, 0, 0])
        let name = host.hasSuffix(".") ? String(host.dropLast()) : host
        for label in name.split(separator: ".", omittingEmptySubsequences: false) {
            let bytes = Array(label.utf8)
            guard (1...63).contains(bytes.count) else { throw Failure.badName }
            data.append(UInt8(bytes.count))
            data.append(contentsOf: bytes)
        }
        data.append(contentsOf: [0, 0, 1, 0, 1])
        return data
    }

    static func addresses(in message: Data, id: UInt16) throws -> [String] {
        let bytes = [UInt8](message)
        guard bytes.count >= 12, UInt16(bytes[0]) << 8 | UInt16(bytes[1]) == id, bytes[2] & 0x80 != 0 else {
            throw Failure.malformed
        }
        let questions = Int(bytes[4]) << 8 | Int(bytes[5])
        let answers = Int(bytes[6]) << 8 | Int(bytes[7])
        var offset = 12
        func skipName() throws {
            while true {
                guard offset < bytes.count else { throw Failure.malformed }
                let length = bytes[offset]
                if length & 0xC0 == 0xC0 { offset += 2; return }
                offset += 1
                if length == 0 { return }
                offset += Int(length)
            }
        }
        for _ in 0..<questions { try skipName(); offset += 4 }
        var result: [String] = []
        for _ in 0..<answers {
            try skipName()
            guard offset + 10 <= bytes.count else { throw Failure.malformed }
            let type = Int(bytes[offset]) << 8 | Int(bytes[offset + 1])
            let length = Int(bytes[offset + 8]) << 8 | Int(bytes[offset + 9])
            offset += 10
            guard offset + length <= bytes.count else { throw Failure.malformed }
            if type == 1, length == 4 {
                let text = bytes[offset..<offset + 4].map(String.init).joined(separator: ".")
                if !result.contains(text) { result.append(text) }
            }
            offset += length
        }
        return result
    }
}
