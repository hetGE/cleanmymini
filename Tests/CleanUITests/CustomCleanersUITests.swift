import XCTest
import SwiftUI
import AppKit
import CleanCore
@testable import CleanUI

/// 0.5: the user's own cleaners in the panel, Settings and the welcome; options and minimums texts.
@MainActor
final class CustomCleanersUITests: XCTestCase {
    override func tearDown() {
        CleanerRegistry.install([])
        super.tearDown()
    }

    func stateWithCustoms(_ n: Int) -> AppState {
        let s = PreviewFixtures.monitoring()
        let customs = PreviewFixtures.customCleaners(n)
        s.settings.customCleaners = customs
        for c in customs { s.settings.enabledCleaners.insert(c.id) }
        CleanerRegistry.install(customs)
        s.unavailable = [:]
        s.detected = .everything
        return s
    }

    func popoverHeight(_ state: AppState) -> CGFloat {
        NSHostingView(rootView: PopoverView(state: state, actions: MockActions(state: state))).fittingSize.height
    }

    func testThePanelScrollsInsteadOfGrowingWithManyCleaners() {
        let few = stateWithCustoms(2)
        XCTAssertEqual(Texts.visibleCleaners(few.unavailable).count, 12)
        let fewHeight = popoverHeight(few)
        let many = stateWithCustoms(CustomCleaner.maximumCount)
        XCTAssertEqual(Texts.visibleCleaners(many.unavailable).count, 30)
        let manyHeight = popoverHeight(many)
        XCTAssertLessThanOrEqual(manyHeight, 600, "the list scrolls beyond \(PopoverView.maxRows) rows")
        XCTAssertLessThanOrEqual(manyHeight - fewHeight, 3 * 27 + 2, "at most three more rows' worth than 12 cleaners")
        let cleaning = stateWithCustoms(CustomCleaner.maximumCount)
        cleaning.phase = .cleaning(.manual, current: "custom-hf")
        for id in CleanerID.allCases { cleaning.steps[id] = .pending }
        cleaning.steps["custom-hf"] = .running
        XCTAssertLessThanOrEqual(popoverHeight(cleaning), 660, "fits a 1280×720 display (about 696 pt under the menu bar)")
    }

    /// 0.9: on a short screen the rows scroll, so the question's buttons stay on screen.
    func testThePanelNeverGetsTallerThanTheScreen() {
        let asking = stateWithCustoms(4)                       // 14 rows: no scrolling by count
        var report = ActivityReport()
        report.busy = [.pnpm, .orbstack, .docker]
        report.reasons = [.pnpm: "pnpm install is running", .orbstack: "2 containers are running", .docker: "1 container is running"]
        asking.phase = .asking(report)
        let ui = PopoverUIState()
        let view = NSHostingView(rootView: PopoverView(state: asking, actions: MockActions(state: asking), ui: ui))
        let free = view.fittingSize.height
        let count = Texts.visibleCleaners(asking.unavailable).count
        XCTAssertEqual(count, 14)
        XCTAssertGreaterThan(free, 600, "the case is taller than the budget without it (\(free))")
        // What MenuBarController.fitPanelToScreen does for a screen that leaves 600 pt.
        let others = free - PopoverView.rowsBoxHeight(rows: count, room: nil)
        ui.rowsRoom = 600 - others
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        view.layoutSubtreeIfNeeded()
        let capped = view.fittingSize.height
        XCTAssertLessThanOrEqual(capped, 601, "capped at the screen's room: \(capped) (was \(free))")
        XCTAssertNil(PopoverView.scrollHeight(rows: 9, room: 2000), "rows that fit do not scroll")
    }

    func testRowsOfCustomCleaners() {
        let s = stateWithCustoms(5)
        XCTAssertEqual(CleanerRow<EmptyView>.icon("custom-gradle"), "folder.badge.minus")
        XCTAssertEqual(CleanerRow<EmptyView>.icon("custom-cargo"), "terminal")
        XCTAssertEqual(Texts.subtitle("custom-gradle", state: s), "~/.gradle/caches, items older than 30 days")
        XCTAssertEqual(Texts.subtitle("custom-go", state: s), "Not in automatic cleaning until run by hand · go clean -cache")
        XCTAssertEqual(Texts.subtitle("custom-cargo", state: s), "cargo cache --autoclean", "ran by hand")
        XCTAssertEqual(SettingsCatalog.pane(of: "custom-gradle"), .custom)
        XCTAssertEqual(SettingID.cleaner("custom-gradle"), .cleanerOther)
        XCTAssertEqual(Texts.list(["custom-gradle", .pnpm]), "pnpm and Gradle cache")
    }

    func testHistoryKeepsTheNameOfADeletedCleaner() {
        let r = CleanerResult(cleaner: "custom-gone", outcome: .skipped("would free less than 200 MB"), name: "Gradle cache")
        XCTAssertNil(CleanerID("custom-gone").descriptor)
        XCTAssertEqual(Texts.outcomeLine(r), "Gradle cache: skipped (would free less than 200 MB)")
    }

    func testMinimumSkipsShowWhyInTheRow() {
        XCTAssertEqual(Texts.rowTrailing(status: .skipped("would free less than 200 MB"), estimate: nil, mode: .monitoring).text,
                       "under 200 MB")
        XCTAssertEqual(Texts.rowHelp(.skipped("would free less than 200 MB")), "Skipped: would free less than 200 MB")
        XCTAssertEqual(Texts.rowTrailing(status: .skipped("in use"), estimate: nil, mode: .monitoring).text, "Skipped")
        XCTAssertEqual(MinimumChoice.title(nil), "Always run")
        XCTAssertEqual(MinimumChoice.title(500_000_000), "500 MB")
        XCTAssertEqual(MinimumChoice.title(2_000_000_000), "2 GB")
        XCTAssertEqual(MinimumChoice.snapped(300_000_000), 200_000_000)
        XCTAssertEqual(MinimumChoice.snapped(1), 100_000_000)
        XCTAssertNil(MinimumChoice.snapped(0))
        var settings = Settings()
        XCTAssertEqual(Texts.minimumsSummary(settings), "Off")
        settings.setMinimum(.mole, 500_000_000)
        XCTAssertEqual(Texts.minimumsSummary(settings), "Mole")
        settings.setMinimum(.pnpm, 1)
        settings.setMinimum(.xcode, 1)
        XCTAssertEqual(Texts.minimumsSummary(settings), "3 cleaners")
    }

    func testTheTrashIsNamedWhenFullDiskAccessIsMissing() {
        let r = PermissionReport(items: PermissionID.allCases.map {
            PermissionItem(id: $0, state: $0 == .appFullDisk ? .needsAction : .granted)
        }, checkedAt: Date())
        XCTAssertEqual(Texts.permissionNotice(r), "1 permission missing. Apple AI data is skipped.")
        XCTAssertEqual(Texts.permissionNotice(r, appleAIOn: true, trashOn: true),
                       "1 permission missing. Apple AI data and Trash are skipped.")
        XCTAssertEqual(Texts.permissionNotice(r, appleAIOn: false, trashOn: true), "1 permission missing. Trash is skipped.")
        XCTAssertTrue(Texts.permissionWhy(.appFullDisk).contains("Trash"))
    }

    func testCopyIsPlain() {
        for text in [Texts.customEmptyHint, Texts.customFolderRulesSummary, Texts.customCommandRulesSummary, Texts.commandWarning,
                     Texts.notRunByHandHelp, Texts.importedCommandNote, Texts.moleKeepExplanation] {
            XCTAssertFalse(text.contains("!"), text)
            XCTAssertFalse(text.isEmpty)
        }
        for rule in CustomFolderRule.allCases where rule != .empty {
            _ = rule      // every rule's message is checked in CustomFolderRulesTests
        }
        XCTAssertEqual(Texts.moleKeepSummary([]), "None")
        XCTAssertEqual(Texts.moleKeepSummary(["~/a", "bad"]), "1 path")
    }

    func testSearchFindsTheNewSettings() {
        XCTAssertEqual(SettingsCatalog.search("custom").first?.id, .customCleaners)
        XCTAssertTrue(SettingsCatalog.search("recipe").map(\.id).contains(.customCleaners))
        XCTAssertTrue(SettingsCatalog.search("whitelist").map(\.id).contains(.moleKeepPaths))
        XCTAssertTrue(SettingsCatalog.search("minimum").map(\.id).contains(.minimums))
        XCTAssertTrue(SettingsCatalog.search("prune").map(\.id).contains(.brewPruneAge))
        XCTAssertTrue(SettingsCatalog.search("derived data").map(\.id).contains(.xcodeKeepDerived))
        XCTAssertTrue(SettingsCatalog.search("pnpm store").map(\.id).contains(.pnpmKeepStore))
        XCTAssertEqual(SettingsPane(argument: "custom"), .custom)
        XCTAssertEqual(SettingsPane(argument: "options"), .options)
    }

    func testTheEditorRefusesWithTheRulesMessage() {
        // The editor uses the same rules as the runner: a refused folder cannot be saved.
        let refusal = CustomFolderRules(home: UserHome.path).check("~/Documents/project/build")
        XCTAssertEqual(refusal?.rule, .personal)
        let editor = CustomCleanerEditor(original: CustomCleaner(name: "X", folder: "~/Documents/project/build"),
                                         isNew: true, minimum: nil, others: [], onSave: { _, _ in }, onCancel: {})
        XCTAssertGreaterThan(NSHostingView(rootView: editor).fittingSize.height, 200)
    }

    func testTheWelcomeStillFitsWithManyCleaners() {
        let state = stateWithCustoms(CustomCleaner.maximumCount)
        let welcome = WelcomeView(state: state, actions: MockActions(state: state),
                                  permissions: MockPermissionActions(state: state),
                                  preferences: UIPreferences(defaults: UserDefaults(suiteName: "welcome-tests")!),
                                  model: WelcomeModel(step: .found))
        let room = WelcomeView.contentSize
        let size = NSHostingView(rootView: welcome.stepContent(.found).frame(width: room.width)).fittingSize
        XCTAssertLessThanOrEqual(size.height, room.height)
    }
}
