import AppKit
import CLIManagerCore
import SwiftUI

struct LogPane: View {
    let model: AppViewModel
    let projectID: UUID
    @StateObject private var viewer = LogViewer()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("Logs").font(.headline)
                if viewer.hasPendingOutput {
                    Text("New output").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button { model.revealLog(for: projectID) } label: {
                    Label("Show Log File in Finder", systemImage: "folder")
                        .labelStyle(.iconOnly)
                        .frame(minWidth: 28, minHeight: 28)
                }
                .help("Show the full log file in Finder")
                Button(action: viewer.find) {
                    Label("Find", systemImage: "magnifyingglass")
                        .frame(minHeight: 28)
                }
                .keyboardShortcut("f")
                .help("Find in displayed logs (⌘F)")
                Button(action: viewer.showLatest) {
                    Label("Latest", systemImage: "arrow.down.to.line")
                        .frame(minHeight: 28)
                }
                .help("Jump to the latest output and resume following")
            }
            .disabled(viewer.isEmpty)
            .buttonStyle(.borderless)
            .padding(.vertical, 6)
            .padding(.horizontal, 16)
            Divider()
            LogTextView(viewer: viewer)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay {
                    if viewer.isEmpty {
                        ContentUnavailableView("No Output Yet", systemImage: "text.alignleft")
                            .allowsHitTesting(false)
                    }
                }
        }
        .task {
            for await snapshot in await model.logSnapshots(for: projectID) {
                guard !Task.isCancelled else { break }
                viewer.receive(snapshot)
            }
        }
    }
}

private struct LogTextView: NSViewRepresentable {
    let viewer: LogViewer
    func makeNSView(context: Context) -> NSScrollView { viewer.scrollView }
    func updateNSView(_ nsView: NSScrollView, context: Context) {}
}

final class LogScrollView: NSScrollView {
    var isFollowing: Bool {
        guard let view = documentView as? NSTextView else { return false }
        // TextKit may leave part of the bottom inset outside the visible rect.
        return view.selectedRange().length == 0 && !isFindBarVisible &&
            view.frame.maxY - contentView.bounds.maxY <= view.textContainerInset.height
    }

    override func setFrameSize(_ newSize: NSSize) {
        let follow = isFollowing
        super.setFrameSize(newSize)
        if follow { documentView?.scrollToEndOfDocument(nil) }
    }
}

@MainActor
final class LogViewer: ObservableObject {
    let scrollView = LogScrollView()
    let textView = NSTextView(usingTextLayoutManager: true)
    @Published private(set) var isEmpty = true
    @Published private(set) var hasPendingOutput = false
    private var pending: LogSnapshot?
    private var displayedThrough = 0

    init() {
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        textView.frame = scrollView.contentView.bounds
        textView.autoresizingMask = [.width]
        textView.isVerticallyResizable = true
        textView.textContainer?.widthTracksTextView = true
        scrollView.documentView = textView
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.allowsUndo = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.textContainerInset = NSSize(width: 12, height: 12)
        textView.setAccessibilityLabel(String(localized: "Project logs"))
    }

    func receive(_ snapshot: LogSnapshot) {
        guard snapshot.endOffset > displayedThrough else { return }
        // Leave both text and geometry untouched while the user reads. Only the
        // newest bounded snapshot is needed to catch up, even after the head expires.
        if !isEmpty && (pending != nil || !scrollView.isFollowing) {
            pending = snapshot
            if !hasPendingOutput { hasPendingOutput = true }
        } else {
            display(snapshot)
        }
    }

    func find() {
        textView.window?.makeFirstResponder(textView)
        findAction(.showFindInterface)
    }

    private func findAction(_ action: NSTextFinder.Action) {
        let sender = NSMenuItem()
        sender.tag = action.rawValue
        textView.performTextFinderAction(sender)
    }

    func showLatest() {
        if scrollView.isFindBarVisible { findAction(.hideFindInterface) }
        textView.setSelectedRange(NSRange(location: textView.textStorage?.length ?? 0, length: 0))
        if let pending {
            self.pending = nil
            hasPendingOutput = false
            display(pending)
        } else {
            textView.scrollToEndOfDocument(nil)
        }
    }

    private func display(_ snapshot: LogSnapshot) {
        guard let storage = textView.textStorage else { return }
        let length = snapshot.text.utf16.count
        let added = min(snapshot.endOffset - displayedThrough, length)
        let retained = length - added
        let suffix = String(decoding: snapshot.text.utf16.suffix(added), as: UTF16.self)
        storage.beginEditing()
        if storage.length > retained {
            storage.deleteCharacters(in: NSRange(location: 0, length: storage.length - retained))
        }
        storage.append(Self.formatted(suffix))
        storage.endEditing()
        displayedThrough = snapshot.endOffset
        if isEmpty { isEmpty = false }
        textView.scrollToEndOfDocument(nil)
    }

    private static let markers = try! NSRegularExpression(
        pattern: #"(?m)^\[?(?:\d{4}-\d{2}-\d{2}[ T])?\d{2}:\d{2}:\d{2}(?:[.,]\d+)?Z?\]?|\b(?:ERROR|FATAL|WARN(?:ING)?|INFO|DEBUG|TRACE)\b"#
    )

    private static func formatted(_ text: String) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 3
        let font = NSFont.monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        let output = NSMutableAttributedString(string: text, attributes: [
            .font: font, .foregroundColor: NSColor.textColor, .paragraphStyle: style
        ])
        let source = text as NSString
        markers.enumerateMatches(in: text, range: NSRange(location: 0, length: output.length)) { match, _, _ in
            guard let range = match?.range else { return }
            let color: NSColor = switch source.substring(with: range) {
            case "ERROR", "FATAL": .systemRed
            case "WARN", "WARNING": .systemOrange
            case "INFO": .systemBlue
            default: .secondaryLabelColor
            }
            output.addAttribute(.foregroundColor, value: color, range: range)
        }
        return output
    }
}
