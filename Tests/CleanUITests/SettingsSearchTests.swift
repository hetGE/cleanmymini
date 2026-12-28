import XCTest
import CleanCore
@testable import CleanUI

@MainActor
final class SettingsSearchTests: XCTestCase {
    // MARK: Catalog

    func testEverySettingHasOneEntry() {
        XCTAssertEqual(SettingsCatalog.entries.map(\.id), SettingID.allCases)
        XCTAssertEqual(Set(SettingsCatalog.entries.map(\.id)).count, SettingID.allCases.count)
        for entry in SettingsCatalog.entries {
            XCTAssertFalse(entry.title.isEmpty, "\(entry.id) has no title")
            XCTAssertFalse(entry.keywords.isEmpty, "\(entry.id) has no keywords")
            if let fallback = entry.fallback {
                XCTAssertEqual(SettingsCatalog[fallback].pane, entry.pane, "\(entry.id) falls back to another pane")
            }
        }
    }

    func testEveryPaneHasEntries() {
        for pane in SettingsPane.allCases {
            XCTAssertFalse(SettingsCatalog.entries(in: pane).isEmpty, "\(pane) has nothing searchable")
        }
    }

    func testSidebarGroupsListEveryPaneOnce() {
        XCTAssertEqual(SettingsPane.groups.flatMap { $0 }, SettingsPane.allCases)
    }

    func testEveryCleanerAndPermissionHasARow() {
        for c in CleanerID.allCases {
            XCTAssertNotEqual(SettingID.cleaner(c), .cleanerOther, "\(c) has no row")
            XCTAssertEqual(SettingID.cleaner(c).cleaner, c)
            XCTAssertEqual(SettingsCatalog[.cleaner(c)].pane, c.descriptor?.group == .developer ? .developer : .cleaners)
        }
        XCTAssertEqual(SettingID.cleaner(CleanerID("someoneElse")), .cleanerOther)
        for p in PermissionID.allCases { XCTAssertEqual(SettingsCatalog[.permission(p)].pane, .permissions) }
    }

    // MARK: Matching

    func testSearchFindsByTitleKeywordAndDetail() {
        XCTAssertEqual(SettingsCatalog.search("trash").first?.id, .cleanerTrash)
        XCTAssertEqual(SettingsCatalog.search("TRASH").first?.id, .cleanerTrash)
        XCTAssertTrue(SettingsCatalog.search("trash").map(\.id).contains(.moleLeaveTrash))
        XCTAssertEqual(SettingsCatalog.search("derived data").first?.id, .cleanerXcode)
        XCTAssertEqual(SettingsCatalog.search("brew").first?.id, .cleanerHomebrew)
        XCTAssertEqual(SettingsCatalog.search("trashed").first?.id, .trashMinAge)
        XCTAssertTrue(SettingsCatalog.search("docker").map(\.id).contains(.orbMode))
        XCTAssertTrue(SettingsCatalog.search("docker").map(\.id).contains(.cleanerOrbstack))
        let fullDisk = SettingsCatalog.search("full disk").map(\.id)
        XCTAssertTrue(fullDisk.contains(.permHelperFullDisk))
        XCTAssertTrue(fullDisk.contains(.permAppFullDisk))
        XCTAssertEqual(SettingsCatalog.search("not now").first?.id, .snoozeMinutes)
        XCTAssertEqual(SettingsCatalog.search("“Not now”").first?.id, .snoozeMinutes)
        XCTAssertTrue(SettingsCatalog.search("gpl").map(\.id).contains(.acknowledgements))
        XCTAssertTrue(SettingsCatalog.search("siri").map(\.id).contains(.appleAIModelBundles))
        XCTAssertEqual(SettingsCatalog.search("launch").first?.id, .launchAtLogin)
    }

    func testIconRowIsFoundByMacNames() {
        XCTAssertEqual(SettingsCatalog[.iconDevice].pane, .general)
        XCTAssertEqual(SettingsCatalog.entries(in: .general).map(\.id), [.launchAtLogin, .showWelcome, .iconDevice, .iconStyle, .showIn, .permissionStatus, .commandLineTool])
        XCTAssertEqual(SettingsCatalog.search("icon").first?.id, .iconDevice)
        for query in ["macbook", "iMac", "studio", "mac mini", "menu bar", "status bar", "app icon"] {
            XCTAssertTrue(SettingsCatalog.search(query).map(\.id).contains(.iconDevice), query)
        }
        let nav = SettingsNavigation()
        nav.query = "macbook"
        XCTAssertTrue(nav.activateSelection())
        XCTAssertEqual(nav.pane, .general)
        XCTAssertEqual(nav.highlighted, .iconDevice)
    }

    func testAppIconStyleAndVisibilityRowsAreFound() {
        XCTAssertEqual(SettingsCatalog[.iconStyle].pane, .general)
        XCTAssertEqual(SettingsCatalog[.showIn].pane, .general)
        for query in ["light", "dark", "appearance", "icon", "app icon", "dark mode"] {
            XCTAssertTrue(SettingsCatalog.search(query).map(\.id).contains(.iconStyle), query)
        }
        for query in ["dock", "menu bar", "status bar", "visibility", "hide", "show", "dock icon"] {
            XCTAssertTrue(SettingsCatalog.search(query).map(\.id).contains(.showIn), query)
        }
        XCTAssertEqual(SettingsCatalog.search("dock only").first?.id, .showIn)
        XCTAssertEqual(SettingsCatalog.search("style").first?.id, .iconStyle)
        XCTAssertEqual(SettingsCatalog.search("visibility").first?.id, .showIn)
        let nav = SettingsNavigation()
        nav.query = "dock only"
        XCTAssertTrue(nav.activateSelection())
        XCTAssertEqual(nav.pane, .general)
        XCTAssertEqual(nav.highlighted, .showIn)
    }

    func testEveryWordMustMatch() {
        let ids = SettingsCatalog.search("clean gb").map(\.id)
        XCTAssertTrue(ids.contains(.thresholdGB))
        XCTAssertFalse(ids.contains(.moleLeaveTrash))
        XCTAssertTrue(SettingsCatalog.search("trash docker").isEmpty)
    }

    func testTitleMatchesComeFirst() {
        let ids = SettingsCatalog.search("warn").map(\.id)
        XCTAssertEqual(ids.first, .warnGB)
    }

    func testEmptyAndUnknownQueries() {
        XCTAssertTrue(SettingsCatalog.search("").isEmpty)
        XCTAssertTrue(SettingsCatalog.search("   ").isEmpty)
        XCTAssertTrue(SettingsCatalog.search("zzzz").isEmpty)
    }

    func testEveryEntryFindsItselfByTitle() {
        for entry in SettingsCatalog.entries {
            XCTAssertTrue(SettingsCatalog.search(entry.title).contains(entry), "\(entry.id) not found by its title")
        }
    }

    // MARK: Pane names (--settings-tab, --open-window)

    func testPaneArguments() {
        for pane in SettingsPane.allCases {
            XCTAssertEqual(SettingsPane(argument: pane.rawValue), pane)
            XCTAssertEqual(SettingsPane(argument: pane.rawValue.uppercased()), pane)
        }
        // Names of the old tabbed window keep working.
        XCTAssertEqual(SettingsPane(argument: "general"), .general)
        XCTAssertEqual(SettingsPane(argument: "cleaners"), .cleaners)
        XCTAssertEqual(SettingsPane(argument: "history"), .history)
        XCTAssertEqual(SettingsPane(argument: "mole"), .mole)
        XCTAssertEqual(SettingsPane(argument: "disk-space"), .disk)
        XCTAssertEqual(SettingsPane(argument: "apple-ai"), .appleAI)
        XCTAssertNil(SettingsPane(argument: "bogus"))
        XCTAssertNil(SettingsPane(argument: ""))
    }

    // MARK: Navigation

    func testChoosingAResultOpensItsPaneAndHighlights() {
        let nav = SettingsNavigation()
        nav.query = "leave the trash"
        XCTAssertTrue(nav.isSearching)
        XCTAssertTrue(nav.activateSelection())
        XCTAssertEqual(nav.pane, .mole)
        XCTAssertEqual(nav.selectedResult, .moleLeaveTrash)
        XCTAssertEqual(nav.highlighted, .moleLeaveTrash)
    }

    func testHighlightClearsByItself() async throws {
        let nav = SettingsNavigation()
        nav.highlightSeconds = 0.05
        nav.reveal(.orbMode)
        XCTAssertEqual(nav.highlighted, .orbMode)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertNil(nav.highlighted)
    }

    func testHiddenRowRevealsItsStandIn() {
        let state = PreviewFixtures.monitoring()
        state.settings.stopAtTargetGB = nil
        let nav = SettingsNavigation()
        nav.reveal(.targetGB) { SettingsVisibility.isVisible($0, state: state) }
        XCTAssertEqual(nav.pane, .disk)
        XCTAssertEqual(nav.highlighted, .stopAtTarget)
        state.settings.stopAtTargetGB = 20
        nav.reveal(.targetGB) { SettingsVisibility.isVisible($0, state: state) }
        XCTAssertEqual(nav.highlighted, .targetGB)
    }

    func testArrowKeysMoveThroughResults() {
        let nav = SettingsNavigation()
        nav.query = "full disk"
        let ids = nav.results.map(\.id)
        XCTAssertGreaterThanOrEqual(ids.count, 2)
        XCTAssertTrue(nav.moveSelection(by: 1))
        XCTAssertEqual(nav.selectedResult, ids[0])
        XCTAssertEqual(nav.pane, SettingsCatalog[ids[0]].pane)
        nav.moveSelection(by: 1)
        XCTAssertEqual(nav.selectedResult, ids[1])
        nav.moveSelection(by: -5)
        XCTAssertEqual(nav.selectedResult, ids[0])
        nav.query = "zzzz"
        XCTAssertNil(nav.selectedResult)
        XCTAssertFalse(nav.moveSelection(by: 1))
        XCTAssertFalse(nav.activateSelection())
    }

    func testArrowKeysMoveThroughPanesWhenNotSearching() {
        let nav = SettingsNavigation(pane: .general)
        XCTAssertTrue(nav.moveSelection(by: 1))
        XCTAssertEqual(nav.pane, .disk)
        XCTAssertTrue(nav.moveSelection(by: -1))
        XCTAssertEqual(nav.pane, .general)
        XCTAssertFalse(nav.moveSelection(by: -1))
        XCTAssertFalse(nav.activateSelection())
    }

    func testClearingTheSearchRestoresThePaneList() {
        let nav = SettingsNavigation()
        nav.query = "leave the trash"
        nav.activateSelection()
        nav.clearSearch()
        XCTAssertFalse(nav.isSearching)
        XCTAssertNil(nav.selectedResult)
        XCTAssertEqual(nav.pane, .mole)        // stays on the pane the result opened
    }

    func testFocusRequestsCount() {
        let nav = SettingsNavigation()
        let before = nav.searchFocusRequest
        nav.focusSearch()
        XCTAssertEqual(nav.searchFocusRequest, before + 1)
    }

    // MARK: About

    func testVersionLine() {
        XCTAssertEqual(Texts.versionLine(["CFBundleShortVersionString": "1.2.0", "CFBundleVersion": "42"]), "Version 1.2.0 (42)")
        XCTAssertEqual(Texts.versionLine(["CFBundleShortVersionString": "1.2.0"]), "Version 1.2.0")
        XCTAssertEqual(Texts.versionLine(nil), "Version unknown")
        XCTAssertEqual(Texts.copyright, "© 2026 hetGE. All rights reserved.")
    }

    func testInfoPlistCopyrightMatchesAbout() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let info = try XCTUnwrap(NSDictionary(contentsOf: root.appendingPathComponent("Resources/Info.plist")))
        XCTAssertEqual(info["NSHumanReadableCopyright"] as? String, Texts.copyright)
    }
}
