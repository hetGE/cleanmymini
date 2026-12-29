import AppKit
@testable import CleanUI
import XCTest

/// 1.1.2: a window the user asks for ends up visible on this Space, in front of other apps'
/// windows and key; one that opens by itself is on top but leaves the keyboard to macOS.
final class WindowPresenceTests: XCTestCase {
    private let me: Int32 = 100
    private let mine = CGRect(x: 100, y: 100, width: 400, height: 300)

    private func entry(_ n: Int, pid: Int32, layer: Int = 0, _ r: CGRect, alpha: Double = 1, owner: String = "Other") -> WindowStackEntry {
        WindowStackEntry(number: n, pid: pid, layer: layer, bounds: r, alpha: alpha, owner: owner)
    }

    // MARK: Window stack

    func testAWindowMissingFromTheListIsNotOnScreen() {
        let v = WindowStack.verdict(window: 7, pid: me, in: [entry(1, pid: 5, mine)])
        XCTAssertEqual(v, WindowStackVerdict(onScreen: false, coveredBy: []))
        XCTAssertFalse(v.isFrontmost)
    }

    func testFrontmostWhenNothingOfAnotherAppIsInFront() {
        let list = [entry(7, pid: me, mine), entry(1, pid: 5, mine, owner: "Terminal")]
        XCTAssertTrue(WindowStack.verdict(window: 7, pid: me, in: list).isFrontmost)
    }

    func testAnotherAppsOverlappingWindowInFrontCovers() {
        let list = [entry(1, pid: 5, mine.offsetBy(dx: 50, dy: 50), owner: "Terminal"), entry(7, pid: me, mine)]
        XCTAssertEqual(WindowStack.verdict(window: 7, pid: me, in: list).coveredBy, ["Terminal"])
    }

    func testOwnWindowsAndNonOverlappingWindowsDoNotCover() {
        let list = [entry(2, pid: me, mine, owner: "CleanMyMini"),
                    entry(1, pid: 5, CGRect(x: 900, y: 900, width: 100, height: 100), owner: "Far"),
                    entry(7, pid: me, mine)]
        XCTAssertEqual(WindowStack.verdict(window: 7, pid: me, in: list).coveredBy, [])
    }

    func testMenusTheMenuBarInvisibleWindowsAndSlivers() {
        let list = [entry(1, pid: 5, layer: 25, mine, owner: "Menu bar"),
                    entry(2, pid: 6, layer: 101, mine, owner: "Menu"),
                    entry(3, pid: 8, mine, alpha: 0, owner: "Invisible"),
                    entry(4, pid: 9, CGRect(x: 100, y: 100, width: 400, height: 2), owner: "Sliver"),
                    entry(5, pid: 10, layer: 3, mine, owner: "Floating"),
                    entry(7, pid: me, mine)]
        XCTAssertEqual(WindowStack.verdict(window: 7, pid: me, in: list).coveredBy, ["Floating"])
    }

    func testEntriesFromTheWindowServersDictionaries() {
        let info: [[String: Any]] = [[
            kCGWindowNumber as String: 42, kCGWindowOwnerPID as String: Int32(9), kCGWindowLayer as String: 0,
            kCGWindowBounds as String: CGRect(x: 1, y: 2, width: 3, height: 4).dictionaryRepresentation,
            kCGWindowAlpha as String: 1.0, kCGWindowOwnerName as String: "Finder",
        ], [kCGWindowOwnerName as String: "no number"]]
        XCTAssertEqual(WindowStack.entries(info),
                       [WindowStackEntry(number: 42, pid: 9, layer: 0, bounds: CGRect(x: 1, y: 2, width: 3, height: 4), owner: "Finder")])
    }

    // MARK: Problems

    private func reading(visible: Bool = true, mini: Bool = false, space: Bool = true, onScreen: Bool = true,
                         covered: [String] = [], key: Bool = true, active: Bool = true) -> WindowPresence.Reading {
        .init(visible: visible, miniaturized: mini, onActiveSpace: space,
              stack: WindowStackVerdict(onScreen: onScreen, coveredBy: covered), key: key, appActive: active)
    }

    func testAWindowInFrontKeyAndActiveHasNoProblem() {
        XCTAssertEqual(WindowPresence.problems(reading(), byItself: false), [])
        XCTAssertEqual(WindowPresence.describe(reading(), byItself: false), "in front, key, active")
    }

    func testAskedForWindowMustBeKeyInTheActiveApp() {
        XCTAssertEqual(WindowPresence.problems(reading(key: false, active: false), byItself: false), [.appInactive, .notKey])
        XCTAssertEqual(WindowPresence.problems(reading(key: false, active: false), byItself: true), [], "focus is macOS's call")
        var r = reading(key: false)
        r.anotherOwnWindowKey = true
        XCTAssertEqual(WindowPresence.problems(r, byItself: false), [], "the keyboard went to the popover or a newer window")
    }

    func testCoveredOrOffScreenOrElsewhereIsAProblemEitherWay() {
        for byItself in [false, true] {
            XCTAssertEqual(WindowPresence.problems(reading(covered: ["Safari"]), byItself: byItself), [.covered])
            XCTAssertEqual(WindowPresence.problems(reading(onScreen: false), byItself: byItself), [.offScreen])
            XCTAssertEqual(WindowPresence.problems(reading(space: false), byItself: byItself), [.otherSpace])
            XCTAssertEqual(WindowPresence.problems(reading(visible: false, mini: true), byItself: byItself), [.notVisible, .miniaturized])
        }
        XCTAssertEqual(WindowPresence.describe(reading(covered: ["Safari", "Mail"]), byItself: true), "under Safari, Mail")
    }

    func testACollapsedWindowIsAProblem() {
        let r = WindowPresence.Reading(visible: true, miniaturized: false, size: CGSize(width: 0, height: 24), onActiveSpace: true,
                                       stack: WindowStackVerdict(onScreen: true, coveredBy: []), key: true, appActive: true)
        XCTAssertEqual(WindowPresence.problems(r, byItself: true), [.collapsed])
        XCTAssertTrue(WindowPresence.isCollapsed(CGSize(width: 760, height: 0)))
        XCTAssertFalse(WindowPresence.isCollapsed(CGSize(width: 340, height: 200)))
    }

    @MainActor
    func testEveryFixedWindowHasASizeToComeBackTo() {
        for kind in AppWindows.Kind.allCases where kind != .main {
            let size = AppWindows.defaultContentSize(kind)
            XCTAssertNotNil(size, kind.rawValue)
            XCTAssertFalse(WindowPresence.isCollapsed(size ?? .zero), kind.rawValue)
        }
        XCTAssertNil(AppWindows.defaultContentSize(.main), "the main window follows its content")
    }

    // MARK: Focus

    func testFocusRuleKeepsTheOldKeyboardRules() {
        XCTAssertEqual(WindowPresence.focus(byItself: false, appActive: false, anotherOwnWindowIsKey: false), .take)
        XCTAssertEqual(WindowPresence.focus(byItself: false, appActive: true, anotherOwnWindowIsKey: true), .take)
        XCTAssertEqual(WindowPresence.focus(byItself: true, appActive: true, anotherOwnWindowIsKey: true), .keep)
        XCTAssertEqual(WindowPresence.focus(byItself: true, appActive: false, anotherOwnWindowIsKey: true), .ifAllowed)
        XCTAssertEqual(WindowPresence.focus(byItself: true, appActive: true, anotherOwnWindowIsKey: false), .ifAllowed)
    }

    func testChecksStayShortAndInOrder() {
        XCTAssertEqual(WindowPresence.verifyDelays, [0.1, 0.3, 0.8])
        XCTAssertGreaterThan(WindowPresence.finalLook, WindowPresence.verifyDelays.last!)
    }

    // MARK: Dock icon and Spaces

    func testDroppingTheDockIconBringsBackAWindowStillShowingOnlyIfTheAppWasActive() {
        XCTAssertTrue(DockDecision.refrontsAfterDroppingDock(wasActive: true, windowStillShowing: true))
        XCTAssertFalse(DockDecision.refrontsAfterDroppingDock(wasActive: false, windowStillShowing: true))
        XCTAssertFalse(DockDecision.refrontsAfterDroppingDock(wasActive: true, windowStillShowing: false))
    }

    @MainActor
    func testWindowsComeToTheUsersSpace() {
        for kind in AppWindows.Kind.allCases {
            let b = AppWindows.spaceBehavior(kind)
            XCTAssertTrue(b.contains(.moveToActiveSpace), kind.rawValue)
            XCTAssertEqual(b.contains(.fullScreenAuxiliary), kind != .log, kind.rawValue)
        }
    }
}
