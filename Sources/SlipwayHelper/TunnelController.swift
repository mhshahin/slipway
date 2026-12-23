import Darwin
import Foundation
import OSLog
import SlipwayKit

private let logger = Logger(subsystem: "app.slipway.helper", category: "tunnel")

/// Owns the tunnel: Xray, system DNS and the kill switch. Requests that change state run
/// one at a time; `status` is answered immediately.
actor TunnelController {
    private let packetFilter = PacketFilter()
    private let dns = DNSOverride()
    private let updater = Updater()
    private var persisted = PersistedState.load()

    private var spec: TunnelSpec?
    private var phase: TunnelPhase = .disconnected
    private var core: CoreProcess?
    private var coreGeneration = 0
    private var restartAttempts = 0
    private var tunInterface: String?
    private var tunnelNetwork: TunnelNetwork?
    private var serverAddresses: [String] = []
    private var metricsPort: Int?
    private var probePort: Int?
    private var connectedSince: Date?
    private var lastError: String?
    private var lastLog: [String] = []
    private var coreVersion: String?
    private var probeAddresses: [String: Date] = [:]
    /// The rules currently loaded, so access from the network can be changed in place.
    private var firewallMode: PacketFilterRules.Mode?
    private var queueTail: Task<Void, Never>?
    private var healthTask: Task<Void, Never>?
    private var health: TunnelHealth?
    private var healthEvents: [TunnelHealth] = []
    private var recoveryPolicy = HealthRecoveryPolicy()
    private var recoveryCount = 0
    private var failoverCount = 0
    private var recoveryProfiles: [ServerProfile] = []
    private var endpointCache: [String: CachedEndpoint] = [:]
    private var lastEndpointRefresh = Date.distantPast
    private var lastCoreStart = Date.distantPast

    private static let maximumRestartAttempts = 6

    // MARK: - Requests

    func handle(_ request: HelperRequest) async -> HelperResponse {
        do {
            switch request {
            case .status:
                break
            case .connect(let spec):
                try await serialized { try await self.connect(spec) }
            case .disconnect:
                try await serialized { await self.disconnect() }
            case .reconnect:
                try await serialized {
                    guard await self.spec != nil else { return }
                    guard await Date().timeIntervalSince(self.lastCoreStart) > 4 else { return }
                    try await self.restartCore()
                }
            case .configureAutomation(let automation):
                try await serialized { try await self.configureAutomation(automation) }
            case .allowProbeAddresses(let addresses):
                try await allowProbeAddresses(addresses)
            case .setInboundAccess(let allowed):
                try await serialized { try await self.setInboundAccess(allowed) }
            case .updateGeoAssets:
                try await serialized { try await self.updateGeoAssets() }
            case .useCore(let tag):
                try await serialized { try await self.useCore(tag: tag) }
            case .removeCore(let version):
                try await serialized { try CoreStore.remove(version) }
            case .addGeoFile(let source):
                try await serialized { try await self.addGeoFile(source) }
            case .removeGeoFile(let name):
                try await serialized { try await self.removeGeoFile(name) }
            case .diagnostics:
                return HelperResponse(status: status(), diagnostics: await diagnostics())
            }
            return HelperResponse(status: status())
        } catch {
            logger.error("Request failed: \(error.localizedDescription, privacy: .public)")
            return HelperResponse(status: status(), error: error.localizedDescription)
        }
    }

    private func serialized(_ operation: @escaping @Sendable () async throws -> Void) async throws {
        let previous = queueTail
        let task = Task {
            await previous?.value
            try await operation()
        }
        queueTail = Task { _ = await task.result }
        try await task.value
    }

    func status() -> HelperStatus {
        HelperStatus(
            phase: phase,
            profileID: spec?.profile.id,
            tunInterface: tunInterface,
            serverAddresses: serverAddresses,
            metricsPort: phase == .connected ? metricsPort : nil,
            probePort: phase == .connected ? probePort : nil,
            killSwitchEngaged: persisted.killSwitchActive,
            connectedSince: connectedSince,
            coreMemoryBytes: core?.physicalFootprint,
            lastError: lastError,
            geoAssets: geoAssetInfo(),
            coreVersion: coreVersion,
            installedCores: CoreStore.installedVersions(),
            recentLog: core?.log.tail(30) ?? lastLog,
            health: health, healthEvents: healthEvents, mode: spec?.connectionMode
        )
    }

    // MARK: - Lifecycle

    /// Puts the system back in order after a crash or reboot.
    func recover() async {
        if let pid = persisted.corePID {
            CoreProcess.killOrphan(pid: pid)
            persisted.corePID = nil
        }
        if let backup = persisted.dnsBackup {
            await dns.restore(backup)
            persisted.dnsBackup = nil
        }
        await removeScopedRoute()
        if persisted.killSwitchActive, await packetFilter.hasRulesLoaded() {
            try? await packetFilter.load(
                .blocked, killSwitch: true, allowLAN: persisted.allowLAN, allowInbound: persisted.allowInbound ?? true,
                allowedAddresses: persisted.serverAddresses
            )
            phase = .blocked
            lastError = "Slipway restarted while connected. The kill switch is still blocking traffic."
        } else {
            await releaseFirewall()
        }
        saveState()
        await CoreStore.migrateLegacyBinary()
        coreVersion = CoreStore.activeVersion()
        endpointCache = (persisted.cachedEndpoints ?? [:]).filter { $0.value.isFresh() }
    }

    func shutdown() async {
        try? await serialized { await self.shutdownTunnel() }
    }

    private func shutdownTunnel() async {
        spec = nil
        await stopCore()
        await teardown()
    }

    func networkChanged() async {
        try? await serialized {
            let phase = await self.phase
            guard phase == .connected || phase == .reconnecting else { return }
            logger.info("Network changed; restarting the core")
            try await self.restartCore()
        }
    }

    private func connect(_ newSpec: TunnelSpec) async throws {
        try newSpec.validate()
        if newSpec.usesTunnel {
            guard PrimaryInterface.current() != nil else { throw ValidationError("Waiting for Wi-Fi or Ethernet.") }
            if let other = PrimaryInterface.otherVPN(), other != tunInterface {
                throw ValidationError("Another VPN is active (\(other)). Turn it off before using Full VPN.")
            }
        }
        guard FileManager.default.isExecutableFile(atPath: HelperPaths.core.path) else {
            throw ValidationError("Xray is missing. Reinstall the helper from Slipway's settings.")
        }
        lastError = nil

        if !newSpec.usesTunnel, spec?.usesTunnel == true || persisted.dnsBackup != nil ||
            persisted.scopedRoute != nil || persisted.pfToken != nil || persisted.killSwitchActive {
            await disconnect()
        }

        let candidates = [newSpec.profile] + (newSpec.automation?.automaticFailover == true ? newSpec.automation?.fallbackProfiles ?? [] : [])
        let hosts = Set(candidates.map(\.host))
        var cached = endpointCache.filter { hosts.contains($0.key) && $0.value.isFresh() }
        await withTaskGroup(of: (String, [String]?).self) { group in
            for host in hosts {
                group.addTask { (host, try? await HostResolver.resolveIPv4(host, timeout: .seconds(3))) }
            }
            for await (host, addresses) in group { if let addresses { cached[host] = CachedEndpoint(addresses: addresses) } }
        }
        guard let initial = candidates.first(where: { cached[$0.host]?.isFresh() == true }), let addresses = cached[initial.host]?.addresses else {
            throw ValidationError("Could not resolve the selected server or its fallback servers. Check your network.")
        }

        await stopCore()
        var prepared = newSpec
        prepared.profile = initial
        spec = prepared
        recoveryProfiles = candidates.reduce(into: []) { profiles, candidate in
            if !profiles.contains(where: { $0.id == candidate.id }) { profiles.append(candidate) }
        }
        endpointCache = cached
        persistEndpoints()
        lastEndpointRefresh = Date()
        recoveryCount = 0
        recoveryPolicy = HealthRecoveryPolicy()
        failoverCount = initial.id == newSpec.profile.id ? 0 : 1
        healthEvents = []
        serverAddresses = addresses
        phase = .connecting
        connectedSince = nil
        restartAttempts = 0

        do {
            try await applyFirewall(.blocked)
            try await startCore()
            connectedSince = Date()
        } catch {
            lastError = error.localizedDescription
            await stopCore()
            if newSpec.usesTunnel, PrimaryInterface.current() == nil {
                phase = .reconnecting
                health = TunnelHealth(profileID: initial.id, state: .offline, message: "Waiting for Wi-Fi or Ethernet.")
                scheduleRestart(countAttempt: false)
            } else if newSpec.automation?.automaticFailover == true {
                phase = .reconnecting
                scheduleRestart()
            } else if newSpec.usesTunnel, newSpec.killSwitch {
                phase = .blocked
            } else {
                spec = nil
                await teardown()
            }
            throw error
        }
    }

    private func disconnect() async {
        spec = nil
        await stopCore()
        await teardown()
        health = nil
        recoveryProfiles = []
        endpointCache = [:]
        lastError = nil
    }

    private func startCore() async throws {
        guard let spec else { return }
        if let cached = endpointCache[spec.profile.host], cached.isFresh() { serverAddresses = cached.addresses }
        var physicalInterface: String?
        var interface: String?
        if spec.usesTunnel {
            guard let physical = PrimaryInterface.current() else {
                throw ValidationError("No Wi-Fi or Ethernet connection is up.")
            }
            physicalInterface = physical
            interface = TunInterfaces.unusedName()
            persisted.dnsBackup = try await dns.snapshot(merging: persisted.dnsBackup)
            try persisted.save()
            try await dns.apply(server: XrayConfigBuilder.tunDNSServer)
            await removeScopedRoute()
            if let router = PrimaryInterface.router(for: physical) {
                persisted.scopedRoute = await ScopedRoute.add(interface: physical, router: router)
                saveState()
            }
        } else {
            for (name, port) in [("SOCKS5", spec.localProxy.socksPort), ("HTTP", spec.localProxy.httpPort)] {
                if LocalPorts.isAcceptingConnections(port) {
                    throw ValidationError("\(name) port \(port) is already in use. Choose another port in Settings → Proxy.")
                }
            }
        }
        var reserved: Set<Int> = [spec.localProxy.socksPort, spec.localProxy.httpPort]
        let metrics = try LocalPorts.free(excluding: reserved)
        reserved.insert(metrics)
        let probe = try LocalPorts.free(excluding: reserved)
        let geoAvailable = GeoAssets.names.allSatisfy {
            FileManager.default.fileExists(atPath: HelperPaths.assets.appendingPathComponent($0).path)
        }
        let config = try XrayConfigBuilder.tunnelConfig(
            spec: spec,
            options: .init(
                tunInterface: interface, serverAddresses: serverAddresses, metricsPort: metrics, probePort: probe,
                geoAssetsAvailable: geoAvailable, outboundInterface: physicalInterface,
                extraGeoFiles: GeoRegistry.availableKinds()
            )
        )
        if spec.routing.needsGeoAssets, !geoAvailable {
            lastError = "Geo files are missing, so geosite/geoip rules are off. Update them in Settings."
        }

        coreGeneration += 1
        let generation = coreGeneration
        let process = try CoreProcess(config: config) { status in
            Task { await self.coreExited(generation: generation, status: status) }
        }
        core = process
        persisted.corePID = process.pid
        saveState()

        var ready = false
        for _ in 0..<80 {
            guard process.isRunning else { break }
            let networkReady = if let interface {
                if_nametoindex(interface) != 0
            } else {
                LocalPorts.isAcceptingConnections(spec.localProxy.socksPort) &&
                    LocalPorts.isAcceptingConnections(spec.localProxy.httpPort)
            }
            if networkReady, LocalPorts.isAcceptingConnections(probe) {
                ready = true
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard ready else {
            let log = process.log.tail(20)
            lastLog = log
            if log.contains(where: { $0.contains("prohibited") }), let reason = spec.profile.coreIncompatibility {
                throw ValidationError(reason)
            }
            throw ValidationError("Xray could not start. " + (log.last ?? "No output."))
        }

        if let interface, let physicalInterface {
            let network = try TunnelNetwork(interface: interface)
            try await network.activate(physicalInterface: physicalInterface, serverAddresses: serverAddresses)
            tunnelNetwork = network
            try await applyFirewall(.tunnelUp(interface: interface))
            try await network.checkDNS()
        }
        tunInterface = interface
        metricsPort = metrics
        probePort = probe
        guard process.isRunning else { throw ValidationError("Xray stopped during connection setup.") }
        phase = .connected
        if connectedSince == nil { connectedSince = Date() }
        lastCoreStart = Date()
        health = spec.automation?.monitorHealth == false ? nil : TunnelHealth(profileID: spec.profile.id, state: .checking, message: "Checking \(spec.connectionMode.title) internet access.",
                              recoveryCount: recoveryCount, failoverCount: failoverCount)
        if spec.automation?.monitorHealth ?? true { scheduleHealthChecks(generation: generation) }
        else {
            Task {
                try? await Task.sleep(for: .seconds(30))
                if self.coreGeneration == generation, self.phase == .connected { self.restartAttempts = 0 }
            }
        }
        logger.info("Connection ready in \(spec.connectionMode.title, privacy: .public) mode")
    }

    private func restartCore() async throws {
        phase = .reconnecting
        do {
            if spec != nil { try await applyFirewall(.blocked) }
            await stopCore()
            try await startCore()
        } catch {
            lastError = error.localizedDescription
            await stopCore()
            try? await applyFirewall(.blocked)
            scheduleRestart()
            throw error
        }
    }

    private func stopCore() async {
        coreGeneration += 1
        healthTask?.cancel()
        healthTask = nil
        if spec != nil { try? await applyFirewall(.blocked) }
        if core?.isRunning == true, let tunnelNetwork { await tunnelNetwork.remove() }
        tunnelNetwork = nil
        if let core {
            lastLog = core.log.tail(30)
            await core.terminate()
        }
        core = nil
        tunInterface = nil
        metricsPort = nil
        probePort = nil
        persisted.corePID = nil
        saveState()
    }

    private func coreExited(generation: Int, status: Int32) async {
        try? await serialized { await self.handleCoreExit(generation: generation, status: status) }
    }

    private func handleCoreExit(generation: Int, status: Int32) async {
        guard generation == coreGeneration, spec != nil else { return }
        lastLog = core?.log.tail(30) ?? lastLog
        core = nil
        healthTask?.cancel()
        healthTask = nil
        tunnelNetwork = nil
        tunInterface = nil
        metricsPort = nil
        probePort = nil
        persisted.corePID = nil
        lastError = "Xray stopped unexpectedly (exit code \(status))."
        logger.error("Core exited with \(status)")
        try? await applyFirewall(.blocked)
        phase = .reconnecting
        scheduleRestart()
    }

    private func scheduleRestart(countAttempt: Bool = true) {
        if countAttempt { restartAttempts += 1 }
        guard restartAttempts <= max(Self.maximumRestartAttempts, recoveryProfiles.count + 1) else {
            let generation = coreGeneration
            Task { try? await self.serialized { await self.giveUp(generation: generation) } }
            return
        }
        let delay = countAttempt ? min(1 << max(0, restartAttempts - 1), 30) : 15
        let generation = coreGeneration
        Task {
            try? await Task.sleep(for: .seconds(delay))
            try? await self.serialized { await self.restartIfStillNeeded(generation: generation) }
        }
    }

    private func restartIfStillNeeded(generation: Int) async {
        guard let spec, phase == .reconnecting, generation == coreGeneration else { return }
        if spec.usesTunnel, PrimaryInterface.current() == nil {
            health = TunnelHealth(profileID: spec.profile.id, state: .offline, message: "Waiting for Wi-Fi or Ethernet.")
            scheduleRestart(countAttempt: false)
            return
        }
        if restartAttempts > 1 { chooseNextServer() }
        do {
            try await restartCore()
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func giveUp(generation: Int) async {
        guard generation == coreGeneration, let spec, phase == .reconnecting else { return }
        if spec.usesTunnel, spec.killSwitch {
            phase = .blocked
            lastError = "The tunnel could not be restored. The kill switch is blocking traffic until you reconnect or disconnect."
        } else {
            self.spec = nil
            await teardown()
            lastError = "The connection could not be restored and was turned off."
        }
    }

    private func chooseNextServer() {
        guard var current = spec, current.automation?.automaticFailover == true, recoveryProfiles.count > 1 else { return }
        let index = recoveryProfiles.firstIndex(where: { $0.id == current.profile.id }) ?? 0
        for offset in 1..<recoveryProfiles.count {
            let candidate = recoveryProfiles[(index + offset) % recoveryProfiles.count]
            if let cached = endpointCache[candidate.host], cached.isFresh() {
                current.profile = candidate
                spec = current
                serverAddresses = cached.addresses
                failoverCount += 1
                return
            }
        }
    }

    private func configureAutomation(_ automation: ConnectionAutomation) async throws {
        try automation.validate()
        guard var spec else { return }
        spec.automation = automation
        self.spec = spec
        recoveryProfiles = ([spec.profile] + automation.fallbackProfiles).reduce(into: []) { profiles, profile in
            if !profiles.contains(where: { $0.id == profile.id }) { profiles.append(profile) }
        }
        let hosts = Set(recoveryProfiles.map(\.host))
        var addresses: [String: [String]] = [:]
        await withTaskGroup(of: (String, [String]?).self) { group in
            for host in hosts { group.addTask { (host, try? await HostResolver.resolveIPv4(host, timeout: .seconds(2))) } }
            for await (host, ips) in group { if let ips { addresses[host] = ips } }
        }
        endpointCache = endpointCache.filter { hosts.contains($0.key) && $0.value.isFresh() }
            .merging(addresses.mapValues { CachedEndpoint(addresses: $0) }) { _, new in new }
        persistEndpoints()
        lastEndpointRefresh = Date()
        healthTask?.cancel()
        if automation.monitorHealth, phase == .connected { scheduleHealthChecks(generation: coreGeneration) }
        if !automation.monitorHealth { health = nil; recoveryPolicy = HealthRecoveryPolicy() }
    }

    private func scheduleHealthChecks(generation: Int) {
        healthTask?.cancel()
        healthTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            while !Task.isCancelled {
                await self?.checkHealth(generation: generation)
                do { try await Task.sleep(for: .seconds(20)) } catch { return }
            }
        }
    }

    private func checkHealth(generation: Int) async {
        guard generation == coreGeneration, phase == .connected, let spec else { return }
        let result: TunnelHealth
        if spec.usesTunnel, PrimaryInterface.current() == nil {
            result = TunnelHealth(profileID: spec.profile.id, state: .offline, message: "Waiting for Wi-Fi or Ethernet.")
        } else if let interface = tunInterface {
            result = await TunnelHealthProbe().check(interface: interface, profileID: spec.profile.id, dnsRoute: spec.dns.route)
        } else if !spec.usesTunnel, let probePort {
            result = await TunnelHealthProbe().check(socksPort: probePort, profileID: spec.profile.id)
        } else {
            return
        }
        guard !Task.isCancelled else { return }
        try? await serialized { await self.acceptHealth(result, generation: generation) }
    }

    private func acceptHealth(_ result: TunnelHealth, generation: Int) async {
        guard generation == coreGeneration, phase == .connected, let spec, spec.automation?.monitorHealth ?? true else { return }
        var result = result
        let previousFailures = recoveryPolicy.consecutiveFailures
        let action = recoveryPolicy.observe(result.state)
        if result.state == .healthy {
            lastError = nil
            if Date().timeIntervalSince(lastCoreStart) >= 30 { restartAttempts = 0 }
        }
        result.consecutiveFailures = result.state == .degraded ? previousFailures + 1 : recoveryPolicy.consecutiveFailures
        result.recoveryCount = recoveryCount
        result.failoverCount = failoverCount
        health = result
        healthEvents.append(result)
        if healthEvents.count > 120 { healthEvents.removeFirst(healthEvents.count - 120) }
        if result.state == .healthy, Date().timeIntervalSince(lastEndpointRefresh) >= 300 {
            lastEndpointRefresh = Date()
            let hosts = Set(recoveryProfiles.map(\.host))
            let generation = coreGeneration
            Task {
                var refreshed: [String: [String]] = [:]
                await withTaskGroup(of: (String, [String]?).self) { group in
                    for host in hosts { group.addTask { (host, try? await HostResolver.resolveIPv4(host, timeout: .seconds(2))) } }
                    for await (host, addresses) in group { if let addresses { refreshed[host] = addresses } }
                }
                self.cacheEndpoints(refreshed, generation: generation)
            }
        }
        guard action != .none, spec.automation?.monitorHealth ?? true else { return }
        recoveryCount += 1
        if action == .failover { chooseNextServer() }
        health?.state = .recovering
        health?.message = "Repeated connection checks failed. Restoring the connection."
        do { try await restartCore() } catch { lastError = error.localizedDescription }
    }

    private func cacheEndpoints(_ values: [String: [String]], generation: Int) {
        guard generation == coreGeneration else { return }
        endpointCache.merge(values.mapValues { CachedEndpoint(addresses: $0) }) { _, new in new }
        persistEndpoints()
    }

    private func persistEndpoints() {
        endpointCache = endpointCache.filter { $0.value.isFresh() }
        persisted.cachedEndpoints = endpointCache
        saveState()
    }

    private func removeScopedRoute() async {
        guard let route = persisted.scopedRoute else { return }
        await route.remove()
        persisted.scopedRoute = nil
        saveState()
    }

    private func teardown() async {
        await removeScopedRoute()
        if let backup = persisted.dnsBackup {
            await dns.restore(backup)
            persisted.dnsBackup = nil
        }
        await releaseFirewall()
        probeAddresses.removeAll()
        serverAddresses = []
        connectedSince = nil
        phase = .disconnected
        saveState()
    }

    // MARK: - Firewall

    /// Loaded whenever a tunnel is wanted: with the kill switch it blocks everything outside
    /// the tunnel, without it it still stops plain DNS from leaking.
    private func applyFirewall(_ mode: PacketFilterRules.Mode) async throws {
        guard let spec, spec.usesTunnel else { return }
        if persisted.pfToken == nil {
            try await packetFilter.ensureAnchorIsEvaluated()
            persisted.pfToken = try await packetFilter.enable()
        }
        let killSwitch = spec.killSwitch
        persisted.killSwitchActive = killSwitch
        persisted.allowLAN = spec.allowLAN
        persisted.allowInbound = spec.allowInbound
        persisted.serverAddresses = serverAddresses
        saveState()
        try await packetFilter.load(
            mode, killSwitch: killSwitch, allowLAN: persisted.allowLAN, allowInbound: spec.allowInbound,
            allowedAddresses: allowedAddresses(), exposedPorts: exposedProxyPorts()
        )
        firewallMode = mode
    }

    /// Stored in the spec so reconnects keep it; reloaded at once when rules are loaded.
    private func setInboundAccess(_ allowed: Bool) async throws {
        guard var current = spec else { return }
        current.inboundAccess = allowed
        spec = current
        guard let firewallMode, persisted.pfToken != nil else { return }
        try await applyFirewall(firewallMode)
    }

    private func releaseFirewall() async {
        guard persisted.pfToken != nil || persisted.killSwitchActive else { return }
        await packetFilter.flush()
        firewallMode = nil
        if let token = persisted.pfToken { await packetFilter.release(token: token) }
        persisted.pfToken = nil
        persisted.killSwitchActive = false
        persisted.serverAddresses = []
        saveState()
    }

    private func allowedAddresses() -> [String] {
        let now = Date()
        probeAddresses = probeAddresses.filter { $0.value > now }
        return Array(Set(serverAddresses + probeAddresses.keys)).sorted()
    }

    private func allowProbeAddresses(_ addresses: [String]) async throws {
        let valid = addresses.filter(NetworkAddress.isIPv4).prefix(512)
        let expiry = Date().addingTimeInterval(120)
        for address in valid { probeAddresses[address] = expiry }
        guard persisted.killSwitchActive else { return }
        try await packetFilter.replaceAllowedAddresses(allowedAddresses())
        Task {
            try? await Task.sleep(for: .seconds(125))
            await self.pruneProbeAddresses()
        }
    }

    private func pruneProbeAddresses() async {
        guard persisted.killSwitchActive else { return }
        try? await packetFilter.replaceAllowedAddresses(allowedAddresses())
    }

    // MARK: - Updates

    private func diagnostics() async -> String {
        func run(_ title: String, _ path: String, _ arguments: [String]) async -> String {
            let output = (try? await Command.run(path, arguments, check: false))?.combined ?? "(failed to run)"
            return "## \(title)\n\(output.trimmingCharacters(in: .whitespacesAndNewlines))\n"
        }
        var report = [
            "# Slipway diagnostics \(Date().formatted(.iso8601))",
            "phase=\(phase.rawValue) core=\(coreVersion ?? "-") tun=\(tunInterface ?? "-") physical=\(PrimaryInterface.current() ?? "-") otherVPN=\(PrimaryInterface.otherVPN() ?? "-")",
            "server=\(spec.map { "\($0.profile.proxyProtocol.rawValue) \($0.profile.host):\($0.profile.port) \($0.profile.summary)" } ?? "-") addresses=\(serverAddresses.joined(separator: ","))",
            "killSwitch=\(spec?.killSwitch ?? false) allowLAN=\(spec?.allowLAN ?? false) allowInbound=\(spec?.allowInbound ?? true) dns=\(spec.map { "\($0.dns.transport.rawValue)/\($0.dns.route.rawValue)" } ?? "-") firewallToken=\(persisted.pfToken != nil) lastError=\(lastError ?? "-")",
            "",
        ].joined(separator: "\n")
        report += await run("pf status", "/sbin/pfctl", ["-s", "info"])
        report += await run("pf anchor rules", "/sbin/pfctl", ["-a", PacketFilterRules.anchor, "-v", "-s", "rules"])
        report += await run("pf allow table", "/sbin/pfctl", ["-a", PacketFilterRules.anchor, "-t", PacketFilterRules.allowTable, "-T", "show"])
        report += await run("routes", "/usr/sbin/netstat", ["-rn", "-f", "inet"])
        report += await run("IPv6 routes", "/usr/sbin/netstat", ["-rn", "-f", "inet6"])
        report += await run("network", "/usr/sbin/scutil", ["--nwi"])
        report += await run("dns", "/usr/sbin/scutil", ["--dns"])
        if let tunInterface {
            report += await run("tun interface", "/sbin/ifconfig", [tunInterface])
            report += await run("route to tunnel DNS", "/sbin/route", ["-n", "get", "-inet", XrayConfigBuilder.tunDNSServer])
            report += await run("DNS through TUN", "/usr/bin/dig", ["@" + XrayConfigBuilder.tunDNSServer, "+short", "+time=3", "+tries=1", "www.google.com", "A"])
            report += await run("HTTPS through TUN", "/usr/bin/curl", [
                "--interface", tunInterface, "--noproxy", "*", "-4", "--connect-timeout", "4", "--max-time", "8",
                "--silent", "--show-error", "--output", "/dev/null", "--write-out", "HTTP %{http_code} in %{time_total}s\n",
                HTTPProbe.latencyURL.absoluteString,
            ])
        }
        if let address = serverAddresses.first, let profile = spec?.profile, profile.proxyProtocol != .hysteria2 {
            let port = profile.port
            var arguments = ["-z", "-v", "-G", "4", address, String(port)]
            if let physical = PrimaryInterface.current() { arguments.insert(contentsOf: ["-b", physical], at: 0) }
            report += await run("TCP to server as root (nc \(arguments.joined(separator: " ")))", "/usr/bin/nc", arguments)
        }
        let log = core?.log.tail(400) ?? lastLog
        report += "## core log (\(spec?.logLevel.rawValue ?? "-"))\n" + log.joined(separator: "\n") + "\n"
        return report
    }

    private func exposedProxyPorts() -> [Int] {
        guard let proxy = spec?.localProxy, proxy.enabled, !proxy.isLoopback else { return [] }
        return [proxy.socksPort, proxy.httpPort]
    }

    private func updateGeoAssets() async throws {
        try await updater.updateBuiltInGeoAssets()
        for source in GeoRegistry.load() { try await updater.download(source) }
        if phase == .connected { try await restartCore() }
    }

    private func addGeoFile(_ source: GeoFileSource) async throws {
        try source.validate()
        try await updater.download(source)
        var sources = GeoRegistry.load().filter { $0.name != source.name }
        sources.append(source)
        try GeoRegistry.save(sources)
        if phase == .connected { try await restartCore() }
    }

    private func removeGeoFile(_ name: String) async throws {
        guard !GeoAssets.names.contains(name) else { throw ValidationError("Built-in geo files can't be removed.") }
        let sources = GeoRegistry.load()
        guard sources.contains(where: { $0.name == name }) else { throw ValidationError("\(name) is not an added geo file.") }
        try GeoRegistry.save(sources.filter { $0.name != name })
        try? FileManager.default.removeItem(at: HelperPaths.assets.appendingPathComponent(name))
        if phase == .connected { try await restartCore() }
    }

    private func useCore(tag: String) async throws {
        guard CoreRelease.isValidTag(tag) else { throw ValidationError("Invalid Xray version \(tag).") }
        let version = String(tag.dropFirst())
        if !CoreStore.installedVersions().contains(version) {
            _ = try await updater.downloadCore(tag: tag)
        }
        try CoreStore.activate(version)
        CoreStore.prune()
        coreVersion = version
        if phase == .connected || phase == .reconnecting { try await restartCore() }
    }

    private func geoAssetInfo() -> [GeoAssetInfo] {
        let builtIn = GeoAssets.names.map { ($0, $0 == "geoip.dat" ? GeoFileSource.Kind.ips : .domains, GeoFileSource?.none) }
        let added = GeoRegistry.load().map { ($0.name, $0.kind, Optional($0)) }
        return (builtIn + added).compactMap { name, kind, source -> GeoAssetInfo? in
            let path = HelperPaths.assets.appendingPathComponent(name).path
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
            return GeoAssetInfo(
                name: name,
                size: (attributes[.size] as? NSNumber)?.int64Value ?? 0,
                modifiedAt: attributes[.modificationDate] as? Date ?? .distantPast,
                kind: kind,
                source: source
            )
        }
    }

    private func saveState() {
        do {
            try persisted.save()
        } catch {
            logger.error("Could not save state: \(error.localizedDescription, privacy: .public)")
        }
    }
}
