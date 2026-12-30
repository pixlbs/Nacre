import SwiftUI
import UniformTypeIdentifiers

struct MainView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var shortcuts = ShortcutStore.shared
    @ObservedObject private var theme = Theme.shared

    var body: some View {
        NavigationSplitView {
            Sidebar()
                .background { if let color = theme.recessed { color.ignoresSafeArea() } }
                .navigationSplitViewColumnWidth(min: 200, ideal: 260, max: 420)
                .toolbar {
                    Button { model.addingHost = true } label: { Label("Add Host", systemImage: "plus") }
                        .help("Add a host to a config file")
                }
        } detail: {
            VStack(spacing: 0) {
                if !model.sessions.isEmpty { TabBar() }
                if let session = model.current {
                    SessionView(session: session)
                } else {
                    VStack(spacing: 14) {
                        AppName()
                        Text("Double-click a host to connect"
                             + (shortcuts.shortcuts[.search].map { ", or press \($0.display) to search." } ?? "."))
                            .foregroundStyle(theme.detail)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .themed()
        .sheet(isPresented: $model.addingHost) { HostForm().themed() }
        .sheet(item: $model.editingHost) { HostForm(editing: $0).themed() }
        .onAppear { model.openMainWindow = { openWindow(id: "main") } }
        .navigationTitle(model.current?.host.alias ?? "Nacre")
        .alert("Nacre", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK") {}
        } message: { Text(model.error ?? "") }
    }
}

// MARK: - Sidebar

struct Sidebar: View {
    @EnvironmentObject var model: AppModel
    @FocusState private var searching: Bool
    @ObservedObject private var theme = Theme.shared

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search hosts", text: $model.query)
                    .textFieldStyle(.plain)
                    .focused($searching)
                    .onSubmit {
                        if let host = model.host(model.selectedHost) { model.connect(host); model.query = "" }
                    }
                    .onKeyPress(.downArrow) { model.moveSelection(1); return .handled }
                    .onKeyPress(.upArrow) { model.moveSelection(-1); return .handled }
                    .onKeyPress(.escape) {
                        model.query = ""
                        searching = false
                        model.current?.terminal.focus()
                        return .handled
                    }
                if !model.query.isEmpty {
                    Button { model.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Clear search")
                }
            }
            .padding(7)
            .background(theme.raised, in: RoundedRectangle(cornerRadius: 7))
            .padding(.horizontal, 10).padding(.vertical, 8)

            if !model.allTags.isEmpty { TagFilter().padding(.bottom, 6) }

            List(selection: $model.selectedHost) {
                if model.query.isEmpty {
                    ForEach(model.tree) { FolderRow(folder: $0) }
                } else {
                    ForEach(model.visibleHosts) { HostRow(host: $0) }
                }
            }
            .scrollContentBackground(theme.follows ? .hidden : .automatic)
            .contextMenu(forSelectionType: Host.ID.self) { ids in
                if let host = model.host(ids.first) {
                    Button("Connect") { model.connect(host) }
                    Button("Edit…") { model.editingHost = host }.disabled(!model.canEdit(host))
                    Button("Open Config File") { openInEditor(host.file) }
                    Button("Copy ssh Command") {
                        guard let command = try? Core.command(for: host).display else { return }
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(command, forType: .string)
                    }
                }
            } primaryAction: { ids in
                if let host = model.host(ids.first) { model.connect(host) }
            }
            .overlay {
                if model.visibleHosts.isEmpty {
                    if model.inventory.hosts.isEmpty {
                        ContentUnavailableView("No hosts", systemImage: "server.rack",
                                               description: Text("Add one with +, or add a config file in Settings."))
                    } else {
                        ContentUnavailableView.search
                    }
                }
            }

            if !model.inventory.warnings.isEmpty {
                SettingsLink {
                    Label("^[\(model.inventory.warnings.count) config problem](inflect: true)",
                          systemImage: "exclamationmark.triangle")
                        .font(.caption)
                }
                .buttonStyle(.plain).foregroundStyle(theme.warning).padding(8)
                .help(model.inventory.warnings.joined(separator: "\n"))
            }
        }
        .onChange(of: model.focusSearch) { _, wanted in
            if wanted { searching = true; model.focusSearch = false }
        }
    }
}

struct FolderRow: View {
    let folder: Folder
    @ObservedObject private var theme = Theme.shared
    @State private var expanded = true

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            ForEach(folder.folders) { FolderRow(folder: $0) }
            ForEach(folder.hosts) { HostRow(host: $0) }
        } label: {
            Label {
                Text(folder.name).fontWeight(.semibold).foregroundStyle(theme.heading)
            } icon: {
                GroupIcon(isFile: folder.name.hasPrefix("~") || folder.name.hasPrefix("/"), open: expanded)
            }
                .lineLimit(1).truncationMode(.middle)
        }
        .selectionDisabled()
    }
}

struct HostRow: View {
    let host: Host
    @ObservedObject private var theme = Theme.shared

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(host.alias)
                if let detail = host.detail { Text(detail).font(.caption).foregroundStyle(theme.detail) }
            }
            .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            ForEach(host.tags, id: \.self) { tag in
                let style = theme.tag(tag)
                Text(tag).font(.caption2).foregroundStyle(style.text)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(style.fill, in: RoundedRectangle(cornerRadius: 4))
            }
        }
        .tag(host.id)
    }
}

struct TagFilter: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var theme = Theme.shared

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(model.allTags, id: \.self) { tag in
                    let active = model.activeTags.contains(tag)
                    let style = theme.tag(tag, active: active)
                    Button(tag) {
                        if active { model.activeTags.remove(tag) } else { model.activeTags.insert(tag) }
                    }
                    .buttonStyle(.plain).font(.caption)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(style.fill, in: RoundedRectangle(cornerRadius: 4))
                    .foregroundStyle(style.text)
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }
            .padding(.horizontal, 10)
        }
    }
}

// MARK: - Sessions

struct TabBar: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var theme = Theme.shared

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(model.sessions) { TabItem(session: $0, active: $0.id == model.currentID) }
            }
            .padding(.horizontal, 8)
        }
        .background(theme.bar)
    }
}

struct TabItem: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var session: Session
    @ObservedObject private var theme = Theme.shared
    let active: Bool

    var body: some View {
        HStack(spacing: 6) {
            StateMark(connected: session.connected)
            Button(session.host.alias) { model.currentID = session.id }.buttonStyle(.plain).lineLimit(1)
                .fontWeight(active ? .semibold : .regular)
                .foregroundStyle(active ? theme.heading : theme.detail)
            Button { model.close(session) } label: { Image(systemName: "xmark").font(.caption2) }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .accessibilityLabel("Close \(session.host.alias)")
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .overlay(alignment: .bottom) { if active { Rectangle().fill(.tint).frame(height: 2) } }
        .contentShape(Rectangle())
        .onTapGesture { model.currentID = session.id }
        .help(session.title.isEmpty ? session.host.alias : session.title)
    }
}

struct SessionView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var session: Session
    @ObservedObject private var theme = Theme.shared

    var body: some View {
        VStack(spacing: 0) {
            TerminalHost(terminal: session.terminal, background: theme.colors.background)
            if !session.connected {
                HStack {
                    StateMark(connected: false).accessibilityHidden(true)
                    Text("Disconnected").fontWeight(.semibold).foregroundStyle(theme.problem)
                    Spacer()
                    Button("Reconnect") { model.reconnect(session) }
                    Text("or press Enter").foregroundStyle(.secondary)
                }
                .padding(10)
                .background(theme.bar)
            }
        }
    }
}

/// Swaps terminals in and out of one container, so changing tabs never
/// recreates a live terminal.
struct TerminalHost: NSViewRepresentable {
    let terminal: TerminalView
    let background: NSColor

    func makeNSView(context: Context) -> Container { Container() }
    func updateNSView(_ container: Container, context: Context) {
        container.layer?.backgroundColor = background.cgColor
        container.show(terminal)
    }
    static func dismantleNSView(_ container: Container, coordinator: ()) { container.current?.setVisible(false) }

    final class Container: NSView {
        private(set) weak var current: TerminalView?

        init() {
            super.init(frame: .zero)
            wantsLayer = true
        }

        required init?(coder: NSCoder) { fatalError("not supported") }

        func show(_ terminal: TerminalView) {
            guard terminal.superview !== self else { return }
            current?.setVisible(false)
            subviews.forEach { $0.removeFromSuperview() }
            terminal.frame = bounds
            terminal.autoresizingMask = [.width, .height]
            addSubview(terminal)
            current = terminal
            terminal.setVisible(true)
            terminal.focus()
        }
    }
}

extension TerminalView {
    func focus() {
        DispatchQueue.main.async { self.window?.makeFirstResponder(self) }
    }
}

// MARK: - Settings

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            ShortcutSettings().tabItem { Label("Shortcuts", systemImage: "keyboard") }
        }
        .themed()
    }
}

struct GeneralSettings: View {
    @EnvironmentObject var model: AppModel
    @AppStorage(AppModel.confirmCloseKey) private var confirmClose = true
    @ObservedObject private var theme = Theme.shared
    @State private var selection: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Config files and folders").font(.headline)
            List(model.sources, id: \.self, selection: $selection) { source in
                Label((source as NSString).abbreviatingWithTildeInPath, systemImage: "doc.text")
            }
            .frame(minHeight: 130)
            HStack {
                Button("Add…", action: add)
                Button("Remove") {
                    model.sources.removeAll { $0 == selection }
                    selection = nil
                }
                .disabled(selection == nil)
                Spacer()
                Button("Restore Default") { model.sources = AppModel.defaultSources }
            }
            Text("Files pulled in with Include are found automatically. Group and label hosts with comments above a Host line: # @folder Clients/Acme, # @tags prod, web, # @hidden.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            Toggle("Ask before closing a connected session", isOn: $confirmClose)
            Toggle("Match Ghostty colors", isOn: $theme.follows)
            Toggle("Color tags", isOn: $theme.colorsTags)
            if !model.inventory.warnings.isEmpty {
                Text("Problems").font(.headline)
                ForEach(model.inventory.warnings, id: \.self) {
                    Text($0).font(.caption).foregroundStyle(theme.warning).textSelection(.enabled)
                }
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    private func add() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".ssh")
        guard panel.runModal() == .OK else { return }
        let new = panel.urls.map { ($0.path as NSString).abbreviatingWithTildeInPath }
        model.sources += new.filter { !model.sources.contains($0) }
    }
}

/// Config files have no extension, so ask for the plain-text editor.
func openInEditor(_ path: String) {
    let url = URL(fileURLWithPath: path)
    guard let editor = NSWorkspace.shared.urlForApplication(toOpen: UTType.plainText) else { return }
    NSWorkspace.shared.open([url], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
}
