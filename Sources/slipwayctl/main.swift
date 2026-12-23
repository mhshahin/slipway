import Foundation
import SlipwayKit

/// Headless checks for subscriptions and servers, without the app or the root helper.
///   slipwayctl sub <subscription-url>   fetch, parse and measure the real delay of every server
///   slipwayctl ping <share-link>        measure one server
///   slipwayctl resolve <host>…          resolve hosts the way delay tests do (system DNS raced
///                                       against direct DNS-over-HTTPS), and each path separately
///   slipwayctl tunnel <share-link | subscription-url> [name]
///                                       run the exact tunnel config (minus the TUN inbound, which
///                                       needs root) and measure through it; prints Xray's log
/// Needs an Xray binary: XRAY_BIN, or the one the installed helper uses.

func usage() -> Never {
    print("usage: slipwayctl sub <subscription-url> | ping <share-link> | resolve <host>… | tunnel <link-or-subscription> [name]")
    exit(64)
}

/// SLIPWAY_MEASURE=speed measures download speed instead of delay.
func measure(_ profiles: [ServerProfile]) async -> [UUID: LatencyResult] {
    let results = ResultStore()
    let measurement: LatencyProber.Measurement = ProcessInfo.processInfo.environment["SLIPWAY_MEASURE"] == "speed" ? .downloadSpeed : .latency
    await LatencyProber(measurement: measurement).run(profiles, bindInterface: PrimaryInterface.current(), allowAddresses: { _ in }) { id, result in
        await results.set(id, result)
    }
    return await results.all
}

actor ResultStore {
    private(set) var all: [UUID: LatencyResult] = [:]
    func set(_ id: UUID, _ result: LatencyResult) { all[id] = result }
}

func label(_ result: LatencyResult?) -> String {
    switch result?.value {
    case .milliseconds(let ms): "\(ms) ms"
    case .megabitsPerSecond(let rate): String(format: "%.1f Mb/s", rate)
    case .failed(let reason): reason
    case nil: "—"
    }
}

func report(_ profiles: [ServerProfile], _ results: [UUID: LatencyResult]) {
    let sorted = profiles.sorted { (results[$0.id]?.milliseconds ?? .max) < (results[$1.id]?.milliseconds ?? .max) }
    let answered = results.values.filter { if case .failed = $0.value { false } else { true } }.count
    for profile in sorted {
        let note = profile.coreIncompatibility.map { "  ! \($0)" } ?? (profile.hasInsecureTLS ? "  ! asks to skip certificate checks" : "")
        print(String(format: "%10@  %@  [%@]%@", label(results[profile.id]) as NSString, profile.name, profile.summary, note))
    }
    print("\n\(answered)/\(profiles.count) servers answered.")
}

let arguments = CommandLine.arguments.dropFirst()
guard let command = arguments.first, let target = arguments.dropFirst().first else { usage() }
guard CoreLocator.executable != nil else {
    print("No Xray binary found. Set XRAY_BIN or install the Slipway helper.")
    exit(69)
}

switch command {
case "resolve":
    let hosts = Array(arguments.dropFirst())
    guard !hosts.isEmpty else { usage() }
    let interface = PrimaryInterface.current()
    print("physical interface: \(interface ?? "none")")
    for host in hosts {
        let start = ContinuousClock.now
        let system = (try? await HostResolver.resolveIPv4(host, timeout: .seconds(5))) ?? []
        print("\(host) system  \(system) in \(ContinuousClock.now - start)")
        for resolver in ServerAddressResolver.resolvers {
            for (path, bound) in [("direct", interface), ("default route", nil)] {
                let start = ContinuousClock.now
                do {
                    let found = try await ServerAddressResolver.directLookup(host, via: resolver, bindInterface: bound)
                    print("\(host) \(resolver.address) \(path) \(found) in \(ContinuousClock.now - start)")
                } catch {
                    print("\(host) \(resolver.address) \(path) failed: \(error) in \(ContinuousClock.now - start)")
                }
            }
        }
    }
    let start = ContinuousClock.now
    let combined = await ServerAddressResolver.resolve(Set(hosts), bindInterface: interface)
    print("combined \(combined) in \(ContinuousClock.now - start)")

case "sub":
    guard let url = URL(string: target), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { usage() }
    do {
        let fetched = try await SubscriptionFetcher.fetch(url)
        print("Title: \(fetched.title ?? "—")")
        if let usage = fetched.usage {
            let total = usage.total.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .binary) } ?? "unlimited"
            let expiry = usage.expiresAt.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "never"
            print("Usage: \(ByteCountFormatter.string(fromByteCount: usage.used, countStyle: .binary)) of \(total), expires \(expiry)")
        }
        print("Servers: \(fetched.profiles.count) parsed, \(fetched.skipped) skipped\n")
        report(fetched.profiles, await measure(fetched.profiles))
    } catch {
        print("Failed: \(error.localizedDescription)")
        exit(1)
    }
case "ping":
    do {
        let profile = try ShareLinkParser.parse(target)
        report([profile], await measure([profile]))
    } catch {
        print("Failed: \(error.localizedDescription)")
        exit(1)
    }
case "tunnel":
    do {
        let profile: ServerProfile
        if target.hasPrefix("http") {
            let profiles = try await SubscriptionFetcher.fetch(URL(string: target)!).profiles
            let name = arguments.dropFirst(2).first
            guard let match = profiles.first(where: { name == nil || $0.name.localizedCaseInsensitiveContains(name!) }) else {
                print("No server matches.")
                exit(1)
            }
            profile = match
        } else {
            profile = try ShareLinkParser.parse(target)
        }
        print("Server: \(profile.name) [\(profile.summary)]")
        let addresses = try await HostResolver.resolveIPv4(profile.host)
        let probePort = try LocalPorts.free()
        let transport = ProcessInfo.processInfo.environment["SLIPWAY_DNS"].flatMap(DNSPolicy.Transport.init(rawValue:)) ?? DNSPolicy().transport
        let route = ProcessInfo.processInfo.environment["SLIPWAY_DNS_ROUTE"].flatMap(DNSPolicy.Route.init(rawValue:)) ?? .tunnel
        let spec = TunnelSpec(profile: profile, routing: RoutingPolicy(), dns: DNSPolicy(transport: transport, route: route), killSwitch: false, allowLAN: true)
        let options = XrayConfigBuilder.TunnelOptions(
            tunInterface: "utun999", serverAddresses: addresses, metricsPort: try LocalPorts.free(), probePort: probePort,
            geoAssetsAvailable: false, outboundInterface: PrimaryInterface.current()
        )
        guard case .object(var config) = try XrayConfigBuilder.tunnelConfig(spec: spec, options: options),
              case .array(var inbounds)? = config["inbounds"] else { exit(1) }
        inbounds.removeFirst()
        // Stand-in for the TUN's DNS address: queries here take the same dns-out path.
        let dnsPort = try LocalPorts.free()
        inbounds.append([
            "tag": .string(XrayConfigBuilder.Tag.tunIn), "listen": "127.0.0.1", "port": .int(dnsPort), "protocol": "dokodemo-door",
            "settings": ["address": .string(XrayConfigBuilder.tunDNSServer), "port": 53, "network": "tcp,udp"],
        ])
        config["inbounds"] = .array(inbounds)
        config["log"] = ["loglevel": "warning", "access": "none"]

        let process = Process()
        process.executableURL = CoreLocator.executable
        process.arguments = ["run", "-config", "stdin:"]
        let input = Pipe()
        process.standardInput = input
        try process.run()
        input.fileHandleForWriting.write(try JSONValue.object(config).encoded())
        try input.fileHandleForWriting.close()
        for _ in 0..<50 where !LocalPorts.isAcceptingConnections(probePort) { try await Task.sleep(for: .milliseconds(100)) }

        let clock = ContinuousClock()
        let names = (ProcessInfo.processInfo.environment["SLIPWAY_DNS_NAMES"] ?? "www.google.com")
            .split(separator: ",").map(String.init)
        var failures = 0
        var total = Duration.zero
        for name in names {
            let start = clock.now
            let dig = Process()
            dig.executableURL = URL(fileURLWithPath: "/usr/bin/dig")
            dig.arguments = ["@127.0.0.1", "-p", String(dnsPort), "+short", "+time=5", "+tries=1", name]
            let digOutput = Pipe()
            dig.standardOutput = digOutput
            try dig.run()
            dig.waitUntilExit()
            let answer = String(decoding: digOutput.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .split(separator: "\n").last.map(String.init) ?? ""
            let elapsed = clock.now - start
            total += elapsed
            let ok = NetworkAddress.isIP(answer)
            if !ok { failures += 1 }
            if names.count > 1 { try await Task.sleep(for: .milliseconds(700)) }
            print("  \(ok ? "ok  " : "FAIL") \(name) \(elapsed.formatted(.units(allowed: [.milliseconds])))")
        }
        print("DNS through tunnel config (\(spec.dns.transport.displayName), \(spec.dns.route.rawValue)): \(names.count - failures)/\(names.count) answered, average \((total / max(names.count, 1)).formatted(.units(allowed: [.milliseconds])))")

        let ping = await HTTPProbe.latency(throughSOCKSPort: probePort)
        let trace = try? await HTTPProbe.trace(HTTPProbe.tunnelTraceURL, socksPort: probePort)
        if let seconds = ProcessInfo.processInfo.environment["SLIPWAY_HOLD"].flatMap(Int.init) {
            print("SOCKS5 on 127.0.0.1:\(probePort) for \(seconds) s")
            fflush(stdout)
            try await Task.sleep(for: .seconds(seconds))
        }
        if let bytes = ProcessInfo.processInfo.environment["SLIPWAY_SPEED_BYTES"].flatMap(Int.init) {
            let session = HTTPProbe.session(socksPort: probePort, timeout: 60)
            let url = URL(string: "https://speed.cloudflare.com/__down?bytes=\(bytes)")!
            let start = clock.now
            let (data, _) = try await session.data(from: url)
            let seconds = Double((clock.now - start).components.attoseconds) / 1e18 + Double((clock.now - start).components.seconds)
            print(String(format: "Download through tunnel config: %.1f MB in %.1f s = %.1f Mbit/s", Double(data.count) / 1e6, seconds, Double(data.count) * 8 / seconds / 1e6))
        }
        try await Task.sleep(for: .milliseconds(300))
        process.terminate()
        process.waitUntilExit()
        print("\nPing through tunnel config: \(label(ping))")
        print("Exit IP: \(trace.map { "\($0.ip) \($0.flag ?? "")" } ?? "—")")
    } catch {
        print("Failed: \(error.localizedDescription)")
        exit(1)
    }
default:
    usage()
}
