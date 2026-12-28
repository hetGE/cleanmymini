import XCTest
import CleanCore
@testable import CleanEngine

/// A one-shot gate: callers of `wait()` suspend until `open()`.
final class HoldGate: @unchecked Sendable {
    private let lock = NSLock()
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false
    var waiting: Int { lock.lock(); defer { lock.unlock() }; return waiters.count }
    func wait() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            lock.lock()
            if isOpen { lock.unlock(); c.resume(); return }
            waiters.append(c); lock.unlock()
        }
    }
    func open() {
        lock.lock(); isOpen = true; let w = waiters; waiters = []; lock.unlock()
        w.forEach { $0.resume() }
    }
}

/// FakeRunner whose estimates can be held, recording runs that start while an estimate is in flight.
final class EstimateGatedRunner: CleanerRunning, @unchecked Sendable {
    let inner: FakeRunner
    let gate = HoldGate()
    let inEstimate = Locked(0)
    let runsDuringEstimate = Locked<[CleanerID]>([])
    init(_ inner: FakeRunner) { self.inner = inner }
    func estimate(_ cleaner: CleanerID, settings: Settings) async -> Int64? {
        inEstimate.mutate { $0 += 1 }
        await gate.wait()
        inEstimate.mutate { $0 -= 1 }
        return await inner.estimate(cleaner, settings: settings)
    }
    func run(_ cleaner: CleanerID, settings: Settings, onOutput: @escaping @Sendable (String) -> Void) async -> CleanerResult {
        if inEstimate.value > 0 { runsDuringEstimate.mutate { $0.append(cleaner) } }
        return await inner.run(cleaner, settings: settings, onOutput: onOutput)
    }
    func rootDaemonStatus() async -> RootDaemonStatus { await inner.rootDaemonStatus() }
    func availability(_ cleaner: CleanerID) async -> String? { await inner.availability(cleaner) }
    func preview(_ cleaner: CleanerID, settings: Settings, onOutput: @escaping @Sendable (String) -> Void) async -> PreviewResult {
        await inner.preview(cleaner, settings: settings, onOutput: onOutput)
    }
}

/// FakeProbe whose next call can be held.
final class GatedProbe: ActivityProbing, @unchecked Sendable {
    let inner = FakeProbe()
    let gateNext = Locked(false)
    let gate = HoldGate()
    func probe() async -> ActivityReport {
        var hold = false
        gateNext.mutate { hold = $0; $0 = false }
        if hold { await gate.wait() }
        return await inner.probe()
    }
}

@MainActor
/// 0.9 bug hunt: races and stuck states in the coordinator.
final class CoordinatorRaceTests: XCTestCase {
    func make(freeGB: Double, runner: CleanerRunning, probe: ActivityProbing, disk: FakeDisk,
              settings: Settings = .reviewed()) -> (Coordinator, AppState, FakeClock, MemoryHistoryStore, FakeNotifier) {
        let state = AppState()
        disk.setGB(freeGB)
        let clock = FakeClock()
        let history = MemoryHistoryStore()
        let store = MemorySettingsStore(); store.stored.value = settings
        let notifier = FakeNotifier()
        let c = Coordinator(state: state, disk: disk, probe: probe, runner: runner, settingsStore: store,
                            history: history, notifier: notifier, clock: clock)
        return (c, state, clock, history, notifier)
    }

    func spin(until cond: @escaping @MainActor () -> Bool) async {
        var i = 0
        while !cond() && i < 2000 { i += 1; await Task.yield() }
    }

    /// refreshEstimates() checks isBusy once, then awaits slow estimates; a clean may start meanwhile
    /// and run while an estimate (a dry run of the same tool) is still in flight.
    func testEstimatesDoNotOverlapAClean() async {
        let disk = FakeDisk()
        let fake = FakeRunner(disk: disk)
        let runner = EstimateGatedRunner(fake)
        let (c, state, _, _, _) = make(freeGB: 3, runner: runner, probe: FakeProbe(), disk: disk)
        c.refreshEstimates()                          // popover opened
        await spin { runner.inEstimate.value > 0 }
        XCTAssertEqual(runner.inEstimate.value, 1)
        let t = Task { await c.tick(); await c.tick() }   // low space twice: automatic clean
        for _ in 0..<200 { await Task.yield() }
        runner.gate.open()
        await t.value
        await c.waitForActions()
        XCTAssertEqual(runner.runsDuringEstimate.value, [], "a clean ran while an estimate was in flight")
        _ = state
    }

    /// A clock that was ahead when a clean ran leaves a cooldown (and the schedule's notBefore)
    /// far in the future after the clock is corrected: automatic cleaning is dead until then.
    func testCooldownSurvivesClockSetBack() async {
        let disk = FakeDisk()
        let fake = FakeRunner(disk: disk)
        var st = Settings.reviewed()
        st.schedule = CleaningSchedule(kind: .weekly, weekday: 1, hour: 3, minute: 0)
        let (c, state, clock, history, _) = make(freeGB: 3, runner: fake, probe: FakeProbe(), disk: disk, settings: st)
        clock.advance(365 * 86400)                    // clock wrongly a year ahead
        await c.tick(); await c.tick()
        XCTAssertEqual(history.records.value.count, 1)
        clock.advance(-365 * 86400)                   // corrected
        clock.advance(7 * 3600)                       // well past the 6 h cooldown in real time
        for _ in 0..<5 { await c.tick() }
        XCTAssertEqual(history.records.value.count, 2, "low space never cleaned again; phase \(state.phase)")
        if let next = state.scheduleNext {
            XCTAssertLessThan(next.timeIntervalSince(clock.now()), 8 * 86400, "schedule waits until \(next)")
        }
    }

    /// tick()'s "busy tool became idle" path re-checks only `pending != nil` after its await, not that
    /// it is the same question: an automatic question the user said "Not now" to runs anyway, and
    /// the user's own (manual) question opened meanwhile is withdrawn.
    func testStalePendingRunsAfterNotNow() async {
        let disk = FakeDisk()
        let fake = FakeRunner(disk: disk)
        let probe = GatedProbe()
        let (c, state, _, history, _) = make(freeGB: 3, runner: fake, probe: probe, disk: disk)
        probe.inner.setBusy([.orbstack])
        await c.tick(); await c.tick()
        guard case .asking = state.phase, state.askingFor == .automatic else { return XCTFail("\(state.phase)") }

        probe.inner.setBusy([])
        probe.gateNext.value = true
        let t = Task { await c.tick() }               // finds OrbStack idle... while its probe is slow
        await spin { probe.gate.waiting > 0 }
        c.answer(.notNow)                             // user snoozes the automatic question
        probe.inner.setBusy([.pnpm])
        c.cleanAllNow()                               // then asks for a manual clean; pnpm busy: manual question
        await c.waitForActions()
        XCTAssertEqual(state.askingFor, .manual)
        probe.inner.setBusy([])
        probe.gate.open()
        await t.value
        XCTAssertTrue(history.records.value.isEmpty,
                      "ran \(history.records.value.map(\.trigger)) though the automatic question was snoozed; phase \(state.phase)")
    }

    /// cleanAllNow() checks isBusy, then awaits refreshAvailability before beginRun marks the run:
    /// a Preview clicked meanwhile wins and the clean is dropped without a word.
    func testCleanAllNowWindow() async {
        let disk = FakeDisk()
        let fake = FakeRunner(disk: disk)
        let (c, state, _, history, notifier) = make(freeGB: 20, runner: fake, probe: FakeProbe(), disk: disk)
        c.cleanAllNow()
        XCTAssertTrue(c.isBusy, "not busy right after Clean all now")
        c.preview(nil)
        await c.waitForActions()
        await c.waitForActions()
        XCTAssertEqual(history.records.value.count + notifier.questions, 1,
                       "clean dropped silently; preview \(state.preview != nil)")
    }

    /// A manual question nobody answers keeps the phase at .asking forever: low space and the
    /// schedule never clean, even after the busy tool went idle days ago.
    func testUnansweredManualQuestionBlocksAutomaticForever() async {
        let disk = FakeDisk()
        let fake = FakeRunner(disk: disk)
        let probe = FakeProbe()
        let (c, state, clock, history, _) = make(freeGB: 20, runner: fake, probe: probe, disk: disk)
        probe.setBusy([.orbstack])
        c.cleanAllNow(); await c.waitForActions()
        guard case .asking = state.phase else { return XCTFail() }
        probe.setBusy([])
        disk.setGB(2)
        for _ in 0..<10 { clock.advance(86400); await c.tick() }
        XCTAssertGreaterThanOrEqual(history.records.value.count, 1, "10 days at 2 GB free, no clean; phase \(state.phase)")
    }
}
