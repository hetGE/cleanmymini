import XCTest
import SwiftUI
import AppKit
import CleanCore
@testable import CleanUI

/// Writes PNGs of the popover for a human to look at. Runs only when CLEANUI_RENDER_DIR is set,
/// e.g. `CLEANUI_RENDER_DIR=/tmp/cleanui swift test --filter RenderSnapshots`.
@MainActor
final class RenderSnapshots: XCTestCase {
    func testRenderPopoverStates() throws {
        guard let dir = ProcessInfo.processInfo.environment["CLEANUI_RENDER_DIR"] else {
            throw XCTSkip("set CLEANUI_RENDER_DIR to render snapshots")
        }
        let url = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)

        let fixtures: [(String, AppState)] = [
            ("monitoring", PreviewFixtures.monitoring()),
            ("warning", PreviewFixtures.warning()),
            ("asking", PreviewFixtures.asking()),
            ("cleaning", PreviewFixtures.cleaning()),
            ("cooldown", PreviewFixtures.cooldown()),
            ("snoozed", PreviewFixtures.snoozed()),
            ("daemon-off", PreviewFixtures.daemonNotEnabled()),
            ("permissions-missing", PreviewFixtures.monitoringPermissionsMissing()),
            ("after-run-logs", PreviewFixtures.monitoringAfterRun()),
            ("some-logs", PreviewFixtures.monitoringSomeLogs()),
            ("cleaning-mole", PreviewFixtures.cleaningMole()),
            ("mole-not-installed", PreviewFixtures.moleNotInstalled()),
            ("asking-three-busy", PreviewFixtures.askingThreeBusy()),
        ]
        for (name, state) in fixtures {
            let actions = MockActions(state: state)
            for scheme in [ColorScheme.light, .dark] {
                let view = PopoverView(state: state, actions: actions)
                    .background(scheme == .dark ? Color(white: 0.16) : Color(white: 0.96))
                    .environment(\.colorScheme, scheme)
                try write(view, to: url.appendingPathComponent("popover-\(name)-\(scheme == .dark ? "dark" : "light").png"))
            }
        }

        let confirm = PreviewFixtures.monitoring()
        try write(PopoverView(state: confirm, actions: MockActions(state: confirm), confirmingOrb: true)
                    .background(Color(white: 0.96)),
                  to: url.appendingPathComponent("popover-orb-confirm-light.png"))
        let stopping = PreviewFixtures.cleaning()
        stopping.stopRequested = true
        try write(PopoverView(state: stopping, actions: MockActions(state: stopping))
                    .background(Color(white: 0.16)).environment(\.colorScheme, .dark),
                  to: url.appendingPathComponent("popover-stopping-dark.png"))

        // Permissions window in three states (no polling while rendering).
        let windows: [(String, PermissionReport)] = [
            ("nothing-granted", PreviewFixtures.permissionsNothingGranted()),
            ("waiting", PreviewFixtures.permissionsWaiting()),
            ("all-granted", PreviewFixtures.permissionsAllGranted()),
        ]
        for (name, report) in windows {
            let state = PreviewFixtures.permissionsState(report)
            for scheme in [ColorScheme.light, .dark] {
                let view = PermissionsView(state: state, actions: MockPermissionActions(state: state), pollSeconds: nil)
                    .background(scheme == .dark ? Color(white: 0.16) : Color(white: 0.96))
                    .environment(\.colorScheme, scheme)
                try write(view, to: url.appendingPathComponent("permissions-\(name)-\(scheme == .dark ? "dark" : "light").png"))
            }
        }

        // Log window in three states (the log body drawn with SwiftUI Text: ImageRenderer cannot draw NSTextView).
        let logWindows: [(String, AppState, CleanerID?)] = [
            ("run-in-progress", PreviewFixtures.logRunInProgress(), nil),
            ("single-failed", PreviewFixtures.logSingleFailed(), .appleAI),
            ("empty", PreviewFixtures.monitoring(), .orbstack),
            ("mole-after-run", PreviewFixtures.monitoringAfterRun(), .mole),
        ]
        for (name, state, cleaner) in logWindows {
            for scheme in [ColorScheme.light, .dark] {
                let view = LogWindowView(state: state, model: PreviewFixtures.logModel(state, cleaner: cleaner), snapshot: true)
                    .frame(width: 760, height: 520)
                    .background(scheme == .dark ? Color(white: 0.16) : Color(white: 0.96))
                    .environment(\.colorScheme, scheme)
                try write(view, to: url.appendingPathComponent("log-\(name)-\(scheme == .dark ? "dark" : "light").png"))
            }
        }

        // Menu bar labels at each level, on a light and a dark strip.
        let labels: [(String, AppState)] = [
            ("normal", PreviewFixtures.monitoring()),
            ("warning", PreviewFixtures.warning()),
            ("critical", PreviewFixtures.asking()),
            ("cleaning", PreviewFixtures.cleaning()),
        ]
        let strip = HStack(spacing: 18) {
            ForEach(labels, id: \.0) { _, s in MenuBarLabel(state: s) }
        }
        try write(strip.padding(6).background(Color(white: 0.9)).environment(\.colorScheme, .light),
                  to: url.appendingPathComponent("menubar-light.png"))
        try write(strip.padding(6).background(Color(white: 0.15)).environment(\.colorScheme, .dark),
                  to: url.appendingPathComponent("menubar-dark.png"))

        // SettingsView (TabView + Form) is not rendered: ImageRenderer traps on it
        // ("no current update to enqueue action to").
    }

    private func write<V: View>(_ view: V, to file: URL) throws {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let cg = renderer.cgImage else { XCTFail("render failed: \(file.lastPathComponent)"); return }
        let rep = NSBitmapImageRep(cgImage: cg)
        guard let data = rep.representation(using: .png, properties: [:]) else { XCTFail("png failed"); return }
        try data.write(to: file)
    }
}
