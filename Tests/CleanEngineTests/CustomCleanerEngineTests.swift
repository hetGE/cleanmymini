import XCTest
import CleanCore
@testable import CleanEngine

/// 0.5: the user's own cleaners in the registry and the coordinator, the options and minimums, and
/// settings written by 0.4 and earlier.
@MainActor
final class CustomCleanerEngineTests: XCTestCase {
    override func tearDown() {
        CleanerRegistry.install([])
        super.tearDown()
    }

    let gradle = CustomCleaner(id: "custom-gradle", name: "Gradle cache", folder: "~/.gradle/caches", olderThanDays: 30,
                               busyProcessNames: ["gradle", "java"])
    let cargo = CustomCleaner(id: "custom-cargo", name: "Cargo cache", kind: .command, command: "cargo cache --autoclean")

    // MARK: Registry

    func testCustomCleanersRunAfterTheBuiltInsAndBeforeMole() {
        CleanerRegistry.install([gradle, cargo])
        XCTAssertEqual(CleanerID.allCases, [.powerlog, .appleAI, .systemLeftovers, .xcode, .homebrew, .pnpm, .orbstack, .docker, .trash,
                                            "custom-gradle", "custom-cargo", .mole])
        XCTAssertEqual(CleanerID.allCases.sorted(), CleanerID.allCases)
        XCTAssertEqual(CleanerID("custom-gradle").title, "Gradle cache")
        XCTAssertTrue(CleanerID("custom-gradle").isCustom)
        XCTAssertFalse(CleanerID("custom-gradle").needsRoot, "never through the root helper")
        XCTAssertEqual(CleanerID("custom-gradle").descriptor?.kind, .customFolder)
        XCTAssertEqual(CleanerID("custom-cargo").descriptor?.kind, .customCommand)
        XCTAssertEqual(CleanerID("custom-gradle").descriptor?.busy, .processNames)
        XCTAssertEqual(CleanerID("custom-cargo").descriptor?.busy, BusyRule.none)
        XCTAssertEqual(CleanerRegistry.ids(in: .custom), ["custom-gradle", "custom-cargo"])
        XCTAssertNotNil(CleanerID(known: "custom-gradle"))
        XCTAssertNotNil(CleanerID(known: "custom-later"), "flags name custom ids before the settings load")
        XCTAssertNil(CleanerID(known: "custom-"))
        XCTAssertNil(CleanerID(known: "nonsense"))
        CleanerRegistry.install([])
        XCTAssertEqual(CleanerID.allCases.last, .mole)
        XCTAssertNil(CleanerID("custom-gradle").descriptor)
    }

    func testABuiltInIdCannotBeTakenAndTheLimitHolds() {
        var fake = gradle
        fake.id = .xcode
        let many = (0..<30).map { CustomCleaner(id: CleanerID("custom-\($0)"), name: "C\($0)", folder: "~/.c/\($0)") }
        CleanerRegistry.install([fake] + many + [many[0]])
        XCTAssertEqual(CleanerID.xcode.descriptor?.kind, .script("clean_xcode.sh"))
        XCTAssertEqual(CleanerRegistry.custom.count, CustomCleaner.maximumCount)
    }

    func testNoPileHasTwoOwnersWithCustomCleanersAndTheXcodeHandOver() {
        CleanerRegistry.install([gradle, cargo,
                                 CustomCleaner(id: "custom-hf", name: "HF", folder: "~/.cache/huggingface/hub")])
        let all = CleanerID.allCases
        let overlapping: [CleanerID] = [.xcode, .homebrew, .docker, .trash, .pnpm, .orbstack, "custom-gradle", "custom-hf"]
        for mask in 0..<(1 << overlapping.count) {
            for moleOn in [false, true] {
                for leaveTrash in [false, true] {
                    for skipped in [Set<String>(), ["derived-data", "device-support"]] {
                        var s = Settings()
                        s.enabledCleaners = Set(all.filter { !overlapping.contains($0) || mask & (1 << overlapping.firstIndex(of: $0)!) != 0 })
                        if !moleOn { s.enabledCleaners.remove(.mole) }
                        s.moleLeaveTrash = leaveTrash
                        s.moleSkippedPiles = skipped
                        for (claim, owners) in CleanerRegistry.owners(settings: s, moleInstalled: true) {
                            XCTAssertEqual(owners.count, 1, "\(claim) owned by \(owners) (mask \(mask), mole \(moleOn), skipped \(skipped))")
                        }
                        // The hand-over: what Mole skips is the Xcode step's, and Mole is told to keep it.
                        if moleOn && s.enabledCleaners.contains(.xcode) && !skipped.isEmpty {
                            let owners = CleanerRegistry.owners(settings: s, moleInstalled: true)
                            XCTAssertEqual(owners["~/Library/Developer/Xcode/DerivedData"], [.xcode])
                            XCTAssertEqual(owners["~/Library/Developer/CoreSimulator/Caches"], [.mole])
                            XCTAssertTrue(CleanerRegistry.pathsHandedFromMole(s).contains("~/Library/Developer/Xcode/DerivedData"))
                        }
                    }
                }
            }
        }
    }

    // MARK: Settings from older versions

    func testSettingsFrom04LoadWithTheNewDefaults() throws {
        let blob = #"{"appleAIIncludeModelBundles":true,"autoCleanEnabled":true,"cleaningReviewed":true,"cooldownHours":6,"enabledCleaners":["powerlog","appleAI","pnpm","mole","xcode","homebrew"],"knownCleaners":["powerlog","appleAI","pnpm","orbstack","mole","xcode","homebrew","docker","trash"],"launchAtLogin":true,"moleLeaveTrash":true,"newCleanersNotice":[],"orbMode":"prune","snoozeMinutes":30,"thresholdGB":5,"trashMinAgeDays":45,"warnGB":10}"#
        let s = try JSONDecoder().decode(Settings.self, from: Data(blob.utf8))
        XCTAssertEqual(s.customCleaners, [])
        XCTAssertEqual(s.minimumBytes, [:])
        XCTAssertEqual(s.xcodeKeepDerivedDays, 0)
        XCTAssertEqual(s.brewPruneDays, 0)
        XCTAssertFalse(s.pnpmKeepStore)
        XCTAssertEqual(s.moleKeepPaths, [])
        XCTAssertEqual(s.trashMinAgeDays, 45)
        XCTAssertEqual(s.enabledCleaners, [.powerlog, .appleAI, .pnpm, .mole, .xcode, .homebrew])
        XCTAssertEqual(s.newCleanersNotice, [.systemLeftovers], "only 1.1's cleaner is new to it")
    }

    func testCustomCleanersAndOptionsRoundTrip() throws {
        var s = Settings()
        s.customCleaners = [gradle, cargo]
        s.enabledCleaners.insert(gradle.id)
        s.setMinimum(gradle.id, 200_000_000)
        s.setMinimum(.mole, 500_000_000)
        s.xcodeKeepDerivedDays = 7
        s.brewPruneDays = 30
        s.pnpmKeepStore = true
        s.moleKeepPaths = ["~/.cache/huggingface"]
        s.moleSkippedPiles = ["derived-data"]          // never stored
        let data = try JSONEncoder().encode(s)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("moleSkippedPiles"))
        let back = try JSONDecoder().decode(Settings.self, from: data)
        var expected = s
        expected.moleSkippedPiles = []
        XCTAssertEqual(back, expected)
        XCTAssertEqual(back.minimum(gradle.id), 200_000_000)
        XCTAssertNil(back.minimum(cargo.id))
        // The custom ids stay in enabledCleaners and are not taken for cleaners a newer version added.
        XCTAssertTrue(back.enabledCleaners.contains(gradle.id))
        XCTAssertTrue(back.newCleanersNotice.isEmpty)
    }

    func testOneUnreadableCustomCleanerDoesNotLoseTheOthers() throws {
        let blob = #"{"customCleaners":[{"id":"custom-a","name":"A","kind":"emptyFolder","folder":"~/.a/b"},{"id":"custom-b","name":"B","kind":"teleport"},{"name":"no id"},{"id":"custom-c","name":"C","kind":"command","command":"true","ranByHand":true,"futureKey":1}],"minimumBytes":{"custom-a":100000000}}"#
        let s = try JSONDecoder().decode(Settings.self, from: Data(blob.utf8))
        XCTAssertEqual(s.customCleaners.map(\.id), ["custom-a", "custom-c"])
        XCTAssertEqual(s.customCleaners[1].ranByHand, true)
        XCTAssertEqual(s.minimum("custom-a"), 100_000_000)
    }

    func testRemovingACustomCleanerRemovesItsSwitchAndMinimum() {
        var s = Settings()
        s.customCleaners = [gradle]
        s.enabledCleaners.insert(gradle.id)
        s.setMinimum(gradle.id, 1)
        s.removeCustom(gradle.id)
        XCTAssertTrue(s.customCleaners.isEmpty)
        XCTAssertFalse(s.enabledCleaners.contains(gradle.id))
        XCTAssertNil(s.minimum(gradle.id))
    }

    // MARK: Recipes

    func testRecipeRoundTripNeverCarriesIdsOrTrust() throws {
        var trusted = cargo
        trusted.ranByHand = true
        trusted.previewCommand = "cargo cache --dry-run"
        let recipe = CustomCleanerRecipe(cleaners: [gradle, trusted], minimums: [gradle.id: 200_000_000])
        let text = String(decoding: recipe.data(), as: UTF8.self)
        XCTAssertFalse(text.contains("custom-"), "no ids")
        XCTAssertFalse(text.contains("ranByHand"), "never whether a command ran by hand")
        let read = try CustomCleanerRecipe.read(recipe.data())
        let imported = read.importedCleaners()
        XCTAssertEqual(imported.count, 2)
        XCTAssertNotEqual(imported[0].cleaner.id, gradle.id, "fresh ids")
        XCTAssertEqual(imported[0].cleaner.folder, "~/.gradle/caches")
        XCTAssertEqual(imported[0].cleaner.olderThanDays, 30)
        XCTAssertEqual(imported[0].cleaner.busyProcessNames, ["gradle", "java"])
        XCTAssertEqual(imported[0].minimumBytes, 200_000_000)
        XCTAssertEqual(imported[1].cleaner.command, "cargo cache --autoclean")
        XCTAssertEqual(imported[1].cleaner.previewCommand, "cargo cache --dry-run")
        XCTAssertFalse(imported[1].cleaner.ranByHand, "an imported command always starts unproven")
    }

    func testRecipeReadErrors() {
        XCTAssertThrowsError(try CustomCleanerRecipe.read(Data("{}".utf8))) { XCTAssertEqual($0 as? CustomCleanerRecipe.ReadError, .notARecipe) }
        XCTAssertThrowsError(try CustomCleanerRecipe.read(Data("not json".utf8)))
        XCTAssertThrowsError(try CustomCleanerRecipe.read(Data(#"{"format":"cleanmymini-recipe","version":9,"cleaners":[{"name":"x","kind":"command"}]}"#.utf8))) {
            XCTAssertEqual($0 as? CustomCleanerRecipe.ReadError, .newerVersion(9))
        }
        XCTAssertThrowsError(try CustomCleanerRecipe.read(Data(#"{"format":"cleanmymini-recipe","version":1,"cleaners":[]}"#.utf8))) {
            XCTAssertEqual($0 as? CustomCleanerRecipe.ReadError, .empty)
        }
    }

    func testBasicProblems() {
        XCTAssertNil(gradle.basicProblem())
        XCTAssertNil(cargo.basicProblem())
        XCTAssertNotNil(CustomCleaner(name: " ", folder: "~/.a/b").basicProblem())
        XCTAssertNotNil(CustomCleaner(name: "x", folder: "").basicProblem())
        XCTAssertNotNil(CustomCleaner(name: "x", folder: "~/.a/b", namePattern: "a/b").basicProblem())
        XCTAssertNotNil(CustomCleaner(name: "x", kind: .command, command: "  ").basicProblem())
        XCTAssertNotNil(CustomCleaner(name: "x", kind: .command, command: "true", timeoutMinutes: 0).basicProblem())
        XCTAssertNotNil(CustomCleaner(name: "x", folder: "~/.a/b", busyProcessNames: ["/usr/bin/java"]).basicProblem())
        XCTAssertEqual(CustomCleaner.parseProcessNames(" gradle, java ,,gradle\nkotlin "), ["gradle", "java", "kotlin"])
        var c = cargo
        c.ranByHand = true
        var edited = c
        edited.name = "Renamed"
        XCTAssertFalse(edited.commandChanged(from: c))
        edited.command = "cargo cache -a"
        XCTAssertTrue(edited.commandChanged(from: c))
    }

    // MARK: Busy rule by process name

    func testBusyWhileANamedProcessRuns() {
        CleanerRegistry.install([gradle, cargo])
        let processes = [ProcessEntry(pid: 10, ppid: 1, command: "/usr/libexec/claude"),
                         ProcessEntry(pid: 11, ppid: 10, command: "/opt/homebrew/bin/Gradle --daemon"),
                         ProcessEntry(pid: 12, ppid: 1, command: "/Applications/Xcode.app/Contents/MacOS/Xcode")]
        let r = ActivityClassifier(agents: [AgentSignature(executable: "claude", name: "Claude Code")])
            .classify(orbStackRunning: false, runningContainers: 0, processes: processes, secondsSinceUserInput: nil)
        XCTAssertTrue(r.busy.contains("custom-gradle"))
        XCTAssertEqual(r.reasons["custom-gradle"], "Gradle is running, started by Claude Code.")
        XCTAssertFalse(r.busy.contains("custom-cargo"))
        XCTAssertTrue(r.processNames.contains("Xcode"))
        XCTAssertEqual(CleanerRegistry.pilesMoleSkips(runningProcesses: r.processNames), ["derived-data", "device-support"])
    }

    // MARK: Coordinator

    struct SUT {
        let c: Coordinator
        let state: AppState
        let disk: FakeDisk
        let probe: FakeProbe
        let runner: FakeRunner
        let history: MemoryHistoryStore
        let store: MemorySettingsStore
    }

    func makeSUT(_ settings: Settings, freeGB: Double = 20) -> SUT {
        var settings = settings
        settings.cleaningReviewed = true
        let state = AppState()
        let disk = FakeDisk(); disk.setGB(freeGB)
        let probe = FakeProbe()
        let runner = FakeRunner(disk: disk)
        let store = MemorySettingsStore(); store.stored.value = settings
        let history = MemoryHistoryStore()
        let c = Coordinator(state: state, disk: disk, probe: probe, runner: runner, settingsStore: store,
                            history: history, logStore: InMemoryLogStore(), notifier: FakeNotifier(), clock: FakeClock())
        return SUT(c: c, state: state, disk: disk, probe: probe, runner: runner, history: history, store: store)
    }

    func settingsWith(_ cleaners: [CustomCleaner]) -> Settings {
        var s = Settings()
        s.customCleaners = cleaners
        for c in cleaners { s.enabledCleaners.insert(c.id) }
        return s
    }

    func testTheCoordinatorInstallsTheSavedCustomCleaners() {
        let s = makeSUT(settingsWith([gradle]))
        XCTAssertEqual(CleanerRegistry.ids(in: .custom), ["custom-gradle"])
        var next = s.state.settings
        next.customCleaners.append(cargo)
        s.c.updateSettings(next)
        XCTAssertEqual(CleanerRegistry.ids(in: .custom), ["custom-gradle", "custom-cargo"])
        next.removeCustom(gradle.id)
        s.c.updateSettings(next)
        XCTAssertEqual(CleanerRegistry.ids(in: .custom), ["custom-cargo"])
    }

    func testACommandStaysOutOfAutomaticCleaningUntilItRanByHand() async {
        let s = makeSUT(settingsWith([gradle, cargo]), freeGB: 3)
        await s.c.tick(); await s.c.tick()
        await s.c.waitForActions()
        XCTAssertTrue(s.runner.calls.value.contains("custom-gradle"))
        XCTAssertFalse(s.runner.calls.value.contains("custom-cargo"), "not run by hand yet")
        XCTAssertEqual(s.state.logs["custom-cargo"]?.outcome, .skipped(LogLines.notRunByHandYet))
        XCTAssertTrue(s.state.logs["custom-cargo"]?.lines.first?.contains("run it by hand") ?? false)
        XCTAssertFalse(s.state.settings.custom("custom-cargo")!.ranByHand)

        // Run by hand once, successfully: from now on it is part of automatic cleaning.
        s.c.runSingle("custom-cargo")
        await s.c.waitForActions()
        XCTAssertTrue(s.state.settings.custom("custom-cargo")!.ranByHand)
        XCTAssertTrue(s.store.stored.value.custom("custom-cargo")!.ranByHand, "saved")
    }

    func testAFailedRunByHandDoesNotProveTheCommand() async {
        let s = makeSUT(settingsWith([cargo]))
        s.runner.outcomes.value["custom-cargo"] = .failed("exit code 1")
        s.c.runSingle("custom-cargo")
        await s.c.waitForActions()
        XCTAssertFalse(s.state.settings.custom("custom-cargo")!.ranByHand)
    }

    func testMinimumsSkipSmallStepsOnlyInACleanOfSeveral() async {
        var settings = settingsWith([gradle])
        settings.setMinimum(.pnpm, 500_000_000)
        settings.setMinimum(gradle.id, 200_000_000)
        settings.setMinimum(.powerlog, 1_000_000_000)
        let s = makeSUT(settings)
        s.runner.estimates.value = [.pnpm: 120_000_000, "custom-gradle": 900_000_000]      // power log: unknown
        await s.c.refreshEstimatesNow()
        s.c.cleanAllNow()
        await s.c.waitForActions()
        XCTAssertFalse(s.runner.calls.value.contains(.pnpm))
        XCTAssertTrue(s.runner.calls.value.contains("custom-gradle"), "over its minimum")
        XCTAssertTrue(s.runner.calls.value.contains(.powerlog), "an unknown estimate runs")
        XCTAssertEqual(s.state.steps[.pnpm], .skipped("would free less than 500 MB"))
        let result = s.history.records.value.last!.results.first { $0.cleaner == .pnpm }
        XCTAssertEqual(result?.outcome, .skipped("would free less than 500 MB"))
        XCTAssertTrue(s.state.logs[.pnpm]?.lines.first?.contains("under the minimum you set") ?? false)

        // On its own it always runs.
        s.c.runSingle(.pnpm)
        await s.c.waitForActions()
        XCTAssertTrue(s.runner.calls.value.contains(.pnpm))
    }

    func testHistoryKeepsTheNameAfterTheCleanerIsDeleted() async {
        let s = makeSUT(settingsWith([gradle]))
        s.c.runSingle("custom-gradle")
        await s.c.waitForActions()
        var next = s.state.settings
        next.removeCustom(gradle.id)
        s.c.updateSettings(next)
        let r = s.history.records.value.last!.results.first!
        XCTAssertEqual(r.name, "Gradle cache")
        XCTAssertEqual(r.title, "Gradle cache")
        XCTAssertNil(CleanerID("custom-gradle").descriptor)
    }

    func testWithXcodeOpenTheXcodeStepTakesWhatMoleWouldSkip() async {
        var settings = Settings()
        settings.enabledCleaners = [.xcode, .mole]
        let s = makeSUT(settings)
        s.runner.unavailable.value = [:]
        var r = ActivityReport()
        r.processNames = ["Xcode", "launchd"]
        s.probe.report.value = r
        s.c.cleanAllNow()
        await s.c.waitForActions()
        XCTAssertEqual(s.runner.calls.value, [.xcode, .mole])
        let handed = s.runner.runSettings.value[.xcode]!
        XCTAssertEqual(handed.moleSkippedPiles, ["derived-data", "device-support"])
        XCTAssertEqual(s.runner.runSettings.value[.mole]!.moleSkippedPiles, ["derived-data", "device-support"])
        XCTAssertTrue(s.state.settings.moleSkippedPiles.isEmpty, "decided per clean, never kept")
        XCTAssertTrue(s.store.stored.value.moleSkippedPiles.isEmpty)

        // Xcode closed: Mole takes everything again.
        s.probe.report.value = ActivityReport()
        s.c.cleanAllNow()
        await s.c.waitForActions()
        XCTAssertTrue(s.runner.runSettings.value[.xcode]!.moleSkippedPiles.isEmpty)
    }

    func testMoleOffMeansNoHandOver() async {
        var settings = Settings()
        settings.enabledCleaners = [.xcode]
        let s = makeSUT(settings)
        s.runner.unavailable.value = [:]
        var r = ActivityReport()
        r.processNames = ["Xcode"]
        s.probe.report.value = r
        s.c.cleanAllNow()
        await s.c.waitForActions()
        XCTAssertTrue(s.runner.runSettings.value[.xcode]!.moleSkippedPiles.isEmpty)
    }

    func testABusyCustomCleanerIsAskedAbout() async {
        let s = makeSUT(settingsWith([gradle]), freeGB: 3)
        s.probe.setBusy(["custom-gradle"])
        await s.c.tick(); await s.c.tick()
        guard case .asking(let report) = s.state.phase else { return XCTFail("\(s.state.phase)") }
        XCTAssertEqual(report.busy, ["custom-gradle"])
        s.c.answer(.skipBusy)
        await s.c.waitForActions()
        XCTAssertFalse(s.runner.calls.value.contains("custom-gradle"))
    }

    func testStatusReportListsCustomCleanersAndOptions() {
        CleanerRegistry.install([gradle, cargo])
        var settings = settingsWith([gradle, cargo])
        settings.setMinimum(gradle.id, 200_000_000)
        settings.brewPruneDays = 30
        let report = StatusReport(version: "0.5.0", build: "5", settingsSource: "test", disk: nil, permissions: nil,
                                  helperPing: .failed("x"), expectedProtocol: "3", detected: Detected(tools: [:]),
                                  unavailable: [:], settings: settings, hasSavedSettings: true, historyCount: 0,
                                  welcomeDone: true, interface: [], home: "/Users/someone")
        let text = report.render()
        XCTAssertTrue(text.contains("Gradle cache"), text)
        XCTAssertTrue(text.contains("yours: empty ~/.gradle/caches"), text)
        XCTAssertTrue(text.contains("not yet run by hand"), text)
        XCTAssertTrue(text.contains("skipped under 200 MB"), text)
        XCTAssertTrue(text.contains("Homebrew prune 30 days"), text)
        XCTAssertTrue(text.contains("Custom cleaners 2 of 20"), text)
    }
}
