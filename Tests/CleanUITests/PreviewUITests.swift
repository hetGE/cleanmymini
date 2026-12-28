import XCTest
import SwiftUI
import CleanCore
@testable import CleanUI

final class PreviewTextsTests: XCTestCase {
    let gb: Int64 = 1_000_000_000   // decimal, as the app shows sizes (0.9)

    func result(_ c: CleanerID, _ bytes: Int64?, _ bound: PreviewBound = .about, _ outcome: CleanerOutcome = .success) -> PreviewResult {
        PreviewResult(cleaner: c, outcome: outcome, bytes: bytes, bound: bound)
    }

    func testAmounts() {
        XCTAssertEqual(Texts.previewAmount(result(.pnpm, 3 * gb + gb / 2)), "3.5 GB")
        XCTAssertEqual(Texts.previewAmount(result(.mole, 783_000_000, .atLeast)), "783 MB+")
        XCTAssertEqual(Texts.previewAmount(result(.orbstack, 7 * gb, .atMost)), "up to 7.0 GB")
        XCTAssertEqual(Texts.previewAmount(result(.orbstack, nil)), "not measured")
    }

    func testStageLabelsAndHeader() {
        let r = result(.pnpm, 2 * gb)
        XCTAssertEqual(Texts.previewStageLabel(.done(freedBytes: 2 * gb), result: r), RowTrailing("would free 2.0 GB", .plain))
        XCTAssertEqual(Texts.previewStageLabel(.running, result: nil), RowTrailing("Previewing", .running))
        XCTAssertEqual(Texts.previewStageLabel(.waiting, result: nil), RowTrailing("Waiting", .secondary))
        XCTAssertEqual(Texts.previewStageLabel(.skipped("x"), result: nil).text, "A clean would skip it")
        XCTAssertEqual(Texts.previewStageLabel(.failed("x"), result: nil).style, .failure)
        XCTAssertEqual(Texts.previewStatusSentence(.done(freedBytes: 0), result: result(.mole, gb, .atLeast)), "Would free at least 1.0 GB")
        XCTAssertEqual(Texts.previewStatusSentence(.done(freedBytes: 0), result: result(.orbstack, gb, .atMost)), "Would free up to 1.0 GB")
        XCTAssertEqual(Texts.previewStatusSentence(.done(freedBytes: 0), result: result(.orbstack, nil)), "Could not measure what it would free")
    }

    func testTotalAndButton() {
        var p = PreviewRun(scope: .all, cleaners: [.powerlog, .pnpm, .orbstack, .mole], startedAt: Date())
        XCTAssertEqual(Texts.previewTotal(p), "Previewing 1 of 4…")
        p.results = [.powerlog: result(.powerlog, nil, .about, .skipped("root daemon not enabled")),
                     .pnpm: result(.pnpm, 3 * gb)]
        XCTAssertEqual(Texts.previewTotal(p), "Previewing 3 of 4…")
        p.results[.orbstack] = result(.orbstack, 7 * gb, .atMost)
        p.results[.mole] = result(.mole, gb, .atLeast)
        p.finishedAt = Date()
        XCTAssertEqual(p.totalBytes, 4 * gb)
        XCTAssertEqual(Texts.previewTotal(p), "A clean would free at least 4.0 GB · Power log and OrbStack not counted")
        p.results[.mole] = result(.mole, gb)
        p.results[.orbstack] = result(.orbstack, gb)
        p.results[.powerlog] = result(.powerlog, gb)
        XCTAssertEqual(Texts.previewTotal(p), "A clean would free about 6.0 GB")
        XCTAssertEqual(Texts.previewTotal(PreviewRun(scope: .all, cleaners: [], startedAt: Date(), finishedAt: Date())), Texts.previewEmpty)
        XCTAssertEqual(Texts.previewCleanButton(.all), "Clean all now")
        XCTAssertEqual(Texts.previewCleanButton(.single(.orbstack)), "Clean OrbStack now")
    }

    func testOrbStackWordingFollowsTheMode() {
        var s = Settings()
        XCTAssertEqual(s.orbMode, .prune)
        XCTAssertEqual(Texts.subtitle(.orbstack, settings: s), "Unused images and build cache")
        XCTAssertEqual(Texts.orbConfirmQuestion(s.orbMode), "Remove unused OrbStack images?")
        XCTAssertFalse(Texts.consequence(.orbstack, orbMode: .prune).contains("deletes all"))
        s.orbMode = .fullReset
        XCTAssertEqual(Texts.subtitle(.orbstack, settings: s), "Everything: images, volumes, machines")
        XCTAssertEqual(Texts.orbConfirmQuestion(.confirmFirst), "Delete all OrbStack data?")
        XCTAssertTrue(Texts.consequence(.orbstack, orbMode: .confirmFirst).contains("volumes included"))
        XCTAssertEqual(Texts.subtitle(.pnpm, settings: s), CleanerID.pnpm.subtitle)
        XCTAssertEqual(Texts.orbModesInMenu.first, .prune)
        XCTAssertEqual(Set(Texts.orbModesInMenu), Set(OrbMode.allCases))
        for mode in OrbMode.allCases {
            XCTAssertEqual(Texts.orbModeExplanation(mode).contains("kept"), mode == .prune, "\(mode)")
        }
    }

    func testPreviewFirstNotification() {
        let t = Texts.notificationText(.previewFirst(freeBytes: 2 * gb))
        XCTAssertEqual(t.title, "Disk almost full — 2.0 GB free")
        XCTAssertTrue(t.body.contains("preview"))
    }

    func testFirstPreviewSettingIsSearchableAndOnlyShownUntilReviewed() {
        XCTAssertEqual(SettingsCatalog.search("preview").first?.id, .firstPreview)
        XCTAssertTrue(SettingsCatalog.search("script").contains { $0.id == .cleanerPnpm })
        XCTAssertTrue(SettingsCatalog.search("full reset").contains { $0.id == .orbMode })
    }

    @MainActor
    func testFirstPreviewRowVisibility() {
        let s = AppState()
        XCTAssertTrue(SettingsVisibility.isVisible(.firstPreview, state: s))
        s.settings.cleaningReviewed = true
        XCTAssertFalse(SettingsVisibility.isVisible(.firstPreview, state: s))
    }
}

@MainActor
final class PreviewLogWindowTests: XCTestCase {
    func testOpeningOnThePreviewAndGivingWayToTheClean() {
        let m = LogWindowModel()
        m.open(LogWindowRequest(cleaner: .pnpm), logs: [:])
        XCTAssertEqual(m.mode, .runs)
        m.open(LogWindowRequest(preview: true), logs: [:])
        XCTAssertEqual(m.mode, .preview)
        XCTAssertNil(m.pin)

        let p = PreviewFixtures.previewRun(cleaners: [.pnpm, .orbstack], scope: .all, estimates: [.pnpm: 5, .orbstack: 7], finished: false)
        m.previewInProgressChanged(true, preview: p)
        var content = m.content(logs: p.logs, runCleaners: p.cleaners, runInProgress: true)
        XCTAssertEqual(content.stages.map(\.cleaner), [.pnpm, .orbstack])
        XCTAssertEqual(content.selected, .orbstack, "follows the cleaner being previewed")
        XCTAssertTrue(content.followingRun)
        m.observeRunning(.orbstack)
        var done = p
        done.finishedAt = Date()
        done.logs[.orbstack]?.finishedAt = Date()
        m.previewInProgressChanged(false, preview: done)
        content = m.content(logs: done.logs, runCleaners: done.cleaners, runInProgress: false)
        XCTAssertEqual(content.selected, .orbstack, "stays on the last one")

        // The footer's "Clean all now" starts a run: the window shows the run instead.
        m.runInProgressChanged(true, logs: [:], runCleaners: [.pnpm])
        XCTAssertEqual(m.mode, .runs)
    }

    func testSnapshotOfAFinishedPreviewRenders() {
        let s = PreviewFixtures.previewFinished()
        let m = LogWindowModel()
        m.open(LogWindowRequest(preview: true), logs: s.logs)
        let view = LogWindowView(state: s, model: m, snapshot: true)
            .frame(width: 760, height: 520)
        let renderer = ImageRenderer(content: view)
        XCTAssertNotNil(renderer.nsImage)
    }
}

/// With all nine cleaners the panel stays usable on a small display (1280×720: about 696 pt under
/// the menu bar): rows drop their second line above six cleaners.
@MainActor
final class PopoverHeightTests: XCTestCase {
    func height(_ state: AppState) -> CGFloat {
        state.unavailable = [:]
        state.detected = .everything
        let view = NSHostingView(rootView: PopoverView(state: state, actions: MockActions(state: state)))
        return view.fittingSize.height
    }

    func testNineCleanersFitASmallDisplay() {
        let monitoring = PreviewFixtures.monitoring()
        monitoring.settings.newCleanersNotice = [.trash]           // the upgrade note too
        monitoring.settings.enabledCleaners.remove(.trash)
        XCTAssertLessThanOrEqual(height(monitoring), 560)
        XCTAssertLessThanOrEqual(height(PreviewFixtures.cleaning()), 600)
        XCTAssertLessThanOrEqual(height(PreviewFixtures.askingThreeBusy()), 680)
    }

    func testUnavailableCleanersTakeNoRow() {
        let s = PreviewFixtures.monitoring()
        s.unavailable = [.docker: "Docker Desktop is not installed", .mole: "Mole is not installed"]
        XCTAssertFalse(Texts.visibleCleaners(s.unavailable).contains(.docker))
        XCTAssertEqual(Texts.visibleCleaners(s.unavailable).count, CleanerID.allCases.count - 2)
    }
}
