import XCTest
import CleanCore
@testable import CleanEngine

/// Damaged, concurrent and disk-full conditions for the stored data. Nothing may crash, the
/// last good copy of a file must survive a failed write, and the user's settings must not be
/// replaced by defaults without a copy kept.
final class StoreDurabilityTests: XCTestCase {
    func freshDefaults() -> UserDefaults {
        let name = "CleanEngineTests.durability.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        addTeardownBlock { d.removePersistentDomain(forName: name) }
        return d
    }

    func tempDir(in base: URL = FileManager.default.temporaryDirectory) throws -> URL {
        let u = base.appendingPathComponent("CleanEngineTests-durability-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: u) }
        return u
    }

    func rec(_ i: Int) -> RunRecord {
        RunRecord(id: UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", i))!,
                  date: Date(timeIntervalSinceReferenceDate: 788_000_000 + Double(i) * 60), trigger: .manual,
                  freeBytesBefore: 1_000, freeBytesAfter: 2_000,
                  results: [CleanerResult(cleaner: .pnpm, outcome: .success, freedBytes: 1_000, seconds: 1)])
    }

    // MARK: Settings

    /// A blob that is no longer JSON (truncated) is kept aside, and the defaults it falls back to
    /// do not switch on cleaners an existing install may have had off.
    @MainActor
    func testTruncatedSettingsAreKeptAsideAndDoNotTurnCleanersOn() throws {
        let d = freshDefaults()
        let blob = StoredDataFixtureTests.settings08
        let truncated = Data(blob.utf8.prefix(blob.utf8.count / 2))
        d.set(truncated, forKey: UserDefaultsSettingsStore.defaultKey)
        let store = UserDefaultsSettingsStore(defaults: d)
        let s = Coordinator.migrated(store.load(), store: store, hasHistory: true)
        XCTAssertEqual(d.data(forKey: UserDefaultsSettingsStore.unreadableKey), truncated, "the damaged blob is kept")
        XCTAssertTrue(s.enabledCleaners.isDisjoint(with: [.xcode, .homebrew, .docker, .trash]), "\(s.enabledCleaners)")
        XCTAssertFalse(s.orbMode.deletesVolumes)
        // A later damage does not overwrite the first copy.
        d.set(Data("x".utf8), forKey: UserDefaultsSettingsStore.defaultKey)
        _ = store.load()
        XCTAssertEqual(d.data(forKey: UserDefaultsSettingsStore.unreadableKey), truncated)
    }

    func testSettingsOfTheWrongPlistTypeDoNotCrash() {
        let d = freshDefaults()
        let store = UserDefaultsSettingsStore(defaults: d)
        for value: Any in ["a string", 42, [1, 2], ["thresholdGB": 3], Date()] {
            d.set(value, forKey: UserDefaultsSettingsStore.defaultKey)
            XCTAssertTrue(store.hasSavedSettings)
            _ = store.load()
        }
    }

    /// Wrong types in single keys (hand edits, a later version's format) cost those keys only.
    func testWrongTypesCostOnlyTheirOwnKeys() throws {
        var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(StoredDataFixtureTests.settings08.utf8)) as? [String: Any])
        obj["thresholdGB"] = "7"
        obj["enabledCleaners"] = 5
        obj["schedule"] = "weekly"
        obj["trashMinAgeDays"] = 1e30
        obj["minimumBytes"] = ["xcode": "big"]
        let d = freshDefaults()
        d.set(try JSONSerialization.data(withJSONObject: obj), forKey: UserDefaultsSettingsStore.defaultKey)
        let s = UserDefaultsSettingsStore(defaults: d).load()
        let expected = StoredDataFixtureTests.expectedSettings(.v08)
        XCTAssertEqual(s.thresholdGB, Settings().thresholdGB)
        XCTAssertEqual(s.trashMinAgeDays, Settings().trashMinAgeDays)
        XCTAssertEqual(s.warnGB, expected.warnGB)
        XCTAssertEqual(s.customCleaners, expected.customCleaners)
        XCTAssertEqual(s.orbMode, expected.orbMode)
        XCTAssertEqual(s.checkForUpdates, expected.checkForUpdates)
        XCTAssertEqual(s.scheduleLastSlot, expected.scheduleLastSlot)
    }

    /// A custom cleaner this version cannot read (a later version's kind) is not lost when this
    /// version saves the settings: a downgrade and upgrade keeps it.
    func testAnUnreadableCustomCleanerSurvivesASave() throws {
        var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(StoredDataFixtureTests.settings08.utf8)) as? [String: Any])
        var customs = try XCTUnwrap(obj["customCleaners"] as? [[String: Any]])
        customs.append(["id": "custom-99999999", "name": "From the future", "kind": "teleport", "where": "~/x"])
        obj["customCleaners"] = customs
        obj["laterVersionSetting"] = ["a": 1]
        let d = freshDefaults()
        d.set(try JSONSerialization.data(withJSONObject: obj), forKey: UserDefaultsSettingsStore.defaultKey)
        let store = UserDefaultsSettingsStore(defaults: d)
        var s = store.load()
        XCTAssertEqual(s.customCleaners.count, 2, "the readable ones load as before")
        s.thresholdGB = 9
        store.save(s)
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(d.data(forKey: UserDefaultsSettingsStore.defaultKey))) as? [String: Any])
        let names = (saved["customCleaners"] as? [[String: Any]])?.compactMap { $0["name"] as? String }
        XCTAssertEqual(names, ["Gradle caches", "Go cache", "From the future"])
        XCTAssertNotNil(saved["laterVersionSetting"], "a later version's setting is kept")
        XCTAssertEqual(store.load().thresholdGB, 9)
        // Removing every custom cleaner by hand still removes the kept one only if asked: it stays.
        XCTAssertEqual(store.load().customCleaners.count, 2)
    }

    // MARK: History

    func testHalfWrittenGarbageAndHugeLinesAreSkipped() throws {
        let dir = try tempDir()
        let store = FileHistoryStore(directory: dir)
        store.append(rec(1)); store.append(rec(2))
        var data = try Data(contentsOf: store.fileURL)
        let good = String(decoding: try JSONEncoder().encode(rec(3)), as: UTF8.self)
        data.append(Data(good.utf8.prefix(good.utf8.count / 2)))          // the end of a half-written line
        try data.write(to: store.fileURL)
        XCTAssertEqual(store.recent(limit: 10).map(\.id), [rec(2).id, rec(1).id])
        // The next append starts on a line of its own.
        store.append(rec(4))
        XCTAssertEqual(store.recent(limit: 10).map(\.id), [rec(4).id, rec(2).id, rec(1).id])
        // Invalid UTF-8, NUL bytes, a 5 MB line, a line of the wrong shape.
        var junk = try Data(contentsOf: store.fileURL)
        junk.append(contentsOf: [0xFF, 0xFE, 0x00, 0x0A])
        junk.append(Data(repeating: UInt8(ascii: "a"), count: 5_000_000)); junk.append(0x0A)
        junk.append(Data(#"{"id":1}"#.utf8)); junk.append(0x0A)
        try junk.write(to: store.fileURL)
        XCTAssertEqual(store.recent(limit: 10).count, 3)
        store.append(rec(5))
        XCTAssertEqual(store.recent(limit: 10).first?.id, rec(5).id)
    }

    func testAHugeHistoryFileIsTrimmedOnTheNextAppend() throws {
        let dir = try tempDir()
        let store = FileHistoryStore(directory: dir, maxRecords: 500)
        let line = String(decoding: try JSONEncoder().encode(rec(0)), as: UTF8.self)
        try Data((Array(repeating: line, count: 20_000).joined(separator: "\n") + "\n").utf8).write(to: store.fileURL)
        XCTAssertEqual(store.recent(limit: 5).count, 5)
        store.append(rec(1))
        let lines = try String(contentsOf: store.fileURL, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(lines.count, 500)
    }

    /// Two writers on one file (two copies of the app, or a copy and a tool): appends by one must
    /// not wipe out the other's.
    func testTwoWritersDoNotLoseEachOthersAppends() throws {
        let dir = try tempDir()
        let a = FileHistoryStore(directory: dir), b = FileHistoryStore(directory: dir)
        let n = 100
        DispatchQueue.concurrentPerform(iterations: 2 * n) { i in
            (i % 2 == 0 ? a : b).append(rec(i))
        }
        XCTAssertEqual(a.recent(limit: 1000).count, 2 * n)
    }

    /// A reader during writes always sees a whole file (the CLI's `status` while the app records).
    func testAReaderNeverSeesAPartialFile() throws {
        let dir = try tempDir()
        let w = FileHistoryStore(directory: dir), r = FileHistoryStore(directory: dir)
        for i in 0..<50 { w.append(rec(i)) }
        let stop = Locked(false), bad = Locked(0)
        let reader = Thread {
            while !stop.value {
                let n = r.recent(limit: 1000).count
                if n < 50 { bad.value += 1 }
            }
        }
        reader.start()
        for i in 50..<250 { w.append(rec(i)) }
        stop.value = true
        while !reader.isFinished { usleep(1000) }
        XCTAssertEqual(bad.value, 0)
    }

    /// A history that cannot be written at all (read-only file and folder): the clean is kept in
    /// memory, shown, and written with the next append that can be.
    func testAnUnwritableHistoryKeepsTheCleanAndWritesItLater() throws {
        let dir = try tempDir()
        let store = FileHistoryStore(directory: dir)
        store.append(rec(1))
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: store.fileURL.path)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        store.append(rec(2))
        XCTAssertEqual(store.recent(limit: 10).map(\.id), [rec(2).id, rec(1).id])
        XCTAssertEqual(FileHistoryStore(directory: dir).recent(limit: 10).count, 1, "not on disk yet")
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: store.fileURL.path)
        store.append(rec(3))
        XCTAssertEqual(FileHistoryStore(directory: dir).recent(limit: 10).map(\.id), [rec(3).id, rec(2).id, rec(1).id])
    }

    /// The preferences system drops a value it cannot write; the store notices and writes it again.
    func testASettingsSaveThatDidNotStickIsRetried() {
        final class Flaky: UserDefaults {
            var refuse = true
            override func set(_ value: Any?, forKey defaultName: String) {
                if !refuse { super.set(value, forKey: defaultName) }
            }
        }
        let name = "CleanEngineTests.flaky.\(UUID().uuidString)"
        let d = Flaky(suiteName: name)!
        defer { d.removePersistentDomain(forName: name) }
        let store = UserDefaultsSettingsStore(defaults: d)
        var s = Settings(); s.thresholdGB = 3
        store.save(s)
        XCTAssertEqual(store.load(), Settings())
        store.retryPendingSave()
        XCTAssertEqual(store.load(), Settings())
        d.refuse = false
        store.retryPendingSave()
        XCTAssertEqual(store.load(), s)
    }

    // MARK: Totals and trend

    /// One damaged reading does not cost the whole 90-day trend.
    func testOneBadTrendSampleCostsOnlyItself() throws {
        let dir = try tempDir()
        try Data(#"{"samples":[{"free":3100000000,"t":1766303600},{"free":"x","t":1766303700},{"c":true,"free":4600000000,"t":1766307213}],"version":1}"#.utf8)
            .write(to: dir.appendingPathComponent("trend.json"))
        XCTAssertEqual(FileTrendStore(directory: dir).load().count, 2)
    }

    // MARK: Disk full

    /// Runs only with `CMM_FULL_VOLUME` set to a folder on a small volume this test may fill:
    ///   hdiutil create -size 2m -fs HFS+ -volname CMMFull full.dmg
    ///   hdiutil attach -nobrowse -mountpoint <dir> full.dmg
    ///   CMM_FULL_VOLUME=<dir> swift test --filter StoreDurabilityTests
    func testDiskFull() throws {
        guard let path = ProcessInfo.processInfo.environment["CMM_FULL_VOLUME"] else {
            throw XCTSkip("set CMM_FULL_VOLUME to a scratch volume")
        }
        let fm = FileManager.default
        let dir = try tempDir(in: URL(fileURLWithPath: path))
        let history = FileHistoryStore(directory: dir), totals = FileTotalsStore(directory: dir)
        let trend = FileTrendStore(directory: dir), logs = FileLogStore(directory: dir.appendingPathComponent("logs"))
        for i in 0..<40 { history.append(rec(i)) }
        totals.save(CleaningTotals.of(history.recent(limit: 500)))
        let samples = (0..<300).map { FreeSpaceSample(date: Date(timeIntervalSinceReferenceDate: 788_000_000 + Double($0) * 3600), freeBytes: Int64($0)) }
        trend.save(samples)
        let log = CleanerLog(cleaner: .pnpm, runID: UUID(), trigger: .manual, startedAt: Date(timeIntervalSinceReferenceDate: 788_000_000),
                             finishedAt: Date(timeIntervalSinceReferenceDate: 788_000_010), outcome: .success, lines: ["one"])
        logs.save(log)
        // Settings in a preferences file on the same volume (an absolute-path suite).
        let prefsPath = dir.appendingPathComponent("prefs.plist").path
        let prefs = try XCTUnwrap(UserDefaults(suiteName: prefsPath))
        let settingsStore = UserDefaultsSettingsStore(defaults: prefs)
        let settings = StoredDataFixtureTests.expectedSettings(.v08)
        settingsStore.save(settings)
        XCTAssertEqual(settingsStore.load(), settings)
        let before = (history: try Data(contentsOf: history.fileURL), totals: try Data(contentsOf: totals.fileURL),
                      trend: try Data(contentsOf: trend.fileURL))
        let listing = Set(try fm.contentsOfDirectory(atPath: dir.path))

        // Fill the volume to the last byte.
        let filler = dir.appendingPathComponent("filler")
        fm.createFile(atPath: filler.path, contents: nil)
        let h = try FileHandle(forWritingTo: filler)
        for size in [1 << 20, 1 << 16, 1 << 12, 512, 1] {
            while (try? h.write(contentsOf: Data(count: size))) != nil {}
        }
        try? h.close()
        let free = try URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity ?? -1
        print("disk full: \(free) bytes free")

        // Every write fails; nothing crashes and every last good copy stays.
        var changed = settings
        changed.thresholdGB = 3
        changed.moleKeepPaths = Array(repeating: String(repeating: "k", count: 200), count: 50)   // larger than any slack
        settingsStore.save(changed)
        let afterFailedSave = settingsStore.load()
        print("settings after a save on a full disk: thresholdGB \(afterFailedSave.thresholdGB)")
        history.append(rec(100))
        totals.save(CleaningTotals())
        trend.save([])
        var big = log; big.lines = Array(repeating: String(repeating: "x", count: 100), count: 5_000)
        logs.save(big)
        // The history keeps every old line; the new one fits in place (the file's last block) or waits.
        XCTAssertEqual(try Data(contentsOf: history.fileURL).prefix(before.history.count), before.history, "history intact")
        XCTAssertEqual(try Data(contentsOf: totals.fileURL), before.totals, "totals intact")
        XCTAssertEqual(try Data(contentsOf: trend.fileURL), before.trend, "trend intact")
        XCTAssertEqual(logs.loadAll()[.pnpm], log, "log intact")
        XCTAssertEqual(history.recent(limit: 500).count, 41, "the clean shows in History meanwhile")
        XCTAssertEqual(history.recent(limit: 1).first?.id, rec(100).id)
        XCTAssertEqual(totals.load()?.cleans, 40)
        XCTAssertEqual(trend.load().count, 300)
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: dir.path)), listing.union(["filler"]), "no temporary files left behind")

        // The clean that could not be written is not lost: once a little space is back it is recorded.
        try fm.removeItem(at: filler)
        settingsStore.retryPendingSave()
        XCTAssertEqual(settingsStore.load(), changed, "the save the disk refused is written once there is space")
        XCTAssertEqual(UserDefaultsSettingsStore(defaults: try XCTUnwrap(UserDefaults(suiteName: prefsPath))).load(), changed)
        history.append(rec(101))
        let ids = history.recent(limit: 500).map(\.id)
        XCTAssertEqual(ids.first, rec(101).id)
        XCTAssertTrue(ids.contains(rec(100).id), "the clean recorded while the disk was full is kept")
    }
}
