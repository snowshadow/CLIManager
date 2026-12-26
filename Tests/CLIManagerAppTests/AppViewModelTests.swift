import CLIManagerCore
import Foundation
import Testing
@testable import CLIManagerApp

@MainActor
@Suite("Runtime status in the project list")
struct AppViewModelTests {
    @Test("External group changes refresh without losing selection or the last readable groups")
    func externalGroups() async throws {
        let (model, _, project) = try await makeModel(command: "serve")
        await model.createProject(name: "A", path: project.path, command: "worker")
        model.select(projectID: project.id)
        let file = URL(fileURLWithPath: project.path).appendingPathComponent("groups.json")
        var groups = ProjectGroups()
        let groupID = try groups.create(name: "Tools")
        groups.move(project.id, to: groupID)
        try groups.save(to: file)

        let deadline = ContinuousClock.now + .seconds(5)
        while model.projectGroups != groups && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(model.projectGroups == groups)
        #expect(model.selectedProjectID == project.id)

        try Data("{".utf8).write(to: file, options: .atomic)
        await model.forceExternalScan()
        #expect(model.errorMessage != nil)
        #expect(model.projectGroups == groups)
        model.clearError()
        await model.forceExternalScan()
        #expect(model.errorMessage == nil)

        try groups.rename(groupID, to: "Web")
        try groups.save(to: file)
        await model.forceExternalScan()
        #expect(model.projectGroups == groups)
        try FileManager.default.moveItem(at: file, to: file.appendingPathExtension("backup"))
        await model.forceExternalScan()
        #expect(model.projectGroups.groups.isEmpty)
        #expect(model.selectedProjectID == project.id)
    }

    @Test("The browser button waits for this project's local listener and can reopen the same page")
    func browserButton() async throws {
        let (model, _, saved) = try await makeModel(command: "serve")
        var project = saved
        let page = "http://127.0.0.1:8766/dashboard?tab=queue#active"
        project.network = try ProjectNetwork.parse(ports: "8766", webURL: page)
        var opened: [URL] = []
        func click() { model.openWebPage(for: project) { opened.append($0); return true } }
        click()
        var running = RuntimeState(projectId: project.id, status: .running)
        running.listeningPorts = [8767]
        model.states[project.id] = running
        click()
        #expect(opened.isEmpty)

        let groups = ProjectGroups()
        for query in ["8766", "8767"] {
            #expect(groups.sections(for: [project], search: query, states: model.states).first?.projects == [project])
        }
        running.listeningPorts = [8766, 8767]
        model.states[project.id] = running
        click()
        click()
        #expect(opened.map(\.absoluteString) == [page, page])
        model.openWebPage(for: project) { _ in false }
        #expect(model.errorMessage != nil)

        model.states[project.id] = RuntimeState(projectId: project.id)
        click()
        #expect(opened.count == 2)
        #expect(groups.sections(for: [project], search: "8767", states: model.states).isEmpty)
        #expect(groups.sections(for: [project], search: "8766", states: model.states).count == 1)
    }

    @Test("The list follows a managed process through exit without a manual refresh", arguments: [0, 7])
    func managedExit(exitCode: Int32) async throws {
        let (model, runtime, project) = try await makeModel(command: "/bin/sleep 0.2; exit \(exitCode)")
        await model.start(project: project)
        let running = try await waitFor(.running, of: project, in: model)
        #expect(running.ownedByCLIManager)
        let final = try await waitFor(exitCode == 0 ? .stopped : .failed, of: project, in: model)
        #expect(final.exitCode == exitCode)
        #expect(await runtime.state(projectId: project.id) == final)
    }

    @Test("A background scan and subsequent exit update the list without a manual refresh")
    func externalLifecycle() async throws {
        let (model, _, project) = try await makeModel(command: "/bin/sleep 30")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["30"]
        process.currentDirectoryURL = URL(fileURLWithPath: project.path, isDirectory: true)
        try process.run()
        defer { if process.isRunning { process.terminate() } }

        let running = try await waitFor(.running, of: project, in: model)
        #expect(running.pid == process.processIdentifier)
        #expect(running.startedExternally)
        process.terminate()
        let stopped = try await waitFor(.stopped, of: project, in: model)
        #expect(stopped.pid == nil)
        #expect(!stopped.startedExternally)
    }

    private func makeModel(command: String) async throws -> (AppViewModel, RuntimeService, Project) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let paths = AppPaths(root: root)
        let service = ProjectService(repository: JSONProjectRepository(fileURL: paths.projectsFile))
        let project = try service.addProject(name: "Demo", path: root.path, startCommand: command)
        let runtime = RuntimeService(
            stateStore: JSONRuntimeStateStore(fileURL: paths.runtimeStateFile),
            logService: LogService(logsDirectory: paths.logsDirectory)
        )
        let model = AppViewModel(projectService: service, runtimeService: runtime, projectsFileURL: paths.projectsFile)
        await model.bootstrap()
        return (model, runtime, project)
    }

    private func waitFor(_ status: RuntimeStatus, of project: Project, in model: AppViewModel) async throws -> RuntimeState {
        let deadline = ContinuousClock.now + .seconds(4)
        while model.states[project.id]?.status != status && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let state = try #require(model.states[project.id])
        try #require(state.status == status)
        return state
    }
}
