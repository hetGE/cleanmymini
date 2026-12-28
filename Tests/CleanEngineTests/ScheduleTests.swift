import XCTest
import CleanCore
@testable import CleanEngine

/// 0.6: when scheduled cleans fall due (pure, with a pinned calendar).
final class ScheduleCalendarTests: XCTestCase {
    func calendar(_ tz: String) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: tz)!
        return c
    }

    func date(_ s: String, _ tz: String) -> Date {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: tz)!
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.date(from: s)!
    }

    func show(_ d: Date?, _ tz: String) -> String {
        guard let d else { return "nil" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: tz)!
        f.dateFormat = "EEE yyyy-MM-dd HH:mm zzz"
        return f.string(from: d)
    }

    let sundays3 = CleaningSchedule(kind: .weekly, weekday: 1, hour: 3, minute: 0)

    func testWeeklyNextAndLatest() {
        let tz = "Europe/Berlin", cal = calendar(tz)
        // Wednesday 30 Dec 2026, 10:00.
        let now = date("2026-12-30 10:00", tz)
        XCTAssertEqual(show(ScheduleCalendar.nextSlot(after: now, sundays3, calendar: cal), tz), "Sun 2027-01-03 03:00 GMT+1")
        XCTAssertEqual(show(ScheduleCalendar.latestSlot(atOrBefore: now, sundays3, calendar: cal), tz), "Sun 2026-12-27 03:00 GMT+1")
        // Exactly at the slot: it is the latest, and the next is a week on.
        let at = date("2027-01-03 03:00", tz)
        XCTAssertEqual(ScheduleCalendar.latestSlot(atOrBefore: at, sundays3, calendar: cal), at)
        XCTAssertEqual(show(ScheduleCalendar.nextSlot(after: at, sundays3, calendar: cal), tz), "Sun 2027-01-10 03:00 GMT+1")
        XCTAssertNil(ScheduleCalendar.nextSlot(after: now, CleaningSchedule(), calendar: cal), "off has no slots")
    }

    func testMonthlyAcrossMonthLengths() {
        let tz = "America/New_York", cal = calendar(tz)
        let day28 = CleaningSchedule(kind: .monthly, dayOfMonth: 28, hour: 22, minute: 30)
        var t = date("2027-01-29 00:00", tz)
        var got: [String] = []
        for _ in 0..<4 {
            let n = ScheduleCalendar.nextSlot(after: t, day28, calendar: cal)!
            got.append(show(n, tz))
            t = n
        }
        XCTAssertEqual(got, ["Sun 2027-02-28 22:30 EST", "Sun 2027-03-28 22:30 EDT",
                             "Wed 2027-04-28 22:30 EDT", "Fri 2027-05-28 22:30 EDT"])
        let first = CleaningSchedule(kind: .monthly, dayOfMonth: 1, hour: 3, minute: 0)
        XCTAssertEqual(show(ScheduleCalendar.nextSlot(after: date("2027-12-01 03:00", tz), first, calendar: cal), tz),
                       "Sat 2028-01-01 03:00 EST", "across the year")
        // Leap year: February 2028 has 29 days; day 28 is still once.
        XCTAssertEqual(show(ScheduleCalendar.nextSlot(after: date("2028-02-28 23:00", tz), day28, calendar: cal), tz),
                       "Tue 2028-03-28 22:30 EDT")
        XCTAssertEqual(CleaningSchedule(kind: .monthly, dayOfMonth: 31).validated.dayOfMonth, 28, "never a day some months lack")
    }

    func testDSTForwardSkippedTimeRunsAtTheNextTimeThatExists() {
        // Europe: clocks go from 02:00 to 03:00 on Sunday 28 March 2027.
        let tz = "Europe/Berlin", cal = calendar(tz)
        let s = CleaningSchedule(kind: .weekly, weekday: 1, hour: 2, minute: 30)
        let slot = ScheduleCalendar.nextSlot(after: date("2027-03-27 12:00", tz), s, calendar: cal)!
        XCTAssertEqual(show(slot, tz), "Sun 2027-03-28 03:00 GMT+2", "02:30 does not exist that night")
        XCTAssertEqual(ScheduleCalendar.latestSlot(atOrBefore: slot.addingTimeInterval(60), s, calendar: cal), slot)
        XCTAssertEqual(show(ScheduleCalendar.nextSlot(after: slot, s, calendar: cal), tz), "Sun 2027-04-04 02:30 GMT+2")
        // A 03:00 schedule on that night: once, at 03:00 summer time (one hour after 02:00 winter time).
        let s3 = sundays3
        let at3 = ScheduleCalendar.nextSlot(after: date("2027-03-28 00:00", tz), s3, calendar: cal)!
        XCTAssertEqual(show(at3, tz), "Sun 2027-03-28 03:00 GMT+2")
    }

    func testDSTBackRepeatedTimeRunsOnce() {
        // Europe: clocks go from 03:00 back to 02:00 on Sunday 31 October 2027; 02:30 happens twice.
        let tz = "Europe/Berlin", cal = calendar(tz)
        let s = CleaningSchedule(kind: .weekly, weekday: 1, hour: 2, minute: 30)
        let first = ScheduleCalendar.nextSlot(after: date("2027-10-30 12:00", tz), s, calendar: cal)!
        XCTAssertEqual(show(first, tz), "Sun 2027-10-31 02:30 GMT+2", "the first of the two")
        let next = ScheduleCalendar.nextSlot(after: first, s, calendar: cal)!
        XCTAssertEqual(show(next, tz), "Sun 2027-11-07 02:30 GMT+1", "not again an hour later")
        // An hour after the first 02:30 (the second 02:30) nothing new is owed.
        XCTAssertNil(ScheduleCalendar.dueSlot(s, lastSlot: first, now: first.addingTimeInterval(3600), calendar: cal))
    }

    func testMissedSlotsGiveOneClean() {
        let tz = "UTC", cal = calendar(tz)
        let last = date("2027-01-03 03:00", tz)              // the last clean
        let now = date("2027-01-25 09:00", tz)               // three Sundays missed (asleep, off)
        let due = ScheduleCalendar.dueSlot(sundays3, lastSlot: last, now: now, calendar: cal)
        XCTAssertEqual(show(due, tz), "Sun 2027-01-24 03:00 GMT", "only the latest")
        // Once that one is done, nothing more is owed until next Sunday.
        XCTAssertNil(ScheduleCalendar.dueSlot(sundays3, lastSlot: due, now: now, calendar: cal))
        XCTAssertNil(ScheduleCalendar.dueSlot(sundays3, lastSlot: due, now: date("2027-01-31 02:59", tz), calendar: cal))
        XCTAssertNotNil(ScheduleCalendar.dueSlot(sundays3, lastSlot: due, now: date("2027-01-31 03:00", tz), calendar: cal))
        // A schedule set after the slot (last = when it was set) owes nothing for it.
        XCTAssertNil(ScheduleCalendar.dueSlot(sundays3, lastSlot: date("2027-01-24 08:00", tz), now: now, calendar: cal))
    }

    func testClockSetBackwards() {
        let tz = "UTC", cal = calendar(tz)
        let now = date("2027-01-10 09:00", tz)
        // The last slot was recorded "in the future" (the clock was then set back a month).
        let future = date("2027-02-07 03:00", tz)
        let last = ScheduleCalendar.normalizedLastSlot(future, now: now)
        XCTAssertEqual(last, now)
        XCTAssertNil(ScheduleCalendar.dueSlot(sundays3, lastSlot: last, now: now, calendar: cal), "nothing owed at once")
        XCTAssertEqual(show(ScheduleCalendar.nextSlot(after: now, sundays3, calendar: cal), tz), "Sun 2027-01-17 03:00 GMT",
                       "the schedule goes on from the corrected clock, not from February")
        XCTAssertEqual(ScheduleCalendar.normalizedLastSlot(nil, now: now), now, "a new schedule counts from now")
        let earlier = date("2027-01-03 03:00", tz)
        XCTAssertEqual(ScheduleCalendar.normalizedLastSlot(earlier, now: now), earlier)
    }

    func testNextRunWaitsForTheCooldown() {
        let tz = "UTC", cal = calendar(tz)
        let now = date("2027-01-10 03:05", tz)
        let last = date("2027-01-03 03:00", tz)
        XCTAssertEqual(ScheduleCalendar.nextRun(sundays3, lastSlot: last, now: now, notBefore: nil, calendar: cal), now, "owed: now")
        let cooldown = date("2027-01-10 06:00", tz)
        XCTAssertEqual(ScheduleCalendar.nextRun(sundays3, lastSlot: last, now: now, notBefore: cooldown, calendar: cal), cooldown)
        XCTAssertEqual(show(ScheduleCalendar.nextRun(sundays3, lastSlot: date("2027-01-10 03:00", tz), now: now, notBefore: nil, calendar: cal), tz),
                       "Sun 2027-01-17 03:00 GMT")
        XCTAssertNil(ScheduleCalendar.nextRun(CleaningSchedule(), lastSlot: nil, now: now, notBefore: nil, calendar: cal))
    }

    func testArgumentsAndDecoding() throws {
        XCTAssertEqual(CleaningSchedule(argument: "weekly:sun:03:00"), sundays3)
        XCTAssertEqual(CleaningSchedule(argument: "weekly:wed:22:15"), CleaningSchedule(kind: .weekly, weekday: 4, hour: 22, minute: 15))
        XCTAssertEqual(CleaningSchedule(argument: "monthly:1:03:00"), CleaningSchedule(kind: .monthly, dayOfMonth: 1, hour: 3))
        XCTAssertEqual(CleaningSchedule(argument: "off"), CleaningSchedule())
        XCTAssertNil(CleaningSchedule(argument: "monthly:31:03:00"))
        XCTAssertNil(CleaningSchedule(argument: "weekly:sun:25:00"))
        XCTAssertNil(CleaningSchedule(argument: "daily"))
        // A later version's kind reads as off; out-of-range values are clamped.
        let odd = try JSONDecoder().decode(CleaningSchedule.self, from: Data(#"{"kind":"hourly","hour":40,"weekday":9}"#.utf8))
        XCTAssertEqual(odd, CleaningSchedule(kind: .off, weekday: 7, hour: 23))
    }

    func testSettingsFromBeforeTheScheduleLoadWithItOff() throws {
        // A 0.5 blob: no schedule keys.
        let blob = #"{"thresholdGB":5,"warnGB":10,"cooldownHours":6,"snoozeMinutes":30,"enabledCleaners":["pnpm"],"orbMode":"prune","knownCleaners":["powerlog","appleAI","xcode","homebrew","pnpm","orbstack","docker","trash","mole"],"cleaningReviewed":true,"customCleaners":[],"minimumBytes":{}}"#
        let s = try JSONDecoder().decode(Settings.self, from: Data(blob.utf8))
        XCTAssertEqual(s.schedule, CleaningSchedule())
        XCTAssertFalse(s.schedule.isOn)
        XCTAssertNil(s.scheduleLastSlot)
        // Round trip with a schedule.
        var t = s
        t.schedule = CleaningSchedule(kind: .monthly, dayOfMonth: 15, hour: 4, minute: 30)
        t.scheduleLastSlot = Date(timeIntervalSince1970: 1_800_000_000)
        let back = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(t))
        XCTAssertEqual(back.schedule, t.schedule)
        XCTAssertEqual(back.scheduleLastSlot, t.scheduleLastSlot)
    }

    func testOldHistoryLinesStillDecodeAndScheduledOnesRoundTrip() throws {
        let old = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","date":800000000,"trigger":"automatic","freeBytesBefore":1,"freeBytesAfter":5,"results":[]}"#
        let r = try JSONDecoder().decode(RunRecord.self, from: Data(old.utf8))
        XCTAssertEqual(r.trigger, .automatic)
        XCTAssertTrue(r.trigger.isUnattended)
        var s = r; s.trigger = .scheduled
        XCTAssertEqual(try JSONDecoder().decode(RunRecord.self, from: JSONEncoder().encode(s)).trigger, .scheduled)
        XCTAssertFalse(RunTrigger.manual.isUnattended)
    }
}

/// 0.6: scheduled cleans in the engine: same path as a low-space clean.
@MainActor
final class ScheduleCoordinatorTests: XCTestCase {
    struct SUT {
        let c: Coordinator
        let state: AppState
        let disk: FakeDisk
        let probe: FakeProbe
        let runner: FakeRunner
        let notifier: FakeNotifier
        let clock: FakeClock
        let history: MemoryHistoryStore
        let settings: MemorySettingsStore
        let trend: InMemoryTrendStore
        let totals: InMemoryTotalsStore
    }

    static var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }

    /// The fake clock starts on Friday 15 January 2027, 08:00 UTC.
    func makeSUT(schedule: CleaningSchedule = CleaningSchedule(kind: .weekly, weekday: 1, hour: 3, minute: 0),
                 lastSlot: Date? = nil, reviewed: Bool = true, history: [RunRecord] = [],
                 configure: (inout Settings) -> Void = { _ in }) -> SUT {
        var settings = Settings()
        settings.cleaningReviewed = reviewed
        settings.schedule = schedule
        settings.scheduleLastSlot = lastSlot
        configure(&settings)
        let state = AppState()
        let disk = FakeDisk(); disk.setGB(40)
        let probe = FakeProbe()
        let runner = FakeRunner(disk: disk)
        let notifier = FakeNotifier()
        let clock = FakeClock()
        let hist = MemoryHistoryStore(); hist.records.value = history
        let store = MemorySettingsStore(); store.stored.value = settings
        let trend = InMemoryTrendStore()
        let totals = InMemoryTotalsStore()
        let c = Coordinator(state: state, disk: disk, probe: probe, runner: runner, settingsStore: store,
                            history: hist, totals: totals, trend: trend, calendar: Self.utc,
                            notifier: notifier, clock: clock)
        return SUT(c: c, state: state, disk: disk, probe: probe, runner: runner, notifier: notifier, clock: clock,
                   history: hist, settings: store, trend: trend, totals: totals)
    }

    let all: [CleanerID] = [.powerlog, .appleAI, .pnpm, .orbstack]
    var start: Date { Date(timeIntervalSince1970: 1_800_000_000) }
    /// Sunday 17 January 2027, 03:00 UTC.
    var sunday: Date { start.addingTimeInterval(2 * 86_400 - 5 * 3600) }

    func testFiresAtTheStagedTimeThroughTheNormalPath() async {
        let s = makeSUT()
        await s.c.tick()
        XCTAssertEqual(s.runner.calls.value, [], "a new schedule counts from now")
        XCTAssertEqual(s.settings.stored.value.scheduleLastSlot, start)
        XCTAssertEqual(s.state.scheduleNext, sunday)
        s.clock.advance(sunday.timeIntervalSince(start) - 60)
        await s.c.tick()
        XCTAssertEqual(s.runner.calls.value, [], "a minute early")
        s.clock.advance(60)
        await s.c.tick()
        XCTAssertEqual(s.runner.calls.value, all)
        XCTAssertEqual(s.history.records.value.last?.trigger, .scheduled)
        XCTAssertEqual(s.notifier.posted.value.first, .cleaningStarted(.scheduled))
        XCTAssertEqual(s.settings.stored.value.scheduleLastSlot, sunday)
        if case .cooldown = s.state.phase {} else { XCTFail("a scheduled clean is followed by the cooldown, got \(s.state.phase)") }
        XCTAssertEqual(s.state.scheduleNext, sunday.addingTimeInterval(7 * 86_400))
        // It does not run again for the same Sunday.
        s.clock.advance(7 * 3600)
        await s.c.tick(); await s.c.tick()
        XCTAssertEqual(s.runner.calls.value, all)
    }

    func testAMissedSlotRunsOnceAtLaunch() async {
        // Last clean two Sundays before; the app starts on Friday after missing last Sunday's.
        let s = makeSUT(lastSlot: start.addingTimeInterval(-12 * 86_400))
        XCTAssertEqual(s.state.scheduleNext, start, "owed now")
        await s.c.tick()
        XCTAssertEqual(s.runner.calls.value, all)
        XCTAssertEqual(s.settings.stored.value.scheduleLastSlot, sunday.addingTimeInterval(-7 * 86_400), "last Sunday's slot is done")
        s.clock.advance(7 * 3600)                     // past the cooldown
        await s.c.tick(); await s.c.tick()
        XCTAssertEqual(s.runner.calls.value, all, "once, not once per missed Sunday")
    }

    func testBusyToolsMakeItAskAndWait() async {
        let s = makeSUT(lastSlot: start.addingTimeInterval(-6 * 86_400))
        s.probe.setBusy([.orbstack], containers: 2)
        await s.c.tick()
        XCTAssertEqual(s.runner.calls.value, [], "never interrupts a running container without asking")
        guard case .asking(let report) = s.state.phase else { return XCTFail("asks, got \(s.state.phase)") }
        XCTAssertEqual(report.busy, [.orbstack])
        XCTAssertEqual(s.state.askingFor, .scheduled)
        XCTAssertEqual(s.notifier.posted.value.last, .question(report, freeBytes: 40 * GB, scheduled: true))
        // Still busy: keeps asking, nothing runs.
        await s.c.tick()
        XCTAssertEqual(s.runner.calls.value, [])
        // "Not now" snoozes; after the snooze it asks again (the slot is still owed).
        s.c.answer(.notNow)
        guard case .snoozed = s.state.phase else { return XCTFail("snoozed, got \(s.state.phase)") }
        s.clock.advance(31 * 60)
        await s.c.tick()
        if case .asking = s.state.phase {} else { XCTFail("asks again, got \(s.state.phase)") }
        // The containers stop: it cleans everything, unattended.
        s.probe.setBusy([])
        await s.c.tick()
        XCTAssertEqual(s.runner.calls.value, all)
        XCTAssertEqual(s.history.records.value.last?.trigger, .scheduled)
    }

    func testSkipBusyRunsTheRest() async {
        let s = makeSUT(lastSlot: start.addingTimeInterval(-6 * 86_400))
        s.probe.setBusy([.pnpm])
        await s.c.tick()
        s.c.answer(.skipBusy)
        await s.c.waitForActions()
        XCTAssertEqual(s.runner.calls.value, [.powerlog, .appleAI, .orbstack])
        XCTAssertEqual(s.history.records.value.last?.results.first { $0.cleaner == .pnpm }?.outcome, .skipped("in use"))
    }

    func testWaitsForTheCooldownAfterAnotherClean() async {
        // A clean by hand two hours ago; the slot is owed now, cooldown 6 h.
        let manual = RunRecord(date: start.addingTimeInterval(-2 * 3600), trigger: .manual, freeBytesBefore: 1, freeBytesAfter: 2,
                               results: [CleanerResult(cleaner: .pnpm, outcome: .success, seconds: 60)])
        let s = makeSUT(lastSlot: start.addingTimeInterval(-6 * 86_400), history: [manual])
        await s.c.tick()
        XCTAssertEqual(s.runner.calls.value, [])
        XCTAssertEqual(s.state.scheduleNext, start.addingTimeInterval(4 * 3600 + 60))
        s.clock.advance(4 * 3600 + 61)
        await s.c.tick()
        XCTAssertEqual(s.runner.calls.value, all)
    }

    func testWaitsForTheFirstPreview() async {
        let s = makeSUT(lastSlot: start.addingTimeInterval(-6 * 86_400), reviewed: false)
        await s.c.tick()
        XCTAssertEqual(s.runner.calls.value, [])
        XCTAssertNotNil(s.state.scheduleNext)
        s.c.allowAutomaticCleaning()
        await s.c.tick()
        XCTAssertEqual(s.runner.calls.value, all)
    }

    func testCommandsNotRunByHandAndMinimumsApply() async {
        let cmd = CustomCleaner(id: "custom-cmd", name: "My command", kind: .command, command: "true")
        let s = makeSUT(lastSlot: start.addingTimeInterval(-6 * 86_400)) { st in
            st.customCleaners = [cmd]
            st.enabledCleaners.insert(cmd.id)
            st.setMinimum(.appleAI, 500_000_000)
        }
        defer { CleanerRegistry.install([]) }
        s.state.estimates[.appleAI] = 100_000_000
        await s.c.tick()
        XCTAssertEqual(s.runner.calls.value, [.powerlog, .pnpm, .orbstack])
        let results = s.history.records.value.last?.results ?? []
        XCTAssertEqual(results.first { $0.cleaner == .appleAI }?.outcome, .skipped("would free less than 500 MB"))
        XCTAssertEqual(s.state.logs[cmd.id]?.outcome, .skipped("not run by hand yet"))
    }

    func testLowSpaceComesFirstAndTheScheduleWaitsForItsCooldown() async {
        let s = makeSUT(lastSlot: start.addingTimeInterval(-6 * 86_400))
        s.disk.setGB(3)
        await s.c.tick()                              // low (1st reading); schedule owed → scheduled clean
        XCTAssertEqual(s.history.records.value.map(\.trigger), [.scheduled])
        s.clock.advance(60); s.disk.setGB(3)
        await s.c.tick(); await s.c.tick()
        XCTAssertEqual(s.history.records.value.count, 1, "cooldown after the scheduled clean")
    }

    func testChangingTheScheduleStartsCountingAgain() async {
        let s = makeSUT(schedule: CleaningSchedule(), lastSlot: nil)
        await s.c.tick()
        XCTAssertNil(s.state.scheduleNext)
        var st = s.state.settings
        st.schedule = CleaningSchedule(kind: .weekly, weekday: 6, hour: 7, minute: 0)   // Fridays 07:00, an hour ago
        s.c.updateSettings(st)
        XCTAssertEqual(s.state.settings.scheduleLastSlot, start)
        await s.c.tick()
        XCTAssertEqual(s.runner.calls.value, [], "today's 07:00 passed before it was set")
        XCTAssertEqual(s.state.scheduleNext, start.addingTimeInterval(7 * 86_400 - 3600))
        st = s.state.settings
        st.schedule = CleaningSchedule()
        s.c.updateSettings(st)
        XCTAssertNil(s.state.settings.scheduleLastSlot)
        XCTAssertNil(s.state.scheduleNext)
    }

    func testClockSetBackKeepsTheScheduleGoing() async {
        let s = makeSUT(lastSlot: start.addingTimeInterval(30 * 86_400))     // recorded "in the future"
        await s.c.tick()
        XCTAssertEqual(s.settings.stored.value.scheduleLastSlot, start)
        XCTAssertEqual(s.state.scheduleNext, sunday)
        XCTAssertEqual(s.runner.calls.value, [])
    }
}
