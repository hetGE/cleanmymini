import XCTest
import CleanCore
@testable import CleanEngine

@MainActor
final class CoordinatorTests: XCTestCase {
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
        let logs: InMemoryLogStore
    }

    /// - Parameter reviewed: false for a fresh install (first clean shows a preview); the
    ///   other tests run as an app that has been reviewed.
    func makeSUT(settings: Settings = Settings(), freeGB: Double = 20,
                 logs: InMemoryLogStore = InMemoryLogStore(), reviewed: Bool = true) -> SUT {
        var settings = settings
        if reviewed { settings.cleaningReviewed = true }
        let state = AppState()
        let disk = FakeDisk(); disk.setGB(freeGB)
        let probe = FakeProbe()
        let runner = FakeRunner(disk: disk)
        let notifier = FakeNotifier()
        let clock = FakeClock()
        let history = MemoryHistoryStore()
        let store = MemorySettingsStore(); store.stored.value = settings
        let c = Coordinator(state: state, disk: disk, probe: probe, runner: runner, settingsStore: store,
                            history: history, logStore: logs, notifier: notifier, clock: clock)
        return SUT(c: c, state: state, disk: disk, probe: probe, runner: runner, notifier: notifier,
                   clock: clock, history: history, settings: store, logs: logs)
    }

    let all: [CleanerID] = [.powerlog, .appleAI, .pnpm, .orbstack]

    func lowTicks(_ s: SUT, _ n: Int = 2) async { for _ in 0..<n { await s.c.tick() } }

    // MARK: Triggering

    func testNoTriggerAboveThreshold() async {
        let s = makeSUT(freeGB: 20)
        await lowTicks(s, 5)
        XCTAssertEqual(s.runner.calls.value, [])
        XCTAssertEqual(s.state.phase, .monitoring)
        XCTAssertEqual(s.state.disk?.freeBytes, 20 * GB)
        XCTAssertEqual(s.probe.calls.value, 0)
    }

    func testSingleLowReadingDoesNotTriggerTwoDo() async {
        let s = makeSUT(freeGB: 3)
        await s.c.tick()
        XCTAssertEqual(s.runner.calls.value, [])
        s.disk.setGB(8); await s.c.tick()     // streak broken
        s.disk.setGB(3); await s.c.tick()
        XCTAssertEqual(s.runner.calls.value, [])
        await s.c.tick()
        XCTAssertEqual(s.runner.calls.value, all)
    }

    func testAutoCleanDisabledNeverTriggers() async {
        var st = Settings(); st.autoCleanEnabled = false
        let s = makeSUT(settings: st, freeGB: 3)
        await lowTicks(s, 4)
        XCTAssertEqual(s.runner.calls.value, [])
    }

    func testNothingBusyRunsAllInOrderWithoutAsking() async {
        let s = makeSUT(freeGB: 3)
        s.runner.freedPerCleaner.value = [.orbstack: 10 * GB]
        await lowTicks(s)
        XCTAssertEqual(s.runner.calls.value, all)
        XCTAssertEqual(s.notifier.questions, 0)
        XCTAssertEqual(s.notifier.posted.value.first, .cleaningStarted(.automatic))
        XCTAssertEqual(s.notifier.finished.count, 1)
        XCTAssertEqual(s.state.phase, .cooldown(until: s.clock.now().addingTimeInterval(6 * 3600)))
        XCTAssertEqual(s.notifier.stillLows, 0)
        for c in all { if case .done = s.state.steps[c]! {} else { XCTFail("\(c) not done") } }
    }

    func testOrbStackRunningWithNoContainersDoesNotAsk() async {
        let s = makeSUT(freeGB: 3)
        var r = ActivityReport(); r.orbStackRunning = true; r.agentSessions = ["Claude Code"]; r.secondsSinceUserInput = 1
        s.probe.report.value = r
        await lowTicks(s)
        XCTAssertEqual(s.notifier.questions, 0)
        XCTAssertEqual(s.runner.calls.value, all)
    }

    // MARK: Asking

    func testContainersRunningAsksAndWaits() async {
        let s = makeSUT(freeGB: 3)
        s.probe.setBusy([.orbstack], containers: 3)
        await lowTicks(s)
        guard case .asking(let report) = s.state.phase else { return XCTFail("not asking: \(s.state.phase)") }
        XCTAssertEqual(report.runningContainers, 3)
        XCTAssertEqual(s.runner.calls.value, [])
        XCTAssertEqual(s.notifier.questions, 1)
        XCTAssertEqual(s.state.steps[.orbstack], .held("OrbStack busy"))
        XCTAssertEqual(s.state.steps[.powerlog], .pending)
        // Further ticks while asking do nothing.
        await lowTicks(s, 3)
        XCTAssertEqual(s.runner.calls.value, [])
        XCTAssertEqual(s.notifier.questions, 1)
    }

    func testAnswerCleanEverything() async {
        let s = makeSUT(freeGB: 3)
        s.probe.setBusy([.orbstack, .pnpm], containers: 2)
        await lowTicks(s)
        s.c.answer(.cleanEverything)
        await s.c.waitForActions()
        XCTAssertEqual(s.runner.calls.value, all)
        XCTAssertEqual(s.notifier.withdrawn.value, 1)
        XCTAssertEqual(s.history.records.value.first?.results.map(\.outcome), [.success, .success, .success, .success])
        if case .cooldown = s.state.phase {} else { XCTFail("expected cooldown") }
    }

    func testAnswerSkipBusy() async {
        let s = makeSUT(freeGB: 3)
        s.probe.setBusy([.orbstack], containers: 2)
        await lowTicks(s)
        s.c.answer(.skipBusy)
        await s.c.waitForActions()
        XCTAssertEqual(s.runner.calls.value, [.powerlog, .appleAI, .pnpm])
        XCTAssertEqual(s.state.steps[.orbstack], .skipped("in use"))
        let rec = s.history.records.value.first
        XCTAssertEqual(rec?.results.map(\.cleaner), all)
        XCTAssertEqual(rec?.results.last?.outcome, .skipped("in use"))
        XCTAssertEqual(s.notifier.withdrawn.value, 1)
    }

    func testAnswerNotNowSnoozes() async {
        let s = makeSUT(freeGB: 3)
        s.probe.setBusy([.pnpm])
        await lowTicks(s)
        s.c.answer(.notNow)
        await s.c.waitForActions()
        XCTAssertEqual(s.runner.calls.value, [])
        XCTAssertEqual(s.state.phase, .snoozed(until: s.clock.now().addingTimeInterval(30 * 60)))
        XCTAssertTrue(s.state.steps.values.allSatisfy { $0 == .idle })
        XCTAssertEqual(s.notifier.withdrawn.value, 1)
        XCTAssertTrue(s.history.records.value.isEmpty)
    }

    func testAnswerIgnoredWhenNotAsking() async {
        let s = makeSUT()
        s.c.answer(.cleanEverything)
        await s.c.waitForActions()
        XCTAssertEqual(s.runner.calls.value, [])
        XCTAssertEqual(s.notifier.withdrawn.value, 0)
    }

    func testSnoozeExpiryAsksAgain() async {
        let s = makeSUT(freeGB: 3)
        s.probe.setBusy([.orbstack], containers: 1)
        await lowTicks(s)
        s.c.answer(.notNow)
        await lowTicks(s, 3)
        XCTAssertEqual(s.notifier.questions, 1)
        s.clock.advance(31 * 60)
        await s.c.tick()
        XCTAssertEqual(s.state.phase, .monitoring)
        XCTAssertEqual(s.notifier.questions, 1)
        await s.c.tick()
        XCTAssertEqual(s.notifier.questions, 2)
        if case .asking = s.state.phase {} else { XCTFail("expected asking") }
    }

    func testConfirmFirstAsksOnAutomaticOnly() async {
        var st = Settings(); st.orbMode = .confirmFirst
        let s = makeSUT(settings: st, freeGB: 3)
        await lowTicks(s)
        guard case .asking(let report) = s.state.phase else { return XCTFail("not asking") }
        XCTAssertTrue(report.busy.contains(.orbstack))
        XCTAssertNotNil(report.reasons[.orbstack])
        if case .held = s.state.steps[.orbstack]! {} else { XCTFail("orbstack not held") }
        s.c.answer(.skipBusy)
        await s.c.waitForActions()
        XCTAssertEqual(s.runner.calls.value, [.powerlog, .appleAI, .pnpm])

        // Manual run: no question.
        let m = makeSUT(settings: st, freeGB: 3)
        m.c.cleanAllNow()
        await m.c.waitForActions()
        XCTAssertEqual(m.notifier.questions, 0)
        XCTAssertEqual(m.runner.calls.value, all)
        XCTAssertEqual(m.state.phase, .monitoring)
    }

    func testDisabledCleanerNotRun() async {
        var st = Settings(); st.enabledCleaners = [.powerlog, .pnpm, .orbstack]
        let s = makeSUT(settings: st, freeGB: 3)
        await lowTicks(s)
        XCTAssertEqual(s.runner.calls.value, [.powerlog, .pnpm, .orbstack])
        XCTAssertEqual(s.state.steps[.appleAI], .idle)
        XCTAssertEqual(s.history.records.value.first?.results.map(\.cleaner), [.powerlog, .pnpm, .orbstack])
    }

    func testDisabledBusyCleanerDoesNotCauseQuestion() async {
        var st = Settings(); st.enabledCleaners = [.powerlog, .appleAI]
        let s = makeSUT(settings: st, freeGB: 3)
        s.probe.setBusy([.orbstack], containers: 4)
        await lowTicks(s)
        XCTAssertEqual(s.notifier.questions, 0)
        XCTAssertEqual(s.runner.calls.value, [.powerlog, .appleAI])
    }

    // MARK: Stopping

    func testStopAfterCurrentStep() async {
        let s = makeSUT(freeGB: 3)
        let c = s.c
        s.runner.duringRun = { id in if id == .appleAI { c.stopAfterCurrentStep() } }
        await lowTicks(s)
        XCTAssertEqual(s.runner.calls.value, [.powerlog, .appleAI])
        XCTAssertEqual(s.state.steps[.pnpm], .skipped("stopped"))
        XCTAssertEqual(s.state.steps[.orbstack], .skipped("stopped"))
        XCTAssertFalse(s.state.stopRequested)
        XCTAssertEqual(s.history.records.value.first?.results.map(\.outcome),
                       [.success, .success, .skipped("stopped"), .skipped("stopped")])
    }

    func testStopAtTarget() async {
        var st = Settings(); st.stopAtTargetGB = 10
        let s = makeSUT(settings: st, freeGB: 3)
        s.runner.freedPerCleaner.value = [.powerlog: 2 * GB, .appleAI: 6 * GB]
        await lowTicks(s)
        XCTAssertEqual(s.runner.calls.value, [.powerlog, .appleAI])
        XCTAssertEqual(s.state.steps[.pnpm], .skipped("target reached"))
        XCTAssertEqual(s.state.steps[.orbstack], .skipped("target reached"))
    }

    func testStopAtTargetDoesNotSkipFirstStep() async {
        var st = Settings(); st.stopAtTargetGB = 10
        let s = makeSUT(settings: st, freeGB: 50)
        s.c.cleanAllNow()
        await s.c.waitForActions()
        XCTAssertEqual(s.runner.calls.value, [.powerlog])
    }

    // MARK: Cooldown, still low, history

    func testCooldownBlocksSecondAutomaticRunAndExpires() async {
        let s = makeSUT(freeGB: 3)
        await lowTicks(s)
        XCTAssertEqual(s.runner.calls.value.count, 4)
        await lowTicks(s, 5)
        s.clock.advance(5 * 3600)
        await lowTicks(s, 3)
        XCTAssertEqual(s.runner.calls.value.count, 4)
        s.clock.advance(1 * 3600 + 1)
        await s.c.tick()
        XCTAssertEqual(s.state.phase, .monitoring)
        XCTAssertEqual(s.runner.calls.value.count, 4)
        await s.c.tick()
        XCTAssertEqual(s.runner.calls.value.count, 8)
    }

    func testStillLowNotification() async {
        let s = makeSUT(freeGB: 3)
        s.runner.freedPerCleaner.value = [.pnpm: GB / 2]
        await lowTicks(s)
        XCTAssertEqual(s.notifier.stillLows, 1)
        XCTAssertEqual(s.notifier.posted.value.last, .stillLow(freeBytes: 3 * GB + GB / 2))
    }

    func testHistoryRecordAndFreedBytesFromDiskDeltas() async {
        let s = makeSUT(freeGB: 3)
        s.runner.freedPerCleaner.value = [.powerlog: 100, .appleAI: 2 * GB, .orbstack: 5 * GB]
        s.runner.outcomes.value = [.pnpm: .failed("boom")]
        let t0 = s.clock.now()
        await lowTicks(s)
        let rec = s.history.records.value.first!
        XCTAssertEqual(rec.trigger, .automatic)
        XCTAssertEqual(rec.date, t0)
        XCTAssertEqual(rec.freeBytesBefore, 3 * GB)
        XCTAssertEqual(rec.freeBytesAfter, 3 * GB + 100 + 7 * GB)
        XCTAssertEqual(rec.results.map(\.freedBytes), [100, 2 * GB, 0, 5 * GB])
        XCTAssertEqual(rec.results[2].outcome, .failed("boom"))
        XCTAssertEqual(s.state.steps[.pnpm], .failed("boom"))
        XCTAssertEqual(s.state.steps[.appleAI], .done(freedBytes: 2 * GB))
        XCTAssertEqual(s.state.freedThisRun, 100 + 7 * GB)
        XCTAssertEqual(s.state.history.first, rec)
        XCTAssertEqual(s.notifier.finished.first, rec)
        XCTAssertEqual(s.state.disk?.freeBytes, rec.freeBytesAfter)
    }

    func testNegativeDeltaClampedToZero() async {
        let s = makeSUT(freeGB: 3)
        s.runner.freedPerCleaner.value = [.powerlog: -GB]
        await lowTicks(s)
        XCTAssertEqual(s.history.records.value.first?.results.first?.freedBytes, 0)
    }

    func testManualRunDuringCooldown() async {
        let s = makeSUT(freeGB: 3)
        await lowTicks(s)
        if case .cooldown = s.state.phase {} else { return XCTFail("expected cooldown") }
        s.c.cleanAllNow()
        await s.c.waitForActions()
        XCTAssertEqual(s.runner.calls.value.count, 8)
        XCTAssertEqual(s.state.phase, .monitoring)
        XCTAssertEqual(s.history.records.value.last?.trigger, .manual)
        XCTAssertEqual(s.notifier.stillLows, 1) // only from the automatic run
    }

    func testRunSingleBusyAsksAndSkipBusyRunsNothing() async {
        let s = makeSUT()
        s.probe.setBusy([.pnpm])
        s.c.runSingle(.pnpm)
        await s.c.waitForActions()
        if case .asking = s.state.phase {} else { return XCTFail("expected asking") }
        s.c.answer(.skipBusy)
        await s.c.waitForActions()
        XCTAssertEqual(s.runner.calls.value, [])
        XCTAssertEqual(s.state.phase, .monitoring)
        XCTAssertTrue(s.history.records.value.isEmpty)

        s.c.runSingle(.powerlog)
        await s.c.waitForActions()
        XCTAssertEqual(s.runner.calls.value, [.powerlog])
        XCTAssertEqual(s.history.records.value.first?.results.map(\.cleaner), [.powerlog])
    }

    func testCleanAllNowIgnoredWhileAsking() async {
        let s = makeSUT(freeGB: 3)
        s.probe.setBusy([.orbstack], containers: 1)
        await lowTicks(s)
        s.c.cleanAllNow()
        s.c.runSingle(.powerlog)
        await s.c.waitForActions()
        XCTAssertEqual(s.runner.calls.value, [])
        XCTAssertEqual(s.probe.calls.value, 1)
    }

    func testLogTailCollected() async {
        let s = makeSUT()
        var seen: [String] = []
        let st = s.state
        s.runner.duringRun = { _ in seen = st.logTail }
        s.c.runSingle(.pnpm)
        await s.c.waitForActions()
        // Output is delivered via the main queue; give it a chance to drain.
        for _ in 0..<50 where s.state.logTail.isEmpty { await Task.yield() }
        _ = seen
        XCTAssertEqual(s.state.logTail, ["running pnpm"])
    }

    // MARK: Estimates, settings, daemon, loop

    func testRefreshEstimatesAndSettings() async {
        let s = makeSUT()
        s.runner.estimates.value = [.pnpm: 42, .orbstack: 7]
        await s.c.refreshEstimatesNow()
        XCTAssertEqual(s.state.estimates, [.pnpm: 42, .orbstack: 7])

        var st = Settings(); st.thresholdGB = 8
        s.c.updateSettings(st)
        XCTAssertEqual(s.state.settings.thresholdGB, 8)
        XCTAssertEqual(s.settings.stored.value.thresholdGB, 8)
    }

    func testForcedEstimateRefreshSkipsThrottle() async {
        let s = makeSUT()
        s.runner.estimates.value = [.pnpm: 1]
        s.c.refreshEstimates()
        for _ in 0..<100 where s.state.estimates[.pnpm] != 1 { await Task.yield() }
        XCTAssertEqual(s.state.estimates[.pnpm], 1)

        for _ in 0..<50 { await Task.yield() }       // let the first refresh finish

        s.runner.estimates.value = [.pnpm: 2]
        s.c.refreshEstimates()                       // throttled
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(s.state.estimates[.pnpm], 1)

        s.runner.daemonStatus.value = .enabled
        s.c.refreshEstimates(force: true)
        for _ in 0..<200 where s.state.rootDaemon != .enabled { await Task.yield() }
        XCTAssertEqual(s.state.estimates[.pnpm], 2)
        XCTAssertEqual(s.state.rootDaemon, .enabled)
    }

    func testInitLoadsSettingsAndHistory() {
        var st = Settings(); st.cooldownHours = 2
        let store = MemorySettingsStore(); store.stored.value = st
        let hist = MemoryHistoryStore()
        let rec = RunRecord(date: Date(), trigger: .manual, freeBytesBefore: 1, freeBytesAfter: 2, results: [])
        hist.append(rec)
        let disk = FakeDisk()
        let state = AppState()
        _ = Coordinator(state: state, disk: disk, probe: FakeProbe(), runner: FakeRunner(disk: disk),
                        settingsStore: store, history: hist, notifier: FakeNotifier(), clock: FakeClock())
        XCTAssertEqual(state.settings.cooldownHours, 2)
        XCTAssertEqual(state.history, [rec])
    }

    func testRegisterDaemonCallsClosureThenRefreshesStatus() async {
        let state = AppState()
        let disk = FakeDisk()
        let runner = FakeRunner(disk: disk)
        let called = Locked(0)
        let c = Coordinator(state: state, disk: disk, probe: FakeProbe(), runner: runner,
                            settingsStore: MemorySettingsStore(), history: MemoryHistoryStore(),
                            notifier: FakeNotifier(), clock: FakeClock(),
                            registerDaemon: { called.mutate { $0 += 1 }; runner.daemonStatus.value = .enabled })
        c.registerRootDaemon()
        for _ in 0..<50 where state.rootDaemon != .enabled { await Task.yield() }
        XCTAssertEqual(called.value, 1)
        XCTAssertEqual(state.rootDaemon, .enabled)
    }

    func testLoopPollsFasterWhenLow() async {
        let s = makeSUT(freeGB: 8)   // below warnGB 10, above threshold 5
        s.c.start()
        for _ in 0..<200 where s.clock.sleeps.value.count < 3 { await Task.yield() }
        s.c.stop()
        XCTAssertGreaterThanOrEqual(s.clock.sleeps.value.count, 3)
        XCTAssertEqual(s.clock.sleeps.value.first, 15)
        XCTAssertEqual(s.runner.calls.value, [])
    }

    func testDiskReadFailureSetsLastError() async {
        let s = makeSUT()
        s.disk.failNext.value = true
        await s.c.tick()
        XCTAssertNotNil(s.state.lastError)
    }

    // MARK: Orchestrator additions

    func testUnansweredQuestionProceedsOnceActivityEnds() async {
        let s = makeSUT(freeGB: 3)
        s.probe.setBusy([.orbstack], containers: 2)
        await lowTicks(s)
        guard case .asking = s.state.phase else { return XCTFail("expected asking") }
        await s.c.tick()                                  // still busy: keeps asking
        guard case .asking = s.state.phase else { return XCTFail("expected asking") }
        XCTAssertEqual(s.runner.calls.value, [])
        s.probe.setBusy([])                               // containers stopped
        await s.c.tick()
        XCTAssertEqual(s.runner.calls.value, all)
        XCTAssertEqual(s.notifier.withdrawn.value, 1)
        if case .cooldown = s.state.phase {} else { XCTFail("expected cooldown") }
    }

    func testConfirmFirstQuestionNeverProceedsOnItsOwn() async {
        var st = Settings(); st.orbMode = .confirmFirst
        let s = makeSUT(settings: st, freeGB: 3)
        await lowTicks(s, 5)
        guard case .asking = s.state.phase else { return XCTFail("expected asking") }
        XCTAssertEqual(s.runner.calls.value, [])
    }

    func testNotNowOnManualRunDoesNotSnooze() async {
        let s = makeSUT(freeGB: 20)
        s.probe.setBusy([.pnpm])
        s.c.cleanAllNow(); await s.c.waitForActions()
        guard case .asking = s.state.phase else { return XCTFail("expected asking") }
        s.c.answer(.notNow)
        XCTAssertEqual(s.state.phase, .monitoring)
    }
}
