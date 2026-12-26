import Foundation
import Darwin

@preconcurrency public protocol RuntimeManaging {
    func start(project: Project) async throws
    func stop(projectId: UUID) async throws
    func state(projectId: UUID) async -> RuntimeState
    func snapshotStates() async -> [UUID: RuntimeState]
    func subscribeLogs(projectId: UUID) async -> AsyncStream<String>
    func detectExternalProcesses(projects: [Project]) async -> Bool
}

public enum RuntimeError: LocalizedError {
    case alreadyRunning
    case notRunning
    case externalProcessChanged
    case failedToStart(String)

    public var errorDescription: String? {
        switch self {
        case .alreadyRunning:
            return "Project is already running."
        case .notRunning:
            return "Project is not running."
        case .externalProcessChanged:
            return "The external process could no longer be verified. No process was stopped."
        case .failedToStart(let message):
            return "Failed to start process: \(message)"
        }
    }
}

public actor RuntimeService: RuntimeManaging {
    private let stateStore: RuntimeStateStore
    private let logs: LogService

    private var states: [UUID: RuntimeState] {
        didSet {
            guard states != oldValue else { return }
            for subscriber in stateSubscribers.values {
                subscriber.yield(states)
            }
        }
    }
    private var stateSubscribers: [UUID: AsyncStream<[UUID: RuntimeState]>.Continuation] = [:]
    private var processes: [UUID: Process] = [:]
    private var expectedStops: Set<UUID> = []
    private var pollTask: Task<Void, Never>?

    // External process detection backoff
    private var externalScanInterval: TimeInterval = 8
    private var lastExternalScanTime: Date = .distantPast
    private var consecutiveNoFindings: Int = 0

    public init(stateStore: RuntimeStateStore, logService: LogService) {
        self.stateStore = stateStore
        self.logs = logService
        self.states = (try? stateStore.loadStates()) ?? [:]
    }

    deinit {
        pollTask?.cancel()
    }

    public func start(project: Project) async throws {
        let current = states[project.id] ?? RuntimeState(projectId: project.id)
        if current.status == .running || current.status == .starting {
            throw RuntimeError.alreadyRunning
        }

        try await setState(RuntimeState(projectId: project.id, status: .starting, startedAt: Date()))

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", project.startCommand]
        process.currentDirectoryURL = URL(fileURLWithPath: project.path, isDirectory: true)

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        process.terminationHandler = { [weak self] proc in
            Task {
                await self?.handleTermination(projectId: project.id, exitCode: proc.terminationStatus)
            }
        }

        do {
            try process.run()
        } catch {
            try await setState(RuntimeState(projectId: project.id, status: .failed, pid: nil, startedAt: Date(), exitCode: nil, lastError: error.localizedDescription))
            throw RuntimeError.failedToStart(error.localizedDescription)
        }

        processes[project.id] = process
        // Read through EOF, including output still in the pipes after the process exits.
        for pipe in [stdout, stderr] {
            Task { [logs] in await logs.capture(pipe.fileHandleForReading, projectId: project.id) }
        }
        try await setState(RuntimeState(projectId: project.id, status: .running, pid: process.processIdentifier, startedAt: Date(), exitCode: nil, lastError: nil, ownedByCLIManager: true))
    }

    public func stop(projectId: UUID) async throws {
        guard let state = states[projectId], state.status == .running || state.status == .starting else {
            throw RuntimeError.notRunning
        }
        guard let pid = state.pid else {
            try await setState(RuntimeState(projectId: projectId, status: .stopped))
            return
        }

        // The project, the set of candidates or the PID itself may have changed since the scan.
        if state.startedExternally {
            let match = ExternalProcess.find(for: storedProjects(), excluding: [])[projectId]
            guard let match, match.pid == pid, match.startedAt == state.startedAt else {
                try await setState(RuntimeState(projectId: projectId))
                resetExternalScanInterval()
                throw RuntimeError.externalProcessChanged
            }
        }
        if processes[projectId] != nil { expectedStops.insert(projectId) }
        try ProcessTreeKiller.terminateTree(rootPID: pid, graceSeconds: 3)
        try await setState(RuntimeState(projectId: projectId, status: .stopped, pid: nil, startedAt: state.startedAt, exitCode: nil, lastError: nil))
        processes.removeValue(forKey: projectId)
    }

    public func state(projectId: UUID) async -> RuntimeState {
        states[projectId] ?? RuntimeState(projectId: projectId)
    }

    public func snapshotStates() async -> [UUID: RuntimeState] {
        states
    }

    public func stateUpdates() -> AsyncStream<[UUID: RuntimeState]> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(
            of: [UUID: RuntimeState].self, bufferingPolicy: .bufferingNewest(1)
        )
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeStateSubscriber(id) }
        }
        stateSubscribers[id] = continuation
        continuation.yield(states)
        return stream
    }

    private func removeStateSubscriber(_ id: UUID) {
        stateSubscribers.removeValue(forKey: id)
    }

    public func startMonitoring() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(2))
                } catch { return }
                guard let self else { return }
                await self.poll()
            }
        }
    }

    public func resetExternalScanInterval() {
        externalScanInterval = 8
        lastExternalScanTime = .distantPast
        consecutiveNoFindings = 0
    }

    public func detectExternalProcesses(projects: [Project]) async -> Bool {
        let found = scanForExternalProcesses(projects: projects)
        refreshListeningPorts()
        return found
    }

    private func scanForExternalProcesses(projects: [Project]) -> Bool {
        let eligible = projects.filter { project in
            guard let current = states[project.id] else { return true }
            return current.status == .stopped || current.status == .failed || current.startedExternally
        }
        let scanning = Set(eligible.map(\.id))
        let reserved = Set(states.values.compactMap { scanning.contains($0.projectId) ? nil : $0.pid })
        let matches = ExternalProcess.find(for: eligible, excluding: reserved)
        var updated = states
        var found = false
        for project in eligible {
            if let match = matches[project.id] {
                // Keep the live ports of an unchanged external process between scans.
                if let previous = states[project.id], previous.startedExternally,
                   previous.pid == match.pid, previous.startedAt == match.startedAt { continue }
                updated[project.id] = RuntimeState(projectId: project.id, status: .running, pid: match.pid,
                                                   startedAt: match.startedAt, startedExternally: true)
                found = true
            } else if states[project.id]?.startedExternally == true {
                updated[project.id] = RuntimeState(projectId: project.id)
            }
        }
        if updated != states {
            states = updated
            try? stateStore.saveStates(states)
        }
        return found
    }

    public func subscribeLogs(projectId: UUID) async -> AsyncStream<String> {
        await logs.subscribeLogs(projectId: projectId)
    }

    /// A bounded view of this project's output, starting with its saved history.
    public func logSnapshots(projectId: UUID) async -> AsyncStream<LogSnapshot> {
        await logs.logSnapshots(projectId: projectId)
    }

    public nonisolated func logFileURL(projectId: UUID) -> URL {
        logs.fileURL(projectId)
    }

    public func reconcilePersistedStates() async {
        // Older versions treated a path anywhere in the command line as a match.
        // Re-discover external processes from the current project definitions.
        let hadExternal = states.values.contains { $0.startedExternally }
        for (projectId, state) in states where state.startedExternally || (state.pid != nil && !isCurrentProcess(state)) {
            states[projectId] = RuntimeState(projectId: projectId, status: .stopped, startedAt: state.startedAt,
                                             exitCode: state.exitCode, lastError: state.lastError)
        }
        if hadExternal { _ = scanForExternalProcesses(projects: storedProjects()) }
        refreshListeningPorts()
        try? stateStore.saveStates(states)
    }

    /// Restore logs from disk into the ring buffer so log view has history after restart.
    public func restoreLogsFromDisk(for projectIds: [UUID]) async {
        await logs.loadFromDisk(projectIds: projectIds)
    }

    private func storedProjects() -> [Project] {
        guard let store = stateStore as? JSONRuntimeStateStore else { return [] }
        let paths = AppPaths(root: store.fileURL.deletingLastPathComponent())
        return (try? JSONProjectRepository(fileURL: paths.projectsFile).loadProjects()) ?? []
    }

    private func poll() {
        refreshRunningStates()
        // Servers can bind or release a port long after the process starts.
        defer { refreshListeningPorts() }
        let now = Date()
        guard now.timeIntervalSince(lastExternalScanTime) >= externalScanInterval else { return }
        let projects = storedProjects()
        guard !projects.isEmpty else { return }
        lastExternalScanTime = now
        if scanForExternalProcesses(projects: projects) {
            externalScanInterval = 8
            consecutiveNoFindings = 0
        } else {
            consecutiveNoFindings += 1
            externalScanInterval = min(8 * pow(2.0, Double(consecutiveNoFindings)), 120)
        }
    }

    private func refreshListeningPorts() {
        var updated = states
        for (id, state) in states where state.status == .running {
            guard let pid = state.pid else { continue }
            let ports = ListeningPorts.scan(rootPID: pid)
            if ports != state.listeningPorts { updated[id]?.listeningPorts = ports }
        }
        if updated != states { states = updated }
    }

    private func isCurrentProcess(_ state: RuntimeState) -> Bool {
        guard let pid = state.pid, pid > 1 else { return false }
        if state.startedExternally {
            guard let startedAt = state.startedAt else { return false }
            return ExternalProcess.startTime(pid: pid) == startedAt
        }
        // Managed launches record the time just after run(). A newer PID owner
        // must not donate its listeners to a project restored from disk.
        if let startedAt = state.startedAt, let actual = ExternalProcess.startTime(pid: pid) {
            return actual <= startedAt
        }
        return kill(pid, 0) == 0
    }

    private func refreshRunningStates() {
        var changed = false
        for (projectId, state) in states where state.status == .running || state.status == .starting {
            if state.pid != nil && !isCurrentProcess(state) {
                states[projectId] = RuntimeState(projectId: projectId, status: .stopped, pid: nil, startedAt: state.startedAt, exitCode: state.exitCode, lastError: state.lastError)
                processes.removeValue(forKey: projectId)
                changed = true
            }
        }
        if changed {
            // A known process died — reset backoff in case it gets restarted externally
            resetExternalScanInterval()
            try? stateStore.saveStates(states)
        }
    }

    private func handleTermination(projectId: UUID, exitCode: Int32) async {
        let prior = states[projectId] ?? RuntimeState(projectId: projectId)
        let isExpectedStop = expectedStops.remove(projectId) != nil
        let status: RuntimeStatus = (exitCode == 0 || isExpectedStop) ? .stopped : .failed
        let errorMessage: String? = status == .failed ? "Process exited with code \(exitCode)" : nil
        states[projectId] = RuntimeState(projectId: projectId, status: status, pid: nil, startedAt: prior.startedAt, exitCode: exitCode, lastError: errorMessage)
        try? stateStore.saveStates(states)
        processes.removeValue(forKey: projectId)
        // Reset backoff — process may be restarted externally
        resetExternalScanInterval()
    }

    private func setState(_ state: RuntimeState) async throws {
        states[state.projectId] = state
        try stateStore.saveStates(states)
    }
}

public enum ProcessTreeKiller {
    public static func terminateTree(rootPID: Int32, graceSeconds: UInt64) throws {
        let pids = try processTree(rootPID: rootPID)
        for pid in pids {
            _ = kill(pid, SIGTERM)
        }

        usleep(useconds_t(graceSeconds * 1_000_000))

        for pid in pids where kill(pid, 0) == 0 {
            _ = kill(pid, SIGKILL)
        }
    }

    private static func processTree(rootPID: Int32) throws -> [Int32] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-axo", "pid=,ppid="]

        let output = Pipe()
        process.standardOutput = output
        process.standardError = Pipe()
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard let raw = String(data: data, encoding: .utf8) else {
            return [rootPID]
        }

        var children: [Int32: [Int32]] = [:]
        for line in raw.split(separator: "\n") {
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard parts.count == 2,
                  let pid = Int32(parts[0]),
                  let ppid = Int32(parts[1]) else { continue }
            children[ppid, default: []].append(pid)
        }

        var collected: [Int32] = []
        var queue: [Int32] = [rootPID]
        while let next = queue.first {
            queue.removeFirst()
            collected.append(next)
            queue.append(contentsOf: children[next] ?? [])
        }
        return collected.reversed()
    }
}
