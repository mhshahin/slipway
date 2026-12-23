import Darwin
import Foundation
import SystemConfiguration

public enum HostResolver {
    /// Resolves IPv4 addresses with a deadline; `getaddrinfo` itself has none.
    public static func resolveIPv4(_ host: String, timeout: Duration = .seconds(5)) async throws -> [String] {
        if NetworkAddress.isIPv4(host) { return [host] }
        if NetworkAddress.isIPv6(host) { throw ValidationError("IPv6-only server addresses are not supported yet.") }

        let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
        let gate = ResumeGate()
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Result { try lookup(host) }
                if gate.claim() { continuation.resume(with: result) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
                if gate.claim() { continuation.resume(throwing: ValidationError("Timed out resolving \(host).")) }
            }
        }
    }

    private static func lookup(_ host: String) throws -> [String] {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_STREAM
        var result: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, nil, &hints, &result)
        guard status == 0, let first = result else {
            throw ValidationError("Could not resolve \(host): \(String(cString: gai_strerror(status))).")
        }
        defer { freeaddrinfo(first) }

        var addresses: [String] = []
        for entry in sequence(first: first, next: { $0.pointee.ai_next }) {
            guard let address = entry.pointee.ai_addr, address.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { pointer in
                var inAddr = pointer.pointee.sin_addr
                _ = inet_ntop(AF_INET, &inAddr, &buffer, socklen_t(buffer.count))
            }
            let text = String(nullTerminated: buffer)
            if !addresses.contains(text) { addresses.append(text) }
        }
        guard !addresses.isEmpty else { throw ValidationError("\(host) has no IPv4 address.") }
        return addresses
    }
}

public enum LocalPorts {
    public static func free(excluding reserved: Set<Int>) throws -> Int {
        for _ in 0..<16 {
            let port = try free()
            if !reserved.contains(port) { return port }
        }
        throw ValidationError("Could not reserve separate local ports.")
    }

    /// Asks the kernel for an unused loopback TCP port.
    public static func free() throws -> Int {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw ValidationError("Could not open a socket.") }
        defer { close(descriptor) }

        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                bind(descriptor, sockaddrPointer, length) == 0 && getsockname(descriptor, sockaddrPointer, &length) == 0
            }
        }
        guard bound else { throw ValidationError("Could not reserve a local port.") }
        return Int(UInt16(bigEndian: address.sin_port))
    }

    public static func isAcceptingConnections(_ port: Int) -> Bool {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = UInt16(port).bigEndian
        return withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
    }
}

extension String {
    public init(nullTerminated buffer: [CChar]) {
        self = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}

public enum PrimaryInterface {
    /// The physical interface (`en0`, …) carrying traffic. When another VPN owns the default
    /// route this is still the Wi-Fi or Ethernet interface underneath it, never the VPN's utun.
    public static func current() -> String? {
        guard let store = SCDynamicStoreCreate(nil, "app.slipway" as CFString, nil, nil) else { return nil }
        if let name = globalPrimary(store), isPhysical(name) { return name }

        let order = (SCDynamicStoreCopyValue(store, "Setup:/Network/Global/IPv4" as CFString) as? [String: Any])?["ServiceOrder"] as? [String] ?? []
        let keys = SCDynamicStoreCopyKeyList(store, "State:/Network/Service/[^/]+/IPv4" as CFString) as? [String] ?? []
        var best: (rank: Int, name: String)?
        for key in keys {
            guard let value = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any], value["Router"] != nil,
                  let name = value["InterfaceName"] as? String, isPhysical(name)
            else { continue }
            let parts = key.split(separator: "/")
            let rank = parts.count > 3 ? order.firstIndex(of: String(parts[3])) ?? Int.max : Int.max
            if best == nil || rank < best!.rank { best = (rank, name) }
        }
        return best?.name
    }

    /// The tunnel interface of another VPN that currently owns the default route, if any.
    public static func otherVPN() -> String? {
        guard let store = SCDynamicStoreCreate(nil, "app.slipway" as CFString, nil, nil),
              let name = globalPrimary(store), !isPhysical(name)
        else { return nil }
        return name
    }

    /// The IPv4 router of a physical interface, such as `192.168.1.1` for `en0`.
    public static func router(for interface: String) -> String? {
        guard let store = SCDynamicStoreCreate(nil, "app.slipway" as CFString, nil, nil) else { return nil }
        let keys = SCDynamicStoreCopyKeyList(store, "State:/Network/Service/[^/]+/IPv4" as CFString) as? [String] ?? []
        for key in keys {
            guard let value = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any],
                  value["InterfaceName"] as? String == interface,
                  let router = value["Router"] as? String, NetworkAddress.isIPv4(router)
            else { continue }
            return router
        }
        return nil
    }

    public static func isPhysical(_ name: String) -> Bool {
        name.range(of: "^(en|eth|bridge)[0-9]+$", options: .regularExpression) != nil
    }

    private static func globalPrimary(_ store: SCDynamicStore) -> String? {
        let value = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        guard let name = value?["PrimaryInterface"] as? String, name.range(of: "^[a-z]+[0-9]+$", options: .regularExpression) != nil else { return nil }
        return name
    }
}

/// Lets exactly one of several racing callbacks win.
final class ResumeGate: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.withLock {
            defer { claimed = true }
            return !claimed
        }
    }
}
