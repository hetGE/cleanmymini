import SwiftUI
import AppKit
import CleanCore

/// The log body: a read-only, selectable NSTextView in a vertical scroll view; long lines wrap.
///
/// Lines are appended to the text storage incrementally (and the oldest removed when the log
/// drops them), so a 5 000-line log that grows quickly costs only the new lines per update.
/// While `following` is true the view keeps the end of the log in view. A scroll by the user is
/// reported through `onScroll(atBottom:)`.
struct LogTextView: NSViewRepresentable {
    let log: CleanerLog?
    let following: Bool
    /// Changes when "Jump to latest" is clicked.
    let jumpToken: Int
    let onScroll: (Bool) -> Void

    static let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = NSTextView(usingTextLayoutManager: false)
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.allowsUndo = false
        textView.drawsBackground = true
        textView.backgroundColor = .textBackgroundColor
        textView.textContainerInset = NSSize(width: 6, height: 6)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.layoutManager?.allowsNonContiguousLayout = true
        textView.setAccessibilityLabel("Log")

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = .textBackgroundColor
        scroll.documentView = textView
        scroll.contentView.postsBoundsChangedNotifications = true

        let c = context.coordinator
        c.textView = textView
        c.scrollView = scroll
        c.onScroll = onScroll
        NotificationCenter.default.addObserver(c, selector: #selector(Coordinator.boundsChanged(_:)),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let c = context.coordinator
        c.onScroll = onScroll
        let changed = c.show(log)
        if jumpToken != c.jumpToken {
            c.jumpToken = jumpToken
            c.scrollToEnd()
        } else if following && changed {
            c.scrollToEnd()
        }
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        NotificationCenter.default.removeObserver(coordinator)
    }

    @MainActor
    final class Coordinator: NSObject {
        weak var textView: NSTextView?
        weak var scrollView: NSScrollView?
        var onScroll: ((Bool) -> Void)?
        var jumpToken = 0

        private var key: String?
        private var shownLines = 0
        private var shownDropped = 0
        private var headerLength = 0
        private var scrollingProgrammatically = false
        private var lastReportedAtBottom = true

        private var lineAttributes: [NSAttributedString.Key: Any] {
            [.font: LogTextView.font, .foregroundColor: NSColor.textColor]
        }
        private var headerAttributes: [NSAttributedString.Key: Any] {
            [.font: LogTextView.font, .foregroundColor: NSColor.secondaryLabelColor]
        }

        /// Brings the text in line with `log`. Returns true when anything changed.
        @discardableResult
        func show(_ log: CleanerLog?) -> Bool {
            guard let storage = textView?.textStorage else { return false }
            let newKey = log.map { "\($0.cleaner.rawValue)|\($0.runID.uuidString)" }
            guard let log else {
                if key != nil || storage.length > 0 { reset(storage, with: nil); return true }
                return false
            }
            if newKey != key { reset(storage, with: log); key = newKey; return true }

            let newlyDropped = log.droppedLines - shownDropped
            let appended = (log.droppedLines + log.lines.count) - (shownDropped + shownLines)
            if newlyDropped < 0 || appended < 0 || newlyDropped > shownLines || appended > log.lines.count {
                reset(storage, with: log)
                return true
            }
            if newlyDropped == 0 && appended == 0 { return false }

            storage.beginEditing()
            if newlyDropped > 0 {
                // Remove the oldest lines, then rewrite the "earlier lines not kept" header.
                let text = storage.mutableString
                var end = headerLength
                for _ in 0..<newlyDropped {
                    let r = text.range(of: "\n", options: [], range: NSRange(location: end, length: text.length - end))
                    end = r.location == NSNotFound ? text.length : r.location + 1
                }
                storage.deleteCharacters(in: NSRange(location: headerLength, length: end - headerLength))
                let header = Self.header(log.droppedLines)
                storage.replaceCharacters(in: NSRange(location: 0, length: headerLength),
                                          with: NSAttributedString(string: header, attributes: headerAttributes))
                headerLength = (header as NSString).length
            }
            if appended > 0 {
                let text = log.lines.suffix(appended).map { $0 + "\n" }.joined()
                storage.append(NSAttributedString(string: text, attributes: lineAttributes))
            }
            storage.endEditing()
            shownDropped = log.droppedLines
            shownLines = log.lines.count
            return true
        }

        private func reset(_ storage: NSTextStorage, with log: CleanerLog?) {
            let out = NSMutableAttributedString()
            headerLength = 0
            if let log {
                let header = Self.header(log.droppedLines)
                if !header.isEmpty {
                    out.append(NSAttributedString(string: header, attributes: headerAttributes))
                    headerLength = (header as NSString).length
                }
                out.append(NSAttributedString(string: log.lines.map { $0 + "\n" }.joined(), attributes: lineAttributes))
                shownDropped = log.droppedLines
                shownLines = log.lines.count
            } else {
                shownDropped = 0
                shownLines = 0
                key = nil
            }
            storage.setAttributedString(out)
        }

        static func header(_ dropped: Int) -> String {
            Texts.droppedLinesLine(dropped).map { $0 + "\n" } ?? ""
        }

        func scrollToEnd() {
            guard let textView, let scroll = scrollView, let storage = textView.textStorage else { return }
            scrollingProgrammatically = true
            textView.layoutManager?.ensureLayout(forCharacterRange: NSRange(location: max(0, storage.length - 1), length: storage.length > 0 ? 1 : 0))
            let docHeight = textView.frame.height
            let visible = scroll.contentView.bounds.height
            scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, docHeight - visible)))
            scroll.reflectScrolledClipView(scroll.contentView)
            scrollingProgrammatically = false
            report(atBottom: true)
        }

        var isAtBottom: Bool {
            guard let scroll = scrollView, let doc = scroll.documentView else { return true }
            let visible = scroll.contentView.documentVisibleRect
            return visible.maxY >= doc.frame.height - 12
        }

        @objc func boundsChanged(_ note: Notification) {
            guard !scrollingProgrammatically else { return }
            report(atBottom: isAtBottom)
        }

        private func report(atBottom: Bool) {
            guard atBottom != lastReportedAtBottom else { return }
            lastReportedAtBottom = atBottom
            let callback = onScroll
            // Not during SwiftUI's view update.
            DispatchQueue.main.async { callback?(atBottom) }
        }
    }
}

/// The log body drawn with SwiftUI Text, used only for snapshots (ImageRenderer cannot draw
/// AppKit views). Shows the last lines, as the live view does when it follows the end.
struct LogLinesSnapshot: View {
    let log: CleanerLog?
    var maxLines = 40

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Spacer(minLength: 0)
            if let log {
                if let first = Texts.droppedLinesLine(log.droppedLines), log.lines.count <= maxLines {
                    Text(first).foregroundStyle(.secondary)
                }
                ForEach(Array(log.lines.suffix(maxLines).enumerated()), id: \.offset) { _, line in
                    Text(line.isEmpty ? " " : line)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(Font(LogTextView.font))
        .padding(6)
        .frame(minHeight: 0, maxHeight: .infinity, alignment: .bottomLeading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        .background(Color(nsColor: .textBackgroundColor))
    }
}
