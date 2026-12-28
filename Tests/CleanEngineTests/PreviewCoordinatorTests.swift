import XCTest
import CleanCore
@testable import CleanEngine

/// The Preview, the first-clean rule, and the 0.2 settings migration.
@MainActor
final class PreviewCoordinatorTests: XCTestCase {
    struct SUT {
        let c: Coordinator
        let state: AppState
        let disk: FakeDisk
        let probe: FakeProbe
        let runner: FakeRunner
        let notifier: FakeNotifier
        let history: MemoryHistoryStore
        let settings: MemorySettingsStore
        let logs: InMemoryLogStore
    }

    /// A fresh install by default: never cleaned, nothing reviewed, no settings saved.
    func makeSUT(reviewed: Bool = false, history records: [RunRecord] = [], saved: Bool = false, freeGB: Double = 20,
                 settings: Settings = Settings()) -> SUT {
        let state = AppState()
        let disk = FakeDisk(); disk.setGB(freeGB)
        let runner = FakeRunner(disk: disk)
        let store = MemorySettingsStore()
        var s = settings; s.cleaningReviewed = reviewed
        store.stored.value = s
        store.saved.value = saved
        let history = MemoryHistoryStore()
        for r in records { history.append(r) }
        let logs = InMemoryLogStore()
        let notifier = FakeNotifier()
        let probe = FakeProbe()
        let c = Coordinator(state: state, disk: disk, probe: probe, runner: runner, settingsStore: store,
                            history: history, logStore: logs, notifier: notifier, clock: FakeClock())
        return SUT(c: c, state: state, disk: disk, probe: probe, runner: runner, notifier: notifier,
                   history: history, settings: store, logs: logs)
    }

    let four: [CleanerID] = [.powerlog, .appleAI, .pnpm, .orbstack]
    let oldRun = RunRecord(date: Date(timeIntervalSince1970: 1_790_000_000), trigger: .manual,
                           freeBytesBefore: 1, freeBytesAfter: 2, results: [])

    // MARK: Preview

    func testPreviewListsEveryEnabledCleanerAndDeletesNothing() async {
        let s = makeSUT(reviewed: true)
        s.runner.estimates.value = [.pnpm: 3 * GB, .orbstack: 7 * GB]
        s.runner.previews.value[.powerlog] = PreviewResult(cleaner: .powerlog, outcome: .skipped("root daemon not enabled"), bytes: nil)
        s.runner.previews.value[.appleAI] = PreviewResult(cleaner: .appleAI, outcome: .success, bytes: GB, bound: .atLeast)
        s.c.preview(nil)
        XCTAssertTrue(s.state.previewInProgress, "marked at once")
        await s.c.waitForActions()

        XCTAssertEqual(s.runner.previewCalls.value, four)
        XCTAssertEqual(s.runner.calls.value, [], "a preview never runs a cleaner")
        XCTAssertEqual(s.history.records.value, [], "nor writes history")
        XCTAssertEqual(s.state.logs, [:], "nor replaces the cleaners' last logs")
        let p = try! XCTUnwrap(s.state.preview)
        XCTAssertFalse(p.isRunning)
        XCTAssertEqual(p.scope, .all)
        XCTAssertEqual(p.cleaners, four)
        XCTAssertEqual(p.totalBytes, 11 * GB)                 // 1 + 3 + 7; the skipped power log is not counted
        XCTAssertTrue(p.totalIsLowerBound)
        XCTAssertEqual(p.notCounted, [.powerlog])
        XCTAssertEqual(p.logs[.pnpm]?.lines.dropFirst().first, "would remove pnpm things")
        XCTAssertEqual(p.logs[.pnpm]?.lines.last, "Preview finished in 0.0 s: would free about 3.0 GB")
        XCTAssertEqual(p.logs[.appleAI]?.lines.last, "Preview finished in 0.0 s: would free at least 1.0 GB")
        XCTAssertEqual(p.logs[.powerlog]?.lines.last, "Preview finished in 0.0 s: a clean would skip this step (root daemon not enabled)")
        XCTAssertEqual(p.logs[.pnpm]?.freedBytes, 3 * GB)
        XCTAssertEqual(s.state.estimates[.pnpm], 3 * GB, "the row shows the figure just measured")
        XCTAssertEqual(s.state.phase, .monitoring)
    }

    func testSinglePreviewAndBusyToolsAreNotedNotStopped() async {
        let s = makeSUT(reviewed: true)
        s.probe.setBusy([.orbstack], containers: 2)
        s.c.preview(.orbstack)
        await s.c.waitForActions()
        XCTAssertEqual(s.runner.previewCalls.value, [.orbstack])
        let p = try! XCTUnwrap(s.state.preview)
        XCTAssertEqual(p.scope, .single(.orbstack))
        XCTAssertEqual(p.busy[.orbstack], "OrbStack busy")
        XCTAssertTrue(p.logs[.orbstack]?.lines.contains("In use: OrbStack busy. A clean would ask before this step.") ?? false)
        XCTAssertEqual(s.state.phase, .monitoring, "a preview never asks")
        XCTAssertEqual(s.notifier.questions, 0)
    }

    func testNoPreviewDuringACleanAndNoCleanDuringAPreview() async {
        let s = makeSUT(reviewed: true)
        s.runner.duringRun = { _ in s.c.preview(nil) }
        s.c.cleanAllNow()
        await s.c.waitForActions()
        XCTAssertEqual(s.runner.previewCalls.value, [])
        XCTAssertNil(s.state.preview)

        s.c.preview(nil)
        s.c.cleanAllNow()                 // ignored while previewing
        s.c.runSingle(.pnpm)
        await s.c.waitForActions()
        XCTAssertEqual(s.runner.calls.value, four, "only the first clean ran")
    }

    // MARK: First clean

    func testFirstManualCleanShowsThePreviewFirst() async {
        let s = makeSUT()
        XCTAssertFalse(s.state.settings.cleaningReviewed)
        s.c.cleanAllNow()
        await s.c.waitForActions()
        XCTAssertEqual(s.runner.calls.value, [], "nothing was cleaned")
        XCTAssertEqual(s.runner.previewCalls.value, four)
        XCTAssertTrue(s.state.settings.cleaningReviewed, "a finished preview counts as seen")
        XCTAssertTrue(s.settings.stored.value.cleaningReviewed, "and is saved")

        s.c.cleanAllNow()                 // the preview's "Clean all now"
        await s.c.waitForActions()
        XCTAssertEqual(s.runner.calls.value, four)
    }

    func testFirstSingleRunShowsThatCleanersPreview() async {
        let s = makeSUT()
        s.c.runSingle(.pnpm)
        await s.c.waitForActions()
        XCTAssertEqual(s.runner.calls.value, [])
        XCTAssertEqual(s.runner.previewCalls.value, [.pnpm])
        XCTAssertEqual(s.state.preview?.scope, .single(.pnpm))
    }

    func testFirstAutomaticCleanWaitsForAPreview() async {
        let s = makeSUT(freeGB: 3)
        for _ in 0..<6 { await s.c.tick() }
        XCTAssertEqual(s.runner.calls.value, [])
        XCTAssertEqual(s.runner.previewCalls.value, [], "nothing runs on its own, not even a preview")
        let asked = s.notifier.posted.value.filter { if case .previewFirst = $0 { return true }; return false }
        XCTAssertEqual(asked, [.previewFirst(freeBytes: 3 * GB)], "said once per launch")
        XCTAssertTrue(s.state.automaticCleaningWaitsForPreview)

        s.c.preview(nil)
        await s.c.waitForActions()
        for _ in 0..<2 { await s.c.tick() }
        XCTAssertEqual(s.runner.calls.value, four, "after a preview, automatic cleaning works")
    }

    func testAllowingAutomaticCleaningWithoutAPreview() async {
        let s = makeSUT(freeGB: 3)
        s.c.allowAutomaticCleaning()
        XCTAssertTrue(s.settings.stored.value.cleaningReviewed)
        for _ in 0..<2 { await s.c.tick() }
        XCTAssertEqual(s.runner.calls.value, four)
        XCTAssertEqual(s.runner.previewCalls.value, [])
    }

    func testAnEmptyPreviewDoesNotCountAsSeen() async {
        var none = Settings(); none.enabledCleaners = []
        let s = makeSUT(settings: none)
        s.c.preview(nil)
        await s.c.waitForActions()
        XCTAssertEqual(s.state.preview?.cleaners, [])
        XCTAssertFalse(s.state.settings.cleaningReviewed)
    }

    // MARK: Migration from 0.1

    func testAnInstallThatCleanedBeforeIsNotAffected() async {
        var old = Settings(); old.orbMode = .fullReset
        let s = makeSUT(history: [oldRun], saved: true, freeGB: 3, settings: old)
        XCTAssertTrue(s.state.settings.cleaningReviewed)
        XCTAssertTrue(s.settings.stored.value.cleaningReviewed, "saved once")
        XCTAssertEqual(s.state.settings.orbMode, .fullReset, "the stored choice is kept")
        for _ in 0..<2 { await s.c.tick() }
        XCTAssertEqual(s.runner.calls.value, four, "automatic cleaning goes on as before")
    }

    func testAnOldInstallThatNeverSavedSettingsKeepsTheFullReset() {
        // 0.1 never saved settings it was not asked to change: its OrbStack step was the default full reset.
        let s = makeSUT(history: [oldRun], saved: false)
        XCTAssertEqual(s.state.settings.orbMode, .fullReset)
        XCTAssertTrue(s.state.settings.cleaningReviewed)
        XCTAssertTrue(s.settings.saved.value)
    }

    func testAFreshInstallGetsTheGentleDefaultAndIsNotSaved() {
        let s = makeSUT()
        XCTAssertEqual(s.state.settings.orbMode, .prune)
        XCTAssertFalse(s.state.settings.cleaningReviewed)
        XCTAssertFalse(s.settings.saved.value, "nothing written just by launching")
    }
}

/// Settings written by 0.1 (fixtures encoded by the 0.1.0 `Settings` encoder).
final class SettingsMigrationTests: XCTestCase {
    /// `Settings()` of 0.1, as JSONEncoder wrote it (keys sorted here; the stored order varies).
    static let v01Defaults = #"{"appleAIIncludeModelBundles":true,"autoCleanEnabled":true,"cooldownHours":6,"enabledCleaners":["orbstack","powerlog","appleAI","pnpm","mole"],"knownCleaners":["pnpm","orbstack","powerlog","appleAI","mole"],"launchAtLogin":true,"moleLeaveTrash":true,"orbMode":"fullReset","snoozeMinutes":30,"thresholdGB":5,"warnGB":10}"#
    /// A 0.1 user who chose prune, turned the Trash protection off and set a target.
    static let v01Prune = #"{"appleAIIncludeModelBundles":true,"autoCleanEnabled":true,"cooldownHours":6,"enabledCleaners":["orbstack","powerlog","appleAI","pnpm","mole"],"knownCleaners":["pnpm","orbstack","powerlog","appleAI","mole"],"launchAtLogin":true,"moleLeaveTrash":false,"orbMode":"prune","snoozeMinutes":30,"stopAtTargetGB":12,"thresholdGB":5,"warnGB":10}"#

    func freshDefaults() -> UserDefaults {
        let name = "CleanEngineTests.migration.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        addTeardownBlock { d.removePersistentDomain(forName: name) }
        return d
    }

    func testNewInstallsKeepVolumes() {
        XCTAssertEqual(Settings().orbMode, .prune)
        XCTAssertFalse(Settings().orbMode.deletesVolumes)
        XCTAssertFalse(Settings().cleaningReviewed)
    }

    func testV01BlobsKeepTheirOrbStackChoice() throws {
        let d = try JSONDecoder().decode(Settings.self, from: Data(Self.v01Defaults.utf8))
        XCTAssertEqual(d.orbMode, .fullReset)
        XCTAssertFalse(d.cleaningReviewed)
        XCTAssertEqual(d.thresholdGB, 5)
        let p = try JSONDecoder().decode(Settings.self, from: Data(Self.v01Prune.utf8))
        XCTAssertEqual(p.orbMode, .prune)
        XCTAssertEqual(p.stopAtTargetGB, 12)
        XCTAssertFalse(p.moleLeaveTrash)
    }

    func testABlobWithoutOrbModeStaysAFullReset() throws {
        var obj = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(Self.v01Prune.utf8)) as? [String: Any])
        obj.removeValue(forKey: "orbMode")
        let data = try JSONSerialization.data(withJSONObject: obj)
        XCTAssertEqual(try JSONDecoder().decode(Settings.self, from: data).orbMode, .fullReset)

        // Through the store, also on its tolerant path (one bad value forces the key-by-key merge).
        let defaults = freshDefaults()
        let store = UserDefaultsSettingsStore(defaults: defaults)
        XCTAssertFalse(store.hasSavedSettings)
        defaults.set(data, forKey: UserDefaultsSettingsStore.defaultKey)
        XCTAssertTrue(store.hasSavedSettings)
        XCTAssertEqual(store.load().orbMode, .fullReset)
        XCTAssertEqual(store.load().stopAtTargetGB, 12)
        obj["thresholdGB"] = "not a number"
        defaults.set(try JSONSerialization.data(withJSONObject: obj), forKey: UserDefaultsSettingsStore.defaultKey)
        let merged = store.load()
        XCTAssertEqual(merged.orbMode, .fullReset)
        XCTAssertEqual(merged.thresholdGB, 5)
        XCTAssertEqual(merged.stopAtTargetGB, 12)
    }

    func testV01BlobsLoadThroughTheStoreAndRoundTrip() throws {
        let defaults = freshDefaults()
        let store = UserDefaultsSettingsStore(defaults: defaults)
        defaults.set(Data(Self.v01Defaults.utf8), forKey: UserDefaultsSettingsStore.defaultKey)
        var s = store.load()
        XCTAssertEqual(s.orbMode, .fullReset)
        s.cleaningReviewed = true
        store.save(s)
        XCTAssertEqual(store.load(), s)
        XCTAssertTrue(store.load().cleaningReviewed)
    }
}
