import AppKit
import SwiftUI

extension View {
    func quickHelp(_ text: String) -> some View { modifier(QuickHelp(text: text)) }
}

private struct QuickHelp: ViewModifier {
    let text: String
    @State private var hovering = false
    @State private var anchor = HelpAnchor()
    @State private var owner = UUID()

    func body(content: Content) -> some View {
        content
            .background(HelpAnchorView(reference: anchor))
            .accessibilityHint(text)
            .onHover { hovering = $0; if !$0 { HelpPanel.hide(owner: owner) } }
            .task(id: hovering) {
                guard hovering else { return }
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                guard !Task.isCancelled, hovering else { return }
                if let view = anchor.view { HelpPanel.show(text, at: view, owner: owner) }
            }
            .onDisappear { HelpPanel.hide(owner: owner); hovering = false }
    }
}

@MainActor
private final class HelpAnchor { weak var view: NSView? }

private struct HelpAnchorView: NSViewRepresentable {
    let reference: HelpAnchor
    func makeNSView(context: Context) -> NSView {
        let view = TransparentHelpAnchor()
        reference.view = view
        return view
    }
    func updateNSView(_ view: NSView, context: Context) { reference.view = view }
}

private final class TransparentHelpAnchor: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
private enum HelpPanel {
    private static var panel: NSPanel?
    private static var content: NSHostingView<HelpBubble>?
    private static var currentOwner: UUID?

    static func show(_ text: String, at anchor: NSView, owner: UUID) {
        guard let window = anchor.window, window.isVisible, NSApp.isActive else { return }
        let panel = panel ?? makePanel()
        self.panel = panel
        let bubble = HelpBubble(text: text)
        let content: NSHostingView<HelpBubble>
        if let existing = self.content {
            existing.rootView = bubble
            content = existing
        } else {
            content = NSHostingView(rootView: bubble)
            self.content = content
            panel.contentView = content
        }
        let size = content.fittingSize
        let rect = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let screen = window.screen?.visibleFrame ?? rect.insetBy(dx: -400, dy: -400)
        let x = min(max(rect.midX - size.width / 2, screen.minX + 6), screen.maxX - size.width - 6)
        let y = rect.minY - size.height - 6 >= screen.minY ? rect.minY - size.height - 6 : rect.maxY + 6
        panel.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: size), display: true)
        currentOwner = owner
        panel.orderFrontRegardless()
    }

    static func hide(owner: UUID) {
        guard currentOwner == owner else { return }
        panel?.orderOut(nil)
        currentOwner = nil
    }

    private static func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .floating
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = true
        panel.hasShadow = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.transient, .ignoresCycle]
        return panel
    }
}

private struct HelpBubble: View {
    let text: String

    var body: some View {
        Text(text).font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 280, alignment: .leading)
            .padding(9)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
    }
}
