import Foundation
import SlipwayKit

/// macOS route ownership lives here rather than depending on the selected core's TUN features.
struct TunnelNetwork: Sendable {
    typealias Runner = @Sendable (String, [String]) async throws -> CommandOutput
    typealias Resolver = @Sendable (String) async throws -> [String]

    let interface: String
    private let run: Runner
    private let resolve: Resolver

    init(
        interface: String, run: @escaping Runner = { try await Command.run($0, $1) },
        resolve: @escaping Resolver = { try await HostResolver.resolveIPv4($0, timeout: .seconds(3)) }
    ) throws {
        guard interface.range(of: "^utun[0-9]{1,4}$", options: .regularExpression) != nil else {
            throw ValidationError("Invalid tunnel interface.")
        }
        self.interface = interface
        self.run = run
        self.resolve = resolve
    }

    func activate(physicalInterface: String, serverAddresses: [String]) async throws {
        guard PrimaryInterface.isPhysical(physicalInterface), !serverAddresses.isEmpty,
              serverAddresses.allSatisfy(NetworkAddress.isIPv4) else {
            throw ValidationError("No valid physical route to the server.")
        }
        var added: [String] = []
        do {
            for prefix in XrayConfigBuilder.tunRoutes {
                let output = try await run("/sbin/route", routeArguments("add", prefix: prefix))
                guard RouteCommand.didSucceed(output) else {
                    throw CommandError(command: "route add \(prefix)", status: output.status, output: output.combined)
                }
                added.append(prefix)
            }
            for address in ["1.1.1.1", "203.0.113.1", "2001:db8::1", "9000::1", XrayConfigBuilder.tunDNSServer] {
                let family = NetworkAddress.isIPv6(address) ? "-inet6" : "-inet"
                let output = try await run("/sbin/route", ["-n", "get", family, address])
                try Self.requireInterface(interface, in: output.stdout, destination: address)
            }
            for address in serverAddresses {
                let output = try await run("/sbin/route", ["-n", "get", "-inet", "-ifscope", physicalInterface, address])
                try Self.requireInterface(physicalInterface, in: output.stdout, destination: address)
            }
        } catch {
            await remove(added)
            throw error
        }
    }

    /// Tests both DNS transports through the real TUN without depending on an upstream server.
    func checkDNS() async throws {
        for transport in ["+notcp", "+tcp"] {
            let output = try await run("/usr/bin/dig", [
                "@" + XrayConfigBuilder.tunDNSServer, "+short", "+time=2", "+tries=1", transport,
                XrayConfigBuilder.healthCheckHost, "A",
            ])
            guard output.stdout.split(whereSeparator: \.isNewline).map(String.init).contains(XrayConfigBuilder.healthCheckAddress) else {
                throw ValidationError("The tunnel's DNS check failed (\(transport == "+tcp" ? "TCP" : "UDP")). Disconnect and reconnect.")
            }
        }
        let addresses = try await resolve(XrayConfigBuilder.healthCheckHost)
        guard addresses == [XrayConfigBuilder.healthCheckAddress] else {
            throw ValidationError("macOS is not using the tunnel's DNS. Turn off other VPNs and reconnect.")
        }
    }

    func remove() async {
        await remove(XrayConfigBuilder.tunRoutes)
    }

    private func remove(_ prefixes: [String]) async {
        for prefix in prefixes.reversed() {
            let family = prefix.contains(":") ? "-inet6" : "-inet"
            guard let current = try? await run("/sbin/route", ["-n", "get", family, "-net", prefix]),
                  RouteCommand.field("interface", in: current.stdout) == interface else { continue }
            _ = try? await run("/sbin/route", routeArguments("delete", prefix: prefix))
        }
    }

    private func routeArguments(_ action: String, prefix: String) -> [String] {
        ["-n", action, prefix.contains(":") ? "-inet6" : "-inet", "-net", prefix, "-interface", interface]
    }

    private static func requireInterface(_ expected: String, in output: String, destination: String) throws {
        let actual = RouteCommand.field("interface", in: output)
        guard actual == expected else {
            throw ValidationError("Route to \(destination) uses \(actual ?? "no interface") instead of \(expected). Turn off other VPNs and reconnect.")
        }
    }
}
