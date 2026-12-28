import XCTest
import SwiftUI
import AppKit
import CleanCore
@testable import CleanUI

/// Hosts the real Settings window (same factory as the app) offscreen and checks every pane in
/// the worst case: no scroll view has more content than room, and every row a pane draws has a
/// search entry and vice versa. With CLEANUI_RENDER_DIR set it also writes a PNG of every pane,
/// light and dark, plus search states.
@MainActor
final class SettingsLayoutTests: XCTestCase {
    struct Hosted {
        let window: NSWindow
        let navigation: SettingsNavigation
        let rows: RowCollector
    }

    @MainActor final class RowCollector { var ids: [SettingID] = [] }

    /// The app's own Info.plist and icon from the repository (the test bundle has neither).
    static let repoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let repoInfo = NSDictionary(contentsOf: repoRoot.appendingPathComponent("Resources/Info.plist")) as? [String: Any]
    static let repoIcon = NSImage(contentsOf: repoRoot.appendingPathComponent("Resources/AppIcon.icns"))

    func host(_ state: AppState, pane: SettingsPane, appearance: NSAppearance.Name = .aqua,
              typeSize: DynamicTypeSize? = nil) -> Hosted {
        let nav = SettingsNavigation(pane: pane)
        let rows = RowCollector()
        let toolInfo = ToolInfo(moleDescription: "Mole 1.78.0 · /opt/homebrew/bin/mo")
        toolInfo.commandLineTool = CommandLineTool(toolPath: "/Applications/CleanMyMini.app/Contents/Helpers/cleanmymini",
                                                   directories: [NSTemporaryDirectory() + "cmm-no-such-bin"], creatable: [])
        let view = SettingsView(state: state, actions: MockActions(state: state),
                                permissions: MockPermissionActions(state: state), toolInfo: toolInfo,
                                navigation: nav, appInfo: Self.repoInfo, appIcon: Self.repoIcon)
            .onPreferenceChange(SettingRowsKey.self) { ids in MainActor.assumeIsolated { rows.ids = ids } }
            .transformEnvironment(\.dynamicTypeSize) { if let typeSize { $0 = typeSize } }
        let window = AppWindows.makeSettingsWindow(content: AppWindows.settingsHostingController(view))
        window.appearance = NSAppearance(named: appearance)
        window.setFrameOrigin(NSPoint(x: -4000, y: -4000))
        window.orderFrontRegardless()
        spin()
        return Hosted(window: window, navigation: nav, rows: rows)
    }

    func spin(_ seconds: Double = 0.4) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }

    /// The real Settings window (an app with a key, unified-toolbar window) gives a pane 7 pt less
    /// height than this offscreen test window: `--settings-check` measures "content … of 574" where
    /// the harness says "of 581", for the sidebar too (538 / 545). Every check here takes that away,
    /// so a pane that passes here also fits the real window (0.9).
    static let realWindowShortfall: CGFloat = 7

    /// What a pane's scroll view has in the real window ("content … of 574" in `--settings-check`).
    static let realPaneRoom: CGFloat = 574

    /// `fits`, against the real window's room.
    static func fitsReal(_ m: SettingsLayoutProbe.Measurement) -> Bool {
        m.contentHeight <= m.visibleHeight - realWindowShortfall + 0.5
    }

    func testWindowHasTheFixedSize() {
        let h = host(PreviewFixtures.settingsWorstCase(), pane: .general)
        defer { h.window.close() }
        XCTAssertEqual(h.window.frame.size.width, SettingsView.windowSize.width, accuracy: 1)
        XCTAssertEqual(h.window.frame.size.height, SettingsView.windowSize.height, accuracy: 1)
        XCTAssertFalse(h.window.styleMask.contains(.resizable))
    }

    func testNoPaneScrollsInTheWorstCase() {
        let state = PreviewFixtures.settingsWorstCase()
        let h = host(state, pane: .general)
        defer { h.window.close() }
        var report: [String] = []
        for pane in SettingsPane.allCases where pane != .history && pane != .about {  // History is a list; About fills the pane (below)
            h.navigation.open(pane)
            spin()
            let m = SettingsLayoutProbe.measure(h.window.contentView!)
            XCTAssertFalse(m.isEmpty, "\(pane): no scroll view found to measure")
            report.append("\(pane.rawValue): " + m.map(\.description).joined(separator: "; "))
            for one in m {
                XCTAssertTrue(Self.fitsReal(one), "\(pane) would scroll in the real window: \(one)")
            }
        }
        print("settings layout:\n" + report.joined(separator: "\n"))
    }

    /// About centres its content in the pane, so its scroll view always reports the pane's height:
    /// measure the content itself against the real window's room.
    func testAboutFitsTheRealWindow() {
        let room = Self.realPaneRoom
        let about = AboutPane(info: Self.repoInfo, icon: Self.repoIcon, totalsLine: "Freed 212 GB since March 2026")
        let view = NSHostingView(rootView: about.content.frame(width: SettingsView.windowSize.width - SettingsView.sidebarWidth - 1))
        let height = view.fittingSize.height
        XCTAssertLessThanOrEqual(height, room, "About is \(height) pt tall; the real pane has \(room) pt")
        print("settings layout: about content \(Int(height)) of \(Int(room))")
    }

    /// Larger text (0.9): where the system makes text larger, the window keeps its size and a pane
    /// that no longer fits scrolls; nothing is cut off, because every pane's content sits in a
    /// scroll view whose content is at least as tall as what it draws.
    func testLargerTextScrollsInsteadOfClipping() {
        let state = PreviewFixtures.settingsWorstCase()
        let h = host(state, pane: .general, typeSize: .accessibility2)
        defer { h.window.close() }
        var report: [String] = []
        for pane in SettingsPane.allCases {
            h.navigation.open(pane)
            spin()
            let m = SettingsLayoutProbe.measure(h.window.contentView!).filter { $0.frame.minX > 0 }
            XCTAssertFalse(m.isEmpty, "\(pane): its content is not in a scroll view, so larger text would be cut off")
            report.append("\(pane.rawValue): " + m.map(\.description).joined(separator: "; "))
        }
        print("settings layout, larger text:\n" + report.joined(separator: "\n"))
    }

    /// Settings › Updates in each of its states (0.8): none may scroll.
    func testUpdatesPaneFitsInEveryState() {
        let state = PreviewFixtures.settingsWorstCase()
        let h = host(state, pane: .updates)
        defer { h.window.close() }
        var long = PreviewFixtures.sampleUpdate()
        let doubled = long.offer!.notes.map { $0 + " " + $0 }
        long.offer?.notes = doubled
        var unavailable = PreviewFixtures.sampleUpdate()
        unavailable.oneClickUnavailable = "This copy is a development build, not a signed release."
        var working = PreviewFixtures.sampleUpdate()
        working.install = .working(step: "Downloading", fraction: 0.4)
        var none = PreviewFixtures.sampleUpdate(check: .couldNotCheck("GitHub could not be reached."))
        none.offer = nil
        for (label, status) in [("idle", PreviewFixtures.sampleUpdate()), ("long notes", long), ("page only", unavailable),
                                ("working", working), ("failed", PreviewFixtures.sampleUpdate(failed: true)), ("none", none)] {
            state.update = status
            h.navigation.open(.general); spin(0.2)
            h.navigation.open(.updates); spin()
            for one in SettingsLayoutProbe.measure(h.window.contentView!) {
                XCTAssertTrue(Self.fitsReal(one), "updates (\(label)) would scroll in the real window: \(one)")
            }
        }
    }

    func testEveryRowHasASearchEntryAndEveryEntryARow() {
        let state = PreviewFixtures.settingsWorstCase()
        let h = host(state, pane: .general)
        defer { h.window.close() }
        for pane in SettingsPane.allCases {
            h.navigation.open(pane)
            spin(0.3)
            let drawn = Set(h.rows.ids)
            // `cleanerOther` stands for cleaners this version has no row for (0.5's own cleaners).
            let indexed = Set(SettingsCatalog.entries(in: pane).map(\.id)).subtracting([.cleanerOther])
            XCTAssertEqual(drawn, indexed, "\(pane): rows drawn vs search entries")
            XCTAssertEqual(h.rows.ids.count, drawn.count, "\(pane): a row id is drawn twice")
        }
    }

    func testHiddenRowsAreNotDrawnAndFallBack() {
        let state = PreviewFixtures.settingsWorstCase()
        state.settings.stopAtTargetGB = nil
        state.rootDaemon = .notRegistered
        let h = host(state, pane: .disk)
        defer { h.window.close() }
        XCTAssertFalse(h.rows.ids.contains(.targetGB))
        h.navigation.open(.permissions)
        spin(0.3)
        XCTAssertFalse(h.rows.ids.contains(.turnOffRootHelper))
    }

    // MARK: Snapshots

    func testRenderSettingsPanes() throws {
        guard let dir = ProcessInfo.processInfo.environment["CLEANUI_RENDER_DIR"] else {
            throw XCTSkip("set CLEANUI_RENDER_DIR to render snapshots")
        }
        let url = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for (scheme, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            let state = PreviewFixtures.settingsWorstCase()
            let h = host(state, pane: .general, appearance: scheme)
            for pane in SettingsPane.allCases {
                h.navigation.open(pane)
                spin()
                try write(h.window, to: url.appendingPathComponent("settings-\(pane.rawValue)-\(name).png"))
            }
            // Calm states: permissions all granted, Mole not installed.
            state.permissions = PreviewFixtures.permissionsAllGranted()
            state.lastError = nil
            h.navigation.open(.permissions)
            spin()
            try write(h.window, to: url.appendingPathComponent("settings-permissions-granted-\(name).png"))
            state.unavailable[.mole] = "Mole is not installed"
            h.navigation.open(.mole)
            spin()
            try write(h.window, to: url.appendingPathComponent("settings-mole-not-installed-\(name).png"))
            // Search with results, then a chosen result highlighted.
            h.navigation.highlightSeconds = 30
            h.navigation.query = "trash"
            spin()
            try write(h.window, to: url.appendingPathComponent("settings-search-results-\(name).png"))
            h.navigation.query = "gb"
            spin()
            h.navigation.moveSelection(by: 1)
            h.navigation.moveSelection(by: 1)
            spin(0.6)
            try write(h.window, to: url.appendingPathComponent("settings-search-highlight-\(name).png"))
            h.navigation.query = "zzzz"
            spin()
            try write(h.window, to: url.appendingPathComponent("settings-search-none-\(name).png"))
            h.window.close()
        }
    }

    private func write(_ window: NSWindow, to file: URL) throws {
        guard let frameView = window.contentView?.superview else { return XCTFail("no frame view") }
        frameView.layoutSubtreeIfNeeded()
        guard let rep = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds) else { return XCTFail("no rep") }
        frameView.cacheDisplay(in: frameView.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { return XCTFail("png failed") }
        try data.write(to: file)
    }
}
