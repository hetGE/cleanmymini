import XCTest
import CleanCore
@testable import CleanEngine

final class StoreTests: XCTestCase {
    func freshDefaults() -> UserDefaults {
        let name = "CleanEngineTests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        addTeardownBlock { d.removePersistentDomain(forName: name) }
        return d
    }

    func tempDir() -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("CleanEngineTests-\(UUID().uuidString)/nested")
        addTeardownBlock { try? FileManager.default.removeItem(at: u.deletingLastPathComponent()) }
        return u
    }

    func testSettingsRoundTrip() {
        let store = UserDefaultsSettingsStore(defaults: freshDefaults())
        XCTAssertEqual(store.load(), Settings())
        var s = Settings()
        s.thresholdGB = 7; s.orbMode = .prune; s.enabledCleaners = [.pnpm]; s.stopAtTargetGB = 12
        store.save(s)
        XCTAssertEqual(store.load(), s)
    }

    func testSettingsCorruptAndPartial() {
        let d = freshDefaults()
        let store = UserDefaultsSettingsStore(defaults: d)
        // Unreadable: an existing install's defaults (the cleaners of 0.4 and later off, announced).
        d.set(Data("not json".utf8), forKey: UserDefaultsSettingsStore.defaultKey)
        XCTAssertEqual(store.load(), UserDefaultsSettingsStore.unreadableFallback())
        d.set("a string", forKey: UserDefaultsSettingsStore.defaultKey)
        XCTAssertEqual(store.load(), UserDefaultsSettingsStore.unreadableFallback())
        // Partial blob from an older version, with one bad value: known good keys survive.
        d.set(Data(#"{"thresholdGB": 3, "orbMode": "bogus", "stopAtTargetGB": 9, "unknown": 1}"#.utf8),
              forKey: UserDefaultsSettingsStore.defaultKey)
        var expected = Settings(); expected.thresholdGB = 3; expected.stopAtTargetGB = 9
        expected.unknownKeys = ["unknown": .int(1)]   // a later version's key: kept, written back
        expected.applyUpgradeDefaults()          // a blob from before 0.4: its new cleaners stay off
        XCTAssertEqual(store.load(), expected)
    }

    /// 0.8 added `checkForUpdates`: a blob saved by 0.7 (no such key) loads with it on, and
    /// everything it had stays; off round-trips.
    func testSettingsFrom07CheckForUpdates() throws {
        let d = freshDefaults()
        let store = UserDefaultsSettingsStore(defaults: d)
        var old = Settings()
        old.thresholdGB = 8
        old.schedule = CleaningSchedule(kind: .weekly, weekday: 1, hour: 3, minute: 0)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any])
        XCTAssertNotNil(json.removeValue(forKey: "checkForUpdates"))
        d.set(try JSONSerialization.data(withJSONObject: json), forKey: UserDefaultsSettingsStore.defaultKey)
        let loaded = store.load()
        XCTAssertTrue(loaded.checkForUpdates)
        XCTAssertEqual(loaded.thresholdGB, 8)
        XCTAssertEqual(loaded.schedule, old.schedule)
        var off = loaded
        off.checkForUpdates = false
        store.save(off)
        XCTAssertFalse(store.load().checkForUpdates)
    }

    func rec(_ i: Int) -> RunRecord {
        RunRecord(id: UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", i))!, date: Date(timeIntervalSince1970: Double(i)), trigger: i % 2 == 0 ? .manual : .automatic,
                  freeBytesBefore: Int64(i), freeBytesAfter: Int64(i * 2),
                  results: [CleanerResult(cleaner: .pnpm, outcome: .failed("x"), freedBytes: 5, seconds: 1.5)])
    }

    func testHistoryRoundTripCreatesFolder() {
        let dir = tempDir()
        let store = FileHistoryStore(directory: dir)
        XCTAssertEqual(store.recent(limit: 10), [])
        store.append(rec(1)); store.append(rec(2))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("history.jsonl").path))
        XCTAssertEqual(store.recent(limit: 10), [rec(2), rec(1)])
        XCTAssertEqual(store.recent(limit: 1), [rec(2)])
        XCTAssertEqual(FileHistoryStore(directory: dir).recent(limit: 10).count, 2)
    }

    func testHistoryToleratesBadLines() throws {
        let dir = tempDir()
        let store = FileHistoryStore(directory: dir)
        store.append(rec(1))
        let url = dir.appendingPathComponent("history.jsonl")
        let h = try FileHandle(forWritingTo: url); h.seekToEndOfFile()
        h.write(Data("{garbage\n\n{\"id\":1}\n".utf8)); try h.close()
        store.append(rec(2))
        XCTAssertEqual(store.recent(limit: 10), [rec(2), rec(1)])
    }

    func testHistoryCap() {
        let store = FileHistoryStore(directory: tempDir(), maxRecords: 500)
        for i in 0..<505 { store.append(rec(i)) }
        let all = store.recent(limit: 1000)
        XCTAssertEqual(all.count, 500)
        XCTAssertEqual(all.first, rec(504))
        XCTAssertEqual(all.last, rec(5))
    }
}

/// Read-only smoke tests against the real system.
final class SystemSmokeTests: XCTestCase {
    func testRealDiskReader() throws {
        let d = try SystemDiskReader().read()
        XCTAssertGreaterThan(d.freeBytes, 0)
        XCTAssertGreaterThan(d.totalBytes, d.freeBytes)
        let sim = try SystemDiskReader(simulatedFreeBytes: 4 * GB).read()
        XCTAssertEqual(sim.freeBytes, 4 * GB)
        XCTAssertEqual(sim.totalBytes, d.totalBytes)
        XCTAssertEqual(SystemDiskReader.simulatedFreeBytes(from: ["app", "--simulate-free-gb", "4.5"]), Int64(4.5 * Double(GB)))
        XCTAssertNil(SystemDiskReader.simulatedFreeBytes(from: ["app"]))
    }

    func testRealProbeReadOnly() async {
        let r = await SystemActivityProbe().probe()
        XCTAssertGreaterThanOrEqual(r.runningContainers, 0)
        print("probe:", r.orbStackRunning, r.runningContainers, r.agentSessions, r.busy, r.reasons, r.secondsSinceUserInput as Any)
    }

    // MARK: Logs

    func logTempDir() -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("CleanEngineTests-\(UUID().uuidString)/logs")
        addTeardownBlock { try? FileManager.default.removeItem(at: u.deletingLastPathComponent()) }
        return u
    }

    func testLogStoreRoundTripOneFilePerCleaner() throws {
        let dir = logTempDir()
        let store = FileLogStore(directory: dir)
        XCTAssertTrue(store.loadAll().isEmpty)
        var log = CleanerLog(cleaner: .pnpm, runID: UUID(), trigger: .manual,
                             startedAt: Date(timeIntervalSince1970: 1_800_000_000),
                             finishedAt: Date(timeIntervalSince1970: 1_800_000_007),
                             outcome: .failed("exit 1"), freedBytes: 5)
        log.append("Started"); log.append("line two")
        store.save(log)
        let other = CleanerLog(cleaner: .orbstack, runID: UUID(), trigger: .automatic, startedAt: Date(timeIntervalSince1970: 1),
                               finishedAt: Date(timeIntervalSince1970: 2), outcome: .skipped("in use"))
        store.save(other)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("pnpm.json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("orbstack.json").path))
        let loaded = FileLogStore(directory: dir).loadAll()
        XCTAssertEqual(loaded[.pnpm], log)
        XCTAssertEqual(loaded[.orbstack], other)

        // A newer save replaces the file.
        var newer = log; newer.runID = UUID(); newer.lines = ["only"]
        store.save(newer)
        XCTAssertEqual(store.loadAll()[.pnpm], newer)
    }

    func testLogStoreIgnoresUnreadableFiles() throws {
        let dir = logTempDir()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: dir.appendingPathComponent("pnpm.json"))
        // A valid log stored under the wrong cleaner's name is ignored too.
        let misplaced = CleanerLog(cleaner: .orbstack, runID: UUID(), trigger: .manual, startedAt: Date())
        try JSONEncoder().encode(misplaced).write(to: dir.appendingPathComponent("powerlog.json"))
        XCTAssertTrue(FileLogStore(directory: dir).loadAll().isEmpty)
    }

    func testLogStoreDefaultDirectoryIsNextToHistory() {
        XCTAssertEqual(FileLogStore.defaultDirectory.deletingLastPathComponent().standardizedFileURL,
                       FileHistoryStore.defaultDirectory.standardizedFileURL)
        XCTAssertEqual(FileLogStore.defaultDirectory.lastPathComponent, "logs")
    }

    func testCleanerLogCapsLinesAndCountsDropped() {
        var log = CleanerLog(cleaner: .pnpm, runID: UUID(), trigger: .manual, startedAt: Date())
        for i in 0..<(CleanerLog.maxLines + 7) { log.append("l\(i)") }
        XCTAssertEqual(log.lines.count, CleanerLog.maxLines)
        XCTAssertEqual(log.droppedLines, 7)
        XCTAssertEqual(log.lines.first, "l7")
    }
}
