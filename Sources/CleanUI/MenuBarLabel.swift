import SwiftUI
import AppKit
import CleanCore

extension DiskLevel {
    /// Semantic colour for gauges and headers.
    var color: Color {
        switch self {
        case .unknown: .secondary
        case .normal: .accentColor
        case .warning: .orange
        case .critical: .red
        }
    }

    /// Colour for the menu bar glyph; nil means "leave it a template image".
    var menuBarTint: NSColor? {
        switch self {
        case .unknown, .normal: nil
        case .warning: .systemOrange
        case .critical: .systemRed
        }
    }
}

/// Which SF Symbol the menu bar shows.
public enum MenuBarGlyph {
    public static func symbolName(phase: Phase, level: DiskLevel) -> String {
        if case .cleaning = phase { return "arrow.triangle.2.circlepath" }
        switch level {
        case .critical: return "exclamationmark.triangle.fill"
        case .warning: return "internaldrive.fill"
        default: return "internaldrive"
        }
    }
}

/// The menu bar item: glyph + free space. Used for snapshots; the live item is drawn by `MenuBarController`.
///
/// Menu bar labels are drawn as template images, which throws away SwiftUI colours. To make
/// the warning and critical states visible, the glyph is built as an `NSImage` with a palette
/// symbol configuration and `isTemplate = false`, so AppKit draws it in orange / red.
/// The critical state also switches to a different symbol, so it is distinguishable even
/// if the tint were ever dropped. The text stays template-coloured (AppKit ignores text colour).
struct MenuBarLabel: View {
    let state: AppState

    /// What the item shows; `MenuBarController` draws the same thing in the real status item.
    struct Content: Equatable {
        let symbolName: String
        let tint: NSColor?
        let title: String
        var accessibilityLabel: String { "\(title) free" }

        @MainActor init(state: AppState) {
            let level = DiskLevel.of(state.disk, settings: state.settings)
            symbolName = MenuBarGlyph.symbolName(phase: state.phase, level: level)
            tint = level.menuBarTint
            title = Format.menuBar(state.disk)
        }
    }

    var body: some View {
        let content = Content(state: state)
        HStack(spacing: 4) {
            Image(nsImage: Self.glyph(content.symbolName, tint: content.tint))
            Text(content.title).monospacedDigit().fixedSize()
        }
        .accessibilityLabel(content.accessibilityLabel)
    }

    static func glyph(_ name: String, tint: NSColor?) -> NSImage {
        let base = NSImage(systemSymbolName: name, accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "internaldrive", accessibilityDescription: nil)
            ?? NSImage()
        guard let tint else {
            base.isTemplate = true
            return base
        }
        let config = NSImage.SymbolConfiguration(paletteColors: [tint])
        let image = base.withSymbolConfiguration(config) ?? base
        image.isTemplate = false
        return image
    }
}
