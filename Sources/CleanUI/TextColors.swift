import SwiftUI
import AppKit

/// Text colours that stay readable (0.9). The system green and orange are icon colours: as text on
/// the panel's light grey they measure under 2:1. In light mode these are darker shades (about
/// 4.5:1 or better); in dark mode the system colours already read well.
extension Color {
    static let freedText = Color(nsColor: NSColor(name: "CleanMyMini.freedText") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? .systemGreen : NSColor(srgbRed: 0.09, green: 0.45, blue: 0.18, alpha: 1)
    })
    static let warningText = Color(nsColor: NSColor(name: "CleanMyMini.warningText") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? .systemOrange : NSColor(srgbRed: 0.65, green: 0.33, blue: 0.0, alpha: 1)
    })
}
