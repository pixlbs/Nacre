import AppKit
import SwiftUI

/// A tab: one ssh process and its terminal.
@MainActor
final class Session: ObservableObject, Identifiable {
    let id = UUID()
    @Published fileprivate(set) var host: Host
    @Published fileprivate(set) var terminal: TerminalView
    @Published fileprivate(set) var title = ""
    /// ssh is running; `login` tells whether it got through.
    @Published fileprivate(set) var connected = true
    @Published fileprivate(set) var login = LoginProgress.connecting
    @Published fileprivate(set) var exitCode = 0

    func state(networkDown: Bool) -> SessionState {
        if connected {
            if networkDown && !host.isThisMac { return .offline }
            return switch login {
            case .connecting: .connecting
            case .waitingForInput: .waitingForInput
            case .done: .connected
            }
        }
        // ssh's own errors are always 255; otherwise it's the remote shell's.
        return exitCode == 255 ? .lost : .ended
    }

    fileprivate init(host: Host, terminal: TerminalView) {
        self.host = host
        self.terminal = terminal
    }
}

struct Folder: Identifiable {
    let id: String
    let name: String
    var folders: [Folder] = []
    var hosts: [Host] = []
}

@MainActor
final class AppModel: ObservableObject {
    static let defaultSources = ["~/.ssh/config"]
    static let confirmCloseKey = "confirmClose"

    @Published private(set) var inventory = Inventory()
    @Published private(set) var visibleHosts: [Host] = []
    @Published private(set) var sessions: [Session] = []
    @Published var currentID: UUID?
    @Published var selectedHost: Host.ID?
    @Published var focusSearch = false
    @Published var addingHost = false
    @Published var editingHost: Host?
    @Published var error: String?
    @Published var query = "" { didSet { refilter() } }
    @Published var activeTags: Set<String> = [] { didSet { refilter() } }
    @Published var sources: [String] {
        didSet {
            UserDefaults.standard.set(sources, forKey: "sources")
            reload()
        }
    }

    /// Set by the main view; reopens the window after it was closed.
    var openMainWindow: (() -> Void)?

    private var timer: Timer?
    /// Goes up with every direct reload, which makes a background one outdated.
    private var generation = 0
    private var refreshing = false
    private var lastLoadError: String?

    init() {
        UserDefaults.standard.register(defaults: [Self.confirmCloseKey: true])
        sources = UserDefaults.standard.stringArray(forKey: "sources") ?? Self.defaultSources
        // Loads the Ghostty config, so the first window has its colors.
        _ = GhosttyRuntime.shared
        reload()
        // Re-reading a few small files also catches new files behind an
        // Include glob, which watching known files would miss.
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                if NSApp.isActive { self?.refresh() }
            }
        }
        ShortcutStore.shared.perform = { [weak self] in self?.perform($0) }
        // `Nacre -connect <alias>` opens a host at launch.
        if let alias = UserDefaults.standard.string(forKey: "connect"),
           let host = inventory.hosts.first(where: { $0.alias == alias }) {
            DispatchQueue.main.async { self.connect(host) }
        }
    }

    // MARK: Inventory

    /// For something the user did: the result is there when this returns, and
    /// a problem is always shown.
    func reload() {
        generation += 1
        apply(Result { try Core.load(sources: sources) }, showRepeatedError: true)
    }

    /// The regular check. Reads files in the background, because a network
    /// home folder can be slow. A new check waits until the last one is done.
    private func refresh() {
        guard !refreshing else { return }
        refreshing = true
        let sources = sources, started = generation
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = Result { try Core.load(sources: sources) }
            let ghosttyDates = GhosttyRuntime.currentConfigDates()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.refreshing = false
                    if self.generation == started { self.apply(result, showRepeatedError: false) }
                    GhosttyRuntime.shared.reloadConfig(ifChangedSince: ghosttyDates)
                }
            }
        }
    }

    private func apply(_ result: Result<Inventory, Error>, showRepeatedError: Bool) {
        switch result {
        case .success(let new):
            lastLoadError = nil
            guard new != inventory else { return }
            inventory = new
            activeTags.formIntersection(allTags)
            refilter()
        case .failure(let failure):
            let message = failure.localizedDescription
            if showRepeatedError || message != lastLoadError { error = message }
            lastLoadError = message
        }
    }

    func add(_ new: Core.NewHost) throws {
        let new = new.trimmed
        try Core.add(new)
        // A new file has to become a source before its hosts can show up.
        if !inventory.files.contains(new.file) {
            let short = (new.file as NSString).abbreviatingWithTildeInPath
            if !sources.contains(short) && !sources.contains(new.file) { sources.append(short) }
        }
        query = ""
        activeTags = []
        reload()
        selectedHost = inventory.hosts.first { $0.file == new.file && $0.alias == new.alias }?.id
    }

    func canEdit(_ host: Host) -> Bool { inventory.editable.contains(host.file) }

    func edit(_ host: Host, from before: Core.NewHost, to after: Core.NewHost) throws {
        let after = after.trimmed
        let jumpUsers = try Core.edit(host, from: before, to: after)
        reload()
        guard let new = inventory.hosts.first(where: { $0.root == host.root && $0.alias == after.alias }) else { return }
        // Open tabs keep running, and reconnect with the new settings.
        for session in sessions where session.host.id == host.id { session.host = new }
        if visibleHosts.contains(new) { selectedHost = new.id }
        if !jumpUsers.isEmpty {
            // Later: an alert can't appear while the form is closing.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                self.error = "Renamed to \(after.alias). These hosts still use \(host.alias) as their jump host: "
                    + jumpUsers.joined(separator: ", ") + "."
            }
        }
    }

    private func refilter() {
        visibleHosts = (try? Core.search(inventory.hosts, query: query, tags: activeTags)) ?? inventory.hosts
        if !visibleHosts.contains(where: { $0.id == selectedHost }) {
            selectedHost = query.isEmpty ? nil : visibleHosts.first?.id
        } else if !query.isEmpty {
            selectedHost = visibleHosts.first?.id
        }
    }

    var allTags: [String] {
        Set(inventory.hosts.flatMap(\.tags)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Annotated folders first, then the remaining hosts per source file.
    var tree: [Folder] {
        var root = Folder(id: "", name: "")
        for host in inventory.hosts.filter({ Set(visibleHosts.map(\.id)).contains($0.id) }) {
            guard let folder = host.folder else { continue }
            Self.insert(host, path: folder.split(separator: "/").map(String.init)[...], into: &root)
        }
        var files: [Folder] = []
        for host in visibleHosts where host.folder == nil {
            if let index = files.firstIndex(where: { $0.id == host.file }) {
                files[index].hosts.append(host)
            } else {
                files.append(Folder(id: host.file, name: (host.file as NSString).abbreviatingWithTildeInPath, hosts: [host]))
            }
        }
        return root.folders + files
    }

    private static func insert(_ host: Host, path: ArraySlice<String>, into parent: inout Folder) {
        guard let name = path.first else { return parent.hosts.append(host) }
        let index = parent.folders.firstIndex { $0.name == name } ?? {
            parent.folders.append(Folder(id: parent.id + "/" + name, name: name))
            return parent.folders.count - 1
        }()
        insert(host, path: path.dropFirst(), into: &parent.folders[index])
    }

    func moveSelection(_ offset: Int) {
        guard !visibleHosts.isEmpty else { return }
        let current = visibleHosts.firstIndex { $0.id == selectedHost } ?? (offset > 0 ? -1 : visibleHosts.count)
        selectedHost = visibleHosts[min(max(current + offset, 0), visibleHosts.count - 1)].id
    }

    func host(_ id: Host.ID?) -> Host? { inventory.hosts.first { $0.id == id } }

    // MARK: Sessions

    var current: Session? { sessions.first { $0.id == currentID } }

    func connect(_ host: Host) {
        guard let (terminal, statusFile) = makeTerminal(host) else { return }
        let session = Session(host: host, terminal: terminal)
        attach(terminal, to: session, statusFile: statusFile)
        watchLogin(of: session, statusFile: statusFile)
        sessions.append(session)
        currentID = session.id
    }

    func reconnect(_ session: Session) {
        guard !session.connected, let (terminal, statusFile) = makeTerminal(session.host) else { return }
        let old = session.terminal
        attach(terminal, to: session, statusFile: statusFile)
        session.title = ""
        session.connected = true
        session.login = .connecting
        session.terminal = terminal
        watchLogin(of: session, statusFile: statusFile)
        old.close()
    }

    private func makeTerminal(_ host: Host) -> (TerminalView, statusFile: URL)? {
        let statusFile = FileManager.default.temporaryDirectory.appendingPathComponent("nacre-\(UUID().uuidString)")
        do {
            let command = try Core.command(for: host, statusFile: statusFile.path).launch
            if let app = GhosttyRuntime.shared.app, let view = TerminalView(app: app, command: command) {
                return (view, statusFile)
            }
            error = "The terminal could not be started."
        } catch {
            self.error = "Can't connect to \(host.alias): \(error.localizedDescription)"
        }
        return nil
    }

    private func watchLogin(of session: Session, statusFile: URL) {
        let terminal = session.terminal
        Task { [weak session, weak terminal] in
            // No longer needed then; the exit code creates it again.
            defer { try? FileManager.default.removeItem(at: statusFile) }
            // Servers end a login after 2 minutes. Later than that, it's a
            // session without a terminal, such as `RequestTTY no`.
            let end = ContinuousClock.now + .seconds(130)
            while ContinuousClock.now < end {
                try? await Task.sleep(for: .milliseconds(150))
                guard let session, let terminal, session.connected, session.terminal === terminal else { return }
                guard let login = LoginProgress(statusFile: statusFile) else { continue }
                if session.login != login { session.login = login }
                if login == .done { return }
            }
            if let session, let terminal, session.terminal === terminal { session.login = .done }
        }
    }

    private func attach(_ terminal: TerminalView, to session: Session, statusFile: URL) {
        terminal.onTitle = { [weak session] in session?.title = $0 }
        terminal.onExit = { [weak session] in
            let status = try? String(contentsOf: statusFile, encoding: .utf8)
            try? FileManager.default.removeItem(at: statusFile)
            session?.exitCode = status.flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
            session?.connected = false
        }
        terminal.onReconnect = { [weak self, weak session] in if let session { self?.reconnect(session) } }
        terminal.onCloseRequest = { [weak self, weak session] in if let session { self?.close(session) } }
    }

    func close(_ session: Session) {
        if UserDefaults.standard.bool(forKey: Self.confirmCloseKey), session.terminal.needsCloseConfirmation {
            let alert = NSAlert()
            alert.messageText = "Disconnect from \(session.host.alias)?"
            alert.informativeText = "Anything still running in this session may stop."
            alert.addButton(withTitle: "Disconnect")
            alert.addButton(withTitle: "Cancel")
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "Don't ask again"
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            if alert.suppressionButton?.state == .on {
                UserDefaults.standard.set(false, forKey: Self.confirmCloseKey)
            }
        }
        guard let index = sessions.firstIndex(where: { $0.id == session.id }) else { return }
        sessions.remove(at: index)
        if currentID == session.id {
            currentID = sessions.isEmpty ? nil : sessions[min(index, sessions.count - 1)].id
        }
        session.terminal.close()
    }

    func selectTab(_ index: Int) {
        if sessions.indices.contains(index) { currentID = sessions[index].id }
    }

    func cycleTab(_ offset: Int) {
        guard let index = sessions.firstIndex(where: { $0.id == currentID }) else { return }
        selectTab((index + offset + sessions.count) % sessions.count)
    }

    // MARK: Actions

    func perform(_ action: Action) {
        switch action {
        case .toggleVisibility: toggleVisibility()
        case .search:
            showMainWindow()
            focusSearch = true
        case .addHost:
            showMainWindow()
            addingHost = true
        case .editHost:
            guard let host = host(selectedHost) ?? current.flatMap({ self.host($0.host.id) }) else { return NSSound.beep() }
            guard canEdit(host) else {
                error = "\(host.alias) is in a file that another tool manages, so it can't be edited here."
                return
            }
            showMainWindow()
            editingHost = host
        case .duplicateTab: if let current { connect(current.host) }
        case .reconnect: if let current { reconnect(current) }
        case .closeTab:
            if let window = NSApp.keyWindow, !window.isNacreMain || current == nil {
                window.performClose(nil)
            } else if let current {
                close(current)
            }
        case .nextTab: cycleTab(1)
        case .previousTab: cycleTab(-1)
        case .toggleSidebar: NSApp.sendAction(#selector(NSSplitViewController.toggleSidebar(_:)), to: nil, from: nil)
        }
    }

    private var mainWindow: NSWindow? { NSApp.windows.first(where: \.isNacreMain) }

    private func toggleVisibility() {
        // A dialog needs an answer first; hiding it would look like a hang.
        guard NSApp.modalWindow == nil else { return NSApp.activate(ignoringOtherApps: true) }
        if NSApp.isActive, let window = mainWindow, window.isVisible, !window.isMiniaturized {
            // Unlike closing, hiding returns focus to the previous app.
            NSApp.hide(nil)
        } else {
            showMainWindow()
        }
    }

    private func showMainWindow() {
        NSApp.unhide(nil)
        NSApp.activate(ignoringOtherApps: true)
        guard let window = mainWindow, window.isVisible || window.isMiniaturized else {
            openMainWindow?()
            return
        }
        // Come to the user's current Space instead of switching Spaces.
        window.collectionBehavior.insert(.moveToActiveSpace)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }
}
