import CLIManagerCore
import AppKit
import SwiftUI

struct ContentView: View {
    @ObservedObject private var model: AppViewModel
    @State private var activeSheet: EditorSheet?
    @State private var showingAutomationGuide = false

    private struct EditorSheet: Identifiable {
        let id = UUID()
        let project: Project?
    }

    init(model: AppViewModel) {
        self.model = model
    }

    var body: some View {
        NavigationSplitView {
            ProjectSidebar(model: model) { activeSheet = EditorSheet(project: $0) }
                .navigationTitle("Projects")
                .toolbar {
                    ToolbarItem {
                        Button {
                            activeSheet = EditorSheet(project: nil)
                        } label: {
                            Label("Add", systemImage: "plus")
                        }
                    }
                    ToolbarItem {
                        Button {
                            Task { await model.forceExternalScan() }
                        } label: {
                            Label("Refresh", systemImage: "arrow.clockwise")
                        }
                        .help("Refresh project list and scan for externally running processes")
                    }
                    ToolbarItem {
                        Button {
                            showingAutomationGuide = true
                        } label: {
                            Label("Automation", systemImage: "terminal")
                        }
                    }
                }
        } detail: {
            if let project = model.projects.first(where: { $0.id == model.selectedProjectID }) {
                projectDetail(project)
                    .navigationTitle("CLIManager")
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "hammer")
                        .font(.system(size: 36))
                        .foregroundStyle(.secondary)
                    Text("No Project Selected")
                        .font(.headline)
                    Text("Import projects from your terminal with CLIManagerCLI.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button("Open Automation Guide") {
                        showingAutomationGuide = true
                    }
                }
            }
        }
        .sheet(item: $activeSheet) { sheet in
            ProjectEditorView(
                existing: sheet.project, groups: model.projectGroups,
                listeningPorts: sheet.project.flatMap { model.states[$0.id]?.listeningPorts } ?? [],
                onCancel: { activeSheet = nil }
            ) { project, groupID, groupChanged in
                Task {
                    if sheet.project != nil {
                        await model.updateProject(project, groupID: groupID, groupChanged: groupChanged)
                    } else {
                        await model.createProject(name: project.name, path: project.path, command: project.startCommand,
                                                  network: project.network, groupID: groupID)
                    }
                    activeSheet = nil
                }
            }
        }
        .sheet(isPresented: $showingAutomationGuide) {
            AutomationGuideView()
        }
        .task {
            await model.bootstrap()
        }
        .alert("Error", isPresented: Binding(get: {
            model.errorMessage != nil
        }, set: { newValue in
            if !newValue { model.clearError() }
        }), actions: {
            Button("OK", role: .cancel) { model.clearError() }
        }, message: {
            Text(model.errorMessage ?? "Unknown error")
        })
    }

    private func projectDetail(_ project: Project) -> some View {
        let state = model.states[project.id] ?? RuntimeState(projectId: project.id)
        let external = state.startedExternally && !state.ownedByCLIManager

        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 16) {
                    Text(project.name)
                        .font(.title2.bold())
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(project.name)
                    Button {
                        activeSheet = EditorSheet(project: project)
                    } label: {
                        Label("Edit Project", systemImage: "pencil").labelStyle(.iconOnly)
                    }
                    .buttonStyle(.borderless)
                    .help("Edit project, ports and web page")
                    Spacer(minLength: 0)
                    ProjectStatus(state: state)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                    if state.status == .running || state.status == .starting {
                        Button {
                            Task { await model.stop(projectID: project.id) }
                        } label: {
                            Label("Stop", systemImage: "stop.fill").frame(minWidth: 64)
                        }
                    } else {
                        Button {
                            Task { await model.start(project: project) }
                        } label: {
                            Label("Start", systemImage: "play.fill").frame(minWidth: 64)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .controlSize(.large)
                .labelStyle(.titleAndIcon)
                Label(project.path, systemImage: "folder")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(project.path)
                    .textSelection(.enabled)
                Label {
                    Text(project.startCommand).font(.callout.monospaced())
                } icon: {
                    Image(systemName: "terminal").foregroundStyle(.secondary)
                }
                .lineLimit(2)
                .truncationMode(.middle)
                .help(project.startCommand)
                .textSelection(.enabled)
                networkDetails(project, state: state)
                if external {
                    Text("This process started externally. Only previous sessions’ logs are available.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(16)
            Divider()
            LogPane(model: model, projectID: project.id)
                .id(project.id)
        }
    }

    @ViewBuilder
    private func networkDetails(_ project: Project, state: RuntimeState) -> some View {
        let registered = project.network?.registeredPorts ?? []
        let listening = state.listeningPorts
        if project.network != nil || !listening.isEmpty {
            HStack(spacing: 16) {
                Label {
                    HStack(spacing: 14) {
                        if !registered.isEmpty { portList("Registered", registered) }
                        if state.status == .running { portList("Listening", listening) }
                        if registered.isEmpty, state.status != .running, let page = project.network?.webURL {
                            Text(page).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                    }
                } icon: {
                    Image(systemName: "network").foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if let url = project.network?.browserURL {
                    Button {
                        model.openWebPage(for: project)
                    } label: {
                        Label("Open in Browser", systemImage: "arrow.up.right.square")
                    }
                    .fixedSize()
                    .disabled(model.browserURL(for: project) == nil)
                    .help(browserHelp(project, url: url, state: state))
                }
            }
        }
    }

    private func browserHelp(_ project: Project, url: URL, state: RuntimeState) -> String {
        if state.status != .running { return "Start this project to open \(url.absoluteString)" }
        if let port = project.network?.localWebPort, !state.listeningPorts.contains(port) {
            return "Waiting for this project to listen on port \(port)\n\(url.absoluteString)"
        }
        return url.absoluteString
    }

    private func portList(_ title: LocalizedStringKey, _ ports: [Int]) -> some View {
        HStack(spacing: 6) {
            Text(title).foregroundStyle(.secondary)
            if ports.isEmpty {
                Text("None detected").foregroundStyle(.secondary)
            } else {
                Text(ports.map(String.init).joined(separator: ", "))
                    .font(.callout.monospacedDigit().weight(.medium))
                    .textSelection(.enabled)
            }
        }
    }
}

private struct AutomationGuideView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var installStatus: String?
    @State private var installError: String?
    @State private var isInstalling = false

    private let appPaths = AppPaths()

    private var importCommand: String {
        "climanager import --path /absolute/path/to/project --port 3000 --url http://127.0.0.1:3000/"
    }

    private var packageCommand: String {
        "swift run --package-path /path/to/CLIManager CLIManagerCLI import --path /absolute/path/to/project"
    }

    private var installCommand: String {
        "swift run --package-path /path/to/CLIManager CLIManagerCLI install-cli"
    }

    private var shellInitSnippet: String {
        CLIInstaller.shellInitSnippet()
    }

    private var installPath: String {
        CLIInstaller.defaultInstallURL().path
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Automation")
                        .font(.title2.bold())
                    Text("Register CLI projects without using the Add Project form.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    GroupBox("Official Import API") {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("If the `climanager` command is installed:")
                                .font(.subheadline.weight(.medium))
                            commandRow(importCommand)

                            Text("If you are calling from the source checkout:")
                                .font(.subheadline.weight(.medium))
                                .padding(.top, 4)
                            commandRow(packageCommand)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    GroupBox("Install Command-Line Tool") {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Install a user-level `climanager` command linked to the bundled CLI binary.")
                                .foregroundStyle(.secondary)
                            commandRow(installCommand)
                            HStack {
                                Button(isInstalling ? "Installing..." : "Install `climanager`") {
                                    installBundledCLI()
                                }
                                .disabled(isInstalling)
                                Button("Copy PATH Snippet") {
                                    copyToPasteboard(shellInitSnippet)
                                }
                                Spacer()
                            }
                            if let installStatus {
                                Text(installStatus)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    GroupBox("Data Location") {
                        VStack(alignment: .leading, spacing: 10) {
                            pathRow(title: "Installed CLI Link", path: installPath)
                            pathRow(title: "CLIManager Data Root", path: appPaths.root.path)
                            pathRow(title: "Projects File", path: appPaths.projectsFile.path)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    Text("Imported projects appear automatically after external commands update projects.json.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 4)
            }
        }
        .padding(20)
        .frame(minWidth: 720, idealWidth: 760, maxWidth: 860, minHeight: 560, idealHeight: 640, maxHeight: 760)
        .alert("Install Error", isPresented: Binding(get: {
            installError != nil
        }, set: { newValue in
            if !newValue { installError = nil }
        }), actions: {
            Button("OK", role: .cancel) { installError = nil }
        }, message: {
            Text(installError ?? "Unknown error")
        })
    }

    @ViewBuilder
    private func commandRow(_ command: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(command)
                .font(.system(size: 12, weight: .regular, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(Color.secondary.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            HStack {
                Button("Copy Command") {
                    copyToPasteboard(command)
                }
                Spacer()
            }
        }
    }

    @ViewBuilder
    private func pathRow(title: String, path: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.subheadline.weight(.medium))
            Text(path)
                .font(.system(size: 12, weight: .regular, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(Color.secondary.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            HStack {
                Button("Copy Path") {
                    copyToPasteboard(path)
                }
                Button("Reveal in Finder") {
                    let url = URL(fileURLWithPath: path)
                    if FileManager.default.fileExists(atPath: url.path) {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    } else {
                        NSWorkspace.shared.open(url.deletingLastPathComponent())
                    }
                }
                Spacer()
            }
        }
    }

    private func copyToPasteboard(_ string: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(string, forType: .string)
    }

    private func installBundledCLI() {
        guard !isInstalling else { return }
        isInstalling = true
        installStatus = nil

        Task {
            do {
                let target = try bundledCLIURL()
                let result = try await Task.detached(priority: .userInitiated) {
                    try CLIInstaller().installCLI(linkURL: CLIInstaller.defaultInstallURL(), targetExecutableURL: target)
                }.value
                await MainActor.run {
                    installStatus = "\(result.action.rawValue.capitalized): \(result.linkPath)"
                    isInstalling = false
                }
            } catch {
                await MainActor.run {
                    installError = error.localizedDescription
                    isInstalling = false
                }
            }
        }
    }

    private func bundledCLIURL() throws -> URL {
        let candidates: [URL?] = [
            Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/CLIManagerCLI"),
            Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("CLIManagerCLI"),
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/debug/CLIManagerCLI")
        ]

        if let found = candidates.compactMap({ $0 }).first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) {
            return found
        }

        throw NSError(domain: "CLIManagerApp", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "Could not locate the bundled CLIManagerCLI executable."
        ])
    }
}
