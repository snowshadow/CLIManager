import AppKit
import CLIManagerCore
import Testing
@testable import CLIManagerApp

@MainActor
@Suite("Log viewer")
struct LogViewerTests {
    private func makeViewer() -> LogViewer {
        _ = NSApplication.shared
        let viewer = LogViewer()
        viewer.scrollView.setFrameSize(NSSize(width: 540, height: 320))
        return viewer
    }

    @Test("Cross-line copy stays on the same text even after the entire selection expires upstream")
    func copyAfterEviction() throws {
        let viewer = makeViewer()
        let original = "INFO first\nERROR 例🙂\n  at worker()\nlast"
        var offset = original.utf16.count
        viewer.receive(LogSnapshot(text: original, endOffset: offset))
        let selected = "first\nERROR 例🙂\n  at worker()"
        let range = (original as NSString).range(of: selected)
        viewer.textView.setSelectedRange(range)

        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        func copySelection() throws -> String {
            try #require(viewer.textView.writeSelection(to: board, types: viewer.textView.writablePasteboardTypes))
            return try #require(board.string(forType: .string))
        }
        #expect(try copySelection() == selected)
        var latest = ""
        for batch in 1...5 {
            latest = String(repeating: "line \(batch)\n", count: 4_000)
            offset += latest.utf16.count
            viewer.receive(LogSnapshot(text: latest, endOffset: offset))
        }
        #expect(viewer.hasPendingOutput)
        #expect(viewer.textView.selectedRange() == range)
        #expect(try copySelection() == selected)
        viewer.showLatest()
        #expect(!viewer.hasPendingOutput)
        #expect(viewer.textView.selectedRange().length == 0)
        #expect(viewer.textView.string == latest)
    }

    @Test("Partial eviction and incremental appends respect UTF-16 boundaries")
    func rollingTail() {
        let viewer = makeViewer()
        let prefix = "gone 🙂\n"
        let retained = "保留\n\npart"
        let new = "ial🙂\r\n"
        let original = prefix + retained
        viewer.receive(LogSnapshot(text: original, endOffset: original.utf16.count))
        viewer.receive(LogSnapshot(text: retained + new, endOffset: (original + new).utf16.count))
        #expect(viewer.textView.string == retained + new)
        #expect(!viewer.isEmpty)
        #expect(!viewer.hasPendingOutput)
    }

    @Test("Scrolling up pauses the view, resizing at the bottom keeps following")
    func readHistory() {
        let viewer = makeViewer()
        let scroll = viewer.scrollView
        var text = String(repeating: "09:00:01  INFO  first message\n", count: 250)
        viewer.receive(LogSnapshot(text: text, endOffset: text.utf16.count))
        scroll.setFrameSize(NSSize(width: 480, height: 200))
        text += "after resize\n"
        viewer.receive(LogSnapshot(text: text, endOffset: text.utf16.count))
        #expect(viewer.textView.string.hasSuffix("after resize\n"))
        #expect(scroll.isFollowing)
        viewer.textView.scrollRangeToVisible(NSRange(location: 0, length: 1))
        let origin = scroll.contentView.bounds.origin
        let next = text + "latest\n"
        viewer.receive(LogSnapshot(text: next, endOffset: next.utf16.count))
        #expect(viewer.hasPendingOutput)
        #expect(scroll.contentView.bounds.origin == origin)
        #expect(viewer.textView.string == text)
        viewer.showLatest()
        #expect(scroll.isFollowing)
        #expect(viewer.textView.string == next)
    }
}
