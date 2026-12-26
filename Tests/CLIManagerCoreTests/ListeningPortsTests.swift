@testable import CLIManagerCore
import Darwin
import Foundation
import Testing

@Suite("TCP listeners")
struct ListeningPortsTests {
    @Test("Invalid and missing PIDs are never scanned", arguments: [-1, 0, 1, Int32.max])
    func invalidPID(_ pid: Int32) {
        #expect(ListeningPorts.scan(rootPID: pid).isEmpty)
    }

    @Test("Only listening sockets count, even when inherited by a child", arguments: ["127.0.0.1", "::1"])
    func inheritedListener(host: String) async throws {
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        hints.ai_flags = AI_NUMERICHOST | AI_NUMERICSERV
        var result: UnsafeMutablePointer<addrinfo>?
        try #require(getaddrinfo(host, "0", &hints, &result) == 0)
        let addresses = try #require(result)
        defer { freeaddrinfo(addresses) }
        let address = addresses.pointee
        let fd = socket(address.ai_family, SOCK_STREAM, 0)
        try #require(fd >= 0)
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var length = address.ai_addrlen
        try #require(bind(fd, address.ai_addr, length) == 0)
        try #require(getsockname(fd, address.ai_addr, &length) == 0)
        var service = [CChar](repeating: 0, count: Int(NI_MAXSERV))
        try #require(getnameinfo(address.ai_addr, length, nil, 0, &service, socklen_t(service.count), NI_NUMERICSERV) == 0)
        let port = Int(atoi(service))
        try #require(port > 0)

        // Let an isolated child hold the same socket twice without needing a server executable.
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        child.standardInput = handle
        child.standardOutput = handle
        try child.run()
        defer { if child.isRunning { child.terminate() } }
        #expect(ListeningPorts.scan(rootPID: child.processIdentifier).isEmpty)

        let paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let store = JSONRuntimeStateStore(fileURL: paths.runtimeStateFile)
        let id = UUID()
        let initial = RuntimeState(projectId: id, status: .running, pid: child.processIdentifier, ownedByCLIManager: true)
        try store.saveStates([id: initial])
        let runtime = RuntimeService(stateStore: JSONRuntimeStateStore(fileURL: paths.runtimeStateFile),
                                     logService: LogService(logsDirectory: paths.logsDirectory))
        await runtime.reconcilePersistedStates()
        #expect(await runtime.state(projectId: id).listeningPorts.isEmpty)

        try #require(listen(fd, 1) == 0)
        try handle.close()
        #expect(ListeningPorts.scan(rootPID: child.processIdentifier) == [port])
        #expect(ListeningPorts.scan(rootPID: getpid()).contains(port))
        _ = await runtime.detectExternalProcesses(projects: [])
        #expect(await runtime.state(projectId: id).listeningPorts == [port])
        try store.saveStates(await runtime.snapshotStates())
        #expect(try store.loadStates()[id] == initial)

        var stale = initial
        stale.startedAt = .distantPast
        try store.saveStates([id: stale])
        let restored = RuntimeService(stateStore: store, logService: LogService(logsDirectory: paths.logsDirectory))
        await restored.reconcilePersistedStates()
        #expect(await restored.state(projectId: id).status == .stopped)
        #expect(await restored.state(projectId: id).listeningPorts.isEmpty)

        child.terminate()
        child.waitUntilExit()
        #expect(ListeningPorts.scan(rootPID: child.processIdentifier).isEmpty)
        await runtime.reconcilePersistedStates()
        #expect(await runtime.state(projectId: id).listeningPorts.isEmpty)
    }
}
