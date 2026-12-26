import AppKit
import CLIManagerCore
import Combine
import Foundation

@MainActor
final class AppViewModel: ObservableObject {
    @Published var projects: [Project] = []
    @Published var selectedProjectID: UUID?
    @Published var states: [UUID: RuntimeState] = [:]
    @Published private(set) var projectGroups = ProjectGroups()
    @Published var errorMessage: String?

    private let projectService: ProjectService
    private let runtimeService: RuntimeService
    private let projectsFileURL: URL
    private let paths: AppPaths
    private var stateTask: Task<Void, Never>?
    private var projectFileWatchTask: Task<Void, Never>?
    private var lastProjectsFileDate: Date?
    private var lastGroupsFileDate: Date?

    init(projectService: ProjectService, runtimeService: RuntimeService, projectsFileURL: URL) {
        self.projectService = projectService
        self.runtimeService = runtimeService
        self.projectsFileURL = projectsFileURL
        paths = AppPaths(root: projectsFileURL.deletingLastPathComponent())
    }

    deinit {
        stateTask?.cancel()
        projectFileWatchTask?.cancel()
    }

    func bootstrap() async {
        await runtimeService.startMonitoring()
        await runtimeService.reconcilePersistedStates()
        let initial = await runtimeService.snapshotStates()
        subscribeStates(initial: initial)
        await refreshFiles(initial: true)
        startProjectFileWatch()
    }

    private func reload() async {
        do {
            let updated = try projectService.loadProjects()
            guard projects != updated else { return }
            projects = updated
            if !projects.contains(where: { $0.id == selectedProjectID }) {
                select(projectID: projects.first?.id)
            }
            await runtimeService.resetExternalScanInterval()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func forceExternalScan() async {
        await refreshFiles()
        _ = await runtimeService.detectExternalProcesses(projects: projects)
    }

    func createProject(name: String, path: String, command: String,
                       network: ProjectNetwork? = nil, groupID: UUID? = nil) async {
        do {
            let project = try paths.withWriteLock {
                try projectService.addProject(name: name, path: path, startCommand: command, network: network)
            }
            if let groupID { move(project.id, to: groupID) }
            await reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func updateProject(_ project: Project, groupID: UUID?, groupChanged: Bool = true) async {
        do {
            try paths.withWriteLock { try projectService.updateProject(project) }
            // A CLI move can arrive while an editor for another field is still open.
            if groupChanged { move(project.id, to: groupID) }
            await reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func delete(projectID: UUID) async {
        do {
            // Stop needs the saved project definition to revalidate external processes.
            if let state = states[projectID], state.status == .running || state.status == .starting {
                try? await runtimeService.stop(projectId: projectID)
            }
            try paths.withWriteLock { try projectService.deleteProject(id: projectID) }
            if projectGroups.groupID(for: projectID) != nil { move(projectID, to: nil) }
            await reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func start(project: Project) async {
        do {
            try await runtimeService.start(project: project)
        } catch RuntimeError.alreadyRunning {
            // Process may have been started externally — scan and sync
            _ = await runtimeService.detectExternalProcesses(projects: projects)
            errorMessage = "Project appears to be running externally. Status synced."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func stop(projectID: UUID) async {
        do {
            try await runtimeService.stop(projectId: projectID)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func select(projectID: UUID?) {
        selectedProjectID = projectID
    }

    func browserURL(for project: Project) -> URL? {
        guard let network = project.network, let state = states[project.id], state.status == .running else { return nil }
        if let port = network.localWebPort, !state.listeningPorts.contains(port) { return nil }
        return network.browserURL
    }

    func openWebPage(for project: Project, open: (URL) -> Bool = NSWorkspace.shared.open) {
        guard let url = browserURL(for: project) else { return }
        if !open(url) { errorMessage = String(localized: "Could not open the page in your default browser.") }
    }

    func logSnapshots(for projectID: UUID) async -> AsyncStream<LogSnapshot> {
        await runtimeService.logSnapshots(projectId: projectID)
    }

    func revealLog(for projectID: UUID) {
        let file = runtimeService.logFileURL(projectId: projectID)
        guard FileManager.default.fileExists(atPath: file.path) else {
            errorMessage = String(localized: "No log file is available on disk for this project.")
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([file])
    }

    func move(_ projectID: UUID, to groupID: UUID?) {
        editGroups { $0.move(projectID, to: groupID) }
    }

    @discardableResult
    func move(_ projectIDs: Set<UUID>, to groupID: UUID?) -> Bool {
        guard !projectIDs.isEmpty else { return false }
        return editGroups { groups in
            try move(projectIDs, to: groupID, in: &groups)
        }
    }

    @discardableResult
    func createGroup(name: String, moving projectIDs: Set<UUID>) -> Bool {
        editGroups { groups in
            let id = try groups.create(name: name)
            if !projectIDs.isEmpty { try move(projectIDs, to: id, in: &groups) }
        }
    }

    // The CLI can change either file during a drag. Validate the entire batch under the write lock.
    private func move(_ projectIDs: Set<UUID>, to groupID: UUID?, in groups: inout ProjectGroups) throws {
        let currentIDs = try projectService.loadProjects().map(\.id)
        guard projectIDs.isSubset(of: currentIDs),
              groupID == nil || groups.groups.contains(where: { $0.id == groupID }) else {
            throw StaleGroupMove()
        }
        for id in projectIDs { groups.move(id, to: groupID) }
    }

    private struct StaleGroupMove: LocalizedError {
        var errorDescription: String? {
            String(localized: "A selected project or the destination group no longer exists. No projects were moved.")
        }
    }

    @discardableResult
    func editGroups(_ change: (inout ProjectGroups) throws -> Void) -> Bool {
        do {
            projectGroups = try paths.withWriteLock {
                let original = try ProjectGroups.load(from: paths.groupsFile)
                var updated = original
                try change(&updated)
                if updated != original { try updated.save(to: paths.groupsFile) }
                return updated
            }
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func clearError() {
        errorMessage = nil
    }

    private func subscribeStates(initial: [UUID: RuntimeState]) {
        guard stateTask == nil else { return }
        states = initial
        stateTask = Task { [weak self, runtimeService] in
            for await snapshot in await runtimeService.stateUpdates() {
                guard let self, !Task.isCancelled else { break }
                if states != snapshot {
                    states = snapshot
                }
            }
        }
    }

    private func startProjectFileWatch() {
        projectFileWatchTask?.cancel()
        projectFileWatchTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, !Task.isCancelled else { break }
                await refreshFiles()
            }
        }
    }

    private func refreshFiles(initial: Bool = false) async {
        // Record timestamps before reading so a concurrent import is seen on the next poll.
        let groupsDate = modifiedDate(paths.groupsFile)
        if initial || groupsDate != lastGroupsFileDate {
            lastGroupsFileDate = groupsDate
            do {
                let updated = try ProjectGroups.load(from: paths.groupsFile)
                if projectGroups != updated { projectGroups = updated }
            } catch {
                errorMessage = error.localizedDescription
            }
        }

        let projectsDate = modifiedDate(projectsFileURL)
        if initial || projectsDate != lastProjectsFileDate {
            lastProjectsFileDate = projectsDate
            await reload()
        }
    }

    private func modifiedDate(_ url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }
}
