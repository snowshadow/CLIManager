import CLIManagerCore
import AppKit
import SwiftUI

struct ProjectEditorView: View {
    let isNew: Bool
    let groups: [ProjectGroup]
    let listeningPorts: [Int]
    let onCancel: () -> Void
    let onSave: (Project, UUID?, Bool) -> Void

    @State private var groupID: UUID?
    @State private var groupChanged = false
    @State private var project: Project
    @State private var ports: String
    @State private var webURL: String
    @FocusState private var focusedField: Field?

    private enum Field {
        case name, path, command, ports, webURL
    }

    init(existing: Project?, groups: ProjectGroups, listeningPorts: [Int], onCancel: @escaping () -> Void,
         onSave: @escaping (Project, UUID?, Bool) -> Void) {
        self.isNew = existing == nil
        self.groups = groups.groups
        self.listeningPorts = listeningPorts
        _groupID = State(initialValue: existing.flatMap { groups.groupID(for: $0.id) })
        self.onCancel = onCancel
        self.onSave = onSave
        _project = State(initialValue: existing ?? Project(name: "", path: "", startCommand: ""))
        _ports = State(initialValue: existing?.network?.ports.map(String.init).joined(separator: ", ") ?? "")
        _webURL = State(initialValue: existing?.network?.webURL ?? "")
    }

    private var networkInput: (value: ProjectNetwork?, error: String?) {
        do { return (try ProjectNetwork.parse(ports: ports, webURL: webURL), nil) }
        catch { return (nil, error.localizedDescription) }
    }

    var body: some View {
        let network = networkInput
        VStack(alignment: .leading, spacing: 16) {
            Text(isNew ? "New Project" : "Edit Project")
                .font(.title3.bold())

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Name").gridColumnAlignment(.trailing)
                    TextField("Project name", text: $project.name)
                        .focused($focusedField, equals: .name)
                }
                GridRow {
                    Text("Path")
                    TextField("Project folder", text: $project.path)
                        .focused($focusedField, equals: .path)
                }
                GridRow {
                    Text("Start command")
                    TextField("npm run dev", text: $project.startCommand)
                        .focused($focusedField, equals: .command)
                }
                if !groups.isEmpty {
                    GridRow {
                        Text("Group")
                        Picker("Group", selection: $groupID) {
                            Text("Ungrouped").tag(nil as UUID?)
                            ForEach(groups) { group in
                                Text(group.name).tag(Optional(group.id))
                            }
                        }
                        .labelsHidden()
                        .onChange(of: groupID) { groupChanged = true }
                    }
                }
                Divider()
                GridRow {
                    Text("Ports")
                    TextField("Optional, e.g. 3000, 8080", text: $ports)
                        .focused($focusedField, equals: .ports)
                        .accessibilityLabel("Registered ports")
                }
                GridRow {
                    Text("Web page")
                    HStack {
                        TextField("Optional, e.g. http://127.0.0.1:3000/", text: $webURL)
                            .focused($focusedField, equals: .webURL)
                            .accessibilityLabel("Web page")
                        if webURL.isEmpty, network.error == nil {
                            let candidates = network.value?.ports ?? listeningPorts
                            if candidates.count == 1, let port = candidates.first {
                                Button("Use :\(String(port))") { webURL = "http://127.0.0.1:\(port)/" }
                                    .help("Use http://127.0.0.1:\(String(port))/")
                            }
                        }
                    }
                }
            }
            .textFieldStyle(.roundedBorder)
            if let error = network.error {
                Text(error).font(.callout).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                Button("Save") {
                    project.network = network.value
                    onSave(project, groupID, groupChanged)
                }
                .disabled(network.error != nil)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 530)
        .onAppear {
            NSApplication.shared.activate(ignoringOtherApps: true)
            NSApplication.shared.keyWindow?.makeFirstResponder(nil)
            focusedField = .name
        }
    }
}
