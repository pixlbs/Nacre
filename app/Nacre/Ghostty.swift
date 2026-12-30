import AppKit
import GhosttyKit

/// Owns the libghostty app instance and routes its callbacks.
@MainActor
final class GhosttyRuntime {
    static let shared = GhosttyRuntime()

    private(set) var app: ghostty_app_t?
    private var config: ghostty_config_t?
    private let terminals = NSHashTable<TerminalView>.weakObjects()
    private var configDates: [Date?] = []
    private var appearance: NSKeyValueObservation?
    private var observers: [NSObjectProtocol] = []

    private init() {
        // Must be set before ghostty_init. An inherited value (Nacre started
        // from a Ghostty terminal) would point at a different version.
        if let resources = Bundle.main.resourceURL?.appendingPathComponent("ghostty").path,
           FileManager.default.fileExists(atPath: resources) {
            setenv("GHOSTTY_RESOURCES_DIR", resources, 1)
        }
        // Only argv[0]: Nacre's own arguments aren't Ghostty options.
        guard ghostty_init(1, CommandLine.unsafeArgv) == GHOSTTY_SUCCESS,
              let config = Self.loadConfig() else { return }
        self.config = config
        configDates = Self.currentConfigDates()
        Theme.shared.update(from: config)

        var runtime = ghostty_runtime_config_s(
            userdata: Unmanaged.passUnretained(self).toOpaque(),
            supports_selection_clipboard: false,
            wakeup_cb: { _ in
                // Called from any thread.
                DispatchQueue.main.async { GhosttyRuntime.shared.tick() }
            },
            action_cb: { _, target, action in
                MainActor.assumeIsolated { GhosttyRuntime.handle(action, target: target) }
            },
            read_clipboard_cb: { userdata, _, state, mimes, count, list in
                MainActor.assumeIsolated {
                    TerminalView.from(userdata).readClipboard(state, mimes: mimes, count: count, list: list)
                }
            },
            confirm_read_clipboard_cb: { userdata, confirm, state, request in
                MainActor.assumeIsolated {
                    TerminalView.from(userdata).confirmClipboard(confirm, state: state, request: request)
                }
            },
            write_clipboard_cb: { userdata, _, content, count, confirm in
                MainActor.assumeIsolated {
                    TerminalView.from(userdata).writeClipboard(content, count: count, confirm: confirm)
                }
            },
            close_surface_cb: { userdata, _ in
                MainActor.assumeIsolated {
                    let view = TerminalView.from(userdata)
                    // Teardown inside the callback would free the caller.
                    DispatchQueue.main.async { view.onCloseRequest?() }
                }
            }
        )
        app = ghostty_app_new(&runtime, config)
        guard let app else { return }

        ghostty_app_set_focus(app, NSApp.isActive)
        let center = NotificationCenter.default
        for (name, focused) in [(NSApplication.didBecomeActiveNotification, true),
                                (NSApplication.didResignActiveNotification, false)] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    if let app = GhosttyRuntime.shared.app { ghostty_app_set_focus(app, focused) }
                }
            })
        }
        observers.append(center.addObserver(
            forName: NSTextInputContext.keyboardSelectionDidChangeNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                if let app = GhosttyRuntime.shared.app { ghostty_app_keyboard_changed(app) }
            }
        })
        ghostty_app_set_color_scheme(app, NSApp.effectiveAppearance.ghosttyScheme)
        appearance = NSApp.observe(\.effectiveAppearance, options: [.new]) { nsApp, _ in
            MainActor.assumeIsolated {
                let runtime = GhosttyRuntime.shared
                guard let app = runtime.app else { return }
                // Terminals first: the app then hands them its config again.
                runtime.terminals.allObjects.forEach { $0.updateColorScheme() }
                ghostty_app_set_color_scheme(app, nsApp.effectiveAppearance.ghosttyScheme)
            }
        }
    }

    private static func loadConfig() -> ghostty_config_t? {
        guard let config = ghostty_config_new() else { return nil }
        ghostty_config_load_default_files(config)
        ghostty_config_load_recursive_files(config)
        ghostty_config_finalize(config)
        return config
    }

    /// Applies the config to every terminal. Colors come back through
    /// GHOSTTY_ACTION_CONFIG_CHANGE, with light/dark themes resolved.
    func reloadConfig(fromDisk: Bool = true) {
        guard let app, let old = config else { return }
        if fromDisk {
            configDates = Self.currentConfigDates()
            guard let new = Self.loadConfig() else { return }
            config = new
            ghostty_app_update_config(app, new)
            ghostty_config_free(old)
        } else {
            ghostty_app_update_config(app, old)
        }
    }

    func reloadConfig(ifChangedSince dates: [Date?]) {
        if dates != configDates { reloadConfig() }
    }

    /// The main config files only, not themes or included files. Can be called
    /// from any thread.
    nonisolated static func currentConfigDates() -> [Date?] {
        let home = NSHomeDirectory()
        let xdg = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"] ?? home + "/.config"
        return [xdg + "/ghostty", home + "/Library/Application Support/com.mitchellh.ghostty"].flatMap { folder in
            ["config", "config.ghostty"].map { name in
                // Resolved, because dotfiles are often symlinks.
                let path = URL(fileURLWithPath: folder + "/" + name).resolvingSymlinksInPath().path
                return (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
            }
        }
    }

    func register(_ terminal: TerminalView) { terminals.add(terminal) }

    private func tick() {
        if let app { ghostty_app_tick(app) }
    }

    /// Returning false tells libghostty the action isn't supported here.
    private static func handle(_ action: ghostty_action_s, target: ghostty_target_s) -> Bool {
        switch action.tag {
        case GHOSTTY_ACTION_RELOAD_CONFIG:
            let soft = action.action.reload_config.soft
            // Later: this can arrive while `shared` is still being created.
            DispatchQueue.main.async { shared.reloadConfig(fromDisk: !soft) }
            return true
        case GHOSTTY_ACTION_CONFIG_CHANGE where target.tag == GHOSTTY_TARGET_APP:
            if let config = action.action.config_change.config { Theme.shared.update(from: config) }
            return true
        default: break
        }
        guard target.tag == GHOSTTY_TARGET_SURFACE,
              let userdata = ghostty_surface_userdata(target.target.surface) else { return false }
        let view = TerminalView.from(userdata)

        switch action.tag {
        case GHOSTTY_ACTION_SET_TITLE:
            guard let title = action.action.set_title.title.map({ String(cString: $0) }) else { return false }
            DispatchQueue.main.async { view.onTitle?(title) }
        case GHOSTTY_ACTION_SHOW_CHILD_EXITED:
            // Handled here: Nacre shows its own "Disconnected" bar.
            DispatchQueue.main.async { view.processDidExit() }
        case GHOSTTY_ACTION_CELL_SIZE:
            let size = action.action.cell_size
            view.cellSize = view.convertFromBacking(NSSize(width: Int(size.width), height: Int(size.height)))
        case GHOSTTY_ACTION_MOUSE_SHAPE:
            view.setCursor(action.action.mouse_shape)
        case GHOSTTY_ACTION_MOUSE_VISIBILITY:
            NSCursor.setHiddenUntilMouseMoves(action.action.mouse_visibility == GHOSTTY_MOUSE_HIDDEN)
        case GHOSTTY_ACTION_RING_BELL:
            NSSound.beep()
        case GHOSTTY_ACTION_OPEN_URL:
            open(action.action.open_url)
        default:
            return false
        }
        return true
    }

    /// Link targets come from the remote host, so only open web and mail
    /// links. Anything else (file:, app schemes) is dropped. Always counts as
    /// handled: otherwise libghostty falls back to an unrestricted opener.
    private static func open(_ link: ghostty_action_open_url_s) {
        guard let pointer = link.url else { return }
        let text = String(decoding: UnsafeRawBufferPointer(start: pointer, count: Int(link.len)), as: UTF8.self)
        guard let url = URL(string: text),
              let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) else {
            NSSound.beep()
            return
        }
        NSWorkspace.shared.open(url)
    }
}

extension NSAppearance {
    var ghosttyScheme: ghostty_color_scheme_e {
        bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? GHOSTTY_COLOR_SCHEME_DARK : GHOSTTY_COLOR_SCHEME_LIGHT
    }
}
