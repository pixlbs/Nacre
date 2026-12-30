import SwiftUI

@main
struct NacreApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        Window("Nacre", id: "main") {
            MainView()
                .environmentObject(model)
                .frame(minWidth: 640, minHeight: 360)
                .onAppear { delegate.model = model }
        }
        .defaultSize(width: 1100, height: 700)
        .commands {
            CommandGroup(replacing: .newItem) {
                ActionButton(.addHost)
                ActionButton(.editHost)
            }
            CommandGroup(replacing: .saveItem) { ActionButton(.closeTab) }
            CommandGroup(replacing: .sidebar) { ActionButton(.toggleSidebar) }
            CommandMenu("Hosts") {
                ActionButton(.search)
                Button("Reload Config Files") { model.reload() }
                Button("Reload Ghostty Settings") { GhosttyRuntime.shared.reloadConfig() }
                Divider()
                ActionButton(.duplicateTab)
                ActionButton(.reconnect)
                ActionButton(.nextTab)
                ActionButton(.previousTab)
                ForEach(1..<10) { number in
                    Button("Tab \(number)") { model.selectTab(number - 1) }
                        .keyboardShortcut(KeyEquivalent(Character("\(number)")))
                        .disabled(model.sessions.count < number)
                }
            }
        }

        Settings { SettingsView().environmentObject(model) }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel?

    private var liveSessions: Int { model?.sessions.filter(\.terminal.needsCloseConfirmation).count ?? 0 }

    /// Stays alive while sessions are open, or while a global shortcut can
    /// bring the window back. The Dock icon does too.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        liveSessions == 0 && ShortcutStore.shared.shortcuts[.toggleVisibility] == nil
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard liveSessions > 0 else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Quit and disconnect?"
        alert.informativeText = liveSessions == 1
            ? "One session is still connected." : "\(liveSessions) sessions are still connected."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }
}
