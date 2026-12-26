@testable import CLIManagerCore
import Foundation
import Testing

@Suite("Log capture and replay", .timeLimit(.minutes(1)))
struct LogServiceTests {
    private let id = UUID()
    private let paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    private var file: URL { paths.logsDirectory.appendingPathComponent("\(id).log") }

    private func runtime(_ logs: LogService) -> RuntimeService {
        RuntimeService(stateStore: JSONRuntimeStateStore(fileURL: paths.runtimeStateFile), logService: logs)
    }

    @Test("Initial history, partial lines, blank lines and CRLF survive live updates and relaunch")
    func continuousText() async throws {
        let logs = LogService(logsDirectory: paths.logsDirectory)
        await logs.append(projectId: id, message: "A\n\npart")
        var stream = await runtime(logs).logSnapshots(projectId: id).makeAsyncIterator()
        let initial = try #require(await stream.next())
        #expect(initial.text == "A\n\npart")

        await logs.append(projectId: id, message: "ial\n例🙂\r")
        await logs.append(projectId: UUID(), message: "other project")
        await logs.append(projectId: id, message: "\nD\r\n")
        let expected = "A\n\npartial\n例🙂\r\nD\r\n"
        let live = try #require(await stream.next())
        #expect(live.text == expected)
        #expect(live.endOffset == expected.utf16.count)

        let fresh = LogService(logsDirectory: paths.logsDirectory)
        var reopened = await runtime(fresh).logSnapshots(projectId: id).makeAsyncIterator()
        let reopenedText = try #require(await reopened.next()).text
        #expect(reopenedText == expected)
    }

    @Test("A slow reader gets the newest bounded snapshot with absolute UTF-16 offsets")
    func rollingHistory() async throws {
        let logs = LogService(logsDirectory: paths.logsDirectory)
        let service = runtime(logs)
        var stream = await service.logSnapshots(projectId: id).makeAsyncIterator()
        var slowReader = await service.logSnapshots(projectId: id).makeAsyncIterator()
        let initial = try #require(await stream.next())
        #expect(initial.text.isEmpty && initial.endOffset == 0)
        let text = (0..<10_000).map { "行 \($0)🙂\n" }.joined()
        await logs.append(projectId: id, message: text)
        let snapshot = try #require(await stream.next())
        #expect(snapshot.endOffset == text.utf16.count)
        #expect(snapshot.text.hasPrefix("行 6000🙂\n"))
        #expect(snapshot.text.hasSuffix("行 9999🙂\n"))
        await logs.append(projectId: id, message: "末尾")
        let next = try #require(await stream.next())
        #expect(next.text == snapshot.text + "末尾")
        #expect(next.endOffset == snapshot.endOffset + 2)
        let delayed = try #require(await slowReader.next())
        #expect(delayed.endOffset >= snapshot.endOffset)
    }

    @Test("One very long line stays within the byte limit without cutting UTF-8 scalars")
    func longLine() async throws {
        let logs = LogService(logsDirectory: paths.logsDirectory)
        let text = String(repeating: "🙂", count: 262_144) + "x"
        await logs.append(projectId: id, message: text)
        for service in [logs, LogService(logsDirectory: paths.logsDirectory)] {
            var stream = await runtime(service).logSnapshots(projectId: id).makeAsyncIterator()
            let snapshot = try #require(await stream.next())
            #expect(snapshot.text.utf8.count <= 1_048_576)
            #expect(snapshot.text.hasSuffix("🙂x"))
            #expect(!snapshot.text.contains("\u{fffd}"))
        }
        #expect(try Data(contentsOf: file).count == text.utf8.count)
    }

    @Test("A pipe split inside a UTF-8 scalar preserves adjacent text and flushes the last partial line")
    func splitUTF8() async throws {
        let logs = LogService(logsDirectory: paths.logsDirectory)
        let pipe = Pipe()
        let reader = Task { await logs.capture(pipe.fileHandleForReading, projectId: id) }
        var raw = await runtime(logs).subscribeLogs(projectId: id).makeAsyncIterator()
        let bytes = Data("ok 一\n二\n🙂".utf8)
        try pipe.fileHandleForWriting.write(contentsOf: bytes.prefix(4))
        #expect(await raw.next() == "ok ")
        try pipe.fileHandleForWriting.write(contentsOf: bytes.dropFirst(4).dropLast())
        #expect(await raw.next() == "一\n二\n")
        try pipe.fileHandleForWriting.write(contentsOf: bytes.suffix(1))
        try pipe.fileHandleForWriting.close()
        await reader.value
        #expect(try Data(contentsOf: file) == bytes)
    }

    @Test("A fast process can exit with unread data still in the pipe")
    func fastExit() async throws {
        try FileManager.default.createDirectory(at: paths.root, withIntermediateDirectories: true)
        let service = runtime(LogService(logsDirectory: paths.logsDirectory))
        let project = Project(id: id, name: "Output", path: paths.root.path,
                              startCommand: "/usr/bin/seq 1 20000; printf 'last line'")
        try await service.start(project: project)
        let expected = (1...20_000).map { "\($0)\n" }.joined() + "last line"
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if await service.state(projectId: id).status == .stopped,
               let actual = try? String(contentsOf: file, encoding: .utf8), actual.hasSuffix(expected) { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        Issue.record("Missing or reordered output after process exit")
    }
}
