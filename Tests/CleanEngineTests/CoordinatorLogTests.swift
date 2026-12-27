import XCTest
import CleanCore
@testable import CleanEngine

/// Cleaner logs written by the coordinator, and estimates re-measured after a run.
@MainActor
extension CoordinatorTests {

    func testFullRunWritesOneLogPerCleanerSharingTheRunID() async {
        let s = makeSUT(freeGB: 20)
        s.runner.freedPerCleaner.value = [.powerlog: 2 * GB]
        s.c.cleanAllNow(); await s.c.waitForActions()

        XCTAssertEqual(s.state.runCleaners, all)
        let record = s.state.history.first!
        for c in all {
            guard let log = s.state.logs[c] else { return XCTFail("no log for \(c)") }
            XCTAssertEqual(log.runID, record.id, "\(c)")
            XCTAssertEqual(log.trigger, .manual)
            XCTAssertNotNil(log.finishedAt)
            XCTAssertEqual(log.outcome, .success)
            XCTAssertTrue(log.lines.first!.hasPrefix("Started "), log.lines.first!)
            XCTAssertTrue(log.lines.first!.hasSuffix("(manual run)"))
            XCTAssertEqual(log.lines[1], "running \(c.rawValue)")
            XCTAssertTrue(log.lines.last!.hasPrefix("Finished in "), log.lines.last!)
        }
        XCTAssertEqual(s.state.logs[.powerlog]?.freedBytes, 2 * GB)
        XCTAssertTrue(s.state.logs[.powerlog]!.lines.last!.hasSuffix(": freed 2.0 GB"))
        XCTAssertEqual(s.logs.saves, 4)
        XCTAssertEqual(Set(s.logs.loadAll().keys), Set(all))
    }

    func testSingleRunListsOneStageAndKeepsOtherLogs() async {
        let s = makeSUT(freeGB: 20)
        s.c.cleanAllNow(); await s.c.waitForActions()
        let firstRun = s.state.history.first!.id
        s.c.runSingle(.pnpm); await s.c.waitForActions()

        XCTAssertEqual(s.state.runCleaners, [.pnpm])
        let second = s.state.history.first!.id
        XCTAssertNotEqual(firstRun, second)
        XCTAssertEqual(s.state.logs[.pnpm]?.runID, second)
        XCTAssertEqual(s.state.logs[.powerlog]?.runID, firstRun)   // untouched
    }

    func testRunningLogIsLiveAndThenClosed() async {
        let s = makeSUT(freeGB: 20)
        var seen: CleanerLog?
        s.runner.duringRun = { c in if c == .appleAI { seen = s.state.logs[.appleAI] } }
        s.c.runSingle(.appleAI); await s.c.waitForActions()
        XCTAssertNotNil(seen)
        XCTAssertNil(seen?.finishedAt)
        XCTAssertNil(seen?.outcome)
        XCTAssertTrue(seen?.isRunning ?? false)
        XCTAssertNotNil(s.state.logs[.appleAI]?.finishedAt)
    }

    func testFailedStepEndsWithFailureLine() async {
        let s = makeSUT(freeGB: 20)
        s.runner.outcomes.value = [.appleAI: .failed("model bundles: exit 1")]
        s.c.runSingle(.appleAI); await s.c.waitForActions()
        let log = s.state.logs[.appleAI]!
        XCTAssertEqual(log.outcome, .failed("model bundles: exit 1"))
        XCTAssertTrue(log.lines.last!.hasPrefix("Failed after "), log.lines.last!)
        XCTAssertTrue(log.lines.last!.hasSuffix(": model bundles: exit 1"))
    }

    func testDaemonSummaryLineReachesTheLogIntact() async {
        let s = makeSUT(freeGB: 20)
        let summary = "Removed 14 bundles (558.3 MB). 4 left alone: protected by macOS (secure model images that macOS keeps mounted read-only)."
        s.runner.output.value = [.appleAI: ["==> Removing system model bundles (root daemon)", summary]]
        s.c.runSingle(.appleAI); await s.c.waitForActions()
        let log = s.state.logs[.appleAI]!
        XCTAssertEqual(log.outcome, .success)
        XCTAssertTrue(log.lines.contains(summary))
        XCTAssertEqual(log.lines[log.lines.count - 2], summary)     // just before the engine's last line
    }

    func testDisabledHeldAndStoppedCleanersGetSkipLogs() async {
        var st = Settings(); st.enabledCleaners = [.powerlog, .appleAI, .orbstack]   // pnpm off
        let s = makeSUT(settings: st, freeGB: 20)
        s.probe.setBusy([.orbstack])
        s.c.cleanAllNow(); await s.c.waitForActions()
        s.runner.duringRun = { c in if c == .powerlog { s.c.stopAfterCurrentStep() } }
        s.c.answer(.skipBusy); await s.c.waitForActions()

        XCTAssertEqual(s.runner.calls.value, [.powerlog])
        XCTAssertEqual(s.state.runCleaners, all)
        let runID = s.state.history.first!.id
        for c in all { XCTAssertEqual(s.state.logs[c]?.runID, runID, "\(c)") }
        XCTAssertEqual(s.state.logs[.appleAI]?.outcome, .skipped("stopped"))
        XCTAssertEqual(s.state.logs[.pnpm]?.outcome, .skipped("disabled"))
        XCTAssertEqual(s.state.logs[.orbstack]?.outcome, .skipped("in use"))
        XCTAssertEqual(s.state.logs[.appleAI]?.lines.count, 1)
        XCTAssertTrue(s.state.logs[.appleAI]!.lines[0].hasSuffix("you stopped the run before this step."))
        XCTAssertTrue(s.state.logs[.pnpm]!.lines[0].hasSuffix("it is turned off in Settings."))
        XCTAssertTrue(s.state.logs[.orbstack]!.lines[0].contains("you chose to skip it while it was busy (OrbStack busy)"),
                      s.state.logs[.orbstack]!.lines[0])
        for c in all { XCTAssertNotNil(s.state.logs[c]?.finishedAt) }
        XCTAssertEqual(s.logs.saves, 4)
    }

    func testSkipBusyWithNothingLeftStillExplainsInTheLog() async {
        let s = makeSUT(freeGB: 20)
        s.probe.setBusy([.pnpm])
        s.c.runSingle(.pnpm); await s.c.waitForActions()
        s.c.answer(.skipBusy)
        XCTAssertEqual(s.runner.calls.value, [])
        XCTAssertEqual(s.state.runCleaners, [.pnpm])
        XCTAssertEqual(s.state.logs[.pnpm]?.outcome, .skipped("in use"))
    }

    func testLogsLoadedAtStartAndInterruptedOnesMarkedFailed() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let old = UUID(), newer = UUID()
        let logs = InMemoryLogStore([
            .powerlog: CleanerLog(cleaner: .powerlog, runID: old, trigger: .automatic, startedAt: t0,
                                  finishedAt: t0.addingTimeInterval(3), outcome: .success, lines: ["a"]),
            .pnpm: CleanerLog(cleaner: .pnpm, runID: newer, trigger: .manual, startedAt: t0.addingTimeInterval(100),
                              lines: ["Started", "half way"]),
        ])
        let s = makeSUT(logs: logs)
        XCTAssertEqual(s.state.logs[.powerlog]?.outcome, .success)
        XCTAssertEqual(s.state.logs[.pnpm]?.outcome, .failed("Interrupted: the app quit during this step"))
        XCTAssertNotNil(s.state.logs[.pnpm]?.finishedAt)
        XCTAssertEqual(s.state.logs[.pnpm]?.lines, ["Started", "half way"])
        XCTAssertEqual(s.state.runCleaners, [.pnpm])          // most recent run
    }

    func testFinishedRunDropsAndRemeasuresEstimatesOfCleanersThatRan() async {
        let s = makeSUT(freeGB: 20)
        s.runner.estimates.value = [.powerlog: 2 * GB, .pnpm: 300 * 1_048_576]
        await s.c.refreshEstimatesNow()
        XCTAssertEqual(s.state.estimates[.powerlog], 2 * GB)
        s.c.refreshEstimates()                               // starts the 120 s throttle window
        for _ in 0..<200 { await Task.yield() }              // let that refresh finish
        s.c.refreshEstimates()                               // throttled: does nothing

        s.runner.estimates.value = [.powerlog: 0, .pnpm: 300 * 1_048_576]  // the power log is gone
        s.runner.estimateCalls.value = []
        s.c.runSingle(.powerlog); await s.c.waitForActions()
        XCTAssertNil(s.state.estimates[.powerlog])          // stale figure dropped at once
        XCTAssertEqual(s.state.estimates[.pnpm], 300 * 1_048_576)
        await s.c.waitForEstimates()
        XCTAssertEqual(s.state.estimates[.powerlog], 0)     // re-measured despite the throttle
        XCTAssertEqual(s.runner.estimateCalls.value.filter { $0 == .powerlog }.count, 1)
        XCTAssertFalse(s.runner.estimateCalls.value.contains(.pnpm))   // only the cleaners that ran
        if case .done = s.state.steps[.powerlog]! {} else { XCTFail("results should stay visible") }
    }

    func testLogLinesFormatting() {
        let utc = TimeZone(identifier: "UTC")!
        let d = Date(timeIntervalSince1970: 1_798_382_103)   // 27 Dec 2026 14:35:03 UTC
        XCTAssertEqual(LogLines.started(d, trigger: .manual, timeZone: utc), "Started 27 Dec 2026 at 14:35:03 (manual run)")
        XCTAssertEqual(LogLines.finished(.success, seconds: 7, freedBytes: Int64(2.1 * Double(GB))), "Finished in 7.0 s: freed 2.1 GB")
        XCTAssertEqual(LogLines.finished(.failed("exit 1"), seconds: 1.34, freedBytes: 0), "Failed after 1.3 s: exit 1")
        XCTAssertEqual(LogLines.finished(.skipped("root daemon not enabled"), seconds: 0.2, freedBytes: 0),
                       "Skipped after 0.2 s: root daemon not enabled")
        XCTAssertEqual(LogLines.duration(65), "1 min 5 s")
        XCTAssertEqual(LogLines.duration(9.4), "9.4 s")
        XCTAssertEqual(LogLines.duration(3720), "1 h 2 min")
        XCTAssertEqual(LogLines.notRun("it is turned off in Settings.", at: d, trigger: .automatic, timeZone: utc),
                       "Skipped 27 Dec 2026 at 14:35:03 (automatic run): it is turned off in Settings.")
    }
}
