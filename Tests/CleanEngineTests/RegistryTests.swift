import XCTest
import CleanCore
@testable import CleanEngine

/// The cleaner registry (0.4): order, defaults, one owner per pile, and stored data from older versions.
final class RegistryTests: XCTestCase {
    func testOrderIsStableAndMoleRunsLast() {
        XCTAssertEqual(CleanerID.allCases, [.powerlog, .appleAI, .systemLeftovers, .xcode, .homebrew, .pnpm, .orbstack, .docker, .trash, .mole])
        // The five cleaners of 0.3 keep their relative order.
        XCTAssertEqual(CleanerID.allCases.filter([.powerlog, .appleAI, .pnpm, .orbstack, .mole].contains),
                       [.powerlog, .appleAI, .pnpm, .orbstack, .mole])
        XCTAssertEqual(CleanerID.allCases.last, .mole)
        XCTAssertEqual(CleanerID.allCases.sorted(), CleanerID.allCases)
        XCTAssertTrue(CleanerID("zzz-user") > .mole, "unknown ids sort after the registry")
    }

    func testEveryEntryIsComplete() {
        var ids = Set<CleanerID>()
        for d in CleanerRegistry.builtIn {
            XCTAssertTrue(ids.insert(d.id).inserted, "\(d.id) twice")
            XCTAssertFalse(d.title.isEmpty); XCTAssertFalse(d.subtitle.isEmpty); XCTAssertFalse(d.symbol.isEmpty)
            XCTAssertFalse(d.piles.isEmpty, "\(d.id) declares no pile")
            XCTAssertEqual(Set(d.piles.map(\.id)).count, d.piles.count, "\(d.id): pile ids repeat")
        }
        // Only the power log, Apple AI and System leftovers (1.1) go through the root helper.
        XCTAssertEqual(Set(CleanerRegistry.builtIn.filter(\.runsAsRoot).map(\.id)), [.powerlog, .appleAI, .systemLeftovers])
        for id in [CleanerID.xcode, .homebrew, .docker, .trash] {
            XCTAssertFalse(id.needsRoot)
            XCTAssertNotEqual(id.descriptor?.busy, nil)
        }
        XCTAssertEqual(CleanerID.xcode.descriptor?.busy, .xcodeBuild)
        XCTAssertEqual(CleanerID.homebrew.descriptor?.busy, .brewRunning)
        XCTAssertEqual(CleanerID.docker.descriptor?.busy, .dockerDesktop)
        XCTAssertEqual(CleanerID.xcode.requiredTool, .xcode)
        XCTAssertEqual(CleanerID.homebrew.requiredTool, .homebrew)
        XCTAssertEqual(CleanerID.docker.requiredTool, .docker)
        XCTAssertNil(CleanerID.trash.requiredTool)
    }

    func testEveryScriptIsShipped() {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Scripts/embedded")
        for d in CleanerRegistry.builtIn {
            guard let name = d.scriptName else { continue }
            XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path), name)
        }
    }

    func testNoArchivesAndNoVolumesAreEverClaimed() {
        for d in CleanerRegistry.builtIn {
            for claim in d.piles.flatMap(\.claims) {
                XCTAssertFalse(claim.contains("Archives"), "\(d.id): \(claim)")
                XCTAssertFalse(claim.lowercased().contains("volume prune"), "\(d.id): \(claim)")
            }
        }
    }

    // MARK: One owner per pile

    /// No path or command is cleaned by two steps in one run, whatever is on or off.
    func testNoPileHasTwoOwnersInAnyRun() {
        let all = CleanerID.allCases
        // Every subset of the cleaners that overlap Mole, with Mole on and off, both Trash settings.
        let overlapping: [CleanerID] = [.xcode, .homebrew, .docker, .trash, .pnpm, .orbstack]
        for mask in 0..<(1 << overlapping.count) {
            for moleOn in [false, true] {
                for leaveTrash in [false, true] {
                    for moleInstalled in [false, true] {
                        // 0.5: with Xcode open Mole skips derived data and device support, so the
                        // Xcode step takes them in that clean (and Mole is told to keep them).
                        for skipped in [Set<String>(), CleanerRegistry.pilesMoleSkips(runningProcesses: ["Xcode"])] {
                            var s = Settings()
                            s.enabledCleaners = Set(all.filter { !overlapping.contains($0) || mask & (1 << overlapping.firstIndex(of: $0)!) != 0 })
                            if !moleOn { s.enabledCleaners.remove(.mole) }
                            s.moleLeaveTrash = leaveTrash
                            s.moleSkippedPiles = skipped
                            for (claim, owners) in CleanerRegistry.owners(settings: s, moleInstalled: moleInstalled) {
                                XCTAssertEqual(owners.count, 1, "\(claim) owned by \(owners) (mask \(mask), mole \(moleOn), leave \(leaveTrash), skipped \(skipped))")
                            }
                        }
                    }
                }
            }
        }
    }

    func testMoleTakesWhatItRemovesOnlyWhenOnAndInstalled() {
        var s = Settings()
        XCTAssertEqual(CleanerRegistry.pilesLeftToMole(.xcode, settings: s, moleInstalled: true).map(\.id),
                       ["derived-data", "unavailable-simulators", "device-support", "simulator-caches"])
        XCTAssertTrue(CleanerRegistry.entirelyLeftToMole(.xcode, settings: s, moleInstalled: true))
        XCTAssertTrue(CleanerRegistry.entirelyLeftToMole(.homebrew, settings: s, moleInstalled: true))
        XCTAssertEqual(CleanerRegistry.pilesLeftToMole(.docker, settings: s, moleInstalled: true).map(\.id), ["build-cache"])
        XCTAssertFalse(CleanerRegistry.entirelyLeftToMole(.docker, settings: s, moleInstalled: true))
        // The 0.3 cleaners behave as before.
        XCTAssertTrue(CleanerRegistry.pilesLeftToMole(.pnpm, settings: s, moleInstalled: true).isEmpty)
        XCTAssertTrue(CleanerRegistry.pilesLeftToMole(.orbstack, settings: s, moleInstalled: true).isEmpty)
        // Trash: Mole leaves it alone (the default), so the Trash step keeps it.
        XCTAssertTrue(CleanerRegistry.pilesLeftToMole(.trash, settings: s, moleInstalled: true).isEmpty)
        s.moleLeaveTrash = false
        XCTAssertTrue(CleanerRegistry.entirelyLeftToMole(.trash, settings: s, moleInstalled: true))
        // Mole missing or off: every step does its own piles.
        for id in CleanerID.allCases {
            XCTAssertTrue(CleanerRegistry.pilesLeftToMole(id, settings: s, moleInstalled: false).isEmpty, "\(id)")
        }
        s.enabledCleaners.remove(.mole)
        for id in CleanerID.allCases {
            XCTAssertTrue(CleanerRegistry.pilesLeftToMole(id, settings: s, moleInstalled: true).isEmpty, "\(id)")
        }
    }

    // MARK: Defaults: new installs vs upgrades

    func testNewInstallTurnsTheNewToolCleanersOnButNotTheTrash() {
        let s = Settings()
        XCTAssertTrue(s.enabledCleaners.isSuperset(of: [.xcode, .homebrew, .docker, .powerlog, .appleAI, .pnpm, .orbstack, .mole]))
        XCTAssertFalse(s.enabledCleaners.contains(.trash))
        XCTAssertEqual(s.trashMinAgeDays, 30)
        XCTAssertTrue(s.newCleanersNotice.isEmpty)
    }

    /// A blob saved by 0.3 (all five known, OrbStack off).
    static let v03Blob = #"{"appleAIIncludeModelBundles":true,"autoCleanEnabled":true,"cleaningReviewed":true,"cooldownHours":6,"enabledCleaners":["powerlog","appleAI","pnpm","mole"],"knownCleaners":["powerlog","appleAI","pnpm","orbstack","mole"],"launchAtLogin":true,"moleLeaveTrash":true,"orbMode":"prune","snoozeMinutes":30,"thresholdGB":5,"warnGB":10}"#

    func testSettingsFrom03KeepTheNewCleanersOffAndAnnounceThem() throws {
        let s = try JSONDecoder().decode(Settings.self, from: Data(Self.v03Blob.utf8))
        XCTAssertEqual(s.enabledCleaners, [.powerlog, .appleAI, .pnpm, .mole])
        XCTAssertEqual(s.newCleanersNotice, [.xcode, .homebrew, .docker, .trash, .systemLeftovers])
        XCTAssertEqual(s.knownCleaners, Set(CleanerID.allCases))
        XCTAssertEqual(s.orbMode, .prune)
        XCTAssertTrue(s.cleaningReviewed)

        // Saved once: the next launch sees them as known; turning one on sticks, the note stays until dismissed.
        var next = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(next, s)
        next.enabledCleaners.insert(.xcode)
        next.newCleanersNotice = []
        let again = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(next))
        XCTAssertTrue(again.enabledCleaners.contains(.xcode))
        XCTAssertTrue(again.newCleanersNotice.isEmpty)
        XCTAssertFalse(again.enabledCleaners.contains(.homebrew))
    }

    func testSettingsFrom01And02AlsoKeepThemOff() throws {
        for blob in [SettingsMigrationTests.v01Defaults, SettingsMigrationTests.v01Prune,
                     #"{"enabledCleaners":["powerlog","appleAI","pnpm","orbstack"]}"#] {
            let s = try JSONDecoder().decode(Settings.self, from: Data(blob.utf8))
            XCTAssertTrue(s.enabledCleaners.isDisjoint(with: [.xcode, .homebrew, .docker, .trash]), blob)
            XCTAssertEqual(s.newCleanersNotice, Set<CleanerID>([.xcode, .homebrew, .docker, .trash, .systemLeftovers]), blob)
            XCTAssertTrue(s.enabledCleaners.contains(.mole), blob)
            XCTAssertEqual(s.trashMinAgeDays, 30)
        }
    }

    func testStoreFallbackPathAlsoKeepsThemOff() {
        let name = "CleanEngineTests.registry.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        defer { d.removePersistentDomain(forName: name) }
        // A 0.3 blob with one bad value goes through the store's key-by-key path.
        let blob = Self.v03Blob.replacingOccurrences(of: #""orbMode":"prune""#, with: #""orbMode":"bogus""#)
        d.set(Data(blob.utf8), forKey: UserDefaultsSettingsStore.defaultKey)
        let s = UserDefaultsSettingsStore(defaults: d).load()
        XCTAssertEqual(s.enabledCleaners, [.powerlog, .appleAI, .pnpm, .mole])
        XCTAssertEqual(s.newCleanersNotice, [.xcode, .homebrew, .docker, .trash, .systemLeftovers])
    }

    @MainActor
    func testAnInstallWithHistoryButNoSavedSettingsIsAnUpgrade() {
        let store = MemorySettingsStore()
        store.stored.value = Settings()             // nothing could be decoded: the defaults
        store.saved.value = false
        let s = Coordinator.migrated(Settings(), store: store, hasHistory: true)
        XCTAssertTrue(s.enabledCleaners.isDisjoint(with: [.xcode, .homebrew, .docker, .trash]))
        XCTAssertEqual(s.newCleanersNotice, [.xcode, .homebrew, .docker, .trash, .systemLeftovers])
        // A fresh install (no history) keeps the new-install defaults.
        let fresh = Coordinator.migrated(Settings(), store: MemorySettingsStore(), hasHistory: false)
        XCTAssertEqual(fresh, Settings())
    }

    // MARK: History from older versions

    func testHistoryFromOlderVersionsAndUnknownCleanersLoads() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("registry-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        // 0.3 line (Mole with its own figure) and a line naming a cleaner this version does not know.
        let lines = [
            #"{"date":788000000,"freeBytesAfter":9000,"freeBytesBefore":1000,"id":"00000000-0000-0000-0000-000000000001","results":[{"cleaner":"pnpm","freedBytes":5,"outcome":{"success":{}},"seconds":1.5},{"cleaner":"mole","freedBytes":7,"outcome":{"skipped":{"_0":"in use"}},"seconds":0,"toolReportedBytes":8}],"trigger":"automatic"}"#,
            #"{"date":788000100,"freeBytesAfter":9,"freeBytesBefore":1,"id":"00000000-0000-0000-0000-000000000002","results":[{"cleaner":"someUserCleaner","freedBytes":5,"outcome":{"success":{}},"seconds":1}],"trigger":"manual"}"#,
        ]
        try (lines.joined(separator: "\n") + "\n").write(to: dir.appendingPathComponent("history.jsonl"), atomically: true, encoding: .utf8)
        let records = FileHistoryStore(directory: dir).recent(limit: 10)
        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(records[1].results.map(\.cleaner), [.pnpm, .mole])
        XCTAssertEqual(records[1].results[1].toolReportedBytes, 8)
        XCTAssertEqual(records[0].results.first?.cleaner.rawValue, "someUserCleaner")
        XCTAssertEqual(records[0].results.first?.cleaner.title, "someUserCleaner")
        // Encoded exactly as before: a plain string.
        let data = try JSONEncoder().encode(CleanerResult(cleaner: .xcode, outcome: .success))
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains(#""cleaner":"xcode""#))
    }

    func testLogsOfNewCleanersAreStoredUnderTheirIds() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("registry-logs-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = FileLogStore(directory: dir)
        let log = CleanerLog(cleaner: .homebrew, runID: UUID(), trigger: .manual, startedAt: Date(), finishedAt: Date(), outcome: .success)
        store.save(log)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("homebrew.json").path))
        XCTAssertEqual(store.loadAll()[.homebrew], log)
    }

    // MARK: Busy rules

    func testBusyRulesOfTheNewCleaners() {
        let k = ActivityClassifier()
        let brew = k.classify(orbStackRunning: false, runningContainers: 0, processes: ProcessTableParser.parse("""
            1 0 launchd
            50 1 /bin/bash /opt/homebrew/Library/Homebrew/brew.sh upgrade
            51 50 /opt/homebrew/Library/Homebrew/vendor/portable-ruby/current/bin/ruby /opt/homebrew/Library/Homebrew/brew.rb upgrade
            """), secondsSinceUserInput: nil)
        XCTAssertEqual(brew.busy, [.homebrew])
        XCTAssertEqual(brew.reasons[.homebrew], "brew upgrade is running.")

        let swift = k.classify(orbStackRunning: false, runningContainers: 0,
                               processes: ProcessTableParser.parse("1 0 launchd\n70 1 /usr/bin/swift-build -c release"),
                               secondsSinceUserInput: nil)
        XCTAssertTrue(swift.busy.contains(.xcode))
        XCTAssertTrue(swift.busy.contains(.mole))

        // Docker Desktop: its containers, or a docker command while it runs; never OrbStack's alone.
        let desktopUp = "1 0 launchd\n80 1 /Applications/Docker.app/Contents/MacOS/com.docker.backend"
        let idle = k.classify(orbStackRunning: false, runningContainers: 0, processes: ProcessTableParser.parse(desktopUp),
                              secondsSinceUserInput: nil, dockerDesktopContainers: 0)
        XCTAssertFalse(idle.busy.contains(.docker))
        let running = k.classify(orbStackRunning: false, runningContainers: 0, processes: ProcessTableParser.parse(desktopUp),
                                 secondsSinceUserInput: nil, dockerDesktopContainers: 2)
        XCTAssertEqual(running.busy, [.docker])
        XCTAssertEqual(running.reasons[.docker], "2 containers are running in Docker Desktop.")
        let build = k.classify(orbStackRunning: false, runningContainers: 0,
                               processes: ProcessTableParser.parse(desktopUp + "\n90 1 docker build ."),
                               secondsSinceUserInput: nil)
        XCTAssertTrue(build.busy.contains(.docker))
        let orbOnly = k.classify(orbStackRunning: true, runningContainers: 3,
                                 processes: ProcessTableParser.parse("1 0 launchd"), secondsSinceUserInput: nil)
        XCTAssertEqual(orbOnly.busy, [.orbstack])
        // The probe's own `docker --host … ps -q` is not a command in flight.
        XCTAssertFalse(k.isDockerCommandInFlight(ProcessEntry(pid: 9, ppid: 1, command:
            "/Applications/Docker.app/Contents/Resources/bin/docker --host unix:///x/.docker/run/docker.sock ps -q")))
    }
}
