import XCTest
import CleanCore
import CleanControl
@testable import CleanEngine

/// A probe whose answers follow a script: one report per call, the last one repeating.
final class SequenceProbe: ActivityProbing, @unchecked Sendable {
    let reports: Locked<[ActivityReport]>
    let calls = Locked(0)
    init(_ reports: [ActivityReport]) { self.reports = Locked(reports) }
    func probe() async -> ActivityReport {
        calls.mutate { $0 += 1 }
        var next = ActivityReport()
        reports.mutate { r in next = r.count > 1 ? r.removeFirst() : (r.first ?? ActivityReport()) }
        return next
    }
    static func busy(_ ids: Set<CleanerID>) -> ActivityReport {
        var r = ActivityReport()
        r.busy = ids
        for c in ids { r.reasons[c] = "\(c.title) busy." }
        return r
    }
}

/// 0.7: cleans and previews asked for from outside the app (command line, Shortcuts) and the
/// control service that answers them.
@MainActor
final class RemoteControlTests: XCTestCase {
    struct SUT {
        let c: Coordinator
        let state: AppState
        let disk: FakeDisk
        let runner: FakeRunner
        let notifier: FakeNotifier
        let history: MemoryHistoryStore
        let settings: MemorySettingsStore
        let clock: FakeClock
        let service: ControlService
    }

    override func tearDown() {
        CleanerRegistry.install([])
        super.tearDown()
    }

    func makeSUT(settings: Settings = .reviewed(), probe: ActivityProbing = FakeProbe()) -> SUT {
        let state = AppState()
        let disk = FakeDisk(); disk.setGB(20)
        let runner = FakeRunner(disk: disk)
        let notifier = FakeNotifier()
        let history = MemoryHistoryStore()
        let store = MemorySettingsStore(); store.stored.value = settings
        let clock = FakeClock()
        let c = Coordinator(state: state, disk: disk, probe: probe, runner: runner, settingsStore: store,
                            history: history, notifier: notifier, clock: clock)
        let service = ControlService(coordinator: c, info: .init(version: "0.7.0", build: "7", dryRun: true))
        return SUT(c: c, state: state, disk: disk, runner: runner, notifier: notifier, history: history,
                   settings: store, clock: clock, service: service)
    }

    let all: [CleanerID] = [.powerlog, .appleAI, .pnpm, .orbstack]

    func outcome(_ r: Result<RemoteCleanOutcome, RemoteRefusal>, file: StaticString = #filePath, line: UInt = #line) -> RemoteCleanOutcome? {
        switch r {
        case .success(let o): return o
        case .failure(let f): XCTFail("refused: \(f)", file: file, line: line); return nil
        }
    }

    func refusal(_ r: Result<RemoteCleanOutcome, RemoteRefusal>) -> RemoteRefusal? {
        if case .failure(let f) = r { return f }
        return nil
    }

    // MARK: Clean

    func testACleanFromTheCommandLineRunsWhatCleanAllNowRuns() async {
        let s = makeSUT()
        var events: [String] = []
        let o = outcome(await s.c.remoteClean(RemoteCleanRequest(), observer: { e in
            switch e {
            case .stepStarted(let c): events.append("start \(c.rawValue)")
            case .stepFinished(let r): events.append("done \(r.cleaner.rawValue)")
            case .line(let c, _): events.append("line \(c.rawValue)")
            case .finished: events.append("finished")
            default: break
            }
        }))
        XCTAssertEqual(s.runner.calls.value, all)
        XCTAssertEqual(o?.record.trigger, .commandLine)
        XCTAssertEqual(s.history.records.value.last?.trigger, .commandLine)
        XCTAssertEqual(s.notifier.questions, 0)
        XCTAssertEqual(s.notifier.posted.value.first, .cleaningStarted(.commandLine))
        XCTAssertEqual(s.state.phase, .monitoring)
        XCTAssertEqual(events.first, "start powerlog")
        XCTAssertTrue(events.contains("line pnpm"))
        XCTAssertEqual(events.last, "finished")
        XCTAssertEqual(events.filter { $0.hasPrefix("done") }.count, 4)
    }

    func testTheFirstCleanWaitsForAPreviewSeenInTheApp() async {
        var st = Settings()
        st.cleaningReviewed = false
        let s = makeSUT(settings: st)
        let r1 = await s.c.remoteClean(RemoteCleanRequest())
        XCTAssertEqual(refusal(r1), .notReviewed)
        XCTAssertEqual(s.runner.calls.value, [])
        // A preview from the command line works, but does not count as the first preview.
        let p = await s.c.remotePreview(nil)
        guard case .success(let run) = p else { return XCTFail("\(p)") }
        XCTAssertTrue(run.remote)
        XCTAssertEqual(run.cleaners, all)
        XCTAssertFalse(s.state.settings.cleaningReviewed)
        let r2 = await s.c.remoteClean(RemoteCleanRequest())
        XCTAssertEqual(refusal(r2), .notReviewed)
        // A preview in the app does.
        s.c.preview(nil)
        await s.c.waitForActions()
        XCTAssertTrue(s.state.settings.cleaningReviewed)
        let last = await s.c.remoteClean(RemoteCleanRequest())
        XCTAssertNotNil(outcome(last))
    }

    func testBusyCleanersAreSkippedAndReportedNeverAsked() async {
        let probe = FakeProbe()
        probe.setBusy([.pnpm])
        let s = makeSUT(probe: probe)
        let o = outcome(await s.c.remoteClean(RemoteCleanRequest()))
        XCTAssertEqual(s.runner.calls.value, [.powerlog, .appleAI, .orbstack])
        XCTAssertEqual(o?.leftOut[.pnpm], "in use (pnpm store busy)")
        XCTAssertEqual(o?.record.results.first { $0.cleaner == .pnpm }?.outcome, .skipped("in use"))
        XCTAssertEqual(s.notifier.questions, 0, "from outside, busy never opens a question")
        XCTAssertTrue(s.state.logs[.pnpm]?.lines.first?.contains("the command line skips busy cleaners") ?? false)
    }

    func testEverythingBusyRunsNothing() async {
        let probe = FakeProbe()
        probe.setBusy([.pnpm])
        let s = makeSUT(probe: probe)
        let r3 = await s.c.remoteClean(RemoteCleanRequest(cleaners: [.pnpm]))
        XCTAssertEqual(refusal(r3), .allBusy([.pnpm: "in use (pnpm store busy)"]))
        XCTAssertEqual(s.runner.calls.value, [])
        XCTAssertTrue(s.history.records.value.isEmpty)
        XCTAssertEqual(s.notifier.questions, 0)
        XCTAssertEqual(s.state.phase, .monitoring)
    }

    func testWaitCleansOnceTheToolIsIdle() async {
        let probe = SequenceProbe([SequenceProbe.busy([.pnpm]), SequenceProbe.busy([.pnpm]), ActivityReport()])
        let s = makeSUT(probe: probe)
        var waits: [Int] = []
        let o = outcome(await s.c.remoteClean(RemoteCleanRequest(busy: .wait(seconds: 60)), observer: { e in
            if case .waiting(let busy, let left) = e { XCTAssertEqual(Set(busy.keys), [.pnpm]); waits.append(left) }
        }))
        XCTAssertEqual(waits, [60, 55])
        XCTAssertEqual(s.clock.sleeps.value, [5, 5])
        XCTAssertEqual(s.runner.calls.value, all)
        XCTAssertEqual(o?.leftOut, [:])
    }

    func testWaitGivesUpAndSkipsWhatIsStillBusy() async {
        let probe = FakeProbe()
        probe.setBusy([.pnpm])
        let s = makeSUT(probe: probe)
        let o = outcome(await s.c.remoteClean(RemoteCleanRequest(busy: .wait(seconds: 12))))
        XCTAssertEqual(s.clock.sleeps.value, [5, 5, 2])
        XCTAssertEqual(s.runner.calls.value, [.powerlog, .appleAI, .orbstack])
        XCTAssertNotNil(o?.leftOut[.pnpm])
    }

    func testStopEndsAWait() async {
        let probe = FakeProbe()
        probe.setBusy([.pnpm])
        let s = makeSUT(probe: probe)
        let task = Task { await s.c.remoteClean(RemoteCleanRequest(cleaners: [.pnpm], busy: .wait(seconds: 600))) }
        while !s.c.remoteWaiting { await Task.yield() }
        XCTAssertEqual(s.c.remoteStop(), "Stopped waiting; nothing was cleaned.")
        let stopped = await task.value
        XCTAssertEqual(refusal(stopped), .stoppedWhileWaiting)
        XCTAssertEqual(s.runner.calls.value, [])
        XCTAssertFalse(s.c.remoteWaiting)
    }

    func testAWaitEndsWhenTheCommandWentAway() async {
        let probe = FakeProbe()
        probe.setBusy([.pnpm])
        let s = makeSUT(probe: probe)
        var waits = 0
        let r = await s.c.remoteClean(RemoteCleanRequest(cleaners: [.pnpm], busy: .wait(seconds: 600)),
                                      abandoned: { waits >= 2 }) { e in if case .waiting = e { waits += 1 } }
        XCTAssertEqual(refusal(r), .stoppedWhileWaiting)
        XCTAssertEqual(s.clock.sleeps.value, [5, 5])
        XCTAssertEqual(s.runner.calls.value, [])
        XCTAssertFalse(s.c.remoteWaiting)
    }

    func testSettingsChangedDuringAWaitAreWhatCounts() async {
        let probe = FakeProbe()
        probe.setBusy([.pnpm])
        let cmd = CustomCleaner(id: "custom-cmd", name: "My command", kind: .command, command: "true", ranByHand: true)
        var st = Settings.reviewed()
        st.customCleaners = [cmd]
        st.enabledCleaners.insert(cmd.id)
        st.orbMode = .prune
        let s = makeSUT(settings: st, probe: probe)
        let task = Task { await s.c.remoteClean(RemoteCleanRequest(busy: .wait(seconds: 3600))) }
        while !s.c.remoteWaiting { await Task.yield() }
        // While it waits: a cleaner is switched off, the command is edited (not run by hand any
        // more), OrbStack goes to confirm-first; then the busy tool finishes.
        var changed = s.state.settings
        changed.enabledCleaners.remove(.appleAI)
        changed.customCleaners[0].ranByHand = false
        changed.orbMode = .confirmFirst
        s.c.updateSettings(changed)
        probe.setBusy([])
        let r = await task.value
        let o = outcome(r)
        XCTAssertEqual(s.runner.calls.value, [.powerlog, .pnpm])
        XCTAssertEqual(o?.leftOut[cmd.id], LogLines.notRunByHandYet)
        XCTAssertEqual(o?.leftOut[.orbstack], RemoteReasons.orbConfirmFirst)
    }

    func testStopWhileARemoteCleanIsStarting() async {
        let s = makeSUT()
        s.c.remoteStarting = true                       // as during its availability check and probe
        XCTAssertEqual(s.c.remoteStop(), "Stopped waiting; nothing was cleaned.")
        XCTAssertTrue(s.c.remoteStopRequested)
        s.c.remoteStarting = false
    }

    func testForceCleansBusyOnesButNotABusyOrbStackFullReset() async {
        let probe = FakeProbe()
        probe.setBusy([.pnpm, .orbstack])
        var st = Settings.reviewed()
        st.orbMode = .fullReset
        let s = makeSUT(settings: st, probe: probe)
        let o = outcome(await s.c.remoteClean(RemoteCleanRequest(busy: .force)))
        XCTAssertEqual(s.runner.calls.value, [.powerlog, .appleAI, .pnpm])
        XCTAssertEqual(o?.leftOut[.orbstack], RemoteReasons.orbBusyReset)

        s.runner.calls.value = []
        _ = outcome(await s.c.remoteClean(RemoteCleanRequest(cleaners: [.orbstack], busy: .force, forceOrbStackReset: true)))
        XCTAssertEqual(s.runner.calls.value, [.orbstack])
    }

    func testForceCleansABusyOrbStackInPruneMode() async {
        let probe = FakeProbe()
        probe.setBusy([.orbstack])
        var st = Settings.reviewed()
        st.orbMode = .prune
        let s = makeSUT(settings: st, probe: probe)
        _ = outcome(await s.c.remoteClean(RemoteCleanRequest(cleaners: [.orbstack], busy: .force)))
        XCTAssertEqual(s.runner.calls.value, [.orbstack])
    }

    func testConfirmFirstNeedsTheResetFlagEvenWhenIdle() async {
        var st = Settings.reviewed()
        st.orbMode = .confirmFirst
        let s = makeSUT(settings: st)
        let o = outcome(await s.c.remoteClean(RemoteCleanRequest()))
        XCTAssertEqual(s.runner.calls.value, [.powerlog, .appleAI, .pnpm])
        XCTAssertEqual(o?.leftOut[.orbstack], RemoteReasons.orbConfirmFirst)
        XCTAssertEqual(o?.record.results.first { $0.cleaner == .orbstack }?.outcome, .skipped(RemoteReasons.orbConfirmFirst))
        let r4 = await s.c.remoteClean(RemoteCleanRequest(cleaners: [.orbstack]))
        XCTAssertEqual(refusal(r4),
                       .nothingToRun([.orbstack: RemoteReasons.orbConfirmFirst]))
        s.runner.calls.value = []
        _ = outcome(await s.c.remoteClean(RemoteCleanRequest(cleaners: [.orbstack], forceOrbStackReset: true)))
        XCTAssertEqual(s.runner.calls.value, [.orbstack])
    }

    func testACommandOfYourOwnIsNotRunByHandFromOutside() async {
        let cmd = CustomCleaner(id: "custom-cmd", name: "My command", kind: .command, command: "true")
        var st = Settings.reviewed()
        st.customCleaners = [cmd]
        st.enabledCleaners.insert(cmd.id)
        let s = makeSUT(settings: st)
        let o = outcome(await s.c.remoteClean(RemoteCleanRequest()))
        XCTAssertFalse(s.runner.calls.value.contains(cmd.id))
        XCTAssertEqual(o?.leftOut[cmd.id], LogLines.notRunByHandYet)
        let r5 = await s.c.remoteClean(RemoteCleanRequest(cleaners: [cmd.id]))
        XCTAssertEqual(refusal(r5),
                       .nothingToRun([cmd.id: LogLines.notRunByHandYet]))
        // Run by hand in the app: then a remote clean runs it too, and still does not mark anything.
        s.c.runSingle(cmd.id)
        await s.c.waitForActions()
        XCTAssertTrue(s.state.settings.custom(cmd.id)?.ranByHand ?? false)
        s.runner.calls.value = []
        _ = outcome(await s.c.remoteClean(RemoteCleanRequest(cleaners: [cmd.id])))
        XCTAssertEqual(s.runner.calls.value, [cmd.id])
    }

    func testARemoteRunDoesNotCountAsByHand() async {
        let cmd = CustomCleaner(id: "custom-cmd", name: "My command", kind: .command, command: "true")
        XCTAssertTrue(RunTrigger.manual.isByHand)
        XCTAssertFalse(RunTrigger.commandLine.isByHand)
        XCTAssertFalse(RunTrigger.shortcut.isByHand)
        XCTAssertFalse(RunTrigger.commandLine.isUnattended)
        XCTAssertTrue(RunTrigger.shortcut.isRemote)
        XCTAssertFalse(cmd.ranByHand)
    }

    func testNamedCleanersMustBeKnownOnAndHere() async {
        let s = makeSUT()
        let r6 = await s.c.remoteClean(RemoteCleanRequest(cleaners: ["nope"]))
        XCTAssertEqual(refusal(r6), .unknownCleaner("nope"))
        let r7 = await s.c.remoteClean(RemoteCleanRequest(cleaners: [.mole]))
        XCTAssertEqual(refusal(r7), .unavailable(.mole, "Mole is not installed"))
        var st = s.state.settings
        st.enabledCleaners.remove(.pnpm)
        s.c.updateSettings(st)
        let r8 = await s.c.remoteClean(RemoteCleanRequest(cleaners: [.pnpm]))
        XCTAssertEqual(refusal(r8), .turnedOff(.pnpm))
        XCTAssertEqual(s.runner.calls.value, [])
        // Named ones run in the app's order, once each.
        _ = outcome(await s.c.remoteClean(RemoteCleanRequest(cleaners: [.orbstack, .powerlog, .orbstack])))
        XCTAssertEqual(s.runner.calls.value, [.powerlog, .orbstack])
    }

    func testNothingStartsWhileTheAppIsBusy() async {
        let probe = FakeProbe()
        probe.setBusy([.pnpm])
        let s = makeSUT(probe: probe)
        s.c.cleanAllNow()                      // asks about pnpm
        await s.c.waitForActions()
        guard case .asking = s.state.phase else { return XCTFail("expected a question") }
        let r9 = await s.c.remoteClean(RemoteCleanRequest())
        XCTAssertEqual(refusal(r9), .appBusy("CleanMyMini is asking about busy tools"))
        let r10 = await s.c.remotePreview(nil)
        if case .success = r10 { XCTFail("no preview while asking") }
        XCTAssertEqual(s.c.remoteStop(), "CleanMyMini is asking about busy tools; answer in the app.")
        XCTAssertEqual(s.runner.calls.value, [])
    }

    func testStopDuringARemoteCleanStopsAfterTheCurrentStep() async {
        let s = makeSUT()
        s.runner.duringRun = { c in if c == .appleAI { XCTAssertEqual(s.c.remoteStop(), "Stopping after the current step.") } }
        let o = outcome(await s.c.remoteClean(RemoteCleanRequest()))
        XCTAssertEqual(s.runner.calls.value, [.powerlog, .appleAI])
        XCTAssertEqual(o?.record.results.filter { $0.outcome == .skipped("stopped") }.count, 2)
        XCTAssertEqual(s.c.remoteStop(), "Nothing to stop.")
    }

    func testTheCooldownDoesNotBlockAndGoesOn() async {
        let s = makeSUT()
        let until = s.clock.now().addingTimeInterval(3600)
        s.state.phase = .cooldown(until: until)
        _ = outcome(await s.c.remoteClean(RemoteCleanRequest(cleaners: [.powerlog])))
        XCTAssertEqual(s.runner.calls.value, [.powerlog])
        XCTAssertEqual(s.state.phase, .cooldown(until: until), "a script cannot bring the next automatic clean closer")
    }

    func testARemotePreviewOpensNoWindowAndCanBeOfSomeCleaners() async {
        let s = makeSUT()
        s.runner.estimates.value = [.pnpm: 3 * GB, .powerlog: GB]
        var finished: [CleanerID] = []
        let r = await s.c.remotePreview([.pnpm, .powerlog]) { e in
            if case .previewFinished(let p) = e { finished.append(p.cleaner) }
        }
        guard case .success(let run) = r else { return XCTFail("\(r)") }
        XCTAssertTrue(run.remote)
        XCTAssertEqual(run.cleaners, [.powerlog, .pnpm])
        XCTAssertEqual(finished, [.powerlog, .pnpm])
        XCTAssertEqual(run.totalBytes, 4 * GB)
        XCTAssertEqual(s.runner.calls.value, [], "nothing is cleaned")
        XCTAssertEqual(s.runner.previewCalls.value, [.powerlog, .pnpm])
        let r11 = await s.c.remotePreview(["nope"])
        if case .failure(let f) = r11 { XCTAssertEqual(f, .unknownCleaner("nope")) } else { XCTFail() }
    }

    // MARK: History of the new triggers

    func testNewTriggersAreStoredAndOldLinesStillLoad() throws {
        let record = RunRecord(date: Date(timeIntervalSince1970: 1_800_000_000), trigger: .shortcut,
                               freeBytesBefore: 1, freeBytesAfter: 2, results: [])
        let data = try JSONEncoder().encode(record)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains(#""trigger":"shortcut""#))
        XCTAssertEqual(try JSONDecoder().decode(RunRecord.self, from: data), record)
        let old = #"{"id":"6F0E3C1A-0000-4000-8000-000000000001","date":800000000,"trigger":"manual","freeBytesBefore":1,"freeBytesAfter":2,"results":[]}"#
        XCTAssertEqual(try JSONDecoder().decode(RunRecord.self, from: Data(old.utf8)).trigger, .manual)
        XCTAssertEqual(LogLines.runName(.commandLine), "command-line run")
        XCTAssertEqual(RunTrigger(rawValue: "commandLine"), .commandLine)
    }

    // MARK: Control service

    func testServiceExitCodes() async {
        var st = Settings()
        st.cleaningReviewed = false
        let s = makeSUT(settings: st)
        var reply = await s.service.perform(ControlRequest(cmd: .clean))
        XCTAssertEqual(reply.exit, .gate)
        XCTAssertEqual(reply.errorCode, "notReviewed")
        s.c.allowAutomaticCleaning()
        reply = await s.service.perform(ControlRequest(cmd: .clean, cleaners: ["bogus"]))
        XCTAssertEqual(reply.exit, .usage)
        reply = await s.service.perform(ControlRequest(cmd: .clean, cleaners: ["mole"]))
        XCTAssertEqual(reply.exit, .error)
        s.runner.outcomes.value = [.appleAI: .failed("exit 1")]
        reply = await s.service.perform(ControlRequest(cmd: .clean, busy: .skip))
        XCTAssertEqual(reply.exit, .error, "a step that failed")
        XCTAssertEqual(reply.result?.cleaners?.count, 4)
        XCTAssertEqual(s.history.records.value.last?.trigger, .commandLine)
        s.runner.outcomes.value = [:]
        reply = await s.service.perform(ControlRequest(cmd: .clean), trigger: .shortcut)
        XCTAssertEqual(reply.exit, .ok)
        XCTAssertEqual(s.history.records.value.last?.trigger, .shortcut)
    }

    func testServiceReadOnlyAnswers() async {
        let s = makeSUT()
        var reply = await s.service.perform(ControlRequest(cmd: .free))
        XCTAssertEqual(reply.result?.freeBytes, 20 * GB)
        XCTAssertEqual(reply.result?.dryRun, true)
        reply = await s.service.perform(ControlRequest(cmd: .last))
        XCTAssertEqual(reply.result?.message, "No clean yet.")
        await s.c.refreshAvailability()
        reply = await s.service.perform(ControlRequest(cmd: .list))
        let mole = reply.result?.cleaners?.first { $0.id == "mole" }
        XCTAssertEqual(mole?.available, false)
        XCTAssertEqual(reply.result?.cleaners?.first { $0.id == "pnpm" }?.enabled, true)
        reply = await s.service.perform(ControlRequest(cmd: .status))
        XCTAssertEqual(reply.result?.phase, "monitoring")
        XCTAssertEqual(reply.result?.reviewed, true)
        reply = await s.service.perform(ControlRequest(cmd: .stop))
        XCTAssertEqual(reply.result?.message, "Nothing to stop.")
        XCTAssertEqual(s.runner.calls.value, [])
    }

    func testShortcutActions() async {
        let probe = FakeProbe()
        probe.setBusy([.pnpm])
        let s = makeSUT(probe: probe)
        s.runner.freedPerCleaner.value = [.powerlog: GB]
        let clean = await s.service.shortcutClean(cleaners: nil, waitForBusy: false)
        XCTAssertNil(clean.error)
        XCTAssertTrue(clean.summary.hasPrefix("Freed 1.0 GB."), clean.summary)
        XCTAssertTrue(clean.summary.contains("pnpm store: skipped (in use (pnpm store busy))"), clean.summary)
        XCTAssertEqual(clean.bytes, GB)
        XCTAssertEqual(s.history.records.value.last?.trigger, .shortcut)

        let busy = await s.service.shortcutClean(cleaners: ["pnpm"], waitForBusy: false)
        XCTAssertNil(busy.error, "nothing ran because something was busy: an answer, not an error")
        XCTAssertTrue(busy.summary.hasPrefix("Nothing ran"))

        let off = await s.service.shortcutClean(cleaners: ["trash"], waitForBusy: false)
        XCTAssertNotNil(off.error)

        s.runner.estimates.value = [.pnpm: 2 * GB]
        let preview = await s.service.shortcutPreview(cleaners: ["pnpm"])
        XCTAssertEqual(preview.bytes, 2 * GB)
        XCTAssertTrue(preview.summary.contains("about 2.0 GB"))

        XCTAssertEqual(s.service.shortcutFreeSpace()?.free, s.disk.free.value)
        let last = s.service.shortcutLastClean()
        XCTAssertTrue(last.summary.hasPrefix("Shortcut clean,"), last.summary)
    }

    // MARK: Through the socket

    func testTheChannelEndToEndAndAClientLeavingMidRun() async throws {
        let s = makeSUT()
        let dir = (NSTemporaryDirectory() as NSString).appendingPathComponent("cmm-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let path = (dir as NSString).appendingPathComponent("c.sock")
        let service = s.service
        let server = ControlServer(path: path, hello: service.hello) { request, emit in
            await service.perform(request, trigger: .commandLine, emit: emit)
        }
        try server.start()
        defer { server.stop() }

        // A client that follows a clean to its end.
        let events: [ControlEvent] = try await Task.detached {
            let client = try ControlClient(path: path)
            var out: [ControlEvent] = [client.hello]
            _ = try client.run(ControlRequest(cmd: .clean, busy: .skip)) { out.append($0) }
            return out
        }.value
        XCTAssertEqual(events.first?.type, .hello)
        XCTAssertEqual(events.first?.dryRun, true)
        XCTAssertEqual(events.filter { $0.type == .step }.compactMap(\.id), all.map(\.rawValue))
        XCTAssertEqual(events.filter { $0.type == .stepDone }.count, 4)
        XCTAssertEqual(events.last?.type, .end)
        XCTAssertEqual(events.last?.exit, 0)
        XCTAssertEqual(s.history.records.value.count, 1)

        // A client that leaves after the first step: the clean goes on and is recorded.
        let started = Locked(false)
        s.runner.duringRun = { _ in started.value = true }
        try await Task.detached {
            let client = try ControlClient(path: path)
            try client.send(ControlRequest(cmd: .clean))
            while !started.value { usleep(1000) }
        }.value                                   // the client is closed here
        while s.history.records.value.count < 2 { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(s.history.records.value.last?.results.count, 4)
        XCTAssertEqual(s.state.phase, .monitoring)
    }
}
