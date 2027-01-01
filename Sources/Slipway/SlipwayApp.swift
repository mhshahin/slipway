import SwiftUI

@main
struct SlipwayApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        Window("Slipway", id: "main") {
            MainView()
                .environment(model)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1200, height: 930)
        .commands {
            CommandGroup(after: .appInfo) { UpdateCommands(model: model) }
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .pasteboard) { PasteboardCommands(model: model) }
            CommandGroup(replacing: .appTermination) {
                Button("Uninstall Slipway…") { confirmUninstall() }
                Divider()
                Button("Quit Slipway") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
            }
            CommandMenu("Connection") {
                Button(model.connectionState.isActive ? "Disconnect" : "Connect") { model.toggleConnection() }
                    .keyboardShortcut(.return, modifiers: .command)
                Button("Import from Clipboard") { model.importFromClipboard() }
                    .keyboardShortcut("v", modifiers: [.command, .shift])
                Button("Test All Servers") { model.testLatency(of: model.allProfiles) }
                    .keyboardShortcut("t", modifiers: [.command, .shift])
                Button("Connect Best Server") { model.connectBest() }
            }
        }

        Settings {
            SettingsView()
                .environment(model)
        }

        MenuBarExtra {
            MenuBarContent()
                .environment(model)
        } label: {
            Image(systemName: model.connectionState.menuBarSymbol)
        }
        .onChange(of: scenePhase) { if scenePhase == .active { model.refreshLoginStatus() } }
    }

    @MainActor
    private func confirmUninstall() {
        let alert = NSAlert()
        alert.messageText = "Uninstall Slipway?"
        alert.informativeText = "This removes the network helper, restores your DNS and firewall settings, deletes your servers and settings, and moves Slipway to the Trash."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Uninstall")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        if alert.runModal() == .alertFirstButtonReturn { model.uninstallEverything() }
    }
}

struct UpdateCommands: View {
    let model: AppModel

    var body: some View {
        Button(model.isCheckingForAppUpdate ? "Checking for Updates…" : "Check for Updates…") {
            model.checkForAppUpdate()
        }
        .disabled(model.isCheckingForAppUpdate)
        Button("Update All Subscriptions") { model.refreshAllSubscriptions() }
            .disabled(!model.hasSubscriptions)
    }
}

/// Edit-menu commands. ⌘V pastes into a focused text field as usual; anywhere else it
/// imports links or a subscription URL from the clipboard.
private struct PasteboardCommands: View {
    let model: AppModel

    var body: some View {
        Button("Cut") { send(#selector(NSText.cut(_:))) }.keyboardShortcut("x")
        Button("Copy") { send(#selector(NSText.copy(_:))) }.keyboardShortcut("c")
        Button("Paste") {
            if NSApp.keyWindow?.firstResponder is NSTextView {
                send(#selector(NSText.paste(_:)))
            } else {
                model.importFromClipboard()
            }
        }
        .keyboardShortcut("v")
        Button("Select All") { send(#selector(NSText.selectAll(_:))) }.keyboardShortcut("a")
    }

    private func send(_ action: Selector) {
        NSApp.sendAction(action, to: nil, from: nil)
    }
}
