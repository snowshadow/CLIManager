import CLIManagerCore
import SwiftUI
import UniformTypeIdentifiers

// A row exports just its ID. List builds one provider per selected row.
private struct DraggedProject: Codable, Transferable {
    let id: UUID

    // A dynamic type works in both the app bundle and swift run. Conforming to
    // .item keeps AppKit from offering the private row ID as a file promise.
    private static let type = UTType(tag: "application/x-climanager-project", tagClass: .mimeType, conformingTo: .item)!

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: type).visibility(.ownProcess)
    }

    var itemProvider: NSItemProvider {
        let provider = NSItemProvider()
        provider.register(self)
        return provider
    }
}

private struct ProjectDropTarget: ViewModifier {
    let perform: (Set<UUID>) -> Bool
    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .background {
                if targeted {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.accentColor.opacity(0.16))
                        .stroke(Color.accentColor, lineWidth: 1)
                }
            }
            .dropDestination(for: DraggedProject.self) { items, _ in
                perform(Set(items.map(\.id)))
            } isTargeted: { targeted = $0 }
    }
}

struct ProjectSidebar: View {
    @ObservedObject var model: AppViewModel
    let edit: (Project) -> Void
    @State private var search = ""
    @FocusState private var searching: Bool
    @State private var collapsed = Set<UUID?>()
    @State private var editingGroup = false
    @State private var groupName = ""
    @State private var renamingID: UUID?
    @State private var selection: Set<UUID> = []
    @State private var movingIDs: Set<UUID> = []
    @State private var removing: ProjectSection?

    var body: some View {
        let sections = model.projectGroups.sections(for: model.projects, search: search, states: model.states,
                                                    includeUngroupedTarget: true)
        let visibleIDs = Set(sections.filter { !search.isEmpty || !collapsed.contains($0.id) }
            .flatMap { $0.projects.map(\.id) })
        VStack(spacing: 0) {
            searchField
                .onSubmit {
                    if let first = sections.first?.projects.first {
                        select([first.id])
                        searching = false
                    }
                }
            List(selection: Binding(get: { selection }, set: { select($0) })) {
                ForEach(sections) { section in
                    Section(isExpanded: expanded(section.id)) {
                        ForEach(section.projects) { project in
                            projectRow(project)
                                .modifier(ProjectDropTarget { move($0, to: section.id) })
                                .tag(project.id)
                                .itemProvider { DraggedProject(id: project.id).itemProvider }
                        }
                        // The list handles the gaps between rows separately from their content.
                        .dropDestination(for: DraggedProject.self) { items, _ in
                            move(Set(items.map(\.id)), to: section.id)
                        }
                        if section.projects.isEmpty {
                            Text("Drag projects here")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                                .selectionDisabled()
                                .modifier(ProjectDropTarget { move($0, to: section.id) })
                        }
                    } header: {
                        groupHeader(section)
                            .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                            .modifier(ProjectDropTarget { move($0, to: section.id) })
                    }
                }
            }
            .listStyle(.sidebar)
            .contextMenu(forSelectionType: UUID.self) { ids in
                if !ids.isEmpty { projectActions(ids) }
            }
            .onChange(of: model.selectedProjectID, initial: true) { _, id in
                if let id, !selection.contains(id) { selection = [id] }
            }
            .onChange(of: visibleIDs, initial: true) { _, visible in
                // A later drag must never move rows hidden by a filter or a collapsed group.
                selection.formIntersection(visible)
                if selection.isEmpty, let id = model.selectedProjectID, visible.contains(id) {
                    selection = [id]
                }
            }
            .overlay {
                if sections.isEmpty {
                    if search.isEmpty {
                        ContentUnavailableView("No Projects", systemImage: "folder")
                    } else {
                        ContentUnavailableView.search(text: search)
                    }
                }
            }
            Divider()
            HStack {
                Button { showGroupEditor() } label: {
                    Label("New Group", systemImage: "folder.badge.plus")
                        .frame(minHeight: 28)
                }
                .buttonStyle(.plain)
                .modifier(ProjectDropTarget { ids in
                    guard !ids.isEmpty else { return false }
                    showGroupEditor(moving: ids)
                    return true
                })
                Spacer()
                Group {
                    if selection.count > 1 {
                        Text("\(selection.count) selected")
                    } else {
                        Text("\(model.projects.count) total")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
        }
        .navigationSplitViewColumnWidth(min: 220, ideal: 280, max: 440)
        .alert(renamingID == nil ? "New Group" : "Rename Group", isPresented: $editingGroup) {
            TextField("Group name", text: $groupName)
            Button("Cancel", role: .cancel) {}
            Button("Save") { saveGroup() }
                .disabled(groupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.defaultAction)
        }
        .confirmationDialog("Remove Group?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { section in
            Button("Remove Group", role: .destructive) {
                if let id = section.id { model.editGroups { $0.remove(id) } }
            }
        } message: { section in
            Text("Projects in “\(section.name)” will move to Ungrouped. Their processes will keep running.")
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Button { searching = true } label: {
                Label("Search projects", systemImage: "magnifyingglass").labelStyle(.iconOnly)
            }
            .keyboardShortcut("k")
            .help("Search names, groups, commands, paths and ports (⌘K)")
            TextField("Search projects", text: $search)
                .focused($searching)
                .textFieldStyle(.plain)
                .onExitCommand {
                    if search.isEmpty { searching = false } else { search = "" }
                }
            if !search.isEmpty {
                Button { search = "" } label: {
                    Label("Clear search", systemImage: "xmark.circle.fill").labelStyle(.iconOnly)
                }
            }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 8)
        .frame(minHeight: 28)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            if searching { RoundedRectangle(cornerRadius: 8).stroke(Color.accentColor, lineWidth: 2) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func expanded(_ id: UUID?) -> Binding<Bool> {
        Binding(get: { !search.isEmpty || !collapsed.contains(id) }, set: { expand in
            guard search.isEmpty else { return }
            if expand { collapsed.remove(id) } else { collapsed.insert(id) }
        })
    }

    private func groupHeader(_ section: ProjectSection) -> some View {
        HStack(spacing: 6) {
            Text(section.name).lineLimit(1).help(section.name)
            Text(section.projects.count, format: .number).monospacedDigit().foregroundStyle(.secondary)
            if section.id != nil {
                Spacer()
                Menu {
                    Button("Rename Group…") { showGroupEditor(section) }
                    Button("Remove Group…", role: .destructive) { removing = section }
                } label: {
                    Label("Group actions", systemImage: "ellipsis").labelStyle(.iconOnly)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .padding(.trailing, 28) // Leave room for the sidebar’s disclosure button.
                .help("Group actions")
            }
        }
        .font(.subheadline.weight(.semibold))
    }

    private func projectRow(_ project: Project) -> some View {
        let state = model.states[project.id] ?? RuntimeState(projectId: project.id)
        let live = state.listeningPorts
        let ports = live.isEmpty ? project.network?.registeredPorts ?? [] : live
        return HStack(spacing: 10) {
            ProjectStatus(state: state)
                .labelStyle(.iconOnly)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(project.name).font(.body.weight(.medium))
                    if let first = ports.first {
                        Spacer(minLength: 0)
                        Text(":\(first)" + (ports.count > 1 ? " +\(ports.count - 1)" : ""))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(live.isEmpty ? .secondary : .primary)
                            .fixedSize()
                    }
                }
                Text(project.startCommand)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .truncationMode(.middle)
        }
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .help("\(project.name)\n\(project.path)\n\(project.startCommand)")
    }

    private func select(_ ids: Set<UUID>) {
        selection = ids
        // Keep the current log while extending a selection or hiding a row.
        if let id = model.selectedProjectID, ids.contains(id) { return }
        if let next = model.projects.first(where: { ids.contains($0.id) }) {
            model.select(projectID: next.id)
        }
    }

    @discardableResult
    private func move(_ ids: Set<UUID>, to group: UUID?) -> Bool {
        guard model.move(ids, to: group) else { return false }
        collapsed.remove(group)
        select(ids)
        return true
    }

    @ViewBuilder
    private func projectActions(_ ids: Set<UUID>) -> some View {
        let single = ids.count == 1 ? model.projects.first(where: { ids.contains($0.id) }) : nil
        if let single { Button("Edit…") { edit(single) } }
        Menu("Move to Group") {
            ForEach(model.projectGroups.groups) { group in
                Button(group.name) { move(ids, to: group.id) }
                    .disabled(ids.isSubset(of: group.projectIDs))
            }
            Button("Ungrouped") { move(ids, to: nil) }
                .disabled(ids.allSatisfy { model.projectGroups.groupID(for: $0) == nil })
            Divider()
            Button("New Group…") { showGroupEditor(moving: ids) }
        }
        if let single {
            Divider()
            Button("Delete", role: .destructive) {
                Task { await model.delete(projectID: single.id) }
            }
        }
    }

    private func showGroupEditor(_ section: ProjectSection? = nil, moving: Set<UUID> = []) {
        renamingID = section?.id
        groupName = section?.name ?? ""
        movingIDs = moving
        editingGroup = true
    }

    private func saveGroup() {
        let saved: Bool
        if let renamingID {
            saved = model.editGroups { try $0.rename(renamingID, to: groupName) }
        } else {
            saved = model.createGroup(name: groupName, moving: movingIDs)
            if saved && !movingIDs.isEmpty { select(movingIDs) }
        }
        if saved { search = "" }
    }
}

struct ProjectStatus: View {
    let state: RuntimeState

    private var appearance: (text: LocalizedStringKey, icon: String, color: Color) {
        switch state.status {
        case .running where state.startedExternally && !state.ownedByCLIManager:
            ("Running externally", "antenna.radiowaves.left.and.right", .blue)
        case .running: ("Running", "play.circle.fill", .green)
        case .starting: ("Starting", "clock", .orange)
        case .failed: ("Failed", "exclamationmark.triangle.fill", .red)
        case .stopped: ("Stopped", "circle", .secondary)
        }
    }

    var body: some View {
        Label {
            Text(appearance.text)
        } icon: {
            Image(systemName: appearance.icon).foregroundStyle(appearance.color)
        }
        .help(Text(appearance.text))
    }
}
