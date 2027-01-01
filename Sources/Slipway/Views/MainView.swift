import SlipwayKit
import SwiftUI

struct MainView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            Rectangle().fill(SlipwayTheme.border).frame(height: 1)
            helperBanner
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    DashboardView()
                        .frame(width: min(440, max(330, proxy.size.width * 0.367)))
                    Rectangle().fill(SlipwayTheme.border).frame(width: 1)
                    ServerListView()
                }
            }
        }
        .background(SlipwayTheme.panel)
        .overlay(alignment: .bottom) {
            if let notice = model.notice {
                NoticeBanner(notice: notice) { model.notice = nil }
            }
        }
        .animation(.snappy, value: model.notice)
        .frame(minWidth: 880, minHeight: 660)
        .tint(SlipwayTheme.accent)
        .preferredColorScheme(.dark)
        .onWindowVisibilityChange { model.isMainWindowVisible = $0 }
        .onDisappear { model.isMainWindowVisible = false }
    }

    private var titleBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(SlipwayTheme.cyan)
                .frame(width: 24, height: 24)
                .background(SlipwayTheme.inset, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(SlipwayTheme.cyan.opacity(0.8)))
                .accessibilityHidden(true)
            Text("Slipway").font(.system(size: 14, weight: .semibold))
            ConnectionBadge(state: model.connectionState)
            Spacer()
            ConnectionModeControl()
            Rectangle().fill(SlipwayTheme.border).frame(width: 1, height: 16)
            SettingsLink { Image(systemName: "gearshape") }
                .accessibilityLabel("Settings")
                .quickHelp("Open settings (⌘,)")
                .buttonStyle(IconButtonStyle())
        }
        .padding(.leading, 96)
        .padding(.trailing, 17)
        .frame(height: 48)
        .background(SlipwayTheme.chrome)
    }

    @ViewBuilder
    private var helperBanner: some View {
        switch model.helperAvailability {
        case .notInstalled, .needsReinstall:
            HStack(spacing: 10) {
                Image(systemName: "wrench.and.screwdriver").foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.helperAvailability == .notInstalled
                         ? "Slipway needs a one-time helper install to create the VPN tunnel."
                         : "The helper needs to be reinstalled for this copy of Slipway.")
                        .font(.callout)
                    if case .needsReinstall(let reason) = model.helperAvailability {
                        Text(reason)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                            .textSelection(.enabled)
                    }
                }
                Spacer()
                if let message = model.maintenanceMessage {
                    ProgressView().controlSize(.small)
                    Text(message).font(.caption).foregroundStyle(.secondary)
                } else {
                    Button("Install") { model.installHelper() }.buttonStyle(.borderedProminent)
                }
            }
            .padding(10)
            .background(SlipwayTheme.card, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(SlipwayTheme.border))
            .padding(12)
        default:
            EmptyView()
        }
    }
}

private struct ConnectionModeControl: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 2) {
            ForEach(ConnectionMode.allCases, id: \.self) { mode in
                let selected = mode == model.preferences.connectionMode
                Button { model.changeMode(mode) } label: {
                    Text(mode.title)
                        .font(.system(size: 12, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? .white : SlipwayTheme.muted)
                        .padding(.horizontal, 12)
                        .frame(height: 24)
                        .background(selected ? SlipwayTheme.accent : .clear, in: RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(SlipwayTheme.inset, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(SlipwayTheme.border))
        .disabled(!model.canChangeMode)
        .opacity(model.canChangeMode ? 1 : 0.65)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Connection mode")
    }
}

struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let state = model.connectionState
        Text(state.title)
        Menu("Connection Mode") {
            ForEach(ConnectionMode.allCases, id: \.self) { mode in
                Button { model.changeMode(mode) } label: {
                    if model.preferences.connectionMode == mode {
                        Label(mode.title, systemImage: "checkmark")
                    } else {
                        Text(mode.title)
                    }
                }
            }
        }
        .disabled(!model.canChangeMode)
        if let profile = model.activeProfile {
            Text(profile.name)
            if let ping = model.currentPing { Text("Ping \(ping.label)") }
        }
        Divider()
        Button(state.isActive ? "Disconnect" : "Connect") { model.toggleConnection() }
            .disabled(state == .connecting || state == .disconnecting)
        if model.preferences.connectionMode == .fullVPN {
            Toggle("Kill Switch", isOn: Binding(
                get: { model.preferences.killSwitch },
                set: { model.preferences.killSwitch = $0; model.settingsChanged() }
            ))
        }
        Divider()
        Button("Open Slipway") {
            openWindow(id: "main")
            NSApp.activate()
        }
        .keyboardShortcut("o")
        Button("Connect Best Server") { model.connectBest() }
        SettingsLink { Text("Settings…") }
            .keyboardShortcut(",")
        UpdateCommands(model: model)
        Divider()
        Button("Quit Slipway") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}
