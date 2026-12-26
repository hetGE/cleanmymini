import XCTest
import CleanCore
@testable import CleanUI

final class TextsTests: XCTestCase {
    let gb: Int64 = 1_073_741_824
    let mb: Int64 = 1_048_576
    let utc = TimeZone(identifier: "UTC")!

    func orbBusy() -> ActivityReport {
        var a = ActivityReport()
        a.orbStackRunning = true
        a.runningContainers = 3
        a.busy = [.orbstack]
        a.reasons = [.orbstack: "3 containers are running, started by Claude Code"]
        return a
    }

    // MARK: Status line

    func testStatusLine() {
        XCTAssertNil(Texts.statusLine(nil))
        var a = ActivityReport()
        XCTAssertEqual(Texts.statusLine(a), "OrbStack stopped · pnpm idle · Agents 0 sessions")
        a.orbStackRunning = true
        a.pnpmInstalls = [ProcessSummary(pid: 1, command: "pnpm install")]
        a.agentSessions = ["Claude Code"]
        XCTAssertEqual(Texts.statusLine(a), "OrbStack running · pnpm installing · Agents 1 session")
        a.runningContainers = 2
        a.agentSessions = ["Claude Code", "Codex"]
        XCTAssertEqual(Texts.statusLine(a), "OrbStack running (2) · pnpm installing · Agents 2 sessions")
    }

    // MARK: Rows

    func testRowTrailingEveryStatusMonitoring() {
        let m = PopoverMode.monitoring
        XCTAssertEqual(Texts.rowTrailing(status: .idle, estimate: Int64(1.8 * Double(gb)), mode: m), RowTrailing("1.8 GB", .secondary))
        XCTAssertEqual(Texts.rowTrailing(status: .idle, estimate: 240 * mb, mode: m).text, "240 MB")
        XCTAssertEqual(Texts.rowTrailing(status: .idle, estimate: nil, mode: m).text, "—")
        XCTAssertEqual(Texts.rowTrailing(status: .pending, estimate: nil, mode: m), RowTrailing("next", .secondary))
        XCTAssertEqual(Texts.rowTrailing(status: .running, estimate: nil, mode: .cleaning, stepNumber: 3, stepCount: 4),
                       RowTrailing("Step 3 of 4", .running))
        XCTAssertEqual(Texts.rowTrailing(status: .running, estimate: nil, mode: .cleaning).text, "Running")
        XCTAssertEqual(Texts.rowTrailing(status: .done(freedBytes: Int64(1.9 * Double(gb))), estimate: nil, mode: m),
                       RowTrailing("freed 1.9 GB", .success))
        XCTAssertEqual(Texts.rowTrailing(status: .failed("exit 1"), estimate: nil, mode: m), RowTrailing("failed: exit 1", .failure))
        XCTAssertEqual(Texts.rowTrailing(status: .failed(""), estimate: nil, mode: m).text, "failed")
        XCTAssertEqual(Texts.rowTrailing(status: .skipped("in use"), estimate: nil, mode: m), RowTrailing("skipped: in use", .secondary))
        XCTAssertEqual(Texts.rowTrailing(status: .skipped(""), estimate: nil, mode: m).text, "skipped")
        XCTAssertEqual(Texts.rowTrailing(status: .skipped("root daemon not installed"), estimate: nil, mode: m).text,
                       "skipped: root daemon not…")
        XCTAssertEqual(Texts.rowTrailing(status: .held("3 containers"), estimate: nil, mode: .asking), RowTrailing("in use", .warning))
    }

    func testRowTrailingAsking() {
        XCTAssertEqual(Texts.rowTrailing(status: .idle, estimate: 5 * gb, mode: .asking).text, "ready")
        XCTAssertEqual(Texts.rowTrailing(status: .pending, estimate: nil, mode: .asking).text, "ready")
    }

    func testStepPosition() {
        let steps: [CleanerID: StepStatus] = [.powerlog: .done(freedBytes: 1), .appleAI: .idle, .pnpm: .running, .orbstack: .pending]
        XCTAssertEqual(Texts.stepPosition(of: .pnpm, steps: steps).number, 2)
        XCTAssertEqual(Texts.stepPosition(of: .pnpm, steps: steps).count, 3)
        let all: [CleanerID: StepStatus] = [.powerlog: .done(freedBytes: 1), .appleAI: .done(freedBytes: 1), .pnpm: .running, .orbstack: .pending]
        XCTAssertEqual(Texts.stepPosition(of: .pnpm, steps: all).number, 3)
        XCTAssertEqual(Texts.stepPosition(of: .pnpm, steps: all).count, 4)
    }

    func testHasResults() {
        var steps = Dictionary(uniqueKeysWithValues: CleanerID.allCases.map { ($0, StepStatus.idle) })
        XCTAssertFalse(Texts.hasResults(steps))
        steps[.pnpm] = .skipped("in use")
        XCTAssertTrue(Texts.hasResults(steps))
    }

    // MARK: Asking

    func testSkipLabel() {
        XCTAssertEqual(Texts.skipLabel([]), "Skip busy")
        XCTAssertEqual(Texts.skipLabel([.orbstack]), "Skip OrbStack")
        XCTAssertEqual(Texts.skipLabel([.pnpm]), "Skip pnpm")
        XCTAssertEqual(Texts.skipLabel([.orbstack, .pnpm]), "Skip pnpm and OrbStack")
        XCTAssertEqual(Texts.skipLabel([.orbstack, .pnpm, .appleAI]), "Skip Apple AI, pnpm and OrbStack")
    }

    func testBanner() {
        let a = orbBusy()
        XCTAssertEqual(Texts.bannerTitle(a), "OrbStack is in use")
        XCTAssertEqual(Texts.bannerLines(a),
                       ["3 containers are running, started by Claude Code. Cleaning quits OrbStack and deletes all its data."])
        var b = a
        b.busy.insert(.pnpm)
        b.reasons[.pnpm] = "pnpm install is running"
        XCTAssertEqual(Texts.bannerTitle(b), "pnpm and OrbStack are in use")
        XCTAssertEqual(Texts.bannerLines(b).first,
                       "Pnpm install is running. Cleaning deletes the package store; the running install may fail.")
        var c = ActivityReport()
        c.busy = [.pnpm]
        XCTAssertEqual(Texts.bannerLines(c).first?.hasPrefix("Pnpm is busy."), true)
    }

    func testAskAgainFooter() {
        var s = Settings()
        XCTAssertEqual(Texts.askAgainFooter(s), "Asks again in 30 min if you choose Not now")
        s.snoozeMinutes = 120
        XCTAssertEqual(Texts.askAgainFooter(s), "Asks again in 2 hours if you choose Not now")
    }

    // MARK: Footer

    func testFooters() {
        var s = Settings()
        XCTAssertEqual(Texts.autoCleanFooter(s), "Auto-clean under 5 GB")
        s.autoCleanEnabled = false
        XCTAssertEqual(Texts.autoCleanFooter(s), "Auto-clean off")
        XCTAssertEqual(Texts.lastCleanFooter([]), "Never cleaned")
        let date = Date(timeIntervalSince1970: 1_798_295_400) // 2026-12-26 14:30 UTC
        let record = RunRecord(date: date, trigger: .automatic, freeBytesBefore: 0, freeBytesAfter: 0, results: [])
        XCTAssertEqual(Texts.lastCleanFooter([record], timeZone: utc), "Last clean 26 Dec")
        XCTAssertEqual(Texts.phaseFooter(.cooldown(until: date), timeZone: utc), "Auto-clean paused until 14:30")
        XCTAssertEqual(Texts.phaseFooter(.snoozed(until: date), timeZone: utc), "Snoozed until 14:30")
        XCTAssertNil(Texts.phaseFooter(.monitoring))
    }

    func testPopoverMode() {
        XCTAssertEqual(PopoverMode.of(.monitoring), .monitoring)
        XCTAssertEqual(PopoverMode.of(.cooldown(until: Date())), .monitoring)
        XCTAssertEqual(PopoverMode.of(.snoozed(until: Date())), .monitoring)
        XCTAssertEqual(PopoverMode.of(.asking(ActivityReport())), .asking)
        XCTAssertEqual(PopoverMode.of(.cleaning(.manual, current: .pnpm)), .cleaning)
    }

    func testRootNotice() {
        XCTAssertNil(Texts.rootNotice(.enabled))
        XCTAssertEqual(Texts.rootNotice(.notRegistered)?.text, "Root helper not enabled — Power log and AI model bundles are skipped")
        XCTAssertEqual(Texts.rootNotice(.notRegistered)?.action, .register)
        XCTAssertEqual(Texts.rootNotice(.unreachable)?.action, .register)
        XCTAssertEqual(Texts.rootNotice(.requiresApproval)?.action, .openLoginItems)
        XCTAssertTrue(Texts.rootNotice(.requiresApproval)!.text.contains("Approve in System Settings › Login Items"))
        XCTAssertEqual(Texts.loginItemsURL.absoluteString, "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")
    }

    // MARK: History

    func testHistoryText() {
        let r = RunRecord(date: Date(), trigger: .manual, freeBytesBefore: 4 * gb, freeBytesAfter: 18 * gb,
                          results: [CleanerResult(cleaner: .pnpm, outcome: .success, freedBytes: 240 * mb),
                                    CleanerResult(cleaner: .orbstack, outcome: .skipped("in use")),
                                    CleanerResult(cleaner: .powerlog, outcome: .failed("exit 1"))])
        XCTAssertEqual(Texts.triggerName(.manual), "Manual")
        XCTAssertEqual(Texts.triggerName(.automatic), "Automatic")
        XCTAssertEqual(Texts.freedBytes(r), 14 * gb)
        XCTAssertEqual(Texts.outcomeLine(r.results[0]), "pnpm store: freed 240 MB")
        XCTAssertEqual(Texts.outcomeLine(r.results[1]), "OrbStack: skipped (in use)")
        XCTAssertEqual(Texts.outcomeLine(r.results[2]), "Power log: failed (exit 1)")
        // Space consumed by something else during the run: fall back to the per-cleaner sum.
        let r2 = RunRecord(date: Date(), trigger: .manual, freeBytesBefore: 4 * gb, freeBytesAfter: 3 * gb, results: r.results)
        XCTAssertEqual(Texts.freedBytes(r2), 240 * mb)
    }

    // MARK: Notifications

    func testQuestionText() {
        let t = Texts.notificationText(.question(orbBusy(), freeBytes: Int64(3.1 * Double(gb))))
        XCTAssertEqual(t.title, "Disk almost full — 3.1 GB free")
        XCTAssertEqual(t.body, "3 containers are running, started by Claude Code. Clean everything, skip OrbStack, or ask again later?")
        let empty = Texts.notificationText(.question(ActivityReport(), freeBytes: 2 * gb))
        XCTAssertEqual(empty.body, "Clean everything, skip the busy ones, or ask again later?")
    }

    func testPlainNotificationTexts() {
        XCTAssertEqual(Texts.notificationText(.cleaningStarted(.automatic)).body,
                       "Free space fell under 5 GB. Running the cleaners one by one.")
        XCTAssertEqual(Texts.notificationText(.cleaningStarted(.manual)).body, "Running the cleaners one by one.")
        let rec = RunRecord(date: Date(), trigger: .automatic, freeBytesBefore: Int64(4.1 * Double(gb)),
                            freeBytesAfter: Int64(18.3 * Double(gb)), results: [])
        let fin = Texts.notificationText(.cleaningFinished(rec))
        XCTAssertEqual(fin.title, "Cleaning finished")
        XCTAssertEqual(fin.body, "Freed 14.2 GB. 18.3 GB free now.")
        let low = Texts.notificationText(.stillLow(freeBytes: Int64(3.4 * Double(gb))), thresholdGB: 5)
        XCTAssertTrue(low.body.hasPrefix("Only 3.4 GB free after cleaning, still under the 5 GB threshold."))
    }

    func testAnswerMapping() {
        XCTAssertEqual(UserNotifier.answer(forAction: "CLEAN_EVERYTHING"), .cleanEverything)
        XCTAssertEqual(UserNotifier.answer(forAction: "SKIP_BUSY"), .skipBusy)
        XCTAssertEqual(UserNotifier.answer(forAction: "NOT_NOW"), .notNow)
        XCTAssertNil(UserNotifier.answer(forAction: "com.apple.UNNotificationDefaultActionIdentifier"))
    }

    /// In `swift test` there is no bundle identifier, so the notifier must be a silent no-op.
    func testNotifierIsNoOpWithoutBundleID() {
        guard Bundle.main.bundleIdentifier == nil else { return }  // never post real notifications
        let n = UserNotifier(onAnswer: { _ in })
        n.post(.cleaningStarted(.manual))
        n.withdrawQuestion()
    }

    // MARK: Settings rules

    func testSettingsValidation() {
        XCTAssertTrue(SettingsRules.isValid(Settings()))
        var s = Settings()
        s.thresholdGB = 12   // above warn 10
        XCTAssertFalse(SettingsRules.isValid(s))
        let v = SettingsRules.validated(s)
        XCTAssertEqual(v.thresholdGB, 12)
        XCTAssertEqual(v.warnGB, 13)
        XCTAssertTrue(SettingsRules.isValid(v))

        s = Settings()
        s.thresholdGB = 0; s.snoozeMinutes = 1; s.cooldownHours = 500; s.warnGB = .nan
        let w = SettingsRules.validated(s)
        XCTAssertEqual(w.thresholdGB, 1)
        XCTAssertEqual(w.snoozeMinutes, 5)
        XCTAssertEqual(w.cooldownHours, 48)
        XCTAssertEqual(w.warnGB, 2)
        XCTAssertTrue(SettingsRules.isValid(w))

        s = Settings()
        s.stopAtTargetGB = 3   // at or below threshold 5
        XCTAssertFalse(SettingsRules.isValid(s))
        XCTAssertEqual(SettingsRules.validated(s).stopAtTargetGB, 6)
        s.stopAtTargetGB = nil
        XCTAssertNil(SettingsRules.validated(s).stopAtTargetGB)
    }
}
