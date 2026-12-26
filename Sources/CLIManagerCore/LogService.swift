import Foundation

public struct LogSnapshot: Sendable {
    public let text: String
    /// UTF-16 position of the end of the log, including text evicted from the front.
    public let endOffset: Int

    public init(text: String, endOffset: Int) {
        self.text = text
        self.endOffset = endOffset
    }
}

private struct LogBuffer {
    private(set) var text = ""
    private var endOffset = 0
    private var newlines = 0

    var snapshot: LogSnapshot { LogSnapshot(text: text, endOffset: endOffset) }

    mutating func append(_ message: String, maxLines: Int, maxBytes: Int) {
        endOffset += message.utf16.count
        text.append(message)
        newlines += message.utf8.reduce(0) { $0 + ($1 == 10 ? 1 : 0) }
        let lines = newlines + (text.utf8.last == 10 ? 0 : 1)
        guard lines > maxLines || text.utf8.count > maxBytes else { return }

        // Evict in batches so the text view can usually append without relaying out its history.
        let byteLimit = text.utf8.count > maxBytes ? maxBytes - maxBytes / 5 : maxBytes
        let lineLimit = lines > maxLines ? maxLines - maxLines / 5 : maxLines
        var tail = text.utf8.suffix(byteLimit)
        if tail.startIndex != text.startIndex {
            tail = tail.drop { $0 & 0xc0 == 0x80 }
        }
        var start = tail.endIndex
        newlines = 0
        let maxNewlines = lineLimit - (tail.last == 10 ? 0 : 1)
        while start != tail.startIndex {
            let previous = tail.index(before: start)
            if tail[previous] == 10 {
                if newlines == maxNewlines { break }
                newlines += 1
            }
            start = previous
        }
        text = String(decoding: tail[start...], as: UTF8.self)
    }
}

public actor LogService {
    private let logsDirectory: URL
    private let fileManager: FileManager
    private let maxBufferedLines: Int
    private let maxBufferedBytes = 1 << 20
    private var buffers: [UUID: LogBuffer] = [:]
    private var subscribers: [UUID: [UUID: AsyncStream<LogSnapshot>.Continuation]] = [:]
    private var pendingSnapshots = Set<UUID>()
    private var rawSubscribers: [UUID: [UUID: AsyncStream<String>.Continuation]] = [:]

    public init(logsDirectory: URL, fileManager: FileManager = .default, maxBufferedLines: Int = 5_000) {
        self.logsDirectory = logsDirectory
        self.fileManager = fileManager
        self.maxBufferedLines = max(1, maxBufferedLines)
    }

    func logSnapshots(projectId: UUID) -> AsyncStream<LogSnapshot> {
        loadIfNeeded(projectId)
        let token = UUID()
        let (stream, continuation) = AsyncStream.makeStream(
            of: LogSnapshot.self, bufferingPolicy: .bufferingNewest(1)
        )
        continuation.onTermination = { [weak self] _ in
            Task { await self?.unsubscribe(projectId, token: token) }
        }
        subscribers[projectId, default: [:]][token] = continuation
        continuation.yield(buffers[projectId, default: LogBuffer()].snapshot)
        return stream
    }

    // Keep the original streaming API for clients that consume each raw chunk.
    func subscribeLogs(projectId: UUID) -> AsyncStream<String> {
        let token = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: String.self)
        continuation.onTermination = { [weak self] _ in
            Task { await self?.unsubscribe(projectId, token: token) }
        }
        rawSubscribers[projectId, default: [:]][token] = continuation
        for line in recent(projectId: projectId) { continuation.yield(line) }
        return stream
    }

    private func unsubscribe(_ projectId: UUID, token: UUID) {
        subscribers[projectId]?[token] = nil
        rawSubscribers[projectId]?[token] = nil
    }

    public func append(projectId: UUID, message: String) {
        guard !message.isEmpty else { return }
        loadIfNeeded(projectId)
        buffers[projectId]?.append(message, maxLines: maxBufferedLines, maxBytes: maxBufferedBytes)
        rawSubscribers[projectId]?.values.forEach { $0.yield(message) }
        if subscribers[projectId]?.isEmpty == false, pendingSnapshots.insert(projectId).inserted {
            Task {
                try? await Task.sleep(for: .milliseconds(150))
                pendingSnapshots.remove(projectId)
                guard let snapshot = buffers[projectId]?.snapshot else { return }
                subscribers[projectId]?.values.forEach { $0.yield(snapshot) }
            }
        }

        do {
            let file = fileURL(projectId)
            if !fileManager.fileExists(atPath: file.path) {
                try fileManager.createDirectory(at: logsDirectory, withIntermediateDirectories: true)
                fileManager.createFile(atPath: file.path, contents: nil)
            }
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(message.utf8))
        } catch {
            // Keep live output available even if writing to disk fails.
        }
    }

    public func recent(projectId: UUID) -> [String] {
        loadIfNeeded(projectId)
        return buffers[projectId]?.text.split(whereSeparator: \.isNewline).map(String.init) ?? []
    }

    public func loadFromDisk(projectIds: [UUID]) async {
        for projectId in projectIds { loadIfNeeded(projectId) }
    }

    nonisolated func fileURL(_ projectId: UUID) -> URL {
        logsDirectory.appendingPathComponent("\(projectId.uuidString).log")
    }

    private func loadIfNeeded(_ projectId: UUID) {
        guard buffers[projectId] == nil else { return }
        buffers[projectId] = LogBuffer()
        guard let file = try? FileHandle(forReadingFrom: fileURL(projectId)) else { return }
        defer { try? file.close() }
        guard let length = try? file.seekToEnd() else { return }
        let offset = length - min(length, UInt64(maxBufferedBytes))
        try? file.seek(toOffset: offset)
        guard let data = try? file.read(upToCount: maxBufferedBytes) else { return }
        let tail = data.drop { $0 & 0xc0 == 0x80 }
        buffers[projectId]?.append(String(decoding: tail, as: UTF8.self),
                                   maxLines: maxBufferedLines, maxBytes: maxBufferedBytes)
    }

    // One sequential reader per pipe. Wait for the actor to consume each chunk before
    // requesting another, so bursts can't build an unbounded queue of tasks or data.
    func capture(_ handle: FileHandle, projectId: UUID) async {
        var bytes = Data()
        while true {
            let chunk: Data = await withCheckedContinuation { continuation in
                handle.readabilityHandler = { source in
                    source.readabilityHandler = nil
                    continuation.resume(returning: source.availableData)
                }
            }
            bytes.append(chunk)
            let pending = chunk.isEmpty ? 0 : Self.incompleteUTF8Length(bytes)
            append(projectId: projectId, message: String(decoding: bytes.dropLast(pending), as: UTF8.self))
            if chunk.isEmpty { return }
            bytes = Data(bytes.suffix(pending))
        }
    }

    // Only a trailing, incomplete scalar belongs to the next read. Replace invalid
    // interior bytes instead of losing the entire chunk.
    private static func incompleteUTF8Length(_ bytes: Data) -> Int {
        guard let start = bytes.suffix(3).lastIndex(where: { $0 & 0xc0 != 0x80 }) else { return 0 }
        let width: Int
        switch bytes[start] {
        case 0xc2...0xdf: width = 2
        case 0xe0...0xef: width = 3
        case 0xf0...0xf4: width = 4
        default: return 0
        }
        let length = bytes.endIndex - start
        return length < width ? length : 0
    }
}
