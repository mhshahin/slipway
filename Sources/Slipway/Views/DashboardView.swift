import SlipwayKit
import SwiftUI

struct DashboardView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let state = model.connectionState
        let proxyMode = model.preferences.connectionMode == .proxy

        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 20) {
                    connection(state)
                        .padding(.top, 20)
                        .padding(.bottom, 4)
                    if let profile = model.activeProfile {
                        activeServer(profile)
                    }
                    DashboardTraffic()
                    Card {
                        HStack(spacing: 12) {
                            IPTile(title: proxyMode ? "Proxy IP" : "Tunnel IP", trace: state == .connected ? model.tunnelIP : nil)
                            Rectangle().fill(SlipwayTheme.border).frame(width: 1, height: 38)
                            IPTile(title: proxyMode ? "System IP" : "Real IP", trace: model.realIP)
                        }
                        .frame(minHeight: 42)
                    }
                    if proxyMode || model.preferences.localProxy.enabled {
                        let settings = model.preferences.localProxy
                        ProxyCard(settings: proxyMode ? settings.loopbackOnly : settings, isLive: state == .connected)
                    }
                    if !proxyMode {
                        killSwitch
                    }
                }
                .padding(20)
            }
            .scrollBounceBehavior(.basedOnSize)
            DashboardFooter()
                .padding(.horizontal, 20)
        }
        .background {
            LinearGradient(colors: [SlipwayTheme.chrome, SlipwayTheme.inset], startPoint: .top, endPoint: .bottom)
        }
    }

    private func connection(_ state: ConnectionState) -> some View {
        VStack(spacing: 6) {
            PowerButton(state: state, action: model.toggleConnection)
                .padding(.bottom, 17)
            if state == .connected, let since = model.helperStatus?.connectedSince {
                TimelineView(.periodic(from: since, by: 1)) { context in
                    Text(Format.duration(since: since, now: context.date))
                        .font(.system(size: 25, weight: .semibold, design: .monospaced))
                        .accessibilityLabel("Connected for \(Format.duration(since: since, now: context.date))")
                }
            }
            ConnectionBadge(state: state)
            if state == .blocked {
                Text("Kill switch is holding traffic")
                    .font(.caption)
                    .foregroundStyle(.red)
            } else if state == .waiting {
                Text(model.automationMessage ?? "Waiting for the network; retrying automatically")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
            }
            if let health = model.helperStatus?.health {
                let healthy = health.state == .healthy
                let mode = model.preferences.connectionMode == .proxy ? "Proxy" : "Tunnel"
                Text(healthy ? "\(mode) healthy" : health.message)
                    .font(.caption)
                    .foregroundStyle(healthy ? SlipwayTheme.muted : .orange)
                    .lineLimit(2)
                    .quickHelp(health.message)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func activeServer(_ profile: ServerProfile) -> some View {
        Card {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        ProtocolBadge(proxyProtocol: profile.proxyProtocol)
                        Text(profile.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    }
                    Text(model.group(containing: profile.id)?.name ?? profile.summary)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(SlipwayTheme.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                PingButton()
            }
            .frame(minHeight: 46)
        }
    }

    private var killSwitch: some View {
        @Bindable var model = model
        let enabled = model.preferences.killSwitch
        let color = enabled ? SlipwayTheme.green : SlipwayTheme.muted
        return Card {
            Toggle(isOn: $model.preferences.killSwitch) {
                HStack(spacing: 12) {
                    Image(systemName: "checkmark.shield")
                        .foregroundStyle(color)
                        .frame(width: 32, height: 32)
                        .background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(color.opacity(0.22)))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Kill switch").font(.system(size: 12, weight: .semibold))
                        Text("Block all traffic if the tunnel drops")
                            .font(.system(size: 11))
                            .foregroundStyle(SlipwayTheme.muted)
                    }
                    Spacer(minLength: 8)
                }
            }
            .toggleStyle(.switch)
            .onChange(of: model.preferences.killSwitch) { model.settingsChanged() }
        }
    }
}

private struct DashboardTraffic: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let samples = recentSamples
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                StatTile(symbol: "arrow.up", title: "Upload", value: Format.speed(model.traffic.uploadSpeed),
                         detail: Format.bytes(model.traffic.uplink), color: SlipwayTheme.blue, samples: samples.map(\.upload))
                StatTile(symbol: "arrow.down", title: "Download", value: Format.speed(model.traffic.downloadSpeed),
                         detail: Format.bytes(model.traffic.downlink), color: SlipwayTheme.green, samples: samples.map(\.download))
            }
            RouteSplitTile(proxied: model.traffic.proxied, direct: model.traffic.direct)
        }
    }

    private var recentSamples: [MetricsSample] {
        guard model.connectionState == .connected,
              let status = model.helperStatus, let port = status.metricsPort else { return [] }
        let cutoff = max(status.connectedSince ?? .distantPast, Date().addingTimeInterval(-MetricsSample.window))
        return Array(model.metricsSamples.reversed().prefix { $0.source == port && $0.date >= cutoff }.reversed())
    }
}

/// How this session's traffic divided between the proxy server and direct (rule-bypassed) routes.
private struct RouteSplitTile: View {
    static let directColor = Color(red: 240 / 255, green: 180 / 255, blue: 80 / 255)

    let proxied: Int64
    let direct: Int64

    var body: some View {
        let total = proxied + direct
        let proxyShare = total > 0 ? Double(proxied) / Double(total) : 0
        Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.triangle.branch").foregroundStyle(SlipwayTheme.cyan).accessibilityHidden(true)
                    Text("Proxy vs direct")
                    Spacer(minLength: 2)
                    Text(Format.bytes(total))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(SlipwayTheme.muted)
                }
                .font(.system(size: 12))
                bar(proxyShare: proxyShare, empty: total == 0)
                    .frame(height: 6)
                    .accessibilityHidden(true)
                HStack {
                    legend("Proxy", bytes: proxied, share: proxyShare, total: total, color: SlipwayTheme.cyan)
                    Spacer(minLength: 8)
                    legend("Direct", bytes: direct, share: 1 - proxyShare, total: total, color: Self.directColor)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .quickHelp("Traffic this session sent through the server (Proxy) and straight out by routing rules (Direct)")
    }

    private func bar(proxyShare: Double, empty: Bool) -> some View {
        GeometryReader { geometry in
            if empty {
                Capsule().fill(SlipwayTheme.border)
            } else {
                HStack(spacing: proxyShare > 0 && proxyShare < 1 ? 2 : 0) {
                    Capsule().fill(SlipwayTheme.cyan.opacity(0.8))
                        .frame(width: max(0, geometry.size.width * proxyShare - 1))
                    Capsule().fill(Self.directColor.opacity(0.8))
                }
            }
        }
    }

    private func legend(_ title: String, bytes: Int64, share: Double, total: Int64, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6).accessibilityHidden(true)
            Text(title).font(.system(size: 11)).foregroundStyle(SlipwayTheme.muted)
            Text(total > 0 ? "\(Format.bytes(bytes)) · \(Int((share * 100).rounded()))%" : "—")
                .font(.system(size: 11, design: .monospaced))
                .lineLimit(1)
        }
    }
}

private struct DashboardFooter: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(SlipwayTheme.border).frame(height: 1)
            HStack(spacing: 8) {
                if let version = model.helperStatus?.coreVersion {
                    Text("Xray v\(version)")
                }
                Spacer(minLength: 0)
                Text("App \(Format.memory(model.appMemory))")
                Spacer(minLength: 0)
                Text("Core \(Format.memory(model.coreMemory))")
            }
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(SlipwayTheme.muted)
            .lineLimit(1)
            .frame(height: 52)
            .quickHelp("Physical memory used by Slipway and its Xray core")
        }
    }
}

private struct PingButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let connected = model.connectionState == .connected
        Button {
            Task { await model.pingCurrent() }
        } label: {
            VStack(alignment: .trailing, spacing: 3) {
                if model.isPingingCurrent {
                    ProgressView().controlSize(.small)
                } else {
                    Text(model.currentPing?.label ?? "—")
                        .font(.system(size: 15, weight: .semibold, design: .monospaced))
                        .foregroundStyle(model.currentPing?.tint ?? SlipwayTheme.muted)
                        .lineLimit(1)
                }
                Text("PING").font(.system(size: 9, weight: .medium)).foregroundStyle(SlipwayTheme.muted)
            }
            .frame(width: 70, alignment: .trailing)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!connected || model.isPingingCurrent)
        .quickHelp(model.currentPing?.label ?? (connected ? "Measure the delay through the tunnel now" : "Connect to measure"))
    }
}

private struct PowerButton: View {
    let state: ConnectionState
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(SlipwayTheme.inset)
                    .strokeBorder(.white.opacity(0.14))
                    .shadow(color: .black.opacity(0.6), radius: 10, y: 6)
                Circle()
                    .fill(LinearGradient(
                        colors: [.white.opacity(hovering ? 0.16 : 0.11), .white.opacity(0.045)],
                        startPoint: .top, endPoint: .bottom
                    ))
                    .strokeBorder(.white.opacity(hovering ? 0.21 : 0.10))
                    .padding(6)
                if [.connecting, .reconnecting, .disconnecting].contains(state) {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "power")
                        .font(.system(size: 28, weight: .medium))
                        .foregroundStyle(state == .disconnected ? SlipwayTheme.muted : state.tint)
                }
            }
            .frame(width: 96, height: 96)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .disabled(state == .connecting || state == .disconnecting)
        .accessibilityLabel(state.isActive ? "Disconnect" : "Connect")
        .quickHelp(state.isActive ? "Disconnect (⌘↩)" : "Connect (⌘↩)")
    }
}

private struct ProxyCard: View {
    let settings: LocalProxySettings
    let isLive: Bool

    var body: some View {
        Card {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "point.3.connected.trianglepath.dotted")
                        .font(.system(size: 11))
                        .foregroundStyle(SlipwayTheme.blue)
                        .frame(width: 20, height: 20)
                        .background(SlipwayTheme.blue.opacity(0.10), in: RoundedRectangle(cornerRadius: 5))
                        .accessibilityHidden(true)
                    Text("INBOUND PROXIES")
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(0.35)
                    Spacer(minLength: 4)
                    Text(isLive ? "● Listening" : "Offline")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(isLive ? SlipwayTheme.green : SlipwayTheme.muted)
                        .quickHelp(isLive && !settings.isLoopback ? "Shared on your network" : isLive ? "Local proxy ready" : "Available while connected")
                    Button { copy(shellExports) } label: { Image(systemName: "terminal") }
                        .buttonStyle(.plain)
                        .foregroundStyle(SlipwayTheme.muted)
                        .accessibilityLabel("Copy proxy settings for Terminal")
                        .quickHelp("Copy proxy settings for Terminal")
                }
                HStack(spacing: 8) {
                    proxyEndpoint("SOCKS5", address: endpoint(settings.socksPort), color: SlipwayTheme.cyan)
                    proxyEndpoint("HTTP", address: endpoint(settings.httpPort), color: SlipwayTheme.blue)
                }
            }
            .frame(minHeight: 86)
        }
    }

    private func proxyEndpoint(_ title: String, address: String, color: Color) -> some View {
        HStack(spacing: 3) {
            VStack(alignment: .leading, spacing: 3) {
                ProtocolTag(title: title, color: color)
                Text(address)
                    .font(.system(size: 11, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .minimumScaleFactor(0.8)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
            Button { copy(address) } label: { Image(systemName: "doc.on.doc").imageScale(.small) }
                .buttonStyle(IconButtonStyle(size: 20))
                .accessibilityLabel("Copy \(title) address")
                .quickHelp("Copy \(title) address")
        }
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .padding(.vertical, 7)
        .background(SlipwayTheme.inset, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(SlipwayTheme.border))
    }

    private func copy(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }

    private func endpoint(_ port: Int) -> String {
        let displayHost = settings.displayHost
        let host = displayHost.contains(":") ? "[\(displayHost)]" : displayHost
        return "\(host):\(port)"
    }

    private var shellExports: String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        let user = settings.username.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        let password = settings.password.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        let credentials = settings.requiresAuth ? "\(user):\(password)@" : ""
        let socks = "socks5h://\(credentials)\(endpoint(settings.socksPort))"
        let http = "http://\(credentials)\(endpoint(settings.httpPort))"
        return "export http_proxy='\(http)' https_proxy='\(http)' all_proxy='\(socks)'"
    }
}

private struct StatTile: View {
    let symbol: String
    let title: String
    let value: String
    let detail: String
    let color: Color
    let samples: [Double]

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 4) {
                    Image(systemName: symbol).foregroundStyle(color).accessibilityHidden(true)
                    Text(title).fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 2)
                    Text(detail)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(SlipwayTheme.muted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .font(.system(size: 12))
                Text(value)
                    .font(.system(size: 16, weight: .semibold, design: .monospaced))
                    .lineLimit(1)
                sparkline
                    .frame(height: 27)
                    .padding(.horizontal, 3)
                    .accessibilityHidden(true)
            }
        }
    }

    private var sparkline: some View {
        Canvas { context, size in
            var path = Path()
            if samples.count > 1 {
                let peak = max(samples.max() ?? 0, 1)
                for (index, sample) in samples.enumerated() {
                    let point = CGPoint(x: size.width * Double(index) / Double(samples.count - 1),
                                        y: 2 + (size.height - 4) * (1 - sample / peak))
                    if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
                context.stroke(path, with: .color(color.opacity(0.62)), style: StrokeStyle(lineWidth: 1.3, lineJoin: .round))
            } else {
                path.move(to: CGPoint(x: 0, y: size.height - 2))
                path.addLine(to: CGPoint(x: size.width, y: size.height - 2))
                context.stroke(path, with: .color(SlipwayTheme.border))
            }
        }
    }
}

private struct IPTile: View {
    let title: String
    let trace: IPTrace?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 11)).foregroundStyle(SlipwayTheme.muted)
            HStack(spacing: 6) {
                if let flag = trace?.flag { Text(flag).accessibilityHidden(true) }
                Text(trace?.ip ?? "—")
                    .font(.system(size: 12, design: .monospaced))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
