import XCTest
import SwiftUI
import AppKit
import CleanCore
@testable import CleanUI

@MainActor
final class WelcomeTests: XCTestCase {
    func testShowsAtLaunchOncePerMacFromOnePointZero() {
        XCTAssertTrue(WelcomeRules.showsAtLaunch(welcomeDone: false), "not closed in a 1.0 build yet")
        XCTAssertFalse(WelcomeRules.showsAtLaunch(welcomeDone: true), "seen or skipped once")
        XCTAssertEqual(WelcomeRules.doneKey, "welcomeDone.v1")
        XCTAssertNotEqual(WelcomeRules.doneKey, WelcomeRules.legacyDoneKey, "the key of builds before 1.0 (11) does not keep it closed")
    }

    /// An install with history, a preview seen and the old key set still gets the welcome once.
    func testOldSignalsDoNotKeepItClosed() throws {
        let name = "WelcomeTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: WelcomeRules.legacyDoneKey)
        XCTAssertTrue(WelcomeRules.showsAtLaunch(welcomeDone: defaults.bool(forKey: WelcomeRules.doneKey)))
        defaults.set(true, forKey: WelcomeRules.doneKey)
        XCTAssertFalse(WelcomeRules.showsAtLaunch(welcomeDone: defaults.bool(forKey: WelcomeRules.doneKey)))
    }

    func testStepsAndNumbers() {
        XCTAssertEqual(WelcomeStep.allCases.count, 4)
        XCTAssertEqual(WelcomeStep(number: 1), .welcome)
        XCTAssertEqual(WelcomeStep(number: 4), .preview)
        XCTAssertNil(WelcomeStep(number: 0))
        XCTAssertNil(WelcomeStep(number: 5))
        let m = WelcomeModel()
        m.back()
        XCTAssertEqual(m.step, .welcome)
        m.next(); m.next(); m.next(); m.next()
        XCTAssertEqual(m.step, .preview)
        XCTAssertTrue(m.isLast)
    }

    func testUnavailableLabel() {
        XCTAssertEqual(Texts.unavailableLabel("pnpm is not installed"), "Not installed")
        XCTAssertEqual(Texts.unavailableLabel("Mole is not installed"), "Not installed")
        XCTAssertEqual(Texts.unavailableLabel("OrbStack is not available"), "OrbStack is not available")
    }

    func testTotal() {
        var p = PreviewRun(scope: .all, cleaners: [.powerlog, .mole], startedAt: Date())
        XCTAssertEqual(Texts.welcomeTotal(p), "Looking…")
        p.results[.powerlog] = PreviewResult(cleaner: .powerlog, outcome: .success, bytes: 1_500_000_000)
        p.results[.mole] = PreviewResult(cleaner: .mole, outcome: .success, bytes: 500_000_000, bound: .atLeast)
        p.finishedAt = Date()
        XCTAssertEqual(Texts.welcomeTotal(p), Format.bytes(2_000_000_000) + "+")
        let empty = PreviewRun(scope: .all, cleaners: [], startedAt: Date(), finishedAt: Date())
        XCTAssertEqual(Texts.welcomeTotal(empty), Format.bytes(0))
    }

    func testCopyIsPlain() {
        let all = [Texts.welcomeTitle, Texts.welcomeIntro, Texts.welcomeFoundText, Texts.welcomeNothingFound,
                   Texts.welcomePermissionsText, Texts.welcomePreviewText, Texts.welcomePreviewBusy,
                   Texts.welcomePreviewDone(Settings())] + Texts.welcomePoints.flatMap { [$0.title, $0.detail] }
        for s in all { XCTAssertFalse(s.contains("!"), s) }
    }

    func testShowWelcomeIsASearchableGeneralSetting() {
        XCTAssertEqual(SettingsCatalog[.showWelcome].pane, .general)
        XCTAssertTrue(SettingsCatalog.search("onboarding").map(\.id).contains(.showWelcome))
        XCTAssertTrue(SettingsCatalog.search("welcome").map(\.id).contains(.showWelcome))
    }

    /// Every step fits the fixed window in the worst case (all tools, every permission missing,
    /// a finished preview of five cleaners). Renders PNGs when CLEANUI_RENDER_DIR is set.
    func testEveryStepFitsTheWindow() throws {
        let state = PreviewFixtures.monitoring()
        state.detected = .everything
        state.unavailable = [:]
        state.permissions = PermissionReport(items: PermissionID.allCases.map {
            PermissionItem(id: $0, state: .needsAction, detail: "Cannot list ~/Library/Biome")
        }, checkedAt: Date())
        var run = PreviewRun(scope: .all, cleaners: CleanerID.allCases, startedAt: Date(), finishedAt: Date())
        for c in CleanerID.allCases {
            run.results[c] = PreviewResult(cleaner: c, outcome: .success, bytes: 2_345_000_000, bound: c == .mole ? .atLeast : .about)
            run.logs[c] = CleanerLog(cleaner: c, runID: run.id, trigger: .manual, startedAt: Date())
        }
        state.preview = run
        let dir = ProcessInfo.processInfo.environment["CLEANUI_RENDER_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        for step in WelcomeStep.allCases {
            let model = WelcomeModel(step: step)
            model.startedPreview = run.id
            for scheme in [ColorScheme.light, .dark] {
                let welcome = WelcomeView(state: state, actions: MockActions(state: state),
                                          permissions: MockPermissionActions(state: state),
                                          preferences: UIPreferences(defaults: UserDefaults(suiteName: "welcome-tests")!),
                                          model: model)
                let view = welcome.environment(\.colorScheme, scheme)
                // The step's natural height must fit the room above the footer (12 pt to spare).
                let room = WelcomeView.contentSize
                let content = NSHostingView(rootView: welcome.stepContent(step).frame(width: room.width)
                    .environment(\.colorScheme, scheme))
                let size = content.fittingSize
                XCTAssertLessThanOrEqual(size.height, room.height, "step \(step) overflows: \(size) in \(room)")
                if let dir {
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    let renderer = ImageRenderer(content: view)
                    renderer.scale = 2
                    if let cg = renderer.cgImage,
                       let data = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) {
                        try data.write(to: dir.appendingPathComponent("welcome-\(step.rawValue + 1)-\(scheme == .dark ? "dark" : "light").png"))
                    }
                }
            }
        }
    }
}
