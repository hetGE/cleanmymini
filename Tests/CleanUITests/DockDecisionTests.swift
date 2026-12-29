import AppKit
@testable import CleanUI
import XCTest

/// 1.1: while the welcome, Settings or the Cleaning log is open, the app is in the Dock whatever
/// "Show app in" says; when the last of them closes, the chosen visibility applies again.
final class DockDecisionTests: XCTestCase {
    func testMenuBarOnlyShowsTheDockIconOnlyWhileAWindowNeedsIt() {
        XCTAssertEqual(DockDecision.activationPolicy(.menuBar, openWindows: []), .accessory)
        for w in ["welcome", "settings", "log", "update"] {
            XCTAssertEqual(DockDecision.activationPolicy(.menuBar, openWindows: [w]), .regular, w)
        }
        XCTAssertEqual(DockDecision.activationPolicy(.menuBar, openWindows: ["welcome", "settings"]), .regular)
        // Other windows (What's new, the Dock-only main window) do not bring the Dock icon.
        XCTAssertEqual(DockDecision.activationPolicy(.menuBar, openWindows: ["whatsNew", "main"]), .accessory)
    }

    func testDockModesAreUnchanged() {
        for v in [AppVisibility.both, .dock] {
            XCTAssertEqual(DockDecision.activationPolicy(v, openWindows: []), .regular)
            XCTAssertEqual(DockDecision.activationPolicy(v, openWindows: ["settings"]), .regular)
        }
    }

    /// One of two windows closing leaves the other's Dock icon in place (no flicker).
    func testClosingOneOfTwoWindowsKeepsTheIcon() {
        var open: Set<String> = ["welcome", "settings"]
        open.remove("welcome")
        XCTAssertTrue(DockDecision.showsDockIcon(.menuBar, openWindows: open))
        open.remove("settings")
        XCTAssertFalse(DockDecision.showsDockIcon(.menuBar, openWindows: open))
    }

    func testWindowKindsMatchTheWindows() {
        XCTAssertEqual(DockDecision.windowKinds, Set([AppWindows.Kind.welcome, .settings, .log, .update].map(\.rawValue)))
    }
}
