import XCTest
import CleanCore
@testable import CleanEngine

/// 0.6: running totals (survive the history's trimming) and the free-space trend file.
final class TotalsTrendTests: XCTestCase {
    var dir: URL!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("cmm-totals-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    func record(_ day: Double, freed: Int64, trigger: RunTrigger = .scheduled, name: String? = nil,
                cleaner: CleanerID = .xcode) -> RunRecord {
        RunRecord(date: Date(timeIntervalSince1970: 1_800_000_000 + day * 86_400), trigger: trigger,
                  freeBytesBefore: 10 * GB, freeBytesAfter: 10 * GB + freed,
                  results: [CleanerResult(cleaner: cleaner, outcome: .success, freedBytes: freed, name: name),
                            CleanerResult(cleaner: .pnpm, outcome: .skipped("in use"))])
    }

    func testFreedUsesTheFigureHistoryShows() {
        var r = record(0, freed: 3 * GB)
        XCTAssertEqual(r.freedBytes, 3 * GB)
        // Free space fell during the clean (something else wrote): the steps' own gains count.
        r.freeBytesAfter = r.freeBytesBefore - GB
        r.results[0].freedBytes = 2 * GB
        XCTAssertEqual(r.freedBytes, 2 * GB)
    }

    func testTotalsAddUpPerCleanerAndTrigger() {
        let t = CleaningTotals.of([record(2, freed: 2 * GB, trigger: .manual), record(0, freed: 5 * GB),
                                   record(1, freed: GB, name: "Gradle cache", cleaner: "custom-gradle")])
        XCTAssertEqual(t.cleans, 3)
        XCTAssertEqual(t.freedBytes, 8 * GB)
        XCTAssertEqual(t.since, record(0, freed: 0).date)
        XCTAssertEqual(t.through, record(2, freed: 0).date)
        XCTAssertEqual(t.byTrigger, ["scheduled": 2, "manual": 1])
        XCTAssertEqual(t.perCleaner["xcode"], CleaningTotals.PerCleaner(freedBytes: 7 * GB, runs: 2))
        XCTAssertEqual(t.perCleaner["custom-gradle"]?.name, "Gradle cache")
        XCTAssertNil(t.perCleaner["pnpm"], "a skipped step freed nothing and did not run")
        XCTAssertEqual(t.cleanersByFreed.map(\.0), ["xcode", "custom-gradle"])
    }

    func testTotalsOutliveTheHistorysTrimming() {
        let history = FileHistoryStore(directory: dir, maxRecords: 3)
        let totals = FileTotalsStore(directory: dir)
        // An install from before 0.6: history only.
        for i in 0..<2 { history.append(record(Double(i), freed: GB)) }
        var t = Coordinator.loadedTotals(totals, history: history)
        XCTAssertEqual(t.cleans, 2)
        XCTAssertEqual(totals.load(), t, "built once and saved")
        // From now on each clean is added as it is recorded, while the history keeps only 3.
        for i in 2..<6 {
            let r = record(Double(i), freed: GB)
            history.append(r)
            t.add(r)
            totals.save(t)
        }
        XCTAssertEqual(history.recent(limit: 100).count, 3)
        let reloaded = Coordinator.loadedTotals(totals, history: history)
        XCTAssertEqual(reloaded.cleans, 6)
        XCTAssertEqual(reloaded.freedBytes, 6 * GB)
        XCTAssertEqual(reloaded.since, record(0, freed: 0).date, "since the first recorded clean")
    }

    func testTotalsCatchUpWithACleanTheyMissed() {
        let history = FileHistoryStore(directory: dir)
        let totals = FileTotalsStore(directory: dir)
        history.append(record(0, freed: GB))
        _ = Coordinator.loadedTotals(totals, history: history)
        history.append(record(1, freed: 2 * GB))        // the app quit before writing the totals
        let t = Coordinator.loadedTotals(totals, history: history)
        XCTAssertEqual(t.cleans, 2)
        XCTAssertEqual(t.freedBytes, 3 * GB)
        XCTAssertEqual(Coordinator.loadedTotals(totals, history: history), t, "not counted twice")
    }

    func testDamagedTotalsAreRebuiltFromHistory() throws {
        let history = FileHistoryStore(directory: dir)
        let totals = FileTotalsStore(directory: dir)
        history.append(record(0, freed: GB))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{not json".utf8).write(to: totals.fileURL)
        XCTAssertNil(totals.load())
        XCTAssertEqual(Coordinator.loadedTotals(totals, history: history).cleans, 1)
        XCTAssertEqual(totals.load()?.cleans, 1)
    }

    func testEmptyHistoryHasNoTotals() {
        let t = Coordinator.loadedTotals(FileTotalsStore(directory: dir), history: FileHistoryStore(directory: dir))
        XCTAssertTrue(t.isEmpty)
        XCTAssertNil(t.since)
    }

    // MARK: Trend

    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func sample(_ hours: Double, _ gb: Double, clean: Bool = false) -> FreeSpaceSample {
        FreeSpaceSample(date: t0.addingTimeInterval(hours * 3600), freeBytes: Int64(gb * Double(GB)), clean: clean)
    }

    func testSamplesAtMostHourly() {
        XCTAssertTrue(TrendRules.wantsSample([], now: t0))
        XCTAssertFalse(TrendRules.wantsSample([sample(0, 10)], now: t0.addingTimeInterval(3599)))
        XCTAssertTrue(TrendRules.wantsSample([sample(0, 10)], now: t0.addingTimeInterval(3600)))
    }

    func testBoundedToNinetyDaysAndThinnedAfterTwoWeeks() {
        // Hourly for 120 days.
        var s: [FreeSpaceSample] = []
        for h in 0..<(120 * 24) { s.append(sample(Double(h), 50 - Double(h % 24), clean: h == 100 * 24 + 5)) }
        let now = s.last!.date
        let p = TrendRules.pruned(s, now: now)
        XCTAssertGreaterThanOrEqual(p.first!.date, now.addingTimeInterval(-90 * 86_400))
        let fine = p.filter { $0.date >= now.addingTimeInterval(-14 * 86_400) }
        XCTAssertEqual(fine.count, 14 * 24 + 1, "the last two weeks stay hourly")
        let coarse = p.filter { $0.date < now.addingTimeInterval(-14 * 86_400) }
        XCTAssertLessThanOrEqual(coarse.count, 76 * 4 + 2, "older: one per 6 hours")
        XCTAssertLessThan(p.count, 700)
        XCTAssertTrue(coarse.allSatisfy { Double($0.freeBytes) / Double(GB) <= 45 }, "each slice keeps its lowest reading")
        XCTAssertEqual(p.filter(\.clean).count, 1, "a clean in a thinned slice stays marked")
        // Pruning again changes nothing.
        XCTAssertEqual(TrendRules.pruned(p, now: now), p)
    }

    func testClockSetBackDropsReadingsFromTheFuture() {
        let s = [sample(0, 10), sample(1, 11), sample(2, 12)]
        let after = TrendRules.appending(sample(0.5, 9), to: s)
        XCTAssertEqual(after.map(\.date), [sample(0, 0).date, sample(0.5, 0).date])
    }

    func testChartPointsCoverEightWeeks() {
        var s: [FreeSpaceSample] = []
        for h in 0..<(70 * 24) { s.append(sample(Double(h), 30 + Double(h % 50) / 10, clean: h % (7 * 24) == 3)) }
        let now = s.last!.date
        let pts = TrendRules.chartPoints(s, now: now)
        XCTAssertLessThanOrEqual(pts.count, 112)
        XCTAssertGreaterThan(pts.count, 100)
        XCTAssertGreaterThanOrEqual(pts.first!.date, now.addingTimeInterval(-56 * 86_400))
        XCTAssertEqual(pts.filter(\.clean).count, 8, "every weekly clean is still marked")
    }

    func testTrendFileRoundTripsAndADamagedOneStartsOver() throws {
        let store = FileTrendStore(directory: dir)
        XCTAssertEqual(store.load(), [])
        let s = [sample(0, 10), sample(1, 11, clean: true)]
        store.save(s)
        XCTAssertEqual(store.load(), s)
        let text = String(decoding: try Data(contentsOf: store.fileURL), as: UTF8.self)
        XCTAssertTrue(text.contains(#""c":true"#) && !text.contains("Users"), "compact, nothing personal: \(text)")
        try Data("garbage".utf8).write(to: store.fileURL)
        XCTAssertEqual(store.load(), [])
        store.save([sample(3, 3)])
        XCTAssertEqual(store.load().count, 1)
    }
}

/// 0.6: the engine records totals and the trend.
@MainActor
final class TotalsTrendCoordinatorTests: XCTestCase {
    func testACleanAddsToTotalsAndMarksTheTrend() async {
        let disk = FakeDisk(); disk.setGB(3)
        let runner = FakeRunner(disk: disk)
        runner.freedPerCleaner.value = [.orbstack: 4 * GB]
        let clock = FakeClock()
        let trend = InMemoryTrendStore()
        let totals = InMemoryTotalsStore()
        let state = AppState()
        let c = Coordinator(state: state, disk: disk, probe: FakeProbe(), runner: runner, settingsStore: MemorySettingsStore(),
                            history: MemoryHistoryStore(), totals: totals, trend: trend, notifier: FakeNotifier(), clock: clock)
        await c.tick()
        XCTAssertEqual(state.trend.count, 1, "the first reading")
        clock.advance(60)
        await c.tick()                                 // second low reading: cleans
        XCTAssertEqual(state.totals.cleans, 1)
        XCTAssertEqual(state.totals.freedBytes, 4 * GB)
        XCTAssertEqual(totals.load()?.cleans, 1)
        XCTAssertEqual(state.trend.count, 2, "a reading right after the clean, within the hour")
        XCTAssertTrue(state.trend.last!.clean)
        XCTAssertEqual(trend.load(), state.trend)
        clock.advance(600)
        await c.tick()
        XCTAssertEqual(state.trend.count, 2, "no more than one reading an hour")
        clock.advance(3600)
        await c.tick()
        XCTAssertEqual(state.trend.count, 3)
    }
}
