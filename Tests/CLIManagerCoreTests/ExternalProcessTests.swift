@testable import CLIManagerCore
import Foundation
import Testing

@Suite("External process detection")
struct ExternalProcessTests {
    private let paths: AppPaths

    init() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        paths = AppPaths(root: temp.appendingPathComponent("project", isDirectory: true))
        try FileManager.default.createDirectory(at: paths.root, withIntermediateDirectories: true)
    }

    private func makeRuntime() -> RuntimeService {
        RuntimeService(
            stateStore: JSONRuntimeStateStore(fileURL: paths.runtimeStateFile),
            logService: LogService(logsDirectory: paths.logsDirectory)
        )
    }

    private func launch(_ executable: String = "/bin/sleep", _ arguments: [String] = ["30"]) throws -> Process {
        let process = Process()
        process.currentDirectoryURL = paths.root
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        return process
    }

    @Test("Mentioning a project path in an unrelated command does not claim either project")
    func ignoresPathInArguments() async throws {
        let web = Project(name: "web", path: paths.root.path, startCommand: "npm run dev")
        let worker = Project(name: "worker", path: paths.root.path, startCommand: "npm run worker")
        try JSONProjectRepository(fileURL: paths.projectsFile).saveProjects([web, worker])
        let unrelated = try launch("/usr/bin/tail", ["-f", paths.projectsFile.path])
        defer { unrelated.terminate() }

        let runtime = makeRuntime()
        let found = await runtime.detectExternalProcesses(projects: [web, worker])
        #expect(!found)
        #expect(await runtime.state(projectId: web.id).status == .stopped)
        #expect(await runtime.state(projectId: worker.id).status == .stopped)
        #expect(unrelated.isRunning)
    }

    @Test("Only the matching working directory and full command identify a process")
    func matchesDirectoryAndArguments() async throws {
        let parent = paths.root.deletingLastPathComponent()
        let wrongDirectory = Project(name: "parent", path: parent.path, startCommand: "/bin/sleep 30")
        let wrongArgument = Project(name: "short", path: paths.root.path, startCommand: "/bin/sleep 3")
        let matching = Project(name: "long", path: paths.root.path, startCommand: "/bin/sleep 30")
        let sleeper = try launch()
        defer { sleeper.terminate() }

        let runtime = makeRuntime()
        let found = await runtime.detectExternalProcesses(projects: [wrongDirectory, wrongArgument, matching])
        #expect(found)
        #expect(await runtime.state(projectId: wrongDirectory.id).status == .stopped)
        #expect(await runtime.state(projectId: wrongArgument.id).status == .stopped)
        let state = await runtime.state(projectId: matching.id)
        #expect(state.status == .running)
        #expect(state.pid == sleeper.processIdentifier)
        #expect(state.startedExternally)
        #expect(!state.ownedByCLIManager)
    }

    @Test("Two identical candidates leave the project unclaimed")
    func rejectsAmbiguousCandidates() async throws {
        let file = paths.projectsFile.path
        let project = Project(name: "demo", path: paths.root.path, startCommand: "/usr/bin/tail -f \(file)")
        try JSONProjectRepository(fileURL: paths.projectsFile).saveProjects([project])
        let first = try launch("/usr/bin/tail", ["-f", file])
        defer { if first.isRunning { first.terminate() } }
        let second = try launch("/usr/bin/tail", ["-f", file])
        defer { second.terminate() }

        let runtime = makeRuntime()
        let found = await runtime.detectExternalProcesses(projects: [project])
        #expect(!found)
        let state = await runtime.state(projectId: project.id)
        #expect(state.status == .stopped)
        #expect(state.pid == nil)

        first.terminate()
        first.waitUntilExit()
        _ = await runtime.detectExternalProcesses(projects: [project])
        #expect(await runtime.state(projectId: project.id).pid == second.processIdentifier)
    }

    @Test("One PID cannot be claimed under two different command spellings")
    func rejectsAmbiguousProjects() async throws {
        let absolute = Project(name: "absolute", path: paths.root.path, startCommand: "/bin/sleep 30")
        let bare = Project(name: "bare", path: paths.root.path, startCommand: "sleep 30")
        let sleeper = try launch()
        defer { sleeper.terminate() }

        let runtime = makeRuntime()
        #expect(await runtime.detectExternalProcesses(projects: [bare]))
        #expect(await runtime.state(projectId: bare.id).pid == sleeper.processIdentifier)
        #expect(await !runtime.detectExternalProcesses(projects: [absolute, bare]))
        #expect(await runtime.state(projectId: absolute.id).pid == nil)
        #expect(await runtime.state(projectId: bare.id).pid == nil)
    }

    @Test("npm and pnpm launchers must identify the exact script")
    func packageManagerCommands() {
        let npmTitle = ["npm run dev", "", "", ""]
        #expect(ExternalProcess.matchesCommand("npm run dev", arguments: npmTitle))
        #expect(!ExternalProcess.matchesCommand("npm run worker", arguments: npmTitle))
        #expect(!ExternalProcess.matchesCommand("npm run dev", arguments: ["npm run dev:server", ""]))
        let npm = ["/opt/homebrew/bin/node", "/usr/local/lib/npm/bin/npm-cli.js", "run", "worker"]
        #expect(ExternalProcess.matchesCommand("npm run worker", arguments: npm))
        #expect(!ExternalProcess.matchesCommand("npm run dev", arguments: npm))
        #expect(ExternalProcess.matchesCommand("pnpm dev", arguments: ["/opt/homebrew/bin/pnpm", "dev"]))
        #expect(!ExternalProcess.matchesCommand("pnpm dev", arguments: ["pnpm", "dev", "--debug"]))
    }

    @Test("Stop rechecks the current command before signalling a previously matched external PID")
    func refusesStaleStop() async throws {
        var project = Project(name: "demo", path: paths.root.path, startCommand: "/bin/sleep 30")
        let repository = JSONProjectRepository(fileURL: paths.projectsFile)
        try repository.saveProjects([project])
        let sleeper = try launch()
        defer { if sleeper.isRunning { sleeper.terminate() } }

        let runtime = makeRuntime()
        try #require(await runtime.detectExternalProcesses(projects: [project]))
        project.startCommand = "/bin/sleep 3"
        try repository.saveProjects([project])
        await #expect(throws: RuntimeError.self) {
            try await runtime.stop(projectId: project.id)
        }
        #expect(sleeper.isRunning)
        #expect(await runtime.state(projectId: project.id).pid == nil)
    }

    @Test("A live PID alone cannot restore a stale external match")
    func discardsStaleExternalPID() async throws {
        let project = Project(name: "demo", path: paths.root.path, startCommand: "/bin/sleep 3")
        try JSONProjectRepository(fileURL: paths.projectsFile).saveProjects([project])
        let sleeper = try launch()
        defer { sleeper.terminate() }
        let store = JSONRuntimeStateStore(fileURL: paths.runtimeStateFile)
        let old = RuntimeState(projectId: project.id, status: .running, pid: sleeper.processIdentifier, startedExternally: true)
        try store.saveStates([project.id: old])

        let runtime = makeRuntime()
        await runtime.reconcilePersistedStates()
        let state = await runtime.state(projectId: project.id)
        #expect(state.status == .stopped)
        #expect(state.pid == nil)
        #expect(!state.startedExternally)
        #expect(try store.loadStates()[project.id]?.pid == nil)
        #expect(sleeper.isRunning)
    }

    @Test("An external restart after a failed run is recognized and survives app relaunch")
    func recognizesExternalRestart() async throws {
        let project = Project(name: "demo", path: paths.root.path, startCommand: "/bin/sleep 30")
        try JSONProjectRepository(fileURL: paths.projectsFile).saveProjects([project])
        let store = JSONRuntimeStateStore(fileURL: paths.runtimeStateFile)
        try store.saveStates([project.id: RuntimeState(projectId: project.id, status: .failed, exitCode: 1)])
        let sleeper = try launch()
        defer { sleeper.terminate() }

        let runtime = makeRuntime()
        try #require(await runtime.detectExternalProcesses(projects: [project]))
        let detected = await runtime.state(projectId: project.id)
        #expect(detected.startedExternally && detected.pid == sleeper.processIdentifier)
        let relaunched = makeRuntime()
        await relaunched.reconcilePersistedStates()
        #expect(await relaunched.state(projectId: project.id) == detected)
    }
}
