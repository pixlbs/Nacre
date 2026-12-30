import SwiftUI

/// Adds a host, or edits an existing one.
struct HostForm: View {
    var editing: Host?

    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var host = Core.NewHost()
    @State private var error: String?
    /// What the file said when the form opened.
    @State private var original: Core.NewHost?
    /// Other names on the same Host line: they share every setting.
    @State private var sharedWith: [String] = []
    /// A file picked or created here that isn't a source yet.
    @State private var newFile: String?
    @FocusState private var focus: Bool

    private var files: [String] {
        let known = model.inventory.editable
        guard let newFile, !known.contains(newFile) else { return known }
        return known + [newFile]
    }

    private var folders: [String] { unique(model.inventory.hosts.compactMap(\.folder)) }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    field("Name", $host.alias, "web1").focused($focus).disabled(!sharedWith.isEmpty)
                    field("Address", $host.hostname, "10.0.0.1 or web1.example.com")
                    field("User", $host.user, "Default")
                    field("Port", $host.port, "22")
                }
                Section {
                    HStack {
                        field("Folder", $host.folder, "Clients/Acme")
                        if !folders.isEmpty {
                            choices("Choose a folder", folders) { host.folder = $0 }
                        }
                    }
                    field("Tags", $host.tags, "prod, web")
                }
                Section {
                    HStack {
                        field("Jump host", $host.proxy_jump, "None")
                        choices("Choose a jump host", jumpHosts) { host.proxy_jump = $0 }
                    }
                    HStack {
                        field("Key file", $host.identity_file, "Default")
                        Button("Choose…", action: chooseKey)
                    }
                }
                Section {
                    if editing != nil {
                        LabeledContent("Saved in", value: tilde(host.file))
                    } else { HStack {
                        Picker("Save in", selection: $host.file) {
                            ForEach(files, id: \.self) { Text(tilde($0)).tag($0) }
                        }
                        Button("New File…", action: createFile)
                    } }
                } footer: {
                    if let error {
                        Text(error).foregroundStyle(.red)
                    } else if !sharedWith.isEmpty {
                        Text("These settings also apply to \(sharedWith.joined(separator: ", ")).")
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(editing == nil ? "Add Host" : "Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(host.alias.isEmpty || host.file.isEmpty || host == original || (editing != nil && original == nil))
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 480, height: 500)
        .onChange(of: host) { error = nil }
        .onAppear {
            if let editing {
                do {
                    let (fields, names) = try Core.read(editing)
                    host = fields
                    original = fields
                    sharedWith = names.filter { $0 != editing.alias }
                } catch { self.error = error.localizedDescription }
                focus = true
                return
            }
            // Next to the selected host if possible, else the main config.
            let selected = model.host(model.selectedHost)
            let main = NSHomeDirectory() + "/.ssh/config"
            if let file = selected?.file, files.contains(file) {
                host.file = file
                host.folder = selected?.folder ?? ""
            } else {
                host.file = files.contains(main) ? main : files.first ?? main
                if files.isEmpty { newFile = main }
            }
            focus = true
        }
    }

    private func field(_ title: String, _ text: Binding<String>, _ prompt: String) -> some View {
        TextField(title, text: text, prompt: Text(prompt)).autocorrectionDisabled()
    }

    private func choices(_ label: String, _ values: [String], pick: @escaping (String) -> Void) -> some View {
        Menu {
            ForEach(values, id: \.self) { value in Button(value) { pick(value) } }
        } label: { Image(systemName: "chevron.down") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel(label)
    }

    /// ssh only knows the names in this file and in the user's own config.
    private var jumpHosts: [String] {
        let main = NSHomeDirectory() + "/.ssh/config"
        let roots = Set(model.inventory.hosts.filter { $0.file == host.file }.map(\.root) + [host.file, main])
        return unique(model.inventory.hosts.filter { roots.contains(($0.root as NSString).expandingTildeInPath) && $0.id != editing?.id }.map(\.alias))
    }

    private func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }
    }

    private func tilde(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }

    private func chooseKey() {
        let panel = NSOpenPanel()
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".ssh")
        if panel.runModal() == .OK, let url = panel.url { host.identity_file = tilde(url.path) }
    }

    private func createFile() {
        let panel = NSSavePanel()
        panel.title = "New Config File"
        panel.nameFieldStringValue = "hosts.conf"
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".ssh")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // The panel offers to replace an existing file, but Nacre only ever adds.
        newFile = url.path
        host.file = url.path
    }

    private func save() {
        do {
            if let editing, let original {
                try model.edit(editing, from: original, to: host)
            } else {
                try model.add(host)
            }
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
