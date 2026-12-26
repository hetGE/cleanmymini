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
        d.set(Data("not json".utf8), forKey: UserDefaultsSettingsStore.defaultKey)
        XCTAssertEqual(store.load(), Settings())
        d.set("a string", forKey: UserDefaultsSettingsStore.defaultKey)
        XCTAssertEqual(store.load(), Settings())
        // Partial blob from an older version, with one bad value: known good keys survive.
        d.set(Data(#"{"thresholdGB": 3, "orbMode": "bogus", "stopAtTargetGB": 9, "unknown": 1}"#.utf8),
              forKey: UserDefaultsSettingsStore.defaultKey)
        var expected = Settings(); expected.thresholdGB = 3; expected.stopAtTargetGB = 9
        XCTAssertEqual(store.load(), expected)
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
}
