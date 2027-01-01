import AppKit
import Foundation
import Observation
import SlipwayKit

enum ConnectionState: Equatable {
    case disconnected, waiting, connecting, connected, reconnecting, disconnecting, blocked

    var isActive: Bool { self != .disconnected }

    var title: String {
        switch self {
        case .disconnected: "Disconnected"
        case .waiting: "Waiting to connect"
        case .connecting: "Connecting…"
        case .connected: "Connected"
        case .reconnecting: "Reconnecting…"
        case .disconnecting: "Disconnecting…"
        case .blocked: "Traffic blocked"
        }
    }
}

enum HelperAvailability: Equatable {
    case checking
    case notInstalled
    case needsReinstall(String)
    case ready
}

struct TrafficSnapshot: Equatable {
    var uplink: Int64 = 0
    var downlink: Int64 = 0
    var uploadSpeed: Double = 0
    var downloadSpeed: Double = 0
    var proxied: Int64 = 0
    var direct: Int64 = 0
}

struct Notice: Identifiable, Equatable {
    let id = UUID()
    var message: String
    var isError: Bool
}

@MainActor
@Observable
final class AppModel {
    private(set) var groups: [ProfileGroup]
    var preferences: Preferences {
        didSet { persistPreferences() }
    }

    private(set) var helperStatus: HelperStatus?
    private(set) var helperAvailability: HelperAvailability = .checking
    private(set) var latency: [UUID: LatencyResult] = [:]
    private(set) var testing: Set<UUID> = []
    /// Download speed per server, measured on request.
    private(set) var speeds: [UUID: LatencyResult] = [:]
    private(set) var isPingingCurrent = false
    private(set) var traffic = TrafficSnapshot()
    private(set) var tunnelIP: IPTrace?
    private(set) var realIP: IPTrace?
    private(set) var appMemory: UInt64?
    private(set) var coreMemory: UInt64?
    private(set) var refreshingGroups: Set<UUID> = []
    private(set) var isCheckingForAppUpdate = false
    /// Stable Xray releases on GitHub, newest first.
    private(set) var coreReleases: [String] = []
    private(set) var maintenanceMessage: String?
    private(set) var performance: [UUID: ServerPerformance]
    /// Recent rate samples for the dashboard sparklines (newest last, about 90 seconds).
    private(set) var metricsSamples: [MetricsSample] = []
    private(set) var launchAtLogin = false
    private(set) var loginNeedsApproval = false
    var notice: Notice?
    /// True only while the main window is on screen and not fully covered or minimized.
    var isMainWindowVisible = false {
        didSet { if isMainWindowVisible, !oldValue { Task { await sampleTraffic() } } }
    }

    private var pendingState: ConnectionState?
    private var lastPingAt: Date?
    private var tickCount = 0
    private var monitorTask: Task<Void, Never>?
    private var probeTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var wakeTask: Task<Void, Never>?
    private var automationTask: Task<Void, Never>?
    private var wakeObserver: NSObjectProtocol?
    private var wantsConnection = false
    private var lastConnectionAttempt = Date.distantPast
    private(set) var automationMessage: String?
    private var connectionRequestID = UUID()
    private var rateSampler = TrafficRateSampler()
    private var isSamplingTraffic = false
    private var lastMemorySampleAt: TimeInterval?
    private var lastChartSampleAt: TimeInterval?
    private let store: LibraryStore
    private let fetchSubscription: (URL) async throws -> FetchedSubscription
    private let helper = HelperClient()

    init(
        store: LibraryStore = LibraryStore(),
        fetchSubscription: @escaping (URL) async throws -> FetchedSubscription = SubscriptionFetcher.fetch,
        startMonitoring: Bool = true
    ) {
        self.store = store
        self.fetchSubscription = fetchSubscription
        groups = store.loadGroups()
        preferences = store.loadPreferences()
        performance = store.loadPerformance()
        guard startMonitoring else { return }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.didWake() }
        }
        monitorTask = Task { [weak self] in
            await self?.startup()
            while !Task.isCancelled {
                // Tolerance lets macOS coalesce this wakeup with other timers.
                try? await Task.sleep(for: .seconds(1), tolerance: .milliseconds(300))
                await self?.tick()
            }
        }
    }

    // MARK: - Derived state

    var connectionState: ConnectionState {
        if let pendingState { return pendingState }
        switch helperStatus?.phase {
        case .connected: return .connected
        case .connecting: return .connecting
        case .reconnecting: return .reconnecting
        case .blocked: return .blocked
        case .disconnected, nil: return wantsConnection ? .waiting : .disconnected
        }
    }

    var allProfiles: [ServerProfile] { groups.flatMap(\.profiles) }
    var hasSubscriptions: Bool { groups.contains { $0.subscription != nil } }

    var favouriteProfiles: [ServerProfile] { preferences.favouriteProfileIDs.compactMap(profile(withID:)) }
    var failoverCandidates: [ServerProfile] {
        guard let profile = activeProfile else { return [] }
        return candidatePool(for: profile)
    }

    func moveFavourite(_ profile: ServerProfile, offset: Int) {
        var ids = favouriteProfiles.map(\.id)
        guard let index = ids.firstIndex(of: profile.id), ids.indices.contains(index + offset) else { return }
        ids.swapAt(index, index + offset)
        preferences.favouriteProfileIDs = ids
        automationChanged()
    }

    func toggleFavourite(_ profile: ServerProfile) {
        if preferences.favouriteProfileIDs.contains(profile.id) { preferences.favouriteProfileIDs.removeAll { $0 == profile.id } }
        else { preferences.favouriteProfileIDs.append(profile.id) }
        automationChanged()
    }

    func ranked(_ profiles: [ServerProfile]) -> [ServerProfile] {
        ServerRanking.ranked(profiles, performance: performance)
    }

    private func candidatePool(for profile: ServerProfile) -> [ServerProfile] {
        favouriteProfiles.isEmpty ? group(containing: profile.id)?.profiles ?? [profile] : favouriteProfiles
    }

    func automationChanged() {
        guard connectionState.isActive, let profile = activeProfile else { return }
        let candidates = preferences.smartSelection ? ranked(candidatePool(for: profile)) : candidatePool(for: profile)
        let automation = ConnectionAutomation(monitorHealth: preferences.monitorHealth, automaticFailover: preferences.automaticFailover,
                                             fallbackProfiles: Array(candidates.filter { $0.id != profile.id }.prefix(16)))
        let requestID = connectionRequestID
        automationTask?.cancel()
        automationTask = Task {
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            guard !Task.isCancelled, requestID == connectionRequestID else { return }
            do {
                let status = try await helper.send(.configureAutomation(automation), timeout: .seconds(15))
                guard requestID == connectionRequestID else { return }
                apply(status)
            } catch {
                if requestID == connectionRequestID { show(error.localizedDescription, isError: true) }
            }
        }
    }

    /// Applied by the helper in place, so the tunnel stays up.
    func setNetworkAccess(_ allowed: Bool) {
        guard preferences.allowInbound != allowed else { return }
        preferences.allowInbound = allowed
        guard connectionState.isActive, helperAvailability == .ready else { return }
        let requestID = connectionRequestID
        Task {
            do {
                let status = try await helper.send(.setInboundAccess(allowed), timeout: .seconds(15))
                guard requestID == connectionRequestID else { return }
                apply(status)
            } catch {
                if requestID == connectionRequestID { show(error.localizedDescription, isError: true) }
            }
        }
    }

    func connectBest() {
        let pool = favouriteProfiles.isEmpty ? allProfiles : favouriteProfiles
        guard let best = ranked(pool).first else { return }
        connect(best)
    }

    func refreshLoginStatus() {
        launchAtLogin = LoginItem.enabled
        loginNeedsApproval = LoginItem.needsApproval
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do { try LoginItem.setEnabled(enabled) }
        catch { show(error.localizedDescription, isError: true) }
        refreshLoginStatus()
    }

    var selectedProfile: ServerProfile? {
        preferences.selectedProfileID.flatMap(profile(withID:)) ?? allProfiles.first
    }

    /// The profile the tunnel is running, falling back to the selection when idle.
    var activeProfile: ServerProfile? {
        helperStatus?.profileID.flatMap(profile(withID:)) ?? selectedProfile
    }

    var currentPing: LatencyResult? {
        guard connectionState == .connected, let id = activeProfile?.id else { return nil }
        return latency[id]
    }

    func profile(withID id: UUID) -> ServerProfile? {
        for group in groups {
            if let profile = group.profile(withID: id) { return profile }
        }
        return nil
    }

    func group(containing profileID: UUID) -> ProfileGroup? {
        groups.first { $0.profile(withID: profileID) != nil }
    }

    // MARK: - Connection

    func toggleConnection() {
        if connectionState.isActive { disconnect() } else { connect() }
    }

    var canChangeMode: Bool { pendingState == nil }

    func changeMode(_ mode: ConnectionMode) {
        guard canChangeMode, mode != preferences.connectionMode else { return }
        if connectionState.isActive, helperAvailability != .ready { return }
        preferences.connectionMode = mode
        if connectionState.isActive {
            reconnectTask?.cancel()
            connect(activeProfile)
        }
    }

    func connect(_ profile: ServerProfile? = nil, automatic: Bool = false) {
        guard pendingState == nil else { return }
        lastConnectionAttempt = Date()
        guard let selected = profile ?? selectedProfile else {
            wantsConnection = false
            if !automatic { show("Add a server first: paste a link or a subscription URL.", isError: true) }
            return
        }
        let profile = profile ?? (automatic && preferences.smartSelection ? ranked(candidatePool(for: selected)).first : nil) ?? selected
        guard helperAvailability == .ready else {
            show("Install the network helper first (Settings → Components).", isError: true)
            return
        }
        let mode = preferences.connectionMode
        if mode == .fullVPN, helperStatus?.phase == .disconnected, let other = PrimaryInterface.otherVPN() {
            automationMessage = "Waiting for the other VPN (\(other)) to disconnect."
            if !automatic { show(automationMessage ?? "Another VPN is active.", isError: true) }
            return
        }
        preferences.selectedProfileID = profile.id
        let spec = TunnelSpec(
            profile: profile,
            routing: preferences.routing,
            dns: preferences.dns,
            killSwitch: preferences.killSwitch,
            allowLAN: preferences.allowLAN,
            allowInbound: preferences.allowInbound,
            localProxy: preferences.localProxy,
            logLevel: preferences.coreLogLevel,
            automation: ConnectionAutomation(monitorHealth: preferences.monitorHealth,
                                             automaticFailover: preferences.automaticFailover,
                                             fallbackProfiles: Array((preferences.smartSelection ? ranked(candidatePool(for: profile)) : candidatePool(for: profile))
                                                .filter { $0.id != profile.id }.prefix(16))),
            mode: mode
        )
        wantsConnection = true
        automationMessage = nil
        wakeTask?.cancel()
        connectionRequestID = UUID()
        let requestID = connectionRequestID
        pendingState = .connecting
        Task {
            do {
                let status = try await helper.send(.connect(spec), timeout: .seconds(90))
                guard requestID == connectionRequestID else { return }
                apply(status)
                pendingState = nil
                lastPingAt = nil
                traffic = TrafficSnapshot()
                await afterConnect()
            } catch {
                guard requestID == connectionRequestID else { return }
                pendingState = nil
                await pollStatus()
                guard requestID == connectionRequestID else { return }
                if let activeMode = helperStatus?.mode, activeMode != mode {
                    preferences.connectionMode = activeMode
                }
                automationMessage = error.localizedDescription
                if !automatic { show(error.localizedDescription, isError: true) }
            }
        }
    }

    func disconnect() {
        wantsConnection = false
        connectionRequestID = UUID()
        let requestID = connectionRequestID
        automationMessage = nil
        wakeTask?.cancel()
        automationTask?.cancel()
        reconnectTask?.cancel()
        pendingState = .disconnecting
        Task {
            do {
                let status = try await helper.send(.disconnect)
                guard requestID == connectionRequestID else { return }
                apply(status)
            } catch {
                guard requestID == connectionRequestID else { return }
                show(error.localizedDescription, isError: true)
            }
            guard requestID == connectionRequestID else { return }
            pendingState = nil
            traffic = TrafficSnapshot()
            rateSampler = TrafficRateSampler()
            tunnelIP = nil
            await refreshRealIPDirect()
        }
    }

    /// Marks the server the power button will use. A running tunnel keeps its server
    /// until the user connects explicitly (double-click or the context menu).
    func select(_ profile: ServerProfile) {
        preferences.selectedProfileID = profile.id
    }

    /// Applies changed settings to a running tunnel, coalescing quick successive edits.
    func settingsChanged() {
        guard [.connected, .reconnecting, .blocked].contains(connectionState) else { return }
        reconnectTask?.cancel()
        reconnectTask = Task {
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            connect(activeProfile)
        }
    }

    private func afterConnect() async {
        try? await Task.sleep(for: .milliseconds(500))
        async let ping: Void = pingCurrent()
        async let addresses: Void = refreshIPs()
        _ = await (ping, addresses)
    }

    // MARK: - Ping and IPs

    func pingCurrent() async {
        guard connectionState == .connected, let port = helperStatus?.probePort, let id = activeProfile?.id, !isPingingCurrent else { return }
        isPingingCurrent = true
        lastPingAt = Date()
        let result = await HTTPProbe.latency(throughSOCKSPort: port)
        isPingingCurrent = false
        guard helperStatus?.probePort == port, connectionState == .connected else { return }
        latency[id] = result
    }

    func refreshIPs() async {
        switch connectionState {
        case .connected:
            guard let port = helperStatus?.probePort else { return }
            async let tunnel = try? HTTPProbe.trace(HTTPProbe.tunnelTraceURL, socksPort: port)
            async let real = HTTPProbe.realIP()
            let (tunnelTrace, realTrace) = await (tunnel, real)
            guard helperStatus?.probePort == port, connectionState == .connected else { return }
            tunnelIP = tunnelTrace
            if let realTrace { realIP = realTrace }
        case .disconnected:
            await refreshRealIPDirect()
        default:
            break
        }
    }

    private func refreshRealIPDirect() async {
        if let trace = await HTTPProbe.realIP() {
            realIP = trace
        }
    }

    // MARK: - Latency tests

    var isTesting: Bool { !testing.isEmpty }

    func testLatency(of profiles: [ServerProfile]) {
        runProbe(profiles, measurement: .latency)
    }

    func testSpeed(of profiles: [ServerProfile]) {
        runProbe(profiles, measurement: .downloadSpeed)
    }

    private func runProbe(_ profiles: [ServerProfile], measurement: LatencyProber.Measurement) {
        let profiles = profiles.filter { !testing.contains($0.id) }
        guard !profiles.isEmpty else { return }
        testing.formUnion(profiles.map(\.id))

        let bindInterface = helperStatus?.mode == .fullVPN && connectionState.isActive ? PrimaryInterface.current() : nil
        let killSwitchEngaged = helperStatus?.killSwitchEngaged ?? false
        let helper = helper
        let previous = probeTask
        let fingerprints = Dictionary(uniqueKeysWithValues: profiles.map { ($0.id, $0.fingerprint) })
        probeTask = Task {
            await previous?.value
            await LatencyProber(measurement: measurement).run(
                profiles,
                bindInterface: bindInterface,
                allowAddresses: { addresses in
                    guard killSwitchEngaged else { return }
                    _ = try? await helper.send(.allowProbeAddresses(addresses))
                },
                report: { [weak self] id, result in
                    guard let fingerprint = fingerprints[id] else { return }
                    await self?.record(id, result, measurement: measurement, fingerprint: fingerprint)
                }
            )
            for profile in profiles { testing.remove(profile.id) }
        }
    }

    func cancelTests() {
        probeTask?.cancel()
        testing.removeAll()
    }

    private func record(_ id: UUID, _ result: LatencyResult, measurement: LatencyProber.Measurement, fingerprint: String) {
        guard profile(withID: id)?.fingerprint == fingerprint else { return }
        switch measurement {
        case .latency: latency[id] = result
        case .downloadSpeed: speeds[id] = result
        }
        testing.remove(id)
        var history = performance[id] ?? ServerPerformance()
        switch result.value {
        case .milliseconds(let value): history.record(success: true, latency: value)
        case .megabitsPerSecond(let value): history.record(success: value > 0, speed: value)
        case .failed: history.record(success: false)
        }
        performance[id] = history
        persistPerformance()
        if preferences.smartSelection { automationChanged() }
    }

    // MARK: - Importing

    func importFromClipboard() {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else {
            show("The clipboard is empty.", isError: true)
            return
        }
        importText(text)
    }

    func importText(_ text: String) {
        let result = SubscriptionDecoder.scan(text)
        var added = 0
        if !result.profiles.isEmpty {
            let index = manualGroupIndex()
            let known = Set(groups[index].profiles.map(\.fingerprint))
            let fresh = result.profiles.filter { !known.contains($0.fingerprint) }
            groups[index].addProfiles(fresh)
            added = fresh.count
            if preferences.selectedProfileID == nil { preferences.selectedProfileID = fresh.first?.id }
            persistGroups()
        }
        for url in result.subscriptionURLs { addSubscription(url) }

        if added == 0, result.subscriptionURLs.isEmpty {
            show(result.failures.first ?? "No supported share link or subscription URL found.", isError: true)
        } else if added > 0 {
            let skipped = result.failures.isEmpty ? "" : " (\(result.failures.count) skipped)"
            show("Added \(added) server\(added == 1 ? "" : "s")\(skipped).", isError: false)
        } else if result.profiles.count > 0 {
            show("Those servers are already in your list.", isError: false)
        }
    }

    func addSubscription(_ url: URL) {
        if let existing = groups.first(where: { $0.subscription?.url == url }) {
            refreshSubscription(existing.id)
            return
        }
        let group = ProfileGroup(id: UUID(), name: url.host ?? "Subscription", subscription: Subscription(url: url), profiles: [])
        groups.append(group)
        persistGroups()
        refreshSubscription(group.id, removeOnFailure: true)
    }

    func refreshSubscription(_ groupID: UUID, removeOnFailure: Bool = false) {
        guard let subscription = groups.first(where: { $0.id == groupID })?.subscription, !refreshingGroups.contains(groupID) else { return }
        refreshingGroups.insert(groupID)
        Task {
            defer { refreshingGroups.remove(groupID) }
            do {
                let fetched = try await fetchSubscription(subscription.url)
                guard let index = groups.firstIndex(where: { $0.id == groupID }) else { return }
                let isNew = groups[index].profiles.isEmpty
                let name = (isNew ? fetched.title : nil) ?? groups[index].name
                try saveSubscription(at: index, name: name, url: subscription.url, fetched: fetched)
                if isNew { show("Imported \(fetched.profiles.count) servers from \(name).", isError: false) }
            } catch {
                if removeOnFailure { groups.removeAll { $0.id == groupID }; persistGroups() }
                show("Subscription update failed: \(error.localizedDescription)", isError: true)
            }
        }
    }

    func refreshAllSubscriptions(onlyStale: Bool = false) {
        for group in groups {
            guard let subscription = group.subscription, !onlyStale || subscription.isStale else { continue }
            refreshSubscription(group.id)
        }
    }

    func updateProfile(_ profile: ServerProfile, originalName: String) throws {
        guard let index = groups.firstIndex(where: { $0.profile(withID: profile.id) != nil }),
              let current = groups[index].profile(withID: profile.id) else {
            throw ValidationError("This server is no longer in the list.")
        }
        var profile = profile
        if profile.name == originalName { profile.name = current.name }
        profile.shareLink = current.shareLink
        guard profile != current else { return }
        try profile.validate()

        var updatedGroups = groups
        guard updatedGroups[index].replaceProfile(profile) else { return }
        try store.save(groups: updatedGroups)
        groups = updatedGroups

        if profile.fingerprint != current.fingerprint {
            latency[profile.id] = nil
            speeds[profile.id] = nil
            performance[profile.id] = nil
            persistPerformance()
            if connectionState.isActive, helperStatus?.profileID == profile.id ||
                (pendingState == .connecting && selectedProfile?.id == profile.id) {
                show("Server saved. Reconnect to apply your changes.", isError: false)
            }
            automationChanged()
        }
    }

    func moveGroup(_ groupID: UUID, toPositionOf targetID: UUID) {
        guard groupID != targetID,
              let source = groups.firstIndex(where: { $0.id == groupID }),
              let destination = groups.firstIndex(where: { $0.id == targetID }) else { return }
        var reordered = groups
        let group = reordered.remove(at: source)
        reordered.insert(group, at: destination)
        do {
            try store.save(groups: reordered)
            groups = reordered
        } catch {
            show("Could not save group order: \(error.localizedDescription)", isError: true)
        }
    }

    func updateSubscription(_ groupID: UUID, name: String, urlText: String) async throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw ValidationError("Enter a subscription name.") }
        guard let url = SubscriptionDecoder.subscriptionURL(from: urlText) else {
            throw ValidationError("Enter an HTTP or HTTPS subscription URL.")
        }
        guard let index = groups.firstIndex(where: { $0.id == groupID }),
              let subscription = groups[index].subscription else {
            throw ValidationError("This subscription is no longer in the list.")
        }
        guard !refreshingGroups.contains(groupID) else {
            throw ValidationError("This subscription is updating. Try again when it finishes.")
        }

        if url == subscription.url {
            if name != groups[index].name {
                try saveSubscription(at: index, name: name, url: url, fetched: nil)
            }
            return
        }

        try checkSubscriptionURL(url, for: groupID)
        refreshingGroups.insert(groupID)
        defer { refreshingGroups.remove(groupID) }
        let fetched = try await fetchSubscription(url)
        guard let index = groups.firstIndex(where: { $0.id == groupID }) else {
            throw ValidationError("This subscription is no longer in the list.")
        }
        try checkSubscriptionURL(url, for: groupID)
        try saveSubscription(at: index, name: name, url: url, fetched: fetched)
    }

    private func checkSubscriptionURL(_ url: URL, for groupID: UUID) throws {
        if groups.contains(where: { $0.id != groupID && $0.subscription?.url == url }) {
            throw ValidationError("Another subscription already uses this URL.")
        }
    }

    private func saveSubscription(at index: Int, name: String, url: URL, fetched: FetchedSubscription?) throws {
        var updatedGroups = groups
        updatedGroups[index].name = name
        if let fetched {
            updatedGroups[index].refreshProfiles(fetched.profiles)
            updatedGroups[index].subscription = Subscription(
                url: url, lastUpdated: Date(), usage: fetched.usage, updateIntervalHours: fetched.updateIntervalHours
            )
        }
        try store.save(groups: updatedGroups)
        groups = updatedGroups
        if fetched != nil, preferences.selectedProfileID.flatMap(profile(withID:)) == nil {
            preferences.selectedProfileID = groups[index].profiles.first?.id
        }
        reconcileGroups()
    }

    func deleteGroup(_ groupID: UUID) {
        guard groupID != ProfileGroup.manualID else { return }
        if connectionState.isActive, let id = helperStatus?.profileID, group(containing: id)?.id == groupID {
            show("Disconnect before deleting the active server's group.", isError: true)
            return
        }
        groups.removeAll { $0.id == groupID }
        persistGroups()
    }

    func deleteProfile(_ profileID: UUID) {
        guard helperStatus?.profileID != profileID || connectionState == .disconnected else {
            show("Disconnect before deleting the server in use.", isError: true)
            return
        }
        for index in groups.indices { groups[index].removeProfile(profileID) }
        latency[profileID] = nil
        if preferences.selectedProfileID == profileID { preferences.selectedProfileID = nil }
        persistGroups()
    }

    func copyShareLink(_ profile: ServerProfile) {
        copyToPasteboard(ShareLinkEncoder.link(for: profile))
        show("Link for “\(profile.name)” copied.", isError: false)
    }

    func copyShareLinks(of groupID: UUID) {
        guard let group = groups.first(where: { $0.id == groupID }), !group.profiles.isEmpty else { return }
        copyToPasteboard(group.profiles.map(ShareLinkEncoder.link(for:)).joined(separator: "\n"))
        show("\(group.profiles.count) server links copied.", isError: false)
    }

    func copySubscriptionURL(of groupID: UUID) {
        guard let url = groups.first(where: { $0.id == groupID })?.subscription?.url else { return }
        copyToPasteboard(url.absoluteString)
        show("Subscription URL copied.", isError: false)
    }

    private func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: - Components

    func installHelper() {
        runMaintenance("Installing the helper…") {
            try await HelperInstaller.install()
            self.helper.reset()
            try? await Task.sleep(for: .seconds(1))
            await self.pollStatus()
            return "The helper is installed."
        }
    }

    func uninstallHelper() {
        runMaintenance("Removing the helper…") {
            try await HelperInstaller.uninstall()
            self.helper.reset()
            self.helperStatus = nil
            self.coreMemory = nil
            self.helperAvailability = .notInstalled
            return "The helper was removed."
        }
    }

    /// Removes the helper, Slipway's data and the app itself, then quits.
    func uninstallEverything() {
        runMaintenance("Uninstalling Slipway…") {
            if self.connectionState.isActive { _ = try? await self.helper.send(.disconnect) }
            if self.helper.isInstalled { try await HelperInstaller.uninstall() }
            self.helper.reset()
            try? FileManager.default.removeItem(at: LibraryStore().directory)
            if let domain = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: domain) }
            if Bundle.main.bundleURL.pathExtension == "app" {
                try? FileManager.default.trashItem(at: Bundle.main.bundleURL, resultingItemURL: nil)
            }
            NSApp.terminate(nil)
            return ""
        }
    }

    func updateGeoAssets() {
        runMaintenance("Downloading geo files…") {
            self.apply(try await self.helper.send(.updateGeoAssets, timeout: .seconds(600)))
            return "Geo files are up to date."
        }
    }

    func checkForAppUpdate(automatically: Bool = false) {
        guard !isCheckingForAppUpdate else { return }
        guard let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              AppRelease.isAppVersion(version) else {
            if !automatically { showAppUpdateAlert("Couldn’t read this copy of Slipway’s version.") }
            return
        }
        isCheckingForAppUpdate = true
        Task {
            defer { isCheckingForAppUpdate = false }
            do {
                let release = try await AppRelease.latest()
                if release.isNewer(than: version) {
                    if automatically {
                        show("Slipway \(release.version) is available. Choose Check for Updates from the Slipway menu.", isError: false)
                    } else {
                        showAppUpdateAlert("Slipway \(release.version) is available.",
                                           detail: "You’re running Slipway \(version). Open the release page to download the update.",
                                           release: release)
                    }
                } else if !automatically {
                    showAppUpdateAlert("Slipway is up to date.", detail: "You’re running Slipway \(version).")
                }
            } catch {
                if !automatically { showAppUpdateAlert("Couldn’t check for updates.", detail: error.localizedDescription) }
            }
        }
    }

    private func showAppUpdateAlert(_ title: String, detail: String = "", release: AppRelease? = nil) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        if release != nil { alert.addButton(withTitle: "Open Release Page") }
        alert.addButton(withTitle: release == nil ? "OK" : "Later")
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn, let release {
            NSWorkspace.shared.open(release.page)
        }
    }

    var installedCores: [String] { helperStatus?.installedCores ?? [] }

    /// Installed versions plus recent releases, newest first.
    var coreVersionsToShow: [String] {
        CoreRelease.sortedDescending(Array(Set(installedCores + coreReleases.prefix(12))))
    }

    var coreUpdateAvailable: Bool {
        guard let latest = coreReleases.first, let installed = helperStatus?.coreVersion else { return false }
        return latest.compare(installed, options: .numeric) == .orderedDescending
    }

    func refreshCoreReleases() async {
        if let releases = try? await CoreReleaseChecker.releases(), !releases.isEmpty { coreReleases = releases }
    }

    func useCore(_ version: String) {
        let installing = !installedCores.contains(version)
        runMaintenance(installing ? "Downloading Xray \(version)…" : "Switching to Xray \(version)…") {
            self.apply(try await self.helper.send(.useCore(tag: "v\(version)"), timeout: .seconds(600)))
            return "Slipway now uses Xray \(version)."
        }
    }

    func removeCore(_ version: String) {
        runMaintenance("Removing Xray \(version)…") {
            self.apply(try await self.helper.send(.removeCore(version: version)))
            return "Removed Xray \(version)."
        }
    }

    /// Copies a troubleshooting report (no credentials) to the clipboard.
    func copyDiagnostics() {
        runMaintenance("Collecting diagnostics…") {
            let response = try await self.helper.exchange(.diagnostics, timeout: .seconds(30))
            var report = response.diagnostics ?? ""
            report += "\n## app\nversion=\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev") memory=\(ResourceUsage.footprint() ?? 0)"
            report += " ping=\(self.currentPing.map { "\($0.value)" } ?? "-") tunnelIP=\(self.tunnelIP?.ip ?? "-")\n"
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(report, forType: .string)
            return "Diagnostics copied to the clipboard."
        }
    }

    func addGeoFile(_ source: GeoFileSource) {
        do {
            try source.validate()
        } catch {
            show(error.localizedDescription, isError: true)
            return
        }
        runMaintenance("Downloading \(source.name)…") {
            self.apply(try await self.helper.send(.addGeoFile(source), timeout: .seconds(600)))
            return "Added \(source.name). Use it in rules as ext:\(source.name):<category>."
        }
    }

    func removeGeoFile(_ name: String) {
        runMaintenance("Removing \(name)…") {
            self.apply(try await self.helper.send(.removeGeoFile(name: name)))
            return "Removed \(name)."
        }
    }

    private func runMaintenance(_ message: String, _ work: @escaping @MainActor () async throws -> String) {
        guard maintenanceMessage == nil else { return }
        maintenanceMessage = message
        Task {
            defer { maintenanceMessage = nil }
            do {
                show(try await work(), isError: false)
            } catch HelperInstaller.InstallerError.cancelled {
                return
            } catch {
                show(error.localizedDescription, isError: true)
            }
        }
    }

    // MARK: - Monitoring

    private func startup() async {
        refreshLoginStatus()
        checkForAppUpdate(automatically: true)
        await pollStatus()
        if connectionState == .connected {
            wantsConnection = true
            Task { await afterConnect() }
        } else if preferences.autoConnect, helperAvailability == .ready {
            wantsConnection = true
            connect(automatic: true)
        } else {
            Task { await refreshRealIPDirect() }
        }
        if preferences.autoUpdateSubscriptions { refreshAllSubscriptions(onlyStale: true) }
        Task { await refreshCoreReleases() }
    }

    private func didWake() {
        guard wantsConnection, preferences.reconnectOnWake else { return }
        wakeTask?.cancel()
        let requestID = connectionRequestID
        wakeTask = Task {
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard wantsConnection, !Task.isCancelled, requestID == connectionRequestID else { return }
            await pollStatus()
            guard wantsConnection, !Task.isCancelled, requestID == connectionRequestID else { return }
            if helperStatus?.phase == .disconnected { connect(selectedProfile, automatic: true) }
            else if pendingState == nil {
                do {
                    let status = try await helper.send(.reconnect, timeout: .seconds(90))
                    guard wantsConnection, requestID == connectionRequestID else { return }
                    apply(status)
                }
                catch { show(error.localizedDescription, isError: true) }
            }
        }
    }

    /// Runs every second. Work that only feeds the window pauses while it is closed.
    private func tick() async {
        tickCount += 1
        let visible = isMainWindowVisible
        let statusInterval = visible ? 2 : 5
        if tickCount % statusInterval == 0 { await pollStatus() }
        if wantsConnection, pendingState == nil, helperAvailability == .ready,
           (helperStatus?.phase == .disconnected || (helperStatus?.phase == .blocked && helperStatus?.profileID == nil)),
           Date().timeIntervalSince(lastConnectionAttempt) >= 15 {
            connect(selectedProfile, automatic: true)
        }

        if visible {
            let uptime = ProcessInfo.processInfo.systemUptime
            if lastMemorySampleAt.map({ uptime - $0 >= 5 }) ?? true {
                lastMemorySampleAt = uptime
                appMemory = ResourceUsage.footprint()
            }
            if tickCount.isMultiple(of: 2) { await sampleTraffic() }
        }

        if connectionState == .connected, lastPingAt.map({ Date().timeIntervalSince($0) >= 60 }) ?? true {
            Task { await pingCurrent() }
        }
    }

    private func sampleTraffic() async {
        guard !isSamplingTraffic, connectionState == .connected, let port = helperStatus?.metricsPort else { return }
        isSamplingTraffic = true
        defer { isSamplingTraffic = false }
        guard let counters = try? await MetricsReader.traffic(port: port),
              helperStatus?.metricsPort == port, connectionState == .connected else { return }
        let uptime = ProcessInfo.processInfo.systemUptime
        var snapshot = TrafficSnapshot(uplink: counters.uplink, downlink: counters.downlink,
                                       proxied: counters.proxied, direct: counters.direct)
        let rates = rateSampler.sample(counters, source: port, uptime: uptime)
        snapshot.uploadSpeed = rates.upload
        snapshot.downloadSpeed = rates.download
        if traffic != snapshot { traffic = snapshot }
        if metricsSamples.last?.source != port || (lastChartSampleAt.map { uptime - $0 >= 5 } ?? true) {
            lastChartSampleAt = uptime
            let now = Date()
            let cutoff = now.addingTimeInterval(-MetricsSample.retention)
            let expired = metricsSamples.prefix { $0.date < cutoff }.count
            metricsSamples.removeFirst(max(expired, metricsSamples.count - MetricsSample.capacity + 1))
            metricsSamples.append(MetricsSample(date: now, upload: rates.upload, download: rates.download, source: port))
        }
    }

    private func pollStatus() async {
        guard helper.isInstalled else {
            helperAvailability = .notInstalled
            helperStatus = nil
            coreMemory = nil
            return
        }
        do {
            apply(try await helper.send(.status, timeout: .seconds(5)))
        } catch HelperError.clientRejected(let reason) {
            helperStatus = nil
            coreMemory = nil
            helperAvailability = .needsReinstall("The helper refused this copy of Slipway (\(reason)). Reinstall it from this copy.")
        } catch {
            helperStatus = nil
            coreMemory = nil
            helperAvailability = .needsReinstall(error.localizedDescription)
        }
    }

    private func apply(_ status: HelperStatus) {
        let previousPhase = helperStatus?.phase
        let previousProfile = helperStatus?.profileID
        if coreMemory != status.coreMemoryBytes { coreMemory = status.coreMemoryBytes }
        var connectionStatus = status
        connectionStatus.coreMemoryBytes = nil
        if helperStatus != connectionStatus { helperStatus = connectionStatus }
        if status.phase != .connected {
            traffic.uploadSpeed = 0
            traffic.downloadSpeed = 0
        }
        if previousProfile != status.profileID, status.phase == .connected, let id = status.profileID {
            preferences.selectedProfileID = id
            if previousProfile != nil, previousPhase != .disconnected { show("Connected to \(profile(withID: id)?.name ?? "another server").", isError: false) }
        }
        var performanceChanged = false
        let knownProfiles = Set(allProfiles.map(\.id))
        for event in status.healthEvents ?? [] where knownProfiles.contains(event.profileID) && (event.state == .healthy || event.state == .degraded) {
            var history = performance[event.profileID] ?? ServerPerformance()
            guard history.lastHealthCheck.map({ $0 < event.checkedAt }) ?? true else { continue }
            if history.updatedAt.map({ $0 <= event.checkedAt }) ?? true {
                history.record(success: event.state == .healthy, latency: event.latencyMilliseconds, now: event.checkedAt)
            }
            history.lastHealthCheck = event.checkedAt
            performance[event.profileID] = history
            performanceChanged = true
        }
        if performanceChanged { persistPerformance() }
        helperAvailability = status.protocolVersion == HelperConstants.protocolVersion
            ? .ready
            : .needsReinstall("The helper is from a different Slipway version.")
        if previousPhase != nil, previousPhase != .connected, status.phase == .connected, pendingState == nil {
            Task { await afterConnect() }
        }
    }

    // MARK: - Persistence and notices

    func show(_ message: String, isError: Bool) {
        let notice = Notice(message: message, isError: isError)
        self.notice = notice
        Task {
            try? await Task.sleep(for: .seconds(isError ? 8 : 4))
            if self.notice == notice { self.notice = nil }
        }
    }

    private func manualGroupIndex() -> Int {
        if let index = groups.firstIndex(where: \.isManual) { return index }
        groups.insert(.manual(), at: 0)
        return 0
    }

    private func persistGroups() {
        do { try store.save(groups: groups) } catch { show("Could not save servers: \(error.localizedDescription)", isError: true) }
        reconcileGroups()
    }

    private func reconcileGroups() {
        let known = Set(allProfiles.map(\.id))
        preferences.favouriteProfileIDs.removeAll { !known.contains($0) }
        persistPerformance()
        automationChanged()
    }

    private func persistPerformance() {
        let known = Set(allProfiles.map(\.id))
        performance = performance.filter { known.contains($0.key) }
        do { try store.save(performance: performance) }
        catch { show("Could not save server measurements.", isError: true) }
    }

    private func persistPreferences() {
        do { try store.save(preferences: preferences) } catch { show("Could not save settings: \(error.localizedDescription)", isError: true) }
    }
}
