import AppKit
import Carbon
import SwiftUI

enum Action: String, CaseIterable, Identifiable {
    case toggleVisibility, search, addHost, editHost, duplicateTab, reconnect, closeTab, nextTab, previousTab, toggleSidebar

    var id: String { rawValue }

    var title: String {
        switch self {
        case .toggleVisibility: "Show or Hide Nacre"
        case .search: "Search Hosts"
        case .addHost: "Add Host"
        case .editHost: "Edit Host"
        case .duplicateTab: "Duplicate Tab"
        case .reconnect: "Reconnect"
        case .closeTab: "Close Tab"
        case .nextTab: "Next Tab"
        case .previousTab: "Previous Tab"
        case .toggleSidebar: "Toggle Sidebar"
        }
    }

    var defaultShortcut: Shortcut? {
        switch self {
        case .toggleVisibility: Shortcut("ctrl+space")
        case .search: Shortcut("cmd+k")
        case .addHost: Shortcut("cmd+n")
        case .editHost: Shortcut("cmd+e")
        case .duplicateTab: Shortcut("cmd+t")
        case .reconnect: Shortcut("cmd+r")
        case .closeTab: Shortcut("cmd+w")
        case .nextTab: Shortcut("cmd+shift+]")
        case .previousTab: Shortcut("cmd+shift+[")
        case .toggleSidebar: Shortcut("cmd+ctrl+s")
        }
    }
}

/// A key with modifiers, stored as text such as "cmd+shift+k".
struct Shortcut: Equatable {
    /// A named key ("space", "f5") or the character the key types unmodified.
    let key: String
    let modifiers: NSEvent.ModifierFlags

    private static let relevant: NSEvent.ModifierFlags = [.control, .option, .shift, .command]
    private static let names: [(name: String, flag: NSEvent.ModifierFlags, symbol: String)] = [
        ("ctrl", .control, "⌃"), ("opt", .option, "⌥"), ("shift", .shift, "⇧"), ("cmd", .command, "⌘"),
    ]
    private static let named: [(name: String, code: Int, symbol: String, character: Int)] = [
        ("space", kVK_Space, "Space", 0x20), ("return", kVK_Return, "↩", 0x0D), ("tab", kVK_Tab, "⇥", 0x09),
        ("delete", kVK_Delete, "⌫", 0x08), ("escape", kVK_Escape, "⎋", 0x1B),
        ("up", kVK_UpArrow, "↑", NSUpArrowFunctionKey), ("down", kVK_DownArrow, "↓", NSDownArrowFunctionKey),
        ("left", kVK_LeftArrow, "←", NSLeftArrowFunctionKey), ("right", kVK_RightArrow, "→", NSRightArrowFunctionKey),
        ("f1", kVK_F1, "F1", NSF1FunctionKey), ("f2", kVK_F2, "F2", NSF2FunctionKey),
        ("f3", kVK_F3, "F3", NSF3FunctionKey), ("f4", kVK_F4, "F4", NSF4FunctionKey),
        ("f5", kVK_F5, "F5", NSF5FunctionKey), ("f6", kVK_F6, "F6", NSF6FunctionKey),
        ("f7", kVK_F7, "F7", NSF7FunctionKey), ("f8", kVK_F8, "F8", NSF8FunctionKey),
        ("f9", kVK_F9, "F9", NSF9FunctionKey), ("f10", kVK_F10, "F10", NSF10FunctionKey),
        ("f11", kVK_F11, "F11", NSF11FunctionKey), ("f12", kVK_F12, "F12", NSF12FunctionKey),
    ]

    init?(_ text: String) {
        var parts = text.lowercased().split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        // "cmd++" is the plus key.
        if text.hasSuffix("++") { parts = parts.dropLast(2) + ["+"] }
        guard let key = parts.popLast(), key.count == 1 || Self.named.contains(where: { $0.name == key }) else { return nil }
        var flags: NSEvent.ModifierFlags = []
        for part in parts {
            guard let match = Self.names.first(where: { $0.name == part }) else { return nil }
            flags.insert(match.flag)
        }
        self.key = key
        modifiers = flags
    }

    init?(event: NSEvent) {
        if let match = Self.named.first(where: { $0.code == Int(event.keyCode) }) {
            key = match.name
        } else if let typed = event.characters(byApplyingModifiers: [])?.lowercased(), typed.count == 1 {
            key = typed
        } else {
            return nil
        }
        modifiers = event.modifierFlags.intersection(Self.relevant)
    }

    var text: String {
        (Self.names.filter { modifiers.contains($0.flag) }.map(\.name) + [key]).joined(separator: "+")
    }

    var display: String {
        Self.names.filter { modifiers.contains($0.flag) }.map(\.symbol).joined()
            + (Self.named.first { $0.name == key }?.symbol ?? key.uppercased())
    }

    /// Plain letters would make typing in the terminal impossible.
    var isUsable: Bool {
        !modifiers.isDisjoint(with: [.control, .option, .command]) || (key.count > 1 && key.hasPrefix("f"))
    }

    /// Physical key on the current keyboard layout, for the system-wide hotkey.
    var keyCode: UInt32? {
        if let match = Self.named.first(where: { $0.name == key }) { return UInt32(match.code) }
        return (0..<UInt16(128)).first { code in
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code
            )?.characters(byApplyingModifiers: [])?.lowercased() == key
        }.map(UInt32.init)
    }

    var carbonModifiers: UInt32 {
        var result = 0
        if modifiers.contains(.command) { result |= cmdKey }
        if modifiers.contains(.option) { result |= optionKey }
        if modifiers.contains(.control) { result |= controlKey }
        if modifiers.contains(.shift) { result |= shiftKey }
        return UInt32(result)
    }

    var keyEquivalent: KeyEquivalent {
        if let match = Self.named.first(where: { $0.name == key }), let scalar = Unicode.Scalar(UInt32(match.character)) {
            return KeyEquivalent(Character(scalar))
        }
        return KeyEquivalent(Character(key))
    }

    var eventModifiers: SwiftUI.EventModifiers {
        var result: SwiftUI.EventModifiers = []
        if modifiers.contains(.command) { result.insert(.command) }
        if modifiers.contains(.option) { result.insert(.option) }
        if modifiers.contains(.control) { result.insert(.control) }
        if modifiers.contains(.shift) { result.insert(.shift) }
        return result
    }
}

@MainActor
final class ShortcutStore: ObservableObject {
    static let shared = ShortcutStore()

    @Published private(set) var shortcuts: [Action: Shortcut] = [:]
    /// Set when macOS or another app refuses to give up the global shortcut.
    @Published private(set) var globalProblem: String?
    @Published private(set) var recording: Action?
    var perform: ((Action) -> Void)?

    private static let key = "shortcuts"
    private var hotKey: EventHotKeyRef?
    private var monitor: Any?

    private init() {
        let saved = UserDefaults.standard.dictionary(forKey: Self.key) as? [String: String] ?? [:]
        for action in Action.allCases {
            // An empty string means the user turned it off.
            if let text = saved[action.rawValue] { shortcuts[action] = Shortcut(text) } else { shortcuts[action] = action.defaultShortcut }
        }
        installHotKeyHandler()
        registerHotKey()
        // Before the menu and the terminal, so any combination works,
        // including ones AppKit never offers to menus.
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) == true } ? nil : event
        }
    }

    func isCustom(_ action: Action) -> Bool { shortcuts[action] != action.defaultShortcut }

    /// Returns the action already using this shortcut, if any.
    func set(_ shortcut: Shortcut?, for action: Action) -> Action? {
        if let shortcut, let other = Action.allCases.first(where: { $0 != action && shortcuts[$0] == shortcut }) {
            return other
        }
        shortcuts[action] = shortcut
        save()
        if action == .toggleVisibility { registerHotKey() }
        return nil
    }

    func resetAll() {
        shortcuts = Dictionary(uniqueKeysWithValues: Action.allCases.compactMap { a in a.defaultShortcut.map { (a, $0) } })
        save()
        registerHotKey()
    }

    private func save() {
        let changed = Action.allCases.filter(isCustom)
        UserDefaults.standard.set(
            Dictionary(uniqueKeysWithValues: changed.map { ($0.rawValue, shortcuts[$0]?.text ?? "") }), forKey: Self.key)
    }

    // MARK: Recording

    private var onRecord: ((Shortcut) -> Void)?

    func startRecording(_ action: Action, then: @escaping (Shortcut) -> Void) {
        recording = action
        onRecord = then
        // Otherwise pressing the current global shortcut would hide the app.
        unregisterHotKey()
    }

    func stopRecording() {
        guard recording != nil else { return }
        recording = nil
        onRecord = nil
        registerHotKey()
    }

    private func handle(_ event: NSEvent) -> Bool {
        if recording != nil {
            if event.keyCode == UInt16(kVK_Escape), event.modifierFlags.isDisjoint(with: [.command, .control, .option]) {
                stopRecording()
            } else if let shortcut = Shortcut(event: event), shortcut.isUsable {
                let done = onRecord
                stopRecording()
                done?(shortcut)
            } else {
                NSSound.beep()
            }
            return true
        }
        guard NSApp.modalWindow == nil, let window = NSApp.keyWindow, window.isNacreMain, window.attachedSheet == nil,
              let pressed = Shortcut(event: event),
              let action = shortcuts.first(where: { $0.value == pressed })?.key else { return false }
        // The system-wide hotkey owns this one unless it failed to register.
        if action == .toggleVisibility && hotKey != nil { return false }
        if !event.isARepeat || action == .nextTab || action == .previousTab { perform?(action) }
        return true
    }

    // MARK: System-wide hotkey

    /// Carbon hotkeys work in every app without Accessibility permission.
    private func installHotKeyHandler() {
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            MainActor.assumeIsolated { ShortcutStore.shared.perform?(.toggleVisibility) }
            return noErr
        }, 1, &type, nil, nil)
    }

    private func registerHotKey() {
        unregisterHotKey()
        globalProblem = nil
        guard let shortcut = shortcuts[.toggleVisibility] else { return }
        let id = EventHotKeyID(signature: 0x4E41_4352, id: 1) // "NACR"
        if let code = shortcut.keyCode,
           RegisterEventHotKey(code, shortcut.carbonModifiers, id, GetApplicationEventTarget(), 0, &hotKey) == noErr { return }
        hotKey = nil
        globalProblem = "\(shortcut.display) is taken by another app. Choose a different shortcut."
    }

    private func unregisterHotKey() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
    }
}

extension NSWindow {
    var isNacreMain: Bool { identifier?.rawValue.hasPrefix("main") == true }
}

/// Menu item that shows and follows the configured shortcut.
struct ActionButton: View {
    @ObservedObject private var store = ShortcutStore.shared
    let action: Action

    init(_ action: Action) { self.action = action }

    var body: some View {
        let button = Button(action.title) { store.perform?(action) }
        if let shortcut = store.shortcuts[action] {
            // Defaults adapt to the keyboard layout; recorded ones are exact.
            button.keyboardShortcut(
                shortcut.keyEquivalent, modifiers: shortcut.eventModifiers,
                localization: store.isCustom(action) ? .custom : .automatic)
        } else {
            button
        }
    }
}

struct ShortcutSettings: View {
    @ObservedObject private var store = ShortcutStore.shared
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Form {
                Section {
                    row(.toggleVisibility)
                } header: {
                    Text("In every app")
                } footer: {
                    if let text = store.globalProblem { Text(text).foregroundStyle(.orange) }
                }
                Section("In Nacre") {
                    ForEach(Action.allCases.filter { $0 != .toggleVisibility }) { row($0) }
                    LabeledContent("Switch to Tab 1–9", value: "⌘1 – ⌘9")
                }
            }
            .formStyle(.grouped)
            HStack {
                Text(problem ?? (store.recording == nil ? "Click a shortcut to change it." : "Press the new shortcut, or Esc to cancel."))
                    .font(.caption).foregroundStyle(problem == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
                Spacer()
                Button("Restore Defaults") { problem = nil; store.stopRecording(); store.resetAll() }
            }
            .padding(.horizontal, 20).padding(.bottom, 16)
        }
        .frame(width: 480, height: 500)
        .onDisappear { store.stopRecording() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in store.stopRecording() }
    }

    private func row(_ action: Action) -> some View {
        LabeledContent(action.title) {
            HStack(spacing: 6) {
                Button(store.recording == action ? "Press keys…" : store.shortcuts[action]?.display ?? "None") {
                    problem = nil
                    store.startRecording(action) { shortcut in
                        if let other = store.set(shortcut, for: action) {
                            problem = "\(shortcut.display) is already used for \(other.title)."
                        }
                    }
                }
                .accessibilityLabel("Change shortcut for \(action.title)")
                Button { problem = nil; store.stopRecording(); _ = store.set(nil, for: action) } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .opacity(store.shortcuts[action] == nil ? 0 : 1)
                .disabled(store.shortcuts[action] == nil)
                .accessibilityLabel("Remove shortcut for \(action.title)")
            }
        }
    }
}
