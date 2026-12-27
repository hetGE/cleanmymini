import AppKit

/// Measures the scroll views inside a window: how tall their content is against the room they
/// have. Used by the layout tests and the dry-run `--settings-check` to prove no pane scrolls.
@MainActor
public enum SettingsLayoutProbe {
    public struct Measurement: CustomStringConvertible {
        public var frame: NSRect           // in window coordinates
        public var contentHeight: CGFloat
        public var visibleHeight: CGFloat
        public var overflow: CGFloat { contentHeight - visibleHeight }
        public var fits: Bool { overflow <= 0.5 }
        public var description: String {
            "x \(Int(frame.minX)) w \(Int(frame.width)): content \(Int(contentHeight.rounded())) of \(Int(visibleHeight.rounded()))\(fits ? "" : " OVERFLOW \(Int(overflow.rounded()))")"
        }
    }

    /// Every visible NSScrollView under `view` with a document view.
    public static func measure(_ view: NSView) -> [Measurement] {
        var out: [Measurement] = []
        func walk(_ v: NSView) {
            if let scroll = v as? NSScrollView, !scroll.isHiddenOrHasHiddenAncestor, let doc = scroll.documentView {
                let insets = scroll.contentInsets
                let visible = scroll.contentView.bounds.height - insets.top - insets.bottom
                let content = (doc as? NSTableView).map { t in
                    t.numberOfRows > 0 ? t.rect(ofRow: t.numberOfRows - 1).maxY : 0
                } ?? doc.frame.height
                out.append(Measurement(frame: scroll.convert(scroll.bounds, to: nil),
                                       contentHeight: content, visibleHeight: visible))
                return
            }
            v.subviews.forEach(walk)
        }
        walk(view)
        return out
    }
}
