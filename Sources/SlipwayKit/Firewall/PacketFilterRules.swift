import Foundation

/// Renders the pf rules behind the kill switch. They are loaded into a sub-anchor of
/// `com.apple`, which the stock `/etc/pf.conf` already evaluates, so the system ruleset
/// is never rewritten.
public enum PacketFilterRules {
    public static let anchor = "com.apple/slipway"
    public static let allowTable = "slipway_allow"

    public enum Mode: Sendable {
        /// The core is running. Its own sockets (root) may leave on the physical interface;
        /// everything else must go through the tunnel.
        case tunnelUp(interface: String)
        /// No healthy core. Only the proxy servers are reachable, so nothing leaks.
        case blocked
    }

    static let localNetworks = [
        "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16", "224.0.0.0/4", "255.255.255.255/32",
        "fc00::/7", "fe80::/10", "ff00::/8",
    ]

    /// Unicast ranges other devices on the local network connect from.
    static let localSources = [
        "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16", "fc00::/7", "fe80::/10",
    ]

    /// With `killSwitch` off the rules only stop plain DNS from leaving outside the tunnel;
    /// everything else is left alone.
    /// `exposedPorts` are local proxy ports bound beyond loopback; their replies to other
    /// devices are outbound packets, so they need state from a matching inbound rule.
    /// `allowInbound` lets devices on the local network open connections to this Mac. The
    /// inbound rule must keep state: pf only creates state from a SYN, so without it the
    /// SYN-ACK reply would fall through to the kill switch's final block. When off, new
    /// inbound TCP connections are refused on every interface except loopback and the tunnel.
    public static func render(
        mode: Mode, killSwitch: Bool, allowLAN: Bool, allowInbound: Bool, allowedAddresses: [String], exposedPorts: [Int] = []
    ) throws -> String {
        let addresses = allowedAddresses.filter(NetworkAddress.isIP)
        var lines = [
            addresses.isEmpty
                ? "table <\(allowTable)> persist"
                : "table <\(allowTable)> persist { \(addresses.joined(separator: ", ")) }",
            "pass quick on lo0 all",
        ]
        let ports = exposedPorts.filter { (1...65535).contains($0) }
        if !ports.isEmpty {
            lines.append("pass in quick proto { tcp, udp } from any to any port { \(ports.map(String.init).joined(separator: ", ")) } keep state")
        }
        if case .tunnelUp(let interface) = mode {
            guard interface.range(of: "^utun[0-9]{1,4}$", options: .regularExpression) != nil else {
                throw ValidationError("Invalid tunnel interface “\(interface)”.")
            }
            lines += [
                "pass quick on \(interface) all",
                "pass out quick proto { tcp, udp } from any to any user root keep state",
            ]
        }
        lines.append(allowInbound
            ? "pass in quick from { \(localSources.joined(separator: ", ")) } to any keep state"
            : "block drop in quick proto tcp from any to any flags S/SA")
        guard killSwitch else {
            lines.append("block drop out quick proto { tcp, udp } from any to any port 53")
            return lines.joined(separator: "\n") + "\n"
        }
        lines += [
            "pass out quick proto { tcp, udp } from any to <\(allowTable)> keep state",
            "pass out quick inet proto udp from any port 68 to any port 67 keep state",
            "pass out quick inet6 proto ipv6-icmp all icmp6-type { neighbrsol, neighbradv, routersol } keep state",
            "block drop out quick proto { tcp, udp } from any to any port 53",
        ]
        if allowLAN {
            lines.append("pass out quick from any to { \(localNetworks.joined(separator: ", ")) } keep state")
        }
        lines.append("block drop out quick all")
        return lines.joined(separator: "\n") + "\n"
    }
}
