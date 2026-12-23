import SlipwayKit
import SwiftUI

struct SettingsView: View {
    @State private var page: Page = .connection
    @State private var hoveredPage: Page?
    @State private var customDNS = ""

    private enum Page: String, CaseIterable {
        case connection = "Connection"
        case automation = "Automation"
        case proxy = "Proxy"
        case routing = "Routing"
        case components = "Components"

        var symbol: String {
            switch self {
            case .connection: "network"
            case .automation: "wand.and.stars"
            case .proxy: "point.3.connected.trianglepath.dotted"
            case .routing: "arrow.triangle.branch"
            case .components: "shippingbox"
            }
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(SlipwayTheme.border).frame(width: 1)
            VStack(spacing: 0) {
                PanelHeading(title: page.rawValue, symbol: page.symbol)
                    .padding(.horizontal, 20)
                    .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                    .background(SlipwayTheme.chrome)
                PanelDivider()
                switch page {
                case .connection: ConnectionSettings(customDNS: $customDNS)
                case .automation: AutomationSettings()
                case .proxy: ProxySettings()
                case .routing: RoutingSettings()
                case .components: ComponentsSettings()
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .background(SlipwayTheme.panel)
        }
        .frame(width: 740, height: 580)
        .background(SlipwayTheme.panel)
        .tint(SlipwayTheme.accent)
        .preferredColorScheme(.dark)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Settings")
                .font(.system(size: 14, weight: .semibold))
                .padding(.horizontal, 10)
                .padding(.bottom, 13)
                .accessibilityAddTraits(.isHeader)
            ForEach(Page.allCases, id: \.self) { item in
                let selected = page == item
                Button { page = item } label: {
                    HStack(spacing: 9) {
                        Image(systemName: item.symbol)
                            .foregroundStyle(selected ? SlipwayTheme.blue : SlipwayTheme.muted)
                            .frame(width: 18)
                        Text(item.rawValue)
                            .foregroundStyle(selected ? Color.primary : SlipwayTheme.muted)
                    }
                    .font(.system(size: 12, weight: selected ? .semibold : .medium))
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                    .background(
                        selected ? SlipwayTheme.blue.opacity(0.12) : .white.opacity(hoveredPage == item ? 0.05 : 0),
                        in: RoundedRectangle(cornerRadius: 7)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    if hovering { hoveredPage = item }
                    else if hoveredPage == item { hoveredPage = nil }
                }
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.top, 20)
        .frame(width: 170)
        .background(SlipwayTheme.inset)
    }
}

private struct AutomationSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section("Startup") {
                Toggle("Launch Slipway at login", isOn: Binding(get: { model.launchAtLogin || model.loginNeedsApproval }, set: { model.setLaunchAtLogin($0) }))
                if model.loginNeedsApproval {
                    Button("Approve Slipway in Login Items…") { LoginItem.openSettings() }
                }
                Toggle("Connect automatically when Slipway opens", isOn: $model.preferences.autoConnect)
                Toggle("Restore the connection after waking", isOn: $model.preferences.reconnectOnWake)
                Text("Manual Disconnect stays disconnected until you connect again or relaunch with auto-connect enabled.")
                    .font(.caption).foregroundStyle(SlipwayTheme.muted)
            }
            Section("Health and recovery") {
                Toggle("Monitor DNS and HTTPS through the tunnel", isOn: $model.preferences.monitorHealth)
                Text("Checks run about every 20 seconds while connected, even with the window closed. Three failed rounds trigger recovery. Offline periods wait for the network.")
                    .font(.caption).foregroundStyle(SlipwayTheme.muted)
                Toggle("Switch to another server when recovery fails", isOn: $model.preferences.automaticFailover)
                    .disabled(!model.preferences.monitorHealth)
                Toggle("Choose at startup and rank servers by recent quality", isOn: $model.preferences.smartSelection)
                Text("Quality uses recent reliability, delay and explicit download tests. A manual server selection is respected. Switching servers can interrupt existing calls or downloads.")
                    .font(.caption).foregroundStyle(SlipwayTheme.muted)
            }
            Section("Fallback group") {
                Text(model.favouriteProfiles.isEmpty
                     ? "Star servers in the main window to choose a fallback group. Until then, the active server's group is used."
                     : "Only starred servers are fallback candidates. Order them below, or enable quality selection to rank them automatically. Up to 16 alternatives are used.")
                    .font(.caption).foregroundStyle(SlipwayTheme.muted)
                ForEach(model.favouriteProfiles) { profile in
                    HStack {
                        Text(profile.name).lineLimit(1)
                        Spacer()
                        Button { model.moveFavourite(profile, offset: -1) } label: { Image(systemName: "chevron.up") }
                            .quickHelp("Try this server earlier")
                            .disabled(model.favouriteProfiles.first?.id == profile.id)
                        Button { model.moveFavourite(profile, offset: 1) } label: { Image(systemName: "chevron.down") }
                            .quickHelp("Try this server later")
                            .disabled(model.favouriteProfiles.last?.id == profile.id)
                    }.buttonStyle(.borderless)
                }
                Button("Test Candidate Delays") { model.testLatency(of: model.failoverCandidates) }
                    .disabled(model.failoverCandidates.isEmpty || model.isTesting)
            }
        }
        .panelForm()
        .onAppear { model.refreshLoginStatus() }
        .onChange(of: model.preferences.monitorHealth) { model.automationChanged() }
        .onChange(of: model.preferences.automaticFailover) { model.automationChanged() }
        .onChange(of: model.preferences.smartSelection) { model.automationChanged() }
    }
}

private struct ConnectionSettings: View {
    @Environment(AppModel.self) private var model
    @Binding var customDNS: String

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Toggle("Kill switch", isOn: $model.preferences.killSwitch)
                Text("If the tunnel drops, all traffic stays blocked until it is back or you disconnect.")
                    .font(.caption).foregroundStyle(SlipwayTheme.muted)
                Toggle("Allow local network while connected", isOn: $model.preferences.allowLAN)
                Text("Printers, file shares and your router stay reachable.")
                    .font(.caption).foregroundStyle(SlipwayTheme.muted)
            }
            .disabled(model.preferences.connectionMode == .proxy)
            Section("DNS") {
                Picker("Send lookups", selection: $model.preferences.dns.route) {
                    ForEach(DNSPolicy.Route.allCases) { Text($0.displayName).tag($0) }
                }
                if model.preferences.dns.route == .direct {
                    Text("Use this only when DNS through the tunnel fails. Your network and the DNS server can see which sites you look up; the traffic itself still uses the tunnel. IP-based routing rules, including the IP half of the Iran bypass, don't apply to most websites in this mode. If lookups still fail, try another method, or your router's or provider's DNS address below.")
                        .font(.caption).foregroundStyle(.orange)
                }
                Picker("Method", selection: $model.preferences.dns.transport) {
                    ForEach(DNSPolicy.Transport.allCases) { Text($0.displayName).tag($0) }
                }
                Picker("Servers", selection: $model.preferences.dns.servers) {
                    ForEach(DNSPolicy.presets) { preset in
                        Text("\(preset.name) (\(preset.servers.joined(separator: ", ")))").tag(preset.servers)
                    }
                    if !DNSPolicy.presets.contains(where: { $0.servers == model.preferences.dns.servers }) {
                        Text(model.preferences.dns.servers.joined(separator: ", ")).tag(model.preferences.dns.servers)
                    }
                }
                HStack {
                    TextField("Custom servers", text: $customDNS, prompt: Text("1.1.1.1, 8.8.8.8"))
                    Button("Use") {
                        let servers = customDNS.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                        let policy = DNSPolicy(transport: model.preferences.dns.transport, servers: servers, route: model.preferences.dns.route)
                        do {
                            try policy.validate()
                            model.preferences.dns = policy
                            customDNS = ""
                        } catch {
                            model.show(error.localizedDescription, isError: true)
                        }
                    }
                    .disabled(customDNS.isEmpty)
                }
                Text("Through the tunnel, your network never sees your DNS queries. Apps that send plain DNS outside the tunnel are blocked either way. TCP opens a fresh connection per lookup, which stays reliable through proxies; UDP and HTTPS reuse one connection that some servers drop.")
                    .font(.caption).foregroundStyle(SlipwayTheme.muted)
            }
            Section("Subscriptions") {
                Toggle("Update subscriptions when Slipway opens", isOn: $model.preferences.autoUpdateSubscriptions)
            }
        }
        .panelForm()
        .onChange(of: model.preferences.allowLAN) { model.settingsChanged() }
        .onChange(of: model.preferences.killSwitch) { model.settingsChanged() }
        .onChange(of: model.preferences.dns) { model.settingsChanged() }
    }
}

private struct ProxySettings: View {
    @Environment(AppModel.self) private var model
    @State private var draft = LocalProxySettings()
    @State private var customAddress = ""

    private static let addresses = [("This Mac only (127.0.0.1)", "127.0.0.1"), ("All networks (0.0.0.0)", "0.0.0.0")]
    private var proxyMode: Bool { model.preferences.connectionMode == .proxy }

    var body: some View {
        Form {
            Section {
                if proxyMode {
                    Text("Proxy mode offers SOCKS5 and HTTP on 127.0.0.1. Set one of these ports in each app you want to proxy.")
                        .font(.caption).foregroundStyle(SlipwayTheme.muted)
                } else {
                    Toggle("SOCKS5 and HTTP proxy while connected", isOn: $draft.enabled)
                    Text("Apps that support a proxy can use these ports. Traffic follows the same routing rules as the tunnel.")
                        .font(.caption).foregroundStyle(SlipwayTheme.muted)
                }
            }
            Section("Ports") {
                LabeledContent("SOCKS5") { TextField("", value: $draft.socksPort, format: .number.grouping(.never)).frame(width: 90) }
                LabeledContent("HTTP") { TextField("", value: $draft.httpPort, format: .number.grouping(.never)).frame(width: 90) }
            }
            .disabled(!draft.enabled && !proxyMode)
            if !proxyMode {
                Section("Listen on") {
                    Picker("Address", selection: $draft.listenAddress) {
                        ForEach(Self.addresses, id: \.1) { Text($0.0).tag($0.1) }
                        if !Self.addresses.contains(where: { $0.1 == draft.listenAddress }) {
                            Text(draft.listenAddress).tag(draft.listenAddress)
                        }
                    }
                    HStack {
                        TextField("Other address", text: $customAddress, prompt: Text("192.168.1.52"))
                        Button("Use") {
                            draft.listenAddress = customAddress.trimmingCharacters(in: .whitespaces)
                            customAddress = ""
                        }
                        .disabled(customAddress.isEmpty)
                    }
                    if !draft.isLoopback {
                        Label(
                            draft.requiresAuth
                                ? "Other devices on your network can use this proxy with the username and password below."
                                : "Without a username and password, anyone on your network can use this proxy.",
                            systemImage: "exclamationmark.triangle"
                        )
                        .font(.caption)
                        .foregroundStyle(draft.requiresAuth ? Color.secondary : Color.orange)
                    }
                }
                .disabled(!draft.enabled)
            }
            Section("Authentication (optional)") {
                TextField("Username", text: $draft.username)
                SecureField("Password", text: $draft.password)
            }
            .disabled(!draft.enabled && !proxyMode)
            Section {
                HStack {
                    Spacer()
                    Button("Revert") { draft = model.preferences.localProxy }
                        .disabled(draft == model.preferences.localProxy)
                    Button("Apply") { apply() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(draft == model.preferences.localProxy)
                }
            }
        }
        .panelForm()
        .onAppear { draft = model.preferences.localProxy }
    }

    private func apply() {
        do {
            try (proxyMode ? draft.loopbackOnly : draft).validate()
            model.preferences.localProxy = draft
            model.settingsChanged()
        } catch {
            model.show(error.localizedDescription, isError: true)
        }
    }
}

private struct RoutingSettings: View {
    @Environment(AppModel.self) private var model
    @State private var editor: RuleEditorTarget?

    var body: some View {
        @Bindable var model = model
        Form {
            Section("Presets (Chocolate4U geo files)") {
                Toggle("Iranian sites and IPs go direct", isOn: $model.preferences.routing.bypassIran)
                Toggle("Block ads", isOn: $model.preferences.routing.blockAds)
                Toggle("Block malware, phishing and crypto miners", isOn: $model.preferences.routing.blockMalware)
                Toggle("Block QUIC (HTTP/3) so browsers use TCP", isOn: $model.preferences.routing.blockQUIC)
            }
            Section {
                HStack {
                    Text(model.preferences.routing.customRules.isEmpty
                         ? "No custom rules yet."
                         : "\(model.preferences.routing.customRules.count) rules")
                        .foregroundStyle(SlipwayTheme.muted)
                    Spacer()
                    Button {
                        editor = RuleEditorTarget(rule: nil)
                    } label: {
                        Label("Add Rule…", systemImage: "plus")
                    }
                }
                if model.preferences.routing.customRules.isEmpty {
                    Text("Examples: example.com, *.example.*, full:api.example.com, 1.2.3.0/24, geosite:google, geoip:ir")
                        .font(.caption).foregroundStyle(SlipwayTheme.muted)
                }
                ForEach($model.preferences.routing.customRules) { $rule in
                    HStack {
                        Text(rule.matcher.kindName)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 52, alignment: .leading)
                        Text(rule.displayValue).font(.system(.body, design: .monospaced)).lineLimit(1)
                            .quickHelp(rule.matcher.explanation)
                        Spacer()
                        Button {
                            editor = RuleEditorTarget(rule: rule)
                        } label: {
                            Image(systemName: "pencil")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Edit \(rule.displayValue)")
                        Picker("", selection: $rule.action) {
                            ForEach(RouteAction.allCases) { Text($0.displayName).tag($0) }
                        }
                        .labelsHidden()
                        .fixedSize()
                        Button {
                            // Read the id before mutating: `rule` reads through the binding back into
                            // model.preferences, which would overlap removeAll's write access (exclusivity abort).
                            let id = rule.id
                            model.preferences.routing.customRules.removeAll { $0.id == id }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Delete \(rule.displayValue)")
                    }
                }
                .onMove { model.preferences.routing.customRules.move(fromOffsets: $0, toOffset: $1) }
            } header: {
                Text("Custom rules")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Custom rules are checked first, top to bottom. Anything not matched goes through the proxy.")
                    let added = (model.helperStatus?.geoAssets ?? []).filter { !$0.isBuiltIn }.map(\.name)
                    if !added.isEmpty {
                        Text("Added geo files: \(added.joined(separator: ", ")). Use them as ext:<file>:<category>.")
                    }
                }
                .font(.caption).foregroundStyle(SlipwayTheme.muted)
            }
        }
        .panelForm()
        .onChange(of: model.preferences.routing) { model.settingsChanged() }
        .sheet(item: $editor) { target in RuleEditorSheet(editing: target.rule) }
    }

}

private struct RuleEditorTarget: Identifiable {
    let id = UUID()
    let rule: RouteRule?
}

/// Adds custom routing rules (several at once, one per line or comma-separated) or edits one.
private struct RuleEditorSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let editing: RouteRule?
    @State private var text: String
    @State private var action: RouteAction
    @FocusState private var focused: Bool

    init(editing: RouteRule?) {
        self.editing = editing
        _text = State(initialValue: editing?.displayValue ?? "")
        _action = State(initialValue: editing?.action ?? .direct)
    }

    private var entries: [String] {
        text.split(whereSeparator: { $0 == "\n" || $0 == "," || $0 == " " || $0 == "\t" })
            .map(String.init)
            .filter { !$0.isEmpty }
    }

    private var parsed: [(entry: String, result: Result<RouteMatcher, Error>)] {
        entries.map { entry in (entry, Result { try RouteMatcher(parsing: entry) }) }
    }

    /// Matchers already in the rule list (other than the one being edited).
    private var existing: Set<RouteMatcher> {
        Set(model.preferences.routing.customRules.filter { $0.id != editing?.id }.map(\.matcher))
    }

    /// Indices of parsed entries that would add nothing: already a rule, or repeated earlier in the input.
    /// `*.example.com` and `example.com` are the same rule, so this is where a silent no-op would come from.
    private func duplicateIndices(_ parsed: [(entry: String, result: Result<RouteMatcher, Error>)]) -> Set<Int> {
        var seen = existing
        var duplicates = Set<Int>()
        for (index, item) in parsed.enumerated() {
            guard let matcher = try? item.result.get() else { continue }
            if !seen.insert(matcher).inserted { duplicates.insert(index) }
        }
        return duplicates
    }

    var body: some View {
        let parsed = parsed
        let duplicates = duplicateIndices(parsed)
        let newCount = parsed.count - duplicates.count
        let valid = !parsed.isEmpty && parsed.allSatisfy { (try? $0.result.get()) != nil }
            && (editing == nil || parsed.count == 1) && newCount > 0
        PanelSheet(title: editing == nil ? "Add routing rules" : "Edit routing rule", symbol: "arrow.triangle.branch") {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(editing == nil ? "Domains, IPs or categories, one per line" : "Domain, IP or category")
                        .font(.callout.weight(.medium))
                    TextEditor(text: $text)
                        .font(.system(size: 14, design: .monospaced))
                        .scrollContentBackground(.hidden)
                        .padding(8)
                        .frame(height: editing == nil ? 110 : 44)
                        .panelInset()
                        .focused($focused)
                        .accessibilityLabel("Rule values")
                }

                if !parsed.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(Array(parsed.enumerated()), id: \.offset) { index, item in
                            switch item.result {
                            case .success(let matcher) where duplicates.contains(index):
                                Label("Already a rule: \(matcher.displayValue) (\(matcher.explanation))",
                                      systemImage: "info.circle")
                                    .foregroundStyle(.orange)
                            case .success(let matcher):
                                Label {
                                    Text(matcher.explanation)
                                } icon: {
                                    Text(matcher.kindName)
                                        .font(.caption2.weight(.semibold))
                                        .frame(width: 58, alignment: .leading)
                                }
                                .foregroundStyle(SlipwayTheme.muted)
                            case .failure(let error):
                                Label(error.localizedDescription, systemImage: "exclamationmark.circle")
                                    .foregroundStyle(.red)
                            }
                        }
                        if editing != nil, parsed.count > 1 {
                            Label("Edit one value at a time.", systemImage: "exclamationmark.circle").foregroundStyle(.red)
                        }
                    }
                    .font(.caption)
                }

                Picker("Send matching traffic", selection: $action) {
                    ForEach(RouteAction.allCases) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.segmented)

                VStack(alignment: .leading, spacing: 3) {
                    Text("example.com — the domain and its subdomains (same as *.example.com)")
                    Text("api-*.example.com, *.example.*, *google* — wildcards; * matches anything")
                    Text("full:api.example.com — only that exact name · keyword:tars — any domain containing it")
                    Text("1.2.3.4, 10.0.0.0/8 — IPs and ranges · geosite:google, geoip:ir, ext:file.dat:category")
                }
                .font(.caption)
                .foregroundStyle(SlipwayTheme.muted)
            }
            .padding(20)
        } actions: {
            Button("Cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(editing == nil ? (newCount > 1 ? "Add \(newCount) Rules" : "Add Rule") : "Save", action: save)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!valid)
        }
        .frame(width: 560)
        .onAppear { focused = true }
    }

    private func save() {
        let matchers = parsed.compactMap { item in
            (try? item.result.get()).map { (matcher: $0, wildcard: RouteMatcher.isWrittenAsWildcard(item.entry, $0)) }
        }
        guard !matchers.isEmpty else { return }
        var rules = model.preferences.routing.customRules
        if let editing, let index = rules.firstIndex(where: { $0.id == editing.id }), let first = matchers.first {
            rules[index].matcher = first.matcher
            rules[index].writtenAsWildcard = first.wildcard
            rules[index].action = action
        } else {
            var existing = Set(rules.map(\.matcher))
            for item in matchers where existing.insert(item.matcher).inserted {
                rules.append(RouteRule(matcher: item.matcher, action: action, writtenAsWildcard: item.wildcard))
            }
        }
        model.preferences.routing.customRules = rules
        dismiss()
    }
}

private struct ComponentsSettings: View {
    @Environment(AppModel.self) private var model
    @State private var addingGeoFile = false

    var body: some View {
        let busy = model.maintenanceMessage != nil
        let ready = model.helperAvailability == .ready
        Form {
            if let message = model.maintenanceMessage {
                Section {
                    HStack { ProgressView().controlSize(.small); Text(message) }
                }
            }
            Section("Network helper") {
                LabeledContent("Status") { helperStatusText }
                Text("The helper runs as root to create the tunnel, set DNS and enforce the kill switch. It only accepts requests from this copy of Slipway.")
                    .font(.caption).foregroundStyle(SlipwayTheme.muted)
                HStack {
                    Button(model.helperAvailability == .notInstalled ? "Install Helper" : "Reinstall Helper") { model.installHelper() }
                    if model.helperAvailability != .notInstalled {
                        Button("Uninstall Helper", role: .destructive) { model.uninstallHelper() }
                    }
                }
                .disabled(busy || model.connectionState.isActive)
            }
            coreSection(busy: busy, ready: ready)
            geoSection(busy: busy, ready: ready)
            Section("Troubleshooting") {
                @Bindable var model = model
                Picker("Core log detail", selection: $model.preferences.coreLogLevel) {
                    Text("Warnings").tag(CoreLogLevel.warning)
                    Text("Info").tag(CoreLogLevel.info)
                    Text("Debug").tag(CoreLogLevel.debug)
                }
                .onChange(of: model.preferences.coreLogLevel) { model.settingsChanged() }
                Button("Copy Diagnostics") { model.copyDiagnostics() }
                    .disabled(busy || !ready)
                Text("Copies the firewall rules, routes, DNS settings and core log. Server passwords and IDs are not included.")
                    .font(.caption).foregroundStyle(SlipwayTheme.muted)
            }
            if let log = model.helperStatus?.recentLog, !log.isEmpty {
                Section("Recent core log") {
                    ScrollView {
                        Text(log.joined(separator: "\n"))
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(10)
                    .frame(height: 100)
                    .panelInset()
                }
            }
        }
        .panelForm()
        .sheet(isPresented: $addingGeoFile) { AddGeoFileSheet() }
        .task { if model.coreReleases.isEmpty { await model.refreshCoreReleases() } }
    }

    private func coreSection(busy: Bool, ready: Bool) -> some View {
        Section {
            LabeledContent("In use", value: model.helperStatus?.coreVersion.map { "v\($0)" } ?? "—")
            ForEach(model.coreVersionsToShow, id: \.self) { version in
                CoreVersionRow(version: version)
            }
            .disabled(busy || !ready)
            if model.coreVersionsToShow.isEmpty {
                Text("Loading versions from GitHub…").foregroundStyle(.secondary)
            }
        } header: {
            HStack {
                Text("Xray core")
                Spacer()
                Button("Refresh") { Task { await model.refreshCoreReleases() } }
                    .buttonStyle(.borderless)
                    .font(.caption)
            }
        } footer: {
            Text("Up to \(CoreRelease.maximumInstalled) versions are kept; the oldest unused one is removed when you add another. Downloads are checked against the release's SHA-256 digest.")
                .font(.caption).foregroundStyle(SlipwayTheme.muted)
        }
    }

    private func geoSection(busy: Bool, ready: Bool) -> some View {
        Section {
            let assets = model.helperStatus?.geoAssets ?? []
            if assets.isEmpty {
                Text("No geo files installed").foregroundStyle(.secondary)
            }
            ForEach(assets, id: \.name) { asset in
                GeoAssetRow(asset: asset)
            }
            .disabled(busy || !ready)
            HStack {
                Button("Update All") { model.updateGeoAssets() }
                Menu("Add from Chocolate4U") {
                    let added = Set(assets.map(\.name))
                    ForEach(GeoFileSource.chocolatePresets.filter { !added.contains($0.name) }) { preset in
                        Button("\(preset.name) — \(preset.kind.displayName)") { model.addGeoFile(preset) }
                    }
                }
                .fixedSize()
                Button("Add Custom…") { addingGeoFile = true }
            }
            .disabled(busy || !ready)
        } header: {
            Text("Geo files")
        } footer: {
            Text("Built-in rules use geoip.dat and geosite.dat from Chocolate4U/Iran-v2ray-rules. Added files can be used in routing rules as ext:<file>:<category>.")
                .font(.caption).foregroundStyle(SlipwayTheme.muted)
        }
    }

    @ViewBuilder
    private var helperStatusText: some View {
        switch model.helperAvailability {
        case .checking: Text("Checking…").foregroundStyle(.secondary)
        case .notInstalled: Text("Not installed").foregroundStyle(.orange)
        case .needsReinstall(let reason): Text("Needs reinstall").foregroundStyle(.orange).quickHelp(reason)
        case .ready: Text("Running").foregroundStyle(SlipwayTheme.green)
        }
    }
}

private struct CoreVersionRow: View {
    @Environment(AppModel.self) private var model
    let version: String

    var body: some View {
        let active = model.helperStatus?.coreVersion == version
        let installed = model.installedCores.contains(version)
        HStack(spacing: 8) {
            Image(systemName: active ? "checkmark.circle.fill" : (installed ? "circle" : "arrow.down.circle"))
                .foregroundStyle(active ? SlipwayTheme.green : SlipwayTheme.muted)
            Text("v\(version)").font(.system(.body, design: .monospaced))
            if version == model.coreReleases.first { ProtocolTag(title: "Latest", color: SlipwayTheme.blue) }
            if installed && !active { ProtocolTag(title: "Installed", color: SlipwayTheme.muted) }
            Spacer()
            if active {
                Text("In use").font(.caption).foregroundStyle(SlipwayTheme.muted)
            } else {
                Button(installed ? "Use" : "Download & Use") { model.useCore(version) }
                if installed {
                    Button(role: .destructive) { model.removeCore(version) } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                        .quickHelp("Remove this version")
                }
            }
        }
    }
}

private struct GeoAssetRow: View {
    @Environment(AppModel.self) private var model
    let asset: GeoAssetInfo

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(asset.name).font(.system(.body, design: .monospaced))
                    if let kind = asset.kind { ProtocolTag(title: kind == .ips ? "IPs" : "Domains", color: SlipwayTheme.muted) }
                    if asset.isBuiltIn { ProtocolTag(title: "Built in", color: SlipwayTheme.blue) }
                    if let source = asset.source, source.checksumURL == nil {
                        Image(systemName: "exclamationmark.shield")
                            .foregroundStyle(.orange)
                            .quickHelp("No checksum: only HTTPS protects this download")
                    }
                }
                Text("\(Format.bytes(asset.size)) · \(asset.modifiedAt.formatted(date: .abbreviated, time: .shortened))\(asset.source.flatMap(\.url.host).map { " · \($0)" } ?? "")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if !asset.isBuiltIn {
                Button(role: .destructive) { model.removeGeoFile(asset.name) } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
                    .quickHelp("Remove this geo file")
            }
        }
    }
}

private struct AddGeoFileSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var url = ""
    @State private var checksumURL = ""
    @State private var kind: GeoFileSource.Kind = .domains

    var body: some View {
        PanelSheet(title: "Add geo file", symbol: "globe") {
            VStack(alignment: .leading, spacing: 12) {
                Card {
                    VStack(alignment: .leading, spacing: 12) {
                        LabeledContent("File name") {
                            TextField("File name", text: $name, prompt: Text("my-rules.dat"))
                        }
                        LabeledContent("Download URL") {
                            TextField("Download URL", text: $url, prompt: Text("https://…/my-rules.dat"))
                        }
                        LabeledContent("Checksum URL") {
                            TextField("Checksum URL (optional)", text: $checksumURL, prompt: Text("Optional"))
                        }
                        Picker("Contains", selection: $kind) {
                            ForEach(GeoFileSource.Kind.allCases, id: \.self) { Text($0.displayName).tag($0) }
                        }
                    }
                    .textFieldStyle(.roundedBorder)
                }
                Text("Rules use it as ext:\(name.isEmpty ? "file.dat" : name):<category>. Without a checksum URL only HTTPS protects the download.")
                    .font(.caption)
                    .foregroundStyle(SlipwayTheme.muted)
            }
            .padding(20)
        } actions: {
            Button("Cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("Add", action: addFile)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(name.isEmpty || URL(string: url) == nil)
        }
        .frame(width: 540)
    }

    private func addFile() {
        guard let link = URL(string: url.trimmingCharacters(in: .whitespaces)) else { return }
        let checksum = checksumURL.trimmingCharacters(in: .whitespaces)
        model.addGeoFile(GeoFileSource(
            name: name.trimmingCharacters(in: .whitespaces),
            url: link,
            checksumURL: checksum.isEmpty ? nil : URL(string: checksum),
            kind: kind
        ))
        dismiss()
    }
}
