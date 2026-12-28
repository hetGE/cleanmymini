import XCTest
import CleanCore
@testable import CleanUI

@MainActor
final class UpdateUITests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testPanelLineShowsAnOfferUnlessSkippedOrPutOff() {
        var u = PreviewFixtures.sampleUpdate()
        XCTAssertTrue(u.showsInPanel(now: now))
        XCTAssertEqual(UpdateTexts.panelLine(u), "CleanMyMini 0.9 is available.")
        u.laterUntil = now.addingTimeInterval(3600)
        XCTAssertFalse(u.showsInPanel(now: now))
        XCTAssertTrue(u.showsInPanel(now: now.addingTimeInterval(7200)))
        u.laterUntil = nil
        u.skipped = true
        XCTAssertFalse(u.showsInPanel(now: now))
        u.install = .working(step: "Downloading", fraction: 0.42)
        XCTAssertTrue(u.showsInPanel(now: now), "an update in progress always shows")
        XCTAssertEqual(UpdateTexts.panelLine(u), "Updating to 0.9: downloading 42 %…")
        u.install = .failed("The download does not match its checksum.", notVerified: true)
        XCTAssertEqual(UpdateTexts.panelLine(u), "The update could not be verified, so it was not installed. The download does not match its checksum.")
        XCTAssertFalse(UpdateStatus().showsInPanel(now: now))
    }

    func testStatusLines() {
        var u = UpdateStatus()
        u.currentVersion = "0.8.0"
        XCTAssertEqual(UpdateTexts.statusLine(u), "This is CleanMyMini 0.8.")
        u.check = .noInformation
        XCTAssertEqual(UpdateTexts.statusLine(u), "This is CleanMyMini 0.8.", "no information is quiet")
        u.check = .upToDate
        XCTAssertEqual(UpdateTexts.statusLine(u), "CleanMyMini 0.8 is up to date.")
        u.check = .couldNotCheck("The Mac is offline.")
        XCTAssertEqual(UpdateTexts.statusLine(u), "Could not check. The Mac is offline.")
        XCTAssertEqual(UpdateTexts.short("0.8.1"), "0.8.1")
        XCTAssertEqual(UpdateTexts.short("1.0.0"), "1.0")
        XCTAssertEqual(UpdateTexts.lastChecked(nil, now: now), "Not checked yet.")
        XCTAssertTrue(UpdateTexts.lastChecked(now.addingTimeInterval(-60), now: now).hasPrefix("Last checked today at"))
    }

    func testNotificationOncePerVersionWording() {
        let t = Texts.notificationText(.updateAvailable(version: "0.9.0"))
        XCTAssertEqual(t.title, "CleanMyMini 0.9 is available")
        XCTAssertFalse(t.body.contains("!"))
    }

    func testUpdatesPaneIsSearchable() {
        XCTAssertEqual(SettingsCatalog.search("update").first?.pane, .updates)
        XCTAssertTrue(SettingsCatalog.search("what's new").contains { $0.id == .whatsNew })
        XCTAssertEqual(SettingsPane(argument: "updates"), .updates)
    }
}
