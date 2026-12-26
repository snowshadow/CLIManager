import CLIManagerCore
import Foundation
import Testing
@testable import CLIManagerApp

@MainActor
@Suite("Move projects between groups")
struct ProjectBatchMoveTests {
    private let paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    private let api = Project(name: "API", path: "/work/app", startCommand: "serve")
    private let jobs = Project(name: "Jobs", path: "/work/app", startCommand: "worker")
    private let web = Project(name: "Web", path: "/work/site", startCommand: "npm start")
    private var selection: Set<UUID> { [api.id, jobs.id] }

    private func makeModel() throws -> AppViewModel {
        let repo = JSONProjectRepository(fileURL: paths.projectsFile)
        try repo.saveProjects([api, jobs, web])
        let runtime = RuntimeService(stateStore: JSONRuntimeStateStore(fileURL: paths.runtimeStateFile),
                                     logService: LogService(logsDirectory: paths.logsDirectory))
        let model = AppViewModel(projectService: ProjectService(repository: repo), runtimeService: runtime,
                                 projectsFileURL: paths.projectsFile)
        model.projects = try repo.loadProjects()
        model.select(projectID: api.id)
        return model
    }

    @Test("Moving a mixed selection preserves concurrent edits, other projects and the displayed log")
    func moveSelection() throws {
        let model = try makeModel()
        #expect(model.createGroup(name: "Services", moving: [api.id]))
        #expect(model.createGroup(name: "Target", moving: []))
        let target = try #require(model.projectGroups.groups.last?.id)
        var fromCLI = try ProjectGroups.load(from: paths.groupsFile)
        try fromCLI.rename(target, to: "Renamed")
        fromCLI.move(web.id, to: target)
        try fromCLI.save(to: paths.groupsFile)

        #expect(model.move(selection, to: target))
        let saved = try ProjectGroups.load(from: paths.groupsFile)
        #expect(saved == model.projectGroups)
        #expect(saved.groups.first?.projectIDs.isEmpty == true)
        #expect(saved.groups.last?.name == "Renamed")
        #expect(saved.groups.last?.projectIDs == selection.union([web.id]))
        #expect(model.selectedProjectID == api.id)

        let stamp = Date(timeIntervalSince1970: 1_600_000_000)
        try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: paths.groupsFile.path)
        #expect(model.move(selection, to: target))
        #expect(try paths.groupsFile.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate == stamp)
        #expect(model.move(selection, to: nil))
        #expect(try ProjectGroups.load(from: paths.groupsFile).groups.last?.projectIDs == [web.id])
    }

    @Test("A project removed during a drag prevents both partial moves and orphaned new groups")
    func missingProject() throws {
        let model = try makeModel()
        #expect(model.createGroup(name: "Source", moving: [api.id]))
        let original = model.projectGroups
        let source = try #require(original.groups.first?.id)
        try JSONProjectRepository(fileURL: paths.projectsFile).saveProjects([jobs, web])
        #expect(!model.move(selection, to: source))
        #expect(model.errorMessage != nil)
        #expect(!model.createGroup(name: "New", moving: selection))
        #expect(model.projectGroups == original)
        #expect(try ProjectGroups.load(from: paths.groupsFile) == original)
        model.move(api.id, to: nil)
        #expect(model.projectGroups.groupID(for: api.id) == nil)
    }

    @Test("A deleted target cannot be replaced by a different group with the same name")
    func missingGroup() throws {
        let model = try makeModel()
        #expect(model.createGroup(name: "Source", moving: selection))
        #expect(model.createGroup(name: "Target", moving: []))
        let target = try #require(model.projectGroups.groups.last?.id)
        var fromCLI = try ProjectGroups.load(from: paths.groupsFile)
        fromCLI.remove(target)
        try fromCLI.create(name: "Target")
        try fromCLI.save(to: paths.groupsFile)
        #expect(!model.move(selection, to: target))
        #expect(model.errorMessage != nil)
        #expect(try ProjectGroups.load(from: paths.groupsFile) == fromCLI)
    }
}
