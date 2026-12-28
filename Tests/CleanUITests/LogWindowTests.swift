import XCTest
import CleanCore
@testable import CleanUI

final class LogTextsTests: XCTestCase {
    let gb: Int64 = 1_000_000_000   // decimal, as the app shows sizes (0.9)
    let utc = TimeZone(identifier: "UTC")!

    func testStageLabelForEveryOutcome() {
        XCTAssertEqual(Texts.stageLabel(.noLog), RowTrailing("No log yet", .secondary))
        XCTAssertEqual(Texts.stageLabel(.waiting), RowTrailing("Waiting", .secondary))
        XCTAssertEqual(Texts.stageLabel(.running), RowTrailing("Running", .running))
        XCTAssertEqual(Texts.stageLabel(.done(freedBytes: Int64(2.1 * Double(gb)))), RowTrailing("freed 2.1 GB", .success))
        XCTAssertEqual(Texts.stageLabel(.failed("exit 1")), RowTrailing("Failed", .failure))
        XCTAssertEqual(Texts.stageLabel(.skipped("in use")), RowTrailing("Skipped", .secondary))
    }

    func testStatusSentenceAndReason() {
        XCTAssertEqual(Texts.logStatusSentence(.running), "Running")
        XCTAssertEqual(Texts.logStatusSentence(.waiting), "Waiting to start")
        XCTAssertEqual(Texts.logStatusSentence(.noLog), "Never run")
        XCTAssertEqual(Texts.logStatusSentence(.done(freedBytes: 2 * gb)), "Finished, freed 2.0 GB")
        XCTAssertEqual(Texts.logStatusSentence(.failed("x")), "Failed")
        XCTAssertEqual(Texts.logStatusSentence(.skipped("x")), "Skipped")
        let long = "model bundles: 2 could not be removed (operation not permitted) in /System/Library/AssetsV2/com_apple_MobileAsset_UAF_FM_GenerativeModels"
        XCTAssertEqual(Texts.logReason(.failed(long)), "Model bundles: 2 could not be removed (operation not permitted) in /System/Library/AssetsV2/com_apple_MobileAsset_UAF_FM_GenerativeModels.")
        XCTAssertEqual(Texts.logReason(.skipped("in use")), "In use.")
        XCTAssertNil(Texts.logReason(.failed("  ")))
        XCTAssertNil(Texts.logReason(.done(freedBytes: 1)))
        XCTAssertNil(Texts.logReason(.running))
    }

    func testStageStatusFromLog() {
        var log = CleanerLog(cleaner: .pnpm, runID: UUID(), trigger: .manual, startedAt: Date())
        XCTAssertEqual(StageStatus.of(log), .running)
        log.finishedAt = Date(); log.outcome = .success; log.freedBytes = 5
        XCTAssertEqual(StageStatus.of(log), .done(freedBytes: 5))
        log.outcome = .failed("boom")
        XCTAssertEqual(StageStatus.of(log), .failed("boom"))
        log.outcome = .skipped("in use")
        XCTAssertEqual(StageStatus.of(log), .skipped("in use"))
    }

    func testDurationFormatting() {
        XCTAssertEqual(Texts.duration(0), "0.0 s")
        XCTAssertEqual(Texts.duration(0.46), "0.4 s")
        XCTAssertEqual(Texts.duration(7), "7.0 s")
        XCTAssertEqual(Texts.duration(9.4), "9.4 s")
        XCTAssertEqual(Texts.duration(59.99), "59.9 s")
        XCTAssertEqual(Texts.duration(60), "1 min 0 s")
        XCTAssertEqual(Texts.duration(125), "2 min 5 s")
        XCTAssertEqual(Texts.duration(3720), "1 h 2 min")
        XCTAssertEqual(Texts.duration(-3), "0.0 s")
        XCTAssertEqual(Texts.duration(.nan), "0.0 s")
    }

    func testDroppedLinesLine() {
        XCTAssertNil(Texts.droppedLinesLine(0))
        XCTAssertEqual(Texts.droppedLinesLine(1), "… 1 earlier line not kept")
        XCTAssertEqual(Texts.droppedLinesLine(1204), "… 1,204 earlier lines not kept")
    }

    func testMetaLine() {
        let start = Date(timeIntervalSince1970: 1_798_382_103)   // 27 Dec 2026 14:35:03 UTC
        var log = CleanerLog(cleaner: .powerlog, runID: UUID(), trigger: .manual, startedAt: start)
        XCTAssertEqual(Texts.logMeta(log, now: start.addingTimeInterval(3.25), timeZone: utc), "Started 27 Dec, 14:35:03 · 3.2 s")
        log.finishedAt = start.addingTimeInterval(7); log.outcome = .success; log.freedBytes = Int64(2.1 * Double(gb))
        XCTAssertEqual(Texts.logMeta(log, now: start.addingTimeInterval(500), timeZone: utc),
                       "Started 27 Dec, 14:35:03 · 7.0 s · freed 2.1 GB")
        log.outcome = .failed("x")
        XCTAssertEqual(Texts.logMeta(log, timeZone: utc), "Started 27 Dec, 14:35:03 · 7.0 s")
        XCTAssertEqual(Texts.logRunCaption(log, timeZone: utc), "Manual run · 27 Dec, 14:35")
    }

    func testCopyTextIncludesDroppedLine() {
        var log = CleanerLog(cleaner: .pnpm, runID: UUID(), trigger: .manual, startedAt: Date(), lines: ["a", "b"])
        XCTAssertEqual(Texts.logCopyText(log), "a\nb\n")
        log.droppedLines = 3
        XCTAssertEqual(Texts.logCopyText(log), "… 3 earlier lines not kept\na\nb\n")
    }

    func testRowHelpCarriesTheFullReason() {
        let long = "model bundles: 2 could not be removed (operation not permitted); exit code 1"
        XCTAssertEqual(Texts.rowHelp(.failed(long)), "Failed: \(long)")
        XCTAssertEqual(Texts.rowHelp(.failed("")), "Failed")
        XCTAssertEqual(Texts.rowHelp(.skipped("root daemon not enabled")), "Skipped: root daemon not enabled")
        XCTAssertNil(Texts.rowHelp(.done(freedBytes: 1)))
        XCTAssertNil(Texts.rowHelp(.idle))
        XCTAssertNil(Texts.rowHelp(.running))
    }
}

@MainActor
final class LogWindowModelTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func log(_ c: CleanerID, _ run: UUID, at offset: Double, outcome: CleanerOutcome? = .success, freed: Int64 = 0) -> CleanerLog {
        CleanerLog(cleaner: c, runID: run, trigger: .manual, startedAt: t0.addingTimeInterval(offset),
                   finishedAt: outcome == nil ? nil : t0.addingTimeInterval(offset + 1), outcome: outcome,
                   freedBytes: freed, lines: ["line of \(c.rawValue)"])
    }

    /// Full run A (all four), then a single run B of pnpm.
    func twoRuns() -> (logs: [CleanerID: CleanerLog], a: UUID, b: UUID) {
        let a = UUID(), b = UUID()
        let logs: [CleanerID: CleanerLog] = [
            .powerlog: log(.powerlog, a, at: 0, freed: 100),
            .appleAI: log(.appleAI, a, at: 2, outcome: .failed("exit 1")),
            .pnpm: log(.pnpm, b, at: 100),
            .orbstack: log(.orbstack, a, at: 4, outcome: .skipped("in use")),
        ]
        return (logs, a, b)
    }

    // MARK: Which stages belong to a run

    func testStagesOfAnOlderRunLeaveOutCleanersThatRanSince() {
        let (logs, a, b) = twoRuns()
        XCTAssertEqual(LogRuns.currentRunID(logs: logs, runCleaners: [.pnpm]), b)
        XCTAssertEqual(LogRuns.stages(runID: b, logs: logs, runCleaners: [.pnpm]), [.pnpm])
        XCTAssertEqual(LogRuns.stages(runID: a, logs: logs, runCleaners: [.pnpm]), [.powerlog, .appleAI, .orbstack])
        XCTAssertEqual(LogRuns.stages(runID: nil, logs: logs, runCleaners: [.pnpm]), [])
    }

    func testCurrentRunListsPendingStagesAsWaiting() {
        let old = UUID(), now = UUID()
        let logs: [CleanerID: CleanerLog] = [
            .powerlog: log(.powerlog, now, at: 100, freed: 5),
            .appleAI: log(.appleAI, now, at: 102, outcome: nil),      // running
            .pnpm: log(.pnpm, old, at: 0),
            .orbstack: log(.orbstack, old, at: 1),
        ]
        let all = CleanerID.allCases
        XCTAssertEqual(LogRuns.currentRunID(logs: logs, runCleaners: all), now)
        XCTAssertEqual(LogRuns.stages(runID: now, logs: logs, runCleaners: all), all)
        XCTAssertEqual(LogRuns.status(.powerlog, runID: now, logs: logs), .done(freedBytes: 5))
        XCTAssertEqual(LogRuns.status(.appleAI, runID: now, logs: logs), .running)
        XCTAssertEqual(LogRuns.status(.pnpm, runID: now, logs: logs), .waiting)
        XCTAssertEqual(LogRuns.runningCleaner(logs: logs, runCleaners: all), .appleAI)
        XCTAssertEqual(LogRuns.status(.pnpm, runID: now, logs: [:]), .noLog)
    }

    // MARK: Selection

    func testOpenedFromARowShowsThatCleanersRun() {
        let (logs, a, _) = twoRuns()
        let m = LogWindowModel()
        m.open(LogWindowRequest(cleaner: .appleAI), logs: logs)
        let c = m.content(logs: logs, runCleaners: [.pnpm], runInProgress: false)
        XCTAssertEqual(c.runID, a)
        XCTAssertEqual(c.stages.map(\.cleaner), [.powerlog, .appleAI, .orbstack])
        XCTAssertEqual(c.selected, .appleAI)
        XCTAssertEqual(c.selectedStage?.status, .failed("exit 1"))
        XCTAssertEqual(c.selectedStage?.log, logs[.appleAI])
        XCTAssertFalse(c.followingRun)
    }

    func testOpenedFromASingleRunRowShowsOneStage() {
        let (logs, b) = { () -> ([CleanerID: CleanerLog], UUID) in let r = twoRuns(); return (r.logs, r.b) }()
        let m = LogWindowModel()
        m.open(LogWindowRequest(cleaner: .pnpm), logs: logs)
        let c = m.content(logs: logs, runCleaners: [.pnpm], runInProgress: false)
        XCTAssertEqual(c.runID, b)
        XCTAssertEqual(c.stages.map(\.cleaner), [.pnpm])
    }

    func testNeverRunCleanerGivesEmptyState() {
        let m = LogWindowModel()
        m.open(LogWindowRequest(cleaner: .orbstack), logs: [:])
        let c = m.content(logs: [:], runCleaners: [], runInProgress: false)
        XCTAssertEqual(c.stages.map(\.cleaner), [.orbstack])
        XCTAssertEqual(c.selectedStage?.status, .noLog)
        XCTAssertNil(c.selectedStage?.log)
    }

    func testOpenedWithoutCleanerAfterARunSelectsTheFirstStageOfTheLastRun() {
        let (logs, _, b) = twoRuns()
        let m = LogWindowModel()
        m.open(LogWindowRequest(), logs: logs)
        let c = m.content(logs: logs, runCleaners: [.pnpm], runInProgress: false)
        XCTAssertEqual(c.runID, b)
        XCTAssertEqual(c.selected, .pnpm)
        XCTAssertEqual(m.content(logs: [:], runCleaners: [], runInProgress: false).stages, [])
    }

    func testSelectionFollowsTheRunningStageUntilAPick() {
        let old = UUID(), run = UUID()
        let all: [CleanerID] = [.powerlog, .appleAI, .pnpm, .orbstack, .mole]
        var logs: [CleanerID: CleanerLog] = [
            .powerlog: log(.powerlog, run, at: 100, outcome: nil),
            .appleAI: log(.appleAI, old, at: 0), .pnpm: log(.pnpm, old, at: 1), .orbstack: log(.orbstack, old, at: 2),
        ]
        let m = LogWindowModel()
        m.open(LogWindowRequest(), logs: logs)
        var c = m.content(logs: logs, runCleaners: all, runInProgress: true)
        XCTAssertEqual(c.selected, .powerlog)
        XCTAssertTrue(c.followingRun)
        m.observeRunning(.powerlog)

        // Step 2 starts: the selection moves with it.
        logs[.powerlog] = log(.powerlog, run, at: 100)
        logs[.appleAI] = log(.appleAI, run, at: 102, outcome: nil)
        m.observeRunning(.appleAI)
        c = m.content(logs: logs, runCleaners: all, runInProgress: true)
        XCTAssertEqual(c.selected, .appleAI)
        XCTAssertEqual(c.stages.map(\.status), [.done(freedBytes: 0), .running, .waiting, .waiting, .waiting])

        // The user picks step 1: following stops, even when step 3 starts.
        m.pick(.powerlog, in: c, runInProgress: true)
        logs[.appleAI] = log(.appleAI, run, at: 102)
        logs[.pnpm] = log(.pnpm, run, at: 104, outcome: nil)
        m.observeRunning(.pnpm)
        c = m.content(logs: logs, runCleaners: all, runInProgress: true)
        XCTAssertEqual(c.selected, .powerlog)
        XCTAssertFalse(c.followingRun)
        XCTAssertEqual(c.stages.map(\.cleaner), all)          // still the whole current run

        // A pending stage can be picked too; it shows as waiting.
        m.pick(.orbstack, in: c, runInProgress: true)
        c = m.content(logs: logs, runCleaners: all, runInProgress: true)
        XCTAssertEqual(c.selected, .orbstack)
        XCTAssertEqual(c.selectedStage?.status, .waiting)
        XCTAssertNil(c.selectedStage?.log)
    }

    func testQueuedStageThatNeverRanShowsWaiting() {
        let run = UUID()
        let logs: [CleanerID: CleanerLog] = [.powerlog: log(.powerlog, run, at: 0, outcome: nil)]
        let m = LogWindowModel()
        m.open(LogWindowRequest(), logs: logs)
        let c = m.content(logs: logs, runCleaners: [.powerlog, .orbstack], runInProgress: true)
        XCTAssertEqual(c.stages.map(\.status), [.running, .waiting])
    }

    func testRunEndKeepsTheLastFollowedStageAndNextRunFollowsAgain() {
        let run = UUID()
        let all = CleanerID.allCases
        var logs: [CleanerID: CleanerLog] = [:]
        for (i, c) in all.enumerated() { logs[c] = log(c, run, at: Double(i)) }
        let m = LogWindowModel()
        m.open(LogWindowRequest(), logs: [:])
        m.observeRunning(.orbstack)
        m.runInProgressChanged(false, logs: logs, runCleaners: all)
        var c = m.content(logs: logs, runCleaners: all, runInProgress: false)
        XCTAssertEqual(c.selected, .orbstack)                // stays where it was
        XCTAssertEqual(c.runID, run)

        // After the run, a pick sticks.
        m.pick(.powerlog, in: c, runInProgress: false)
        XCTAssertEqual(m.content(logs: logs, runCleaners: all, runInProgress: false).selected, .powerlog)

        // A new single run of pnpm: the window follows it.
        let run2 = UUID()
        m.runInProgressChanged(true, logs: logs, runCleaners: [.pnpm])
        logs[.pnpm] = log(.pnpm, run2, at: 50, outcome: nil)
        m.observeRunning(.pnpm)
        c = m.content(logs: logs, runCleaners: [.pnpm], runInProgress: true)
        XCTAssertEqual(c.stages.map(\.cleaner), [.pnpm])
        XCTAssertEqual(c.selected, .pnpm)
        XCTAssertTrue(c.followingRun)
    }

    func testPickDuringRunSurvivesTheRunEnd() {
        let run = UUID()
        let all = CleanerID.allCases
        var logs: [CleanerID: CleanerLog] = [:]
        for (i, c) in all.enumerated() { logs[c] = log(c, run, at: Double(i), outcome: c == .orbstack ? nil : .success) }
        let m = LogWindowModel()
        m.open(LogWindowRequest(), logs: logs)
        m.observeRunning(.orbstack)
        let c = m.content(logs: logs, runCleaners: all, runInProgress: true)
        m.pick(.appleAI, in: c, runInProgress: true)
        logs[.orbstack] = log(.orbstack, run, at: 3)
        m.runInProgressChanged(false, logs: logs, runCleaners: all)
        XCTAssertEqual(m.content(logs: logs, runCleaners: all, runInProgress: false).selected, .appleAI)
    }

    func testReopeningResetsAPick() {
        let (logs, _, _) = twoRuns()
        let m = LogWindowModel()
        m.open(LogWindowRequest(cleaner: .appleAI), logs: logs)
        let c = m.content(logs: logs, runCleaners: [.pnpm], runInProgress: false)
        m.pick(.orbstack, in: c, runInProgress: false)
        m.open(LogWindowRequest(cleaner: .powerlog), logs: logs)
        XCTAssertEqual(m.content(logs: logs, runCleaners: [.pnpm], runInProgress: false).selected, .powerlog)
    }

    // MARK: Following the end of the log

    func testFollowStopsOnScrollUpAndResumes() {
        var f = LogFollow()
        XCTAssertTrue(f.following)
        XCTAssertFalse(f.showsJumpButton)
        f.scrolled(atBottom: false)
        XCTAssertFalse(f.following)
        XCTAssertTrue(f.showsJumpButton)
        f.scrolled(atBottom: true)                 // back at the bottom by hand
        XCTAssertTrue(f.following)
        f.scrolled(atBottom: false)
        f.jumpToLatest()
        XCTAssertTrue(f.following)
        f.scrolled(atBottom: false)
        f.reset()                                  // another stage selected
        XCTAssertTrue(f.following)
    }

    func testPopoverUIStateResetsOnClose() {
        let ui = PopoverUIState(confirmingOrb: true)
        ui.popoverClosed()
        XCTAssertFalse(ui.confirmingOrb)
    }
}

/// The AppKit text view keeps its text in step with the log incrementally.
@MainActor
final class LogTextViewTests: XCTestCase {
    func makeCoordinator() -> (LogTextView.Coordinator, NSTextView) {
        let c = LogTextView.Coordinator()
        let tv = NSTextView(usingTextLayoutManager: false)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        scroll.documentView = tv
        c.textView = tv
        c.scrollView = scroll
        return (c, tv)
    }

    func expected(_ log: CleanerLog) -> String {
        (Texts.droppedLinesLine(log.droppedLines).map { $0 + "\n" } ?? "") + log.lines.map { $0 + "\n" }.joined()
    }

    func testAppendsDropsAndSwitchesLogs() {
        let (c, tv) = makeCoordinator()
        var log = CleanerLog(cleaner: .pnpm, runID: UUID(), trigger: .manual, startedAt: Date())
        XCTAssertTrue(c.show(log))                          // a new log
        XCTAssertEqual(tv.string, "")
        XCTAssertFalse(c.show(log))
        log.append("one")
        XCTAssertTrue(c.show(log))
        XCTAssertEqual(tv.string, "one\n")
        log.append("two"); log.append("three")
        c.show(log)
        XCTAssertEqual(tv.string, expected(log))
        XCTAssertFalse(c.show(log))                         // nothing new

        // Past the cap: oldest lines go, the header appears and keeps counting.
        for i in 0..<(CleanerLog.maxLines + 2) { log.append("l\(i)") }
        c.show(log)
        XCTAssertEqual(log.droppedLines, 5)
        XCTAssertEqual(tv.string, expected(log))
        log.append("more"); log.append("and more")
        c.show(log)
        XCTAssertEqual(log.droppedLines, 7)
        XCTAssertEqual(tv.string, expected(log))
        XCTAssertTrue(tv.string.hasPrefix("… 7 earlier lines not kept\n"))

        // Another log replaces everything.
        let other = CleanerLog(cleaner: .orbstack, runID: UUID(), trigger: .manual, startedAt: Date(), lines: ["x"])
        c.show(other)
        XCTAssertEqual(tv.string, "x\n")
        c.show(nil)
        XCTAssertEqual(tv.string, "")
    }

    func testFiveThousandLinesStayQuick() {
        let (c, tv) = makeCoordinator()
        var log = CleanerLog(cleaner: .pnpm, runID: UUID(), trigger: .manual, startedAt: Date())
        let start = Date()
        // 6 000 updates of one line each (the last 1 000 also drop a line), as a fast run would.
        for i in 0..<6_000 {
            log.append("[dry run] pnpm line \(i) would remove /Users/me/Library/pnpm/store/v10/files/\(i)")
            c.show(log)
        }
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(tv.string, expected(log))
        print("LogTextView: 6000 one-line updates in \(String(format: "%.3f", elapsed)) s")
        XCTAssertLessThan(elapsed, 3)
    }

    func testArrowKeysMoveThroughTheStages() {
        let stages = [CleanerID.powerlog, .appleAI, .mole].map { LogStage(cleaner: $0, status: .done(freedBytes: 0), log: nil) }
        var c = LogWindowContent(runID: nil, stages: stages, selected: .appleAI, followingRun: false)
        XCTAssertEqual(c.stage(movedBy: 1), CleanerID.mole)
        XCTAssertEqual(c.stage(movedBy: -1), .powerlog)
        c.selected = .mole
        XCTAssertEqual(c.stage(movedBy: 1), .mole, "stays on the last")
        c.selected = .powerlog
        XCTAssertEqual(c.stage(movedBy: -1), .powerlog, "stays on the first")
        c.selected = nil
        XCTAssertEqual(c.stage(movedBy: 1), .powerlog)
        XCTAssertNil(LogWindowContent(runID: nil, stages: [], selected: nil, followingRun: false).stage(movedBy: 1))
    }
}
