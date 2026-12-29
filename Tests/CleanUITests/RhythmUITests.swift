import XCTest
import SwiftUI
import AppKit
import CleanCore
@testable import CleanUI

/// 0.6: schedule, totals and trend texts; the panel's trend box and its height.
@MainActor
final class RhythmUITests: XCTestCase {
    let gb: Int64 = 1_000_000_000   // decimal, as the app shows sizes (0.9)
    let utc = TimeZone(identifier: "UTC")!
    /// Friday 15 January 2027, 08:00 UTC.
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testScheduleTexts() {
        XCTAssertEqual(Texts.scheduleSummary(CleaningSchedule(kind: .weekly, weekday: 1, hour: 3, minute: 0)), "Sundays at 03:00")
        XCTAssertEqual(Texts.scheduleSummary(CleaningSchedule(kind: .monthly, dayOfMonth: 22, hour: 4, minute: 30)),
                       "On the 22nd of each month at 04:30")
        XCTAssertEqual(Texts.scheduleSummary(CleaningSchedule()), "Off")
        XCTAssertEqual(Texts.scheduleWhen(now.addingTimeInterval(2 * 86_400 - 5 * 3600), now: now, timeZone: utc), "Sunday 03:00")
        XCTAssertEqual(Texts.scheduleWhen(now.addingTimeInterval(2 * 86_400 - 5 * 3600), now: now, timeZone: utc, short: true), "Sun 03:00")
        XCTAssertEqual(Texts.scheduleWhen(now.addingTimeInterval(3600), now: now, timeZone: utc), "today 09:00")
        XCTAssertEqual(Texts.scheduleWhen(now.addingTimeInterval(86_400), now: now, timeZone: utc), "tomorrow 08:00")
        XCTAssertEqual(Texts.scheduleWhen(now.addingTimeInterval(9 * 86_400), now: now, timeZone: utc), "24 Jan 08:00")
        XCTAssertEqual(Texts.scheduleWhen(now, now: now, timeZone: utc), "now")
        XCTAssertEqual(Texts.scheduleNextLine(now.addingTimeInterval(2 * 86_400 - 5 * 3600), now: now, timeZone: utc), "Next: Sunday 03:00.")
        XCTAssertNil(Texts.scheduleNextLine(nil, now: now))
        XCTAssertEqual(Texts.scheduleTimes.count, 48)
        XCTAssertEqual(Format.ordinal(1), "1st"); XCTAssertEqual(Format.ordinal(12), "12th"); XCTAssertEqual(Format.ordinal(23), "23rd")
        XCTAssertEqual(Texts.weekdayOrder.map { Texts.weekdayNames[$0 - 1] }.first, "Monday")
    }

    func testFooterShowsTheNextScheduledClean() {
        var s = Settings()
        s.schedule = CleaningSchedule(kind: .weekly, weekday: 1, hour: 3, minute: 0)
        let next = now.addingTimeInterval(2 * 86_400 - 5 * 3600)
        XCTAssertEqual(Texts.footerCaption(s, history: [], scheduleNext: next, now: now, timeZone: utc),
                       "Auto-clean under 5 GB · Next Sun 03:00")
        s.schedule = CleaningSchedule()
        XCTAssertEqual(Texts.footerCaption(s, history: [], scheduleNext: nil, now: now, timeZone: utc),
                       "Auto-clean under 5 GB · Never cleaned")
    }

    func testTriggerTexts() {
        let q = Texts.notificationText(.question(ActivityReport(), freeBytes: 40 * gb, scheduled: true))
        XCTAssertEqual(q.title, "Scheduled clean — something is in use")
        XCTAssertEqual(Texts.notificationText(.cleaningStarted(.scheduled)).body, "Scheduled clean. Running the cleaners one by one.")
        var r = ActivityReport(); r.busy = [.orbstack]
        XCTAssertEqual(Texts.bannerTitle(r, scheduled: true), "Scheduled clean: OrbStack is in use")
        XCTAssertEqual(Texts.bannerTitle(r), "OrbStack is in use")
    }

    func testTotalsTexts() {
        var t = CleaningTotals()
        XCTAssertNil(Texts.totalsLine(t))
        XCTAssertNil(Texts.totalsCaption(t))
        t.since = Date(timeIntervalSince1970: 1_772_323_200)       // 1 March 2026
        t.cleans = 38
        t.freedBytes = Int64(212.4 * Double(gb))
        t.byTrigger = ["automatic": 21, "scheduled": 12, "manual": 5]
        XCTAssertEqual(Texts.totalsLine(t, timeZone: utc), "Freed 212.4 GB since March 2026")
        XCTAssertEqual(Texts.totalsCaption(t, timeZone: utc), "212.4 GB freed since Mar 2026")
        XCTAssertEqual(Texts.totalsDetail(t), "in 38 cleans: 21 low space, 12 scheduled, 5 manual")
        t.byTrigger = ["manual": 38]
        XCTAssertEqual(Texts.totalsDetail(t), "in 38 cleans")
        let p = Texts.perCleanerTotal("custom-x", CleaningTotals.PerCleaner(freedBytes: 3 * gb, runs: 1, name: "Gradle cache"))
        XCTAssertEqual(p.name, "Gradle cache")
        XCTAssertEqual(p.figure, "3.0 GB in 1 clean")
    }

    func testTrendAccessibility() {
        let pts = [FreeSpaceSample(date: now, freeBytes: Int64(3.1 * Double(gb))),
                   FreeSpaceSample(date: now.addingTimeInterval(3600), freeBytes: 47 * gb, clean: true)]
        XCTAssertEqual(Texts.trendAccessibility(pts, now: 47 * gb), "Free space over 8 weeks: lowest 3.1 GB, now 47.0 GB, 1 clean.")
        XCTAssertEqual(Texts.trendAccessibility([], now: nil), "Free space over 8 weeks: no readings yet.")
    }

    func testChartLayoutStaysInside() {
        let pts = PreviewFixtures.sampleTrend(endingAt: now, free: 38 * gb)
        let size = CGSize(width: 300, height: 34)
        let layout = TrendChart.layout(pts, from: now.addingTimeInterval(-56 * 86_400), to: now, size: size)
        XCTAssertEqual(layout.count, pts.count)
        XCTAssertTrue(layout.allSatisfy { $0.x >= 0 && $0.x <= size.width && $0.y >= 0 && $0.y <= size.height })
        XCTAssertEqual(TrendChart.layout([], from: now, to: now, size: size), [])
        // A flat line does not divide by zero.
        let flat = TrendChart.layout([FreeSpaceSample(date: now, freeBytes: 0), FreeSpaceSample(date: now, freeBytes: 0)],
                                     from: now.addingTimeInterval(-60), to: now, size: size)
        XCTAssertTrue(flat.allSatisfy { $0.y.isFinite })
    }

    func popoverHeight(_ state: AppState) -> CGFloat {
        NSHostingView(rootView: PopoverView(state: state, actions: MockActions(state: state))).fittingSize.height
    }

    /// The trend box adds about 63 pt plus the stack's spacing; with nine cleaners the panel stays far inside a 1280×720 display.
    func testTrendFitsThePanelsHeightBudget() {
        let plain = PreviewFixtures.monitoring()
        plain.unavailable = [:]
        plain.detected = .everything
        let withTrend = PreviewFixtures.monitoringWithTrend()
        withTrend.unavailable = [:]
        withTrend.detected = .everything
        XCTAssertEqual(Texts.visibleCleaners(withTrend.unavailable).count, 10)
        let h0 = popoverHeight(plain), h1 = popoverHeight(withTrend)
        print("popover height: \(h0) without the trend, \(h1) with it")
        XCTAssertLessThanOrEqual(h1 - h0, 76)
        XCTAssertGreaterThan(h1 - h0, 40)
        XCTAssertLessThanOrEqual(h1, 520)
        withTrend.trend = []
        XCTAssertEqual(popoverHeight(withTrend), h0, accuracy: 1, "no readings yet: no box")
    }

    func testHistoryAndAboutShowTheTotals() {
        let state = PreviewFixtures.monitoringWithTrend()
        XCTAssertNotNil(Texts.totalsLine(state.totals))
        XCTAssertFalse(state.totals.cleanersByFreed.isEmpty)
        XCTAssertEqual(SettingsCatalog[.schedule].pane, .automatic)
        XCTAssertEqual(SettingsCatalog.search("weekly").first?.id, .schedule)
        XCTAssertEqual(SettingsCatalog.search("schedule").first?.id, .schedule)
    }
}
