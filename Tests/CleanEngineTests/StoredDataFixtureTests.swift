import XCTest
import CleanCore
@testable import CleanEngine

/// Stored data written by every earlier version (0.1–0.8) loads in this one with the values the
/// user had: the settings blob (`CleanMyMini.settings.v1`), history lines, the last log of a
/// cleaner, and (0.6+) totals.json and trend.json. The same user data was saved by each version:
/// thresholds 7.5 / 15 GB, cooldown 4 h, snooze 45 min, OrbStack "ask first", Apple AI model
/// bundles kept, stop at 20 GB, no launch at login, Mole may empty the Trash, OrbStack switched
/// off; from 0.4 the Trash and Xcode on, Docker announced, Trash age 14; from 0.5 two custom
/// cleaners, minimums and options; from 0.6 a weekly schedule; from 0.8 update checks off.
final class StoredDataFixtureTests: XCTestCase {
    enum V: String, CaseIterable { case v01 = "0.1", v02 = "0.2", v03 = "0.3", v04 = "0.4", v05 = "0.5", v06 = "0.6", v07 = "0.7", v08 = "0.8"
        var minor: Int { Int(rawValue.split(separator: ".")[1])! }
    }

    static func settingsBlob(_ v: V) -> String {
        switch v {
        case .v01: settings01; case .v02: settings02; case .v03: settings03; case .v04: settings04
        case .v05: settings05; case .v06: settings06; case .v07: settings07; case .v08: settings08
        }
    }
    static func historyLines(_ v: V) -> [String] {
        switch v {
        case .v01: history01; case .v02: history02; case .v03: history03; case .v04: history04
        case .v05: history05; case .v06: history06; case .v07: history07; case .v08: history08
        }
    }
    static func logFile(_ v: V) -> String {
        switch v {
        case .v01: log01; case .v02: log02; case .v03: log03; case .v04: log04
        case .v05: log05; case .v06: log06; case .v07: log07; case .v08: log08
        }
    }

    static let t0 = Date(timeIntervalSinceReferenceDate: 788_000_000)
    static let gradle = CustomCleaner(id: "custom-0a1b2c3d", name: "Gradle caches", folder: "~/.gradle/caches",
                                      olderThanDays: 30, namePattern: "*.lock", busyProcessNames: ["java"])
    static let goCache = CustomCleaner(id: "custom-4e5f6a7b", name: "Go cache", kind: .command, command: "go clean -cache",
                                       previewCommand: "du -sh ~/Library/Caches/go-build", timeoutMinutes: 20, ranByHand: true)

    /// What this version must make of version `v`'s blob.
    static func expectedSettings(_ v: V) -> Settings {
        var s = Settings()
        s.thresholdGB = 7.5; s.warnGB = 15; s.cooldownHours = 4; s.snoozeMinutes = 45
        s.orbMode = .confirmFirst
        s.appleAIIncludeModelBundles = false
        s.stopAtTargetGB = 20
        s.launchAtLogin = false
        s.autoCleanEnabled = true
        s.moleLeaveTrash = false
        s.cleaningReviewed = v.minor >= 2
        if v.minor >= 4 {
            s.enabledCleaners = [.powerlog, .appleAI, .pnpm, .mole, .xcode, .trash]
            s.trashMinAgeDays = 14
            s.newCleanersNotice = [.docker]
        } else {
            // Cleaners added in 0.4 stay off for an existing install and are announced once.
            s.enabledCleaners = [.powerlog, .appleAI, .pnpm, .mole]
            s.newCleanersNotice = [.xcode, .homebrew, .docker, .trash]
        }
        if v.minor >= 5 {
            s.customCleaners = [gradle, goCache]
            s.enabledCleaners.formUnion([gradle.id, goCache.id])
            s.minimumBytes = ["xcode": 500_000_000, gradle.id.rawValue: 100_000_000]
            s.xcodeKeepDerivedDays = 7; s.brewPruneDays = 30; s.pnpmKeepStore = true
            s.moleKeepPaths = ["~/Library/Caches/keep-me"]
        }
        if v.minor >= 6 {
            s.schedule = CleaningSchedule(kind: .weekly, weekday: 2, hour: 4, minute: 30)
            s.scheduleLastSlot = t0.addingTimeInterval(-3600)
        }
        s.checkForUpdates = v.minor < 8
        // 1.1: System leftovers is new to every earlier version: off, and announced once.
        s.newCleanersNotice.insert(.systemLeftovers)
        return s
    }

    func freshDefaults() -> UserDefaults {
        let name = "CleanEngineTests.fixtures.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        addTeardownBlock { d.removePersistentDomain(forName: name) }
        return d
    }

    func tempDir() throws -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("CleanEngineTests-fixtures-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: u) }
        return u
    }

    // MARK: Settings

    func testSettingsOfEveryVersionDecode() throws {
        for v in V.allCases {
            let s = try JSONDecoder().decode(Settings.self, from: Data(Self.settingsBlob(v).utf8))
            XCTAssertEqual(s, Self.expectedSettings(v), "settings of \(v.rawValue)")
        }
    }

    @MainActor
    func testSettingsOfEveryVersionLoadThroughTheStoreAndSurviveASave() throws {
        for v in V.allCases {
            let d = freshDefaults()
            d.set(Data(Self.settingsBlob(v).utf8), forKey: UserDefaultsSettingsStore.defaultKey)
            let store = UserDefaultsSettingsStore(defaults: d)
            XCTAssertTrue(store.hasSavedSettings)
            let loaded = store.load()
            XCTAssertEqual(loaded, Self.expectedSettings(v), "store, \(v.rawValue)")
            // An install with history keeps them as they are (already reviewed, or reviewed now).
            let migrated = Coordinator.migrated(loaded, store: store, hasHistory: true)
            var expected = Self.expectedSettings(v)
            expected.cleaningReviewed = true
            XCTAssertEqual(migrated, expected, "migrated, \(v.rawValue)")
            // Saved by this version and loaded again: nothing moves.
            store.save(migrated)
            XCTAssertEqual(store.load(), expected, "round trip, \(v.rawValue)")
        }
    }

    /// One wrong value in a real old blob sends it through the store's key-by-key path; every other
    /// value of that version must survive it.
    func testEveryVersionsBlobWithOneBadValueKeepsTheRest() throws {
        for v in V.allCases {
            var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(Self.settingsBlob(v).utf8)) as? [String: Any])
            obj["warnGB"] = "fifteen"
            let d = freshDefaults()
            d.set(try JSONSerialization.data(withJSONObject: obj), forKey: UserDefaultsSettingsStore.defaultKey)
            var expected = Self.expectedSettings(v)
            expected.warnGB = Settings().warnGB
            XCTAssertEqual(UserDefaultsSettingsStore(defaults: d).load(), expected, "fallback, \(v.rawValue)")
        }
    }

    /// 1.0 (build 11) wrote the same keys as 0.8. Its blob gets System leftovers off and announced,
    /// the default age (7 days) and the log archives kept; a stored age other than 1, 7 or 30 reads as 7.
    func testSettingsOf10GetSystemLeftoversOffWithDefaults() throws {
        let s = try JSONDecoder().decode(Settings.self, from: Data(Self.settings10.utf8))
        XCTAssertFalse(s.enabledCleaners.contains(.systemLeftovers))
        XCTAssertTrue(s.newCleanersNotice.contains(.systemLeftovers))
        XCTAssertEqual(s.systemLeftoversStaleDays, 7)
        XCTAssertFalse(s.systemLeftoversIncludeLogStore)
        XCTAssertTrue(s.enabledCleaners.isSuperset(of: [.powerlog, .appleAI, .xcode, .trash]), "1.0's own choices stay")
        // A new install has it on.
        XCTAssertTrue(Settings().enabledCleaners.contains(.systemLeftovers))
        XCTAssertTrue(Settings().newCleanersNotice.isEmpty)
        // 1.1's own values round-trip; odd ones fall back.
        var mine = s
        mine.systemLeftoversStaleDays = 1
        mine.systemLeftoversIncludeLogStore = true
        let again = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(mine))
        XCTAssertEqual(again.systemLeftoversStaleDays, 1)
        XCTAssertTrue(again.systemLeftoversIncludeLogStore)
        var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(Self.settings10.utf8)) as? [String: Any])
        obj["systemLeftoversStaleDays"] = 14
        let odd = try JSONDecoder().decode(Settings.self, from: JSONSerialization.data(withJSONObject: obj))
        XCTAssertEqual(odd.systemLeftoversStaleDays, 7)
    }

    /// A settings blob as 1.0.0 (build 11) saved it: no System leftovers keys, nine known cleaners.
    static let settings10 = #"{"appleAIIncludeModelBundles":true,"autoCleanEnabled":true,"brewPruneDays":0,"checkForUpdates":true,"cleaningReviewed":true,"cooldownHours":6,"customCleaners":[],"enabledCleaners":["powerlog","appleAI","xcode","homebrew","pnpm","orbstack","docker","trash","mole"],"knownCleaners":["powerlog","appleAI","xcode","homebrew","pnpm","orbstack","docker","trash","mole"],"launchAtLogin":true,"minimumBytes":{},"moleKeepPaths":[],"moleLeaveTrash":true,"newCleanersNotice":[],"orbMode":"prune","pnpmKeepStore":false,"schedule":{"dayOfMonth":1,"hour":3,"kind":"off","minute":0,"weekday":1},"snoozeMinutes":30,"thresholdGB":5,"trashMinAgeDays":30,"warnGB":10,"xcodeKeepDerivedDays":0}"#

    // MARK: History and logs

    func testHistoryOfEveryVersionLoads() throws {
        for v in V.allCases {
            let dir = try tempDir()
            let lines = Self.historyLines(v)
            try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: dir.appendingPathComponent("history.jsonl"))
            let store = FileHistoryStore(directory: dir)
            let records = store.recent(limit: 100)
            XCTAssertEqual(records.count, lines.count, "every line of \(v.rawValue) decodes")
            let first = try XCTUnwrap(records.last, v.rawValue)          // oldest
            XCTAssertEqual(first.id, UUID(uuidString: "00000000-0000-0000-0000-0000000000A1"))
            XCTAssertEqual(first.date, Self.t0)
            XCTAssertEqual(first.trigger, .automatic)
            XCTAssertEqual(first.freeBytesBefore, 3_000_000_000)
            XCTAssertEqual(first.freeBytesAfter, 4_600_000_000)
            XCTAssertEqual(first.freedBytes, 1_600_000_000)
            XCTAssertEqual(first.results.map(\.cleaner).prefix(4), [.pnpm, .orbstack, .appleAI, .mole])
            XCTAssertEqual(first.results[0].outcome, .success)
            XCTAssertEqual(first.results[0].seconds, 12.5)
            XCTAssertEqual(first.results[1].outcome, .skipped("in use"))
            XCTAssertEqual(first.results[2].outcome, .failed("permission denied"))
            XCTAssertEqual(first.results[3].toolReportedBytes, 350_000_000)
            if v.minor >= 5 {
                XCTAssertEqual(first.results[4].cleaner.rawValue, "custom-0a1b2c3d")
                XCTAssertEqual(first.results[4].title, "Gradle caches", "the name recorded at the time")
            }
            let triggers = records.reversed().map(\.trigger)
            var expected: [RunTrigger] = [.automatic, .manual]
            if v.minor >= 6 { expected.append(.scheduled) }
            if v.minor >= 7 { expected += [.commandLine, .shortcut] }
            XCTAssertEqual(triggers, expected, v.rawValue)
            // Appending to an old file keeps its lines as they were written.
            store.append(RunRecord(date: Self.t0.addingTimeInterval(9_000), trigger: .manual, freeBytesBefore: 1, freeBytesAfter: 2, results: []))
            XCTAssertEqual(store.recent(limit: 100).count, lines.count + 1)
            let text = try String(contentsOf: store.fileURL, encoding: .utf8)
            for line in lines { XCTAssertTrue(text.contains(line), "line of \(v.rawValue) rewritten") }
        }
    }

    func testLastLogOfEveryVersionLoads() throws {
        for v in V.allCases {
            let dir = try tempDir()
            try Data(Self.logFile(v).utf8).write(to: dir.appendingPathComponent("pnpm.json"))
            let log = try XCTUnwrap(FileLogStore(directory: dir).loadAll()[.pnpm], v.rawValue)
            XCTAssertEqual(log.runID, UUID(uuidString: "00000000-0000-0000-0000-0000000000A1"))
            XCTAssertEqual(log.trigger, .automatic)
            XCTAssertEqual(log.startedAt, Self.t0)
            XCTAssertEqual(log.finishedAt, Self.t0.addingTimeInterval(12.5))
            XCTAssertEqual(log.outcome, .success)
            XCTAssertEqual(log.freedBytes, 1_200_000_000)
            XCTAssertEqual(log.lines, ["Removed 1.2 GB", "done"])
            XCTAssertEqual(log.droppedLines, 3)
        }
    }

    // MARK: Totals and trend (0.6+)

    func testTotalsAndTrendOf06To08LoadAndAreNotCountedTwice() throws {
        let cases: [(V, String, String)] = [(.v06, Self.totals06, Self.trend06), (.v07, Self.totals07, Self.trend07),
                                            (.v08, Self.totals08, Self.trend08)]
        for (v, totalsJSON, trendJSON) in cases {
            let dir = try tempDir()
            try Data(totalsJSON.utf8).write(to: dir.appendingPathComponent("totals.json"))
            try Data(trendJSON.utf8).write(to: dir.appendingPathComponent("trend.json"))
            let lines = Self.historyLines(v)
            try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: dir.appendingPathComponent("history.jsonl"))
            let store = FileTotalsStore(directory: dir)
            let t = try XCTUnwrap(store.load(), v.rawValue)
            XCTAssertEqual(t.version, 1)
            XCTAssertEqual(t.cleans, lines.count)
            XCTAssertEqual(t.freedBytes, v.minor >= 7 ? 1_800_000_000 : 1_700_000_000)
            XCTAssertEqual(t.since, Self.t0)
            XCTAssertEqual(t.perCleaner["custom-0a1b2c3d"]?.name, "Gradle caches")
            XCTAssertEqual(t.perCleaner["mole"]?.freedBytes, 300_000_000)
            XCTAssertEqual(t.byTrigger["scheduled"], 1)
            if v.minor >= 7 { XCTAssertEqual(t.byTrigger["commandLine"], 1); XCTAssertEqual(t.byTrigger["shortcut"], 1) }
            // The history those totals were built from is not added a second time.
            let history = FileHistoryStore(directory: dir)
            XCTAssertEqual(Coordinator.loadedTotals(store, history: history), t, v.rawValue)
            // Exactly what that version computed from its own history.
            XCTAssertEqual(CleaningTotals.of(history.recent(limit: 500)), t, v.rawValue)

            let samples = FileTrendStore(directory: dir).load()
            XCTAssertEqual(samples, [FreeSpaceSample(date: Self.t0.addingTimeInterval(-3600), freeBytes: 3_100_000_000),
                                     FreeSpaceSample(date: Self.t0.addingTimeInterval(13), freeBytes: 4_600_000_000, clean: true)], v.rawValue)
        }
    }

    // MARK: Fixtures

    // Generated by building each tagged version's CleanCore + Stores.swift and saving the same
    // user data with that version's own encoders (keys of the settings blob sorted; order is
    // irrelevant to decoding). Do not edit by hand.
    static let settings01 = #"{"appleAIIncludeModelBundles":false,"autoCleanEnabled":true,"cooldownHours":4,"enabledCleaners":["mole","pnpm","powerlog","appleAI"],"knownCleaners":["orbstack","mole","appleAI","pnpm","powerlog"],"launchAtLogin":false,"moleLeaveTrash":false,"orbMode":"confirmFirst","snoozeMinutes":45,"stopAtTargetGB":20,"thresholdGB":7.5,"warnGB":15}"#
    static let history01: [String] = [
        #"{"trigger":"automatic","id":"00000000-0000-0000-0000-0000000000A1","freeBytesAfter":4600000000,"results":[{"cleaner":"pnpm","outcome":{"success":{}},"seconds":12.5,"freedBytes":1200000000},{"cleaner":"orbstack","outcome":{"skipped":{"_0":"in use"}},"seconds":0,"freedBytes":0},{"cleaner":"appleAI","seconds":0.4,"outcome":{"failed":{"_0":"permission denied"}},"freedBytes":0},{"toolReportedBytes":350000000,"cleaner":"mole","seconds":40,"outcome":{"success":{}},"freedBytes":300000000}],"freeBytesBefore":3000000000,"date":788000000}"#,
        #"{"trigger":"manual","date":788000600,"id":"00000000-0000-0000-0000-0000000000A2","freeBytesBefore":4600000000,"results":[{"cleaner":"powerlog","freedBytes":100000000,"seconds":2,"outcome":{"success":{}}}],"freeBytesAfter":4700000000}"#,
    ]
    static let log01 = #"{"runID":"00000000-0000-0000-0000-0000000000A1","finishedAt":788000012.5,"outcome":{"success":{}},"startedAt":788000000,"droppedLines":3,"freedBytes":1200000000,"lines":["Removed 1.2 GB","done"],"trigger":"automatic","cleaner":"pnpm"}"#
    static let settings02 = #"{"appleAIIncludeModelBundles":false,"autoCleanEnabled":true,"cleaningReviewed":true,"cooldownHours":4,"enabledCleaners":["powerlog","mole","pnpm","appleAI"],"knownCleaners":["powerlog","orbstack","pnpm","mole","appleAI"],"launchAtLogin":false,"moleLeaveTrash":false,"orbMode":"confirmFirst","snoozeMinutes":45,"stopAtTargetGB":20,"thresholdGB":7.5,"warnGB":15}"#
    static let history02: [String] = [
        #"{"date":788000000,"freeBytesBefore":3000000000,"id":"00000000-0000-0000-0000-0000000000A1","freeBytesAfter":4600000000,"trigger":"automatic","results":[{"outcome":{"success":{}},"cleaner":"pnpm","freedBytes":1200000000,"seconds":12.5},{"cleaner":"orbstack","freedBytes":0,"seconds":0,"outcome":{"skipped":{"_0":"in use"}}},{"freedBytes":0,"outcome":{"failed":{"_0":"permission denied"}},"cleaner":"appleAI","seconds":0.4},{"toolReportedBytes":350000000,"freedBytes":300000000,"outcome":{"success":{}},"cleaner":"mole","seconds":40}]}"#,
        #"{"id":"00000000-0000-0000-0000-0000000000A2","date":788000600,"trigger":"manual","freeBytesBefore":4600000000,"freeBytesAfter":4700000000,"results":[{"freedBytes":100000000,"cleaner":"powerlog","outcome":{"success":{}},"seconds":2}]}"#,
    ]
    static let log02 = #"{"trigger":"automatic","startedAt":788000000,"finishedAt":788000012.5,"freedBytes":1200000000,"lines":["Removed 1.2 GB","done"],"droppedLines":3,"outcome":{"success":{}},"cleaner":"pnpm","runID":"00000000-0000-0000-0000-0000000000A1"}"#
    static let settings03 = #"{"appleAIIncludeModelBundles":false,"autoCleanEnabled":true,"cleaningReviewed":true,"cooldownHours":4,"enabledCleaners":["pnpm","mole","appleAI","powerlog"],"knownCleaners":["mole","pnpm","powerlog","orbstack","appleAI"],"launchAtLogin":false,"moleLeaveTrash":false,"orbMode":"confirmFirst","snoozeMinutes":45,"stopAtTargetGB":20,"thresholdGB":7.5,"warnGB":15}"#
    static let history03: [String] = [
        #"{"trigger":"automatic","id":"00000000-0000-0000-0000-0000000000A1","freeBytesBefore":3000000000,"results":[{"outcome":{"success":{}},"seconds":12.5,"cleaner":"pnpm","freedBytes":1200000000},{"outcome":{"skipped":{"_0":"in use"}},"freedBytes":0,"seconds":0,"cleaner":"orbstack"},{"cleaner":"appleAI","outcome":{"failed":{"_0":"permission denied"}},"seconds":0.4,"freedBytes":0},{"toolReportedBytes":350000000,"cleaner":"mole","outcome":{"success":{}},"seconds":40,"freedBytes":300000000}],"freeBytesAfter":4600000000,"date":788000000}"#,
        #"{"id":"00000000-0000-0000-0000-0000000000A2","freeBytesBefore":4600000000,"freeBytesAfter":4700000000,"trigger":"manual","results":[{"seconds":2,"freedBytes":100000000,"cleaner":"powerlog","outcome":{"success":{}}}],"date":788000600}"#,
    ]
    static let log03 = #"{"cleaner":"pnpm","outcome":{"success":{}},"freedBytes":1200000000,"finishedAt":788000012.5,"droppedLines":3,"startedAt":788000000,"trigger":"automatic","runID":"00000000-0000-0000-0000-0000000000A1","lines":["Removed 1.2 GB","done"]}"#
    static let settings04 = #"{"appleAIIncludeModelBundles":false,"autoCleanEnabled":true,"cleaningReviewed":true,"cooldownHours":4,"enabledCleaners":["trash","appleAI","mole","pnpm","xcode","powerlog"],"knownCleaners":["powerlog","homebrew","pnpm","docker","orbstack","mole","xcode","appleAI","trash"],"launchAtLogin":false,"moleLeaveTrash":false,"newCleanersNotice":["docker"],"orbMode":"confirmFirst","snoozeMinutes":45,"stopAtTargetGB":20,"thresholdGB":7.5,"trashMinAgeDays":14,"warnGB":15}"#
    static let history04: [String] = [
        #"{"results":[{"seconds":12.5,"cleaner":"pnpm","freedBytes":1200000000,"outcome":{"success":{}}},{"cleaner":"orbstack","outcome":{"skipped":{"_0":"in use"}},"freedBytes":0,"seconds":0},{"cleaner":"appleAI","outcome":{"failed":{"_0":"permission denied"}},"freedBytes":0,"seconds":0.4},{"outcome":{"success":{}},"toolReportedBytes":350000000,"freedBytes":300000000,"seconds":40,"cleaner":"mole"}],"freeBytesBefore":3000000000,"date":788000000,"trigger":"automatic","id":"00000000-0000-0000-0000-0000000000A1","freeBytesAfter":4600000000}"#,
        #"{"trigger":"manual","freeBytesBefore":4600000000,"freeBytesAfter":4700000000,"results":[{"cleaner":"powerlog","outcome":{"success":{}},"seconds":2,"freedBytes":100000000}],"date":788000600,"id":"00000000-0000-0000-0000-0000000000A2"}"#,
    ]
    static let log04 = #"{"startedAt":788000000,"cleaner":"pnpm","finishedAt":788000012.5,"freedBytes":1200000000,"outcome":{"success":{}},"trigger":"automatic","droppedLines":3,"runID":"00000000-0000-0000-0000-0000000000A1","lines":["Removed 1.2 GB","done"]}"#
    static let settings05 = #"{"appleAIIncludeModelBundles":false,"autoCleanEnabled":true,"brewPruneDays":30,"cleaningReviewed":true,"cooldownHours":4,"customCleaners":[{"busyProcessNames":["java"],"command":"","folder":"~\/.gradle\/caches","id":"custom-0a1b2c3d","isBuildFolder":false,"kind":"emptyFolder","name":"Gradle caches","namePattern":"*.lock","olderThanDays":30,"ranByHand":false,"timeoutMinutes":10},{"busyProcessNames":[],"command":"go clean -cache","folder":"","id":"custom-4e5f6a7b","isBuildFolder":false,"kind":"command","name":"Go cache","previewCommand":"du -sh ~\/Library\/Caches\/go-build","ranByHand":true,"timeoutMinutes":20}],"enabledCleaners":["xcode","custom-4e5f6a7b","powerlog","mole","trash","appleAI","custom-0a1b2c3d","pnpm"],"knownCleaners":["homebrew","appleAI","xcode","powerlog","mole","pnpm","orbstack","docker","trash"],"launchAtLogin":false,"minimumBytes":{"custom-0a1b2c3d":100000000,"xcode":500000000},"moleKeepPaths":["~\/Library\/Caches\/keep-me"],"moleLeaveTrash":false,"newCleanersNotice":["docker"],"orbMode":"confirmFirst","pnpmKeepStore":true,"snoozeMinutes":45,"stopAtTargetGB":20,"thresholdGB":7.5,"trashMinAgeDays":14,"warnGB":15,"xcodeKeepDerivedDays":7}"#
    static let history05: [String] = [
        #"{"id":"00000000-0000-0000-0000-0000000000A1","trigger":"automatic","date":788000000,"freeBytesBefore":3000000000,"freeBytesAfter":4600000000,"results":[{"freedBytes":1200000000,"seconds":12.5,"outcome":{"success":{}},"cleaner":"pnpm"},{"seconds":0,"outcome":{"skipped":{"_0":"in use"}},"cleaner":"orbstack","freedBytes":0},{"seconds":0.4,"outcome":{"failed":{"_0":"permission denied"}},"cleaner":"appleAI","freedBytes":0},{"seconds":40,"outcome":{"success":{}},"toolReportedBytes":350000000,"cleaner":"mole","freedBytes":300000000},{"seconds":1,"outcome":{"success":{}},"name":"Gradle caches","cleaner":"custom-0a1b2c3d","freedBytes":50000000}]}"#,
        #"{"results":[{"seconds":2,"freedBytes":100000000,"cleaner":"powerlog","outcome":{"success":{}}}],"trigger":"manual","date":788000600,"id":"00000000-0000-0000-0000-0000000000A2","freeBytesBefore":4600000000,"freeBytesAfter":4700000000}"#,
    ]
    static let log05 = #"{"trigger":"automatic","finishedAt":788000012.5,"runID":"00000000-0000-0000-0000-0000000000A1","freedBytes":1200000000,"droppedLines":3,"cleaner":"pnpm","startedAt":788000000,"outcome":{"success":{}},"lines":["Removed 1.2 GB","done"]}"#
    static let settings06 = #"{"appleAIIncludeModelBundles":false,"autoCleanEnabled":true,"brewPruneDays":30,"cleaningReviewed":true,"cooldownHours":4,"customCleaners":[{"busyProcessNames":["java"],"command":"","folder":"~\/.gradle\/caches","id":"custom-0a1b2c3d","isBuildFolder":false,"kind":"emptyFolder","name":"Gradle caches","namePattern":"*.lock","olderThanDays":30,"ranByHand":false,"timeoutMinutes":10},{"busyProcessNames":[],"command":"go clean -cache","folder":"","id":"custom-4e5f6a7b","isBuildFolder":false,"kind":"command","name":"Go cache","previewCommand":"du -sh ~\/Library\/Caches\/go-build","ranByHand":true,"timeoutMinutes":20}],"enabledCleaners":["custom-0a1b2c3d","custom-4e5f6a7b","xcode","mole","powerlog","appleAI","trash","pnpm"],"knownCleaners":["trash","mole","xcode","docker","pnpm","powerlog","appleAI","homebrew","orbstack"],"launchAtLogin":false,"minimumBytes":{"custom-0a1b2c3d":100000000,"xcode":500000000},"moleKeepPaths":["~\/Library\/Caches\/keep-me"],"moleLeaveTrash":false,"newCleanersNotice":["docker"],"orbMode":"confirmFirst","pnpmKeepStore":true,"schedule":{"dayOfMonth":1,"hour":4,"kind":"weekly","minute":30,"weekday":2},"scheduleLastSlot":787996400,"snoozeMinutes":45,"stopAtTargetGB":20,"thresholdGB":7.5,"trashMinAgeDays":14,"warnGB":15,"xcodeKeepDerivedDays":7}"#
    static let history06: [String] = [
        #"{"freeBytesBefore":3000000000,"freeBytesAfter":4600000000,"date":788000000,"trigger":"automatic","id":"00000000-0000-0000-0000-0000000000A1","results":[{"seconds":12.5,"freedBytes":1200000000,"cleaner":"pnpm","outcome":{"success":{}}},{"freedBytes":0,"outcome":{"skipped":{"_0":"in use"}},"seconds":0,"cleaner":"orbstack"},{"freedBytes":0,"outcome":{"failed":{"_0":"permission denied"}},"seconds":0.4,"cleaner":"appleAI"},{"freedBytes":300000000,"toolReportedBytes":350000000,"outcome":{"success":{}},"seconds":40,"cleaner":"mole"},{"freedBytes":50000000,"name":"Gradle caches","outcome":{"success":{}},"seconds":1,"cleaner":"custom-0a1b2c3d"}]}"#,
        #"{"trigger":"manual","freeBytesAfter":4700000000,"results":[{"cleaner":"powerlog","seconds":2,"outcome":{"success":{}},"freedBytes":100000000}],"id":"00000000-0000-0000-0000-0000000000A2","date":788000600,"freeBytesBefore":4600000000}"#,
        #"{"trigger":"scheduled","freeBytesAfter":4700000000,"results":[],"id":"00000000-0000-0000-0000-0000000000A3","date":788001200,"freeBytesBefore":4700000000}"#,
    ]
    static let log06 = #"{"cleaner":"pnpm","droppedLines":3,"runID":"00000000-0000-0000-0000-0000000000A1","freedBytes":1200000000,"lines":["Removed 1.2 GB","done"],"startedAt":788000000,"trigger":"automatic","finishedAt":788000012.5,"outcome":{"success":{}}}"#
    static let totals06 = #"{"byTrigger":{"automatic":1,"manual":1,"scheduled":1},"cleans":3,"freedBytes":1700000000,"perCleaner":{"custom-0a1b2c3d":{"freedBytes":50000000,"name":"Gradle caches","runs":1},"mole":{"freedBytes":300000000,"runs":1},"pnpm":{"freedBytes":1200000000,"runs":1},"powerlog":{"freedBytes":100000000,"runs":1}},"since":1766307200,"through":1766308400,"version":1}"#
    static let trend06 = #"{"samples":[{"free":3100000000,"t":1766303600},{"c":true,"free":4600000000,"t":1766307213}],"version":1}"#
    static let settings07 = #"{"appleAIIncludeModelBundles":false,"autoCleanEnabled":true,"brewPruneDays":30,"cleaningReviewed":true,"cooldownHours":4,"customCleaners":[{"busyProcessNames":["java"],"command":"","folder":"~\/.gradle\/caches","id":"custom-0a1b2c3d","isBuildFolder":false,"kind":"emptyFolder","name":"Gradle caches","namePattern":"*.lock","olderThanDays":30,"ranByHand":false,"timeoutMinutes":10},{"busyProcessNames":[],"command":"go clean -cache","folder":"","id":"custom-4e5f6a7b","isBuildFolder":false,"kind":"command","name":"Go cache","previewCommand":"du -sh ~\/Library\/Caches\/go-build","ranByHand":true,"timeoutMinutes":20}],"enabledCleaners":["custom-0a1b2c3d","trash","custom-4e5f6a7b","mole","xcode","pnpm","powerlog","appleAI"],"knownCleaners":["xcode","docker","powerlog","appleAI","pnpm","orbstack","mole","trash","homebrew"],"launchAtLogin":false,"minimumBytes":{"custom-0a1b2c3d":100000000,"xcode":500000000},"moleKeepPaths":["~\/Library\/Caches\/keep-me"],"moleLeaveTrash":false,"newCleanersNotice":["docker"],"orbMode":"confirmFirst","pnpmKeepStore":true,"schedule":{"dayOfMonth":1,"hour":4,"kind":"weekly","minute":30,"weekday":2},"scheduleLastSlot":787996400,"snoozeMinutes":45,"stopAtTargetGB":20,"thresholdGB":7.5,"trashMinAgeDays":14,"warnGB":15,"xcodeKeepDerivedDays":7}"#
    static let history07: [String] = [
        #"{"date":788000000,"freeBytesAfter":4600000000,"freeBytesBefore":3000000000,"id":"00000000-0000-0000-0000-0000000000A1","trigger":"automatic","results":[{"outcome":{"success":{}},"seconds":12.5,"cleaner":"pnpm","freedBytes":1200000000},{"outcome":{"skipped":{"_0":"in use"}},"freedBytes":0,"seconds":0,"cleaner":"orbstack"},{"outcome":{"failed":{"_0":"permission denied"}},"freedBytes":0,"seconds":0.4,"cleaner":"appleAI"},{"toolReportedBytes":350000000,"outcome":{"success":{}},"freedBytes":300000000,"seconds":40,"cleaner":"mole"},{"outcome":{"success":{}},"freedBytes":50000000,"seconds":1,"name":"Gradle caches","cleaner":"custom-0a1b2c3d"}]}"#,
        #"{"date":788000600,"trigger":"manual","freeBytesBefore":4600000000,"results":[{"seconds":2,"cleaner":"powerlog","freedBytes":100000000,"outcome":{"success":{}}}],"id":"00000000-0000-0000-0000-0000000000A2","freeBytesAfter":4700000000}"#,
        #"{"freeBytesAfter":4700000000,"id":"00000000-0000-0000-0000-0000000000A3","trigger":"scheduled","freeBytesBefore":4700000000,"results":[],"date":788001200}"#,
        #"{"results":[{"seconds":3,"cleaner":"pnpm","freedBytes":100000000,"outcome":{"success":{}}}],"freeBytesAfter":4800000000,"trigger":"commandLine","id":"00000000-0000-0000-0000-0000000000A4","date":788001800,"freeBytesBefore":4700000000}"#,
        #"{"freeBytesAfter":4800000000,"id":"00000000-0000-0000-0000-0000000000A5","trigger":"shortcut","freeBytesBefore":4800000000,"results":[],"date":788002400}"#,
    ]
    static let log07 = #"{"runID":"00000000-0000-0000-0000-0000000000A1","droppedLines":3,"trigger":"automatic","startedAt":788000000,"finishedAt":788000012.5,"outcome":{"success":{}},"freedBytes":1200000000,"lines":["Removed 1.2 GB","done"],"cleaner":"pnpm"}"#
    static let totals07 = #"{"byTrigger":{"automatic":1,"commandLine":1,"manual":1,"scheduled":1,"shortcut":1},"cleans":5,"freedBytes":1800000000,"perCleaner":{"custom-0a1b2c3d":{"freedBytes":50000000,"name":"Gradle caches","runs":1},"mole":{"freedBytes":300000000,"runs":1},"pnpm":{"freedBytes":1300000000,"runs":2},"powerlog":{"freedBytes":100000000,"runs":1}},"since":1766307200,"through":1766309600,"version":1}"#
    static let trend07 = #"{"samples":[{"free":3100000000,"t":1766303600},{"c":true,"free":4600000000,"t":1766307213}],"version":1}"#
    static let settings08 = #"{"appleAIIncludeModelBundles":false,"autoCleanEnabled":true,"brewPruneDays":30,"checkForUpdates":false,"cleaningReviewed":true,"cooldownHours":4,"customCleaners":[{"busyProcessNames":["java"],"command":"","folder":"~\/.gradle\/caches","id":"custom-0a1b2c3d","isBuildFolder":false,"kind":"emptyFolder","name":"Gradle caches","namePattern":"*.lock","olderThanDays":30,"ranByHand":false,"timeoutMinutes":10},{"busyProcessNames":[],"command":"go clean -cache","folder":"","id":"custom-4e5f6a7b","isBuildFolder":false,"kind":"command","name":"Go cache","previewCommand":"du -sh ~\/Library\/Caches\/go-build","ranByHand":true,"timeoutMinutes":20}],"enabledCleaners":["custom-4e5f6a7b","appleAI","pnpm","xcode","powerlog","mole","trash","custom-0a1b2c3d"],"knownCleaners":["homebrew","pnpm","xcode","docker","trash","mole","orbstack","powerlog","appleAI"],"launchAtLogin":false,"minimumBytes":{"custom-0a1b2c3d":100000000,"xcode":500000000},"moleKeepPaths":["~\/Library\/Caches\/keep-me"],"moleLeaveTrash":false,"newCleanersNotice":["docker"],"orbMode":"confirmFirst","pnpmKeepStore":true,"schedule":{"dayOfMonth":1,"hour":4,"kind":"weekly","minute":30,"weekday":2},"scheduleLastSlot":787996400,"snoozeMinutes":45,"stopAtTargetGB":20,"thresholdGB":7.5,"trashMinAgeDays":14,"warnGB":15,"xcodeKeepDerivedDays":7}"#
    static let history08: [String] = [
        #"{"date":788000000,"freeBytesAfter":4600000000,"results":[{"outcome":{"success":{}},"seconds":12.5,"freedBytes":1200000000,"cleaner":"pnpm"},{"seconds":0,"cleaner":"orbstack","outcome":{"skipped":{"_0":"in use"}},"freedBytes":0},{"seconds":0.4,"cleaner":"appleAI","outcome":{"failed":{"_0":"permission denied"}},"freedBytes":0},{"seconds":40,"cleaner":"mole","outcome":{"success":{}},"toolReportedBytes":350000000,"freedBytes":300000000},{"seconds":1,"cleaner":"custom-0a1b2c3d","outcome":{"success":{}},"name":"Gradle caches","freedBytes":50000000}],"id":"00000000-0000-0000-0000-0000000000A1","trigger":"automatic","freeBytesBefore":3000000000}"#,
        #"{"results":[{"cleaner":"powerlog","outcome":{"success":{}},"freedBytes":100000000,"seconds":2}],"trigger":"manual","freeBytesAfter":4700000000,"id":"00000000-0000-0000-0000-0000000000A2","date":788000600,"freeBytesBefore":4600000000}"#,
        #"{"results":[],"trigger":"scheduled","freeBytesAfter":4700000000,"id":"00000000-0000-0000-0000-0000000000A3","date":788001200,"freeBytesBefore":4700000000}"#,
        #"{"results":[{"cleaner":"pnpm","outcome":{"success":{}},"freedBytes":100000000,"seconds":3}],"trigger":"commandLine","freeBytesAfter":4800000000,"id":"00000000-0000-0000-0000-0000000000A4","date":788001800,"freeBytesBefore":4700000000}"#,
        #"{"results":[],"trigger":"shortcut","freeBytesAfter":4800000000,"id":"00000000-0000-0000-0000-0000000000A5","date":788002400,"freeBytesBefore":4800000000}"#,
    ]
    static let log08 = #"{"freedBytes":1200000000,"lines":["Removed 1.2 GB","done"],"cleaner":"pnpm","outcome":{"success":{}},"finishedAt":788000012.5,"droppedLines":3,"trigger":"automatic","runID":"00000000-0000-0000-0000-0000000000A1","startedAt":788000000}"#
    static let totals08 = #"{"byTrigger":{"automatic":1,"commandLine":1,"manual":1,"scheduled":1,"shortcut":1},"cleans":5,"freedBytes":1800000000,"perCleaner":{"custom-0a1b2c3d":{"freedBytes":50000000,"name":"Gradle caches","runs":1},"mole":{"freedBytes":300000000,"runs":1},"pnpm":{"freedBytes":1300000000,"runs":2},"powerlog":{"freedBytes":100000000,"runs":1}},"since":1766307200,"through":1766309600,"version":1}"#
    static let trend08 = #"{"samples":[{"free":3100000000,"t":1766303600},{"c":true,"free":4600000000,"t":1766307213}],"version":1}"#
}
