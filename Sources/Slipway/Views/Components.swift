import SlipwayKit
import SwiftUI

enum SlipwayTheme {
    static let chrome = Color(red: 18 / 255, green: 20 / 255, blue: 24 / 255)
    static let panel = Color(red: 21 / 255, green: 23 / 255, blue: 28 / 255)
    static let card = Color(red: 24 / 255, green: 26 / 255, blue: 32 / 255)
    static let inset = Color(red: 15 / 255, green: 17 / 255, blue: 21 / 255)
    static let border = Color.white.opacity(0.09)
    static let muted = Color(red: 156 / 255, green: 173 / 255, blue: 193 / 255)
    static let green = Color(red: 43 / 255, green: 211 / 255, blue: 160 / 255)
    static let blue = Color(red: 106 / 255, green: 174 / 255, blue: 255 / 255)
    static let cyan = Color(red: 44 / 255, green: 205 / 255, blue: 230 / 255)
    static let accent = Color(red: 39 / 255, green: 99 / 255, blue: 225 / 255)
}

struct IconButtonStyle: ButtonStyle {
    var size: CGFloat = 27
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        IconButtonLabel(label: configuration.label, isPressed: configuration.isPressed, size: size)
            .opacity(isEnabled ? 1 : 0.4)
    }

    private struct IconButtonLabel<Label: View>: View {
        let label: Label
        let isPressed: Bool
        let size: CGFloat
        @State private var hovering = false

        var body: some View {
            label
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(hovering ? Color.primary : SlipwayTheme.muted)
                .frame(width: size, height: size)
                .background(.white.opacity(isPressed ? 0.14 : hovering ? 0.07 : 0),
                            in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}

struct ConnectionBadge: View {
    let state: ConnectionState

    var body: some View {
        let color = state == .disconnected ? SlipwayTheme.muted : state.tint
        HStack(spacing: 6) {
            Circle().fill(color.opacity(0.7)).frame(width: 5, height: 5)
                .accessibilityHidden(true)
            Text(state.title).font(.system(size: 11, weight: .medium))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(color.opacity(0.09), in: Capsule())
        .overlay(Capsule().strokeBorder(color.opacity(0.20)))
        .fixedSize()
    }
}

struct ShortcutKey: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 10, weight: .medium, design: .monospaced))
            .foregroundStyle(SlipwayTheme.muted)
            .padding(.horizontal, 5)
            .padding(.vertical, 3)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(SlipwayTheme.border))
            .fixedSize()
    }
}

enum Format {
    static func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .binary)
    }

    static func memory(_ value: UInt64?) -> String {
        guard let value else { return "—" }
        return ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .memory)
    }

    static func speed(_ bytesPerSecond: Double) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytesPerSecond), countStyle: .binary) + "/s"
    }

    static func duration(since start: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(start)))
        return String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }
}

extension LatencyResult {
    var label: String {
        switch value {
        case .milliseconds(let ms): "\(ms) ms"
        case .megabitsPerSecond(let rate): rate >= 10 ? String(format: "%.0f Mb/s", rate) : String(format: "%.1f Mb/s", rate)
        case .failed(let reason): reason
        }
    }

    var tint: Color {
        switch value {
        case .milliseconds(let ms) where ms < 300: SlipwayTheme.green
        case .milliseconds(let ms) where ms < 800: .yellow
        case .milliseconds: .red
        case .megabitsPerSecond(let rate) where rate >= 5: .green
        case .megabitsPerSecond(let rate) where rate >= 1: .orange
        case .megabitsPerSecond: .red
        case .failed: .secondary
        }
    }
}

extension ConnectionState {
    var tint: Color {
        switch self {
        case .connected: SlipwayTheme.green
        case .waiting, .connecting, .reconnecting, .disconnecting: .orange
        case .blocked: .red
        case .disconnected: .secondary
        }
    }

    var menuBarSymbol: String {
        switch self {
        case .connected: "lock.shield.fill"
        case .waiting, .connecting, .reconnecting, .disconnecting: "shield.lefthalf.filled"
        case .blocked: "exclamationmark.shield.fill"
        case .disconnected: "shield"
        }
    }
}

struct ProtocolBadge: View {
    let proxyProtocol: ProxyProtocol

    var body: some View {
        ProtocolTag(title: proxyProtocol.displayName.uppercased(), color: color)
    }

    private var color: Color {
        switch proxyProtocol {
        case .vless: SlipwayTheme.blue
        case .hysteria2: SlipwayTheme.cyan
        case .vmess: .purple
        case .trojan: .teal
        case .shadowsocks: .pink
        }
    }
}

struct ProtocolTag: View {
    let title: String
    let color: Color

    var body: some View {
        Text(title)
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .tracking(0.35)
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(color.opacity(0.26)))
            .fixedSize()
    }
}

struct Card<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(SlipwayTheme.card, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(SlipwayTheme.border))
    }
}

struct PanelHeading: View {
    let title: String
    let symbol: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(SlipwayTheme.cyan)
                .frame(width: 28, height: 28)
                .background(SlipwayTheme.cyan.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(SlipwayTheme.cyan.opacity(0.22)))
                .accessibilityHidden(true)
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
        }
    }
}

struct PanelDivider: View {
    var body: some View {
        Rectangle().fill(SlipwayTheme.border).frame(height: 1)
            .accessibilityHidden(true)
    }
}

struct PanelSheet<Content: View, Actions: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder var content: Content
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PanelHeading(title: title, symbol: symbol)
                .padding(.horizontal, 20)
                .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                .background(SlipwayTheme.chrome)
            PanelDivider()
            content
            PanelDivider()
            HStack(spacing: 8) {
                Spacer()
                actions
            }
            .padding(.horizontal, 20)
            .frame(minHeight: 56)
            .background(SlipwayTheme.chrome)
        }
        .background(SlipwayTheme.panel)
        .tint(SlipwayTheme.accent)
        .preferredColorScheme(.dark)
    }
}

extension View {
    func panelInset() -> some View {
        background(SlipwayTheme.inset, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(SlipwayTheme.border).allowsHitTesting(false))
    }

    func panelForm() -> some View {
        formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .toggleStyle(.switch)
    }
}

struct NoticeBanner: View {
    let notice: Notice
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: notice.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(notice.isError ? .orange : .green)
            Text(notice.message)
                .font(.callout)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(action: dismiss) { Image(systemName: "xmark").font(.caption.weight(.bold)) }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Dismiss")
        }
        .padding(10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
        .padding(12)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}
