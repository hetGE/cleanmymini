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
}

/// The menu bar item: the Mac icon + free space. Used for snapshots; the live item is drawn by
/// `MenuBarController`, which animates the icon with `MiniIconAnimator`. This view shows the still
/// picture for the state (`MiniIconAnimator.still`).
struct MenuBarLabel: View {
    let state: AppState
    var device: MacKind = .mini

    /// What the item shows; `MenuBarController` draws the same thing in the real status item.
    struct Content: Equatable {
        let icon: MiniIconAnimator.Inputs
        let title: String
        /// A question is waiting for an answer (0.9: VoiceOver says so on the menu bar item).
        var asking = false

        /// "4.2 GB free", "4.2 GB free, cleaning", "4.2 GB free, waiting for your answer",
        /// "4.2 GB free, low on space", "4.2 GB free, last clean failed".
        var accessibilityLabel: String {
            if icon.cleaning { return "\(title) free, cleaning" }
            if asking { return "\(title) free, waiting for your answer" }
            if icon.lastRun?.failed == true { return "\(title) free, last clean failed" }
            if icon.level == .critical { return "\(title) free, low on space" }
            return "\(title) free"
        }

        @MainActor init(state: AppState) {
            icon = MiniIconAnimator.Inputs(state: state)
            title = Format.menuBar(state.disk)
            if case .asking = state.phase { asking = true }
        }

        init(icon: MiniIconAnimator.Inputs, title: String, asking: Bool = false) {
            self.icon = icon
            self.title = title
            self.asking = asking
        }
    }

    /// The status item's text for VoiceOver, with "Update available" while the marker shows (1.1.1).
    static func accessibilityLabel(_ content: Content, updateMarker: Bool) -> String {
        updateMarker ? "\(content.accessibilityLabel). \(UpdateTexts.markerAccessibility)" : content.accessibilityLabel
    }

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let content = Content(state: state)
        let appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua) ?? NSAppearance.currentDrawing()
        HStack(spacing: 4) {
            Image(nsImage: MiniIconRenderer.image(MiniIconAnimator.still(content.icon), device: device, appearance: appearance,
                                                  updateMarker: state.update.showsMenuBarMarker(now: state.now())))
            Text(content.title).monospacedDigit().fixedSize()
        }
        .accessibilityLabel(Self.accessibilityLabel(content, updateMarker: state.update.showsMenuBarMarker(now: state.now())))
    }
}
