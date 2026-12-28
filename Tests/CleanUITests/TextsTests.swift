import XCTest
import CleanCore
@testable import CleanUI

final class TextsTests: XCTestCase {
    let gb: Int64 = 1_000_000_000   // decimal, as the app shows sizes (0.9)
    let mb: Int64 = 1_000_000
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
        // Failures and skips stay short; the full reason is in the tooltip and the log.
        XCTAssertEqual(Texts.rowTrailing(status: .failed("exit 1"), estimate: nil, mode: m), RowTrailing("Failed", .failure))
        XCTAssertEqual(Texts.rowTrailing(status: .failed(""), estimate: nil, mode: m).text, "Failed")
        XCTAssertEqual(Texts.rowTrailing(status: .failed("model bundles: 2 could not be removed"), estimate: nil, mode: .cleaning).text, "Failed")
        XCTAssertEqual(Texts.rowTrailing(status: .skipped("in use"), estimate: nil, mode: m), RowTrailing("Skipped", .secondary))
        XCTAssertEqual(Texts.rowTrailing(status: .skipped(""), estimate: nil, mode: m).text, "Skipped")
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
        // Three names do not fit next to "Clean everything" at 340 pt.
        XCTAssertEqual(Texts.skipLabel([.orbstack, .pnpm, .appleAI]), "Skip the 3 busy")
        XCTAssertEqual(Texts.skipLabel([.pnpm, CleanerID("custom-0123abcd")]).count <= 26, true)
        XCTAssertEqual(Texts.skipLabel([.orbstack, .pnpm, .mole]), "Skip the 3 busy")
        XCTAssertEqual(Texts.skipLabel([.mole]), "Skip Mole")
        XCTAssertEqual(Texts.skipLabel([.orbstack, .mole]), "Skip OrbStack and Mole")
    }

    func testBanner() {
        let a = orbBusy()
        XCTAssertEqual(Texts.bannerTitle(a), "OrbStack is in use")
        XCTAssertEqual(Texts.bannerLines(a, orbMode: .fullReset),
                       ["3 containers are running, started by Claude Code. Cleaning quits OrbStack and deletes all its data, volumes included."])
        XCTAssertEqual(Texts.bannerLines(a, orbMode: .confirmFirst), Texts.bannerLines(a, orbMode: .fullReset))
        // The default (new installs) keeps volumes, and the prompt says so.
        XCTAssertEqual(Texts.bannerLines(a),
                       ["3 containers are running, started by Claude Code. Cleaning removes unused images, stopped containers and the build cache; running containers and volumes are kept."])
        var b = a
        b.busy.insert(.pnpm)
        b.reasons[.pnpm] = "pnpm install is running"
        XCTAssertEqual(Texts.bannerTitle(b), "pnpm and OrbStack are in use")
        XCTAssertEqual(Texts.bannerLines(b).first,
                       "pnpm install is running. Cleaning deletes the package store; the running install may fail.")
        var c = ActivityReport()
        c.busy = [.pnpm]
        XCTAssertEqual(Texts.bannerLines(c).first?.hasPrefix("pnpm is busy."), true)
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

    // MARK: Permissions

    func report(_ outstanding: [PermissionID: PermissionState], detail: [PermissionID: String] = [:]) -> PermissionReport {
        PermissionReport(items: PermissionID.allCases.map {
            PermissionItem(id: $0, state: outstanding[$0] ?? .granted, detail: detail[$0])
        }, checkedAt: Date())
    }

    func testPermissionNoticeCombinations() {
        XCTAssertNil(Texts.permissionNotice(nil))
        XCTAssertNil(Texts.permissionNotice(report([:])))
        XCTAssertNil(Texts.permissionNotice(report([.helperFullDisk: .unknown, .appFullDisk: .notNeeded])),
                     "unknown and notNeeded are not outstanding")

        XCTAssertEqual(Texts.permissionNotice(report([.rootHelper: .needsAction])),
                       "1 permission missing. Power log and AI model bundles are skipped.")
        XCTAssertEqual(Texts.permissionNotice(report([.rootHelper: .waitingApproval])),
                       "1 permission missing. Power log and AI model bundles are skipped.")
        XCTAssertEqual(Texts.permissionNotice(report([.rootHelper: .needsAction, .helperFullDisk: .needsAction])),
                       "2 permissions missing. Power log and AI model bundles are skipped.")
        XCTAssertEqual(Texts.permissionNotice(report([.appFullDisk: .needsAction])),
                       "1 permission missing. Apple AI data is skipped.")
        XCTAssertEqual(Texts.permissionNotice(report([.rootHelper: .needsAction, .appFullDisk: .needsAction])),
                       "2 permissions missing. Power log and Apple AI data are skipped.")
        XCTAssertEqual(Texts.permissionNotice(report([.notifications: .needsAction])),
                       "1 permission missing. Can't ask before cleaning.")
        XCTAssertEqual(Texts.permissionNotice(report([.launchAtLogin: .waitingApproval])),
                       "1 permission missing. Won't start at login.")
        XCTAssertEqual(Texts.permissionNotice(report([.notifications: .needsAction, .launchAtLogin: .needsAction])),
                       "2 permissions missing. Can't ask before cleaning or start at login.")
        // Skipped cleaners take priority over the minor effects, keeping the notice to two lines.
        let all = Dictionary(uniqueKeysWithValues: PermissionID.allCases.map { ($0, PermissionState.needsAction) })
        XCTAssertEqual(Texts.permissionNotice(report(all)),
                       "5 permissions missing. Power log and Apple AI data are skipped.")
        XCTAssertEqual(Texts.permissionNoticeButton, "Set up…")
    }

    func testPermissionGlyphForEveryState() {
        XCTAssertEqual(Texts.permissionGlyph(.granted), PermissionGlyph("checkmark.circle.fill", .green))
        XCTAssertEqual(Texts.permissionGlyph(.notNeeded), PermissionGlyph("checkmark.circle.fill", .green))
        XCTAssertEqual(Texts.permissionGlyph(.needsAction), PermissionGlyph("exclamationmark.circle.fill", .orange))
        XCTAssertEqual(Texts.permissionGlyph(.waitingApproval).symbol, "clock")
        XCTAssertEqual(Texts.permissionGlyph(.unknown), PermissionGlyph("questionmark.circle", .secondary))
    }

    func testPermissionButtonPerState() {
        func label(_ id: PermissionID, _ st: PermissionState, _ detail: String? = nil) -> String? {
            Texts.permissionButton(PermissionItem(id: id, state: st, detail: detail))?.label
        }
        XCTAssertEqual(label(.rootHelper, .needsAction), "Enable")
        XCTAssertEqual(label(.rootHelper, .needsAction, "Helper is an older version; turn it off and on again"), "Enable")
        XCTAssertEqual(label(.rootHelper, .waitingApproval), "Open Login Items")
        XCTAssertEqual(label(.helperFullDisk, .needsAction), "Open Full Disk Access")
        XCTAssertEqual(label(.appFullDisk, .needsAction), "Open Full Disk Access")
        XCTAssertEqual(label(.notifications, .needsAction), "Allow notifications")
        XCTAssertEqual(label(.notifications, .needsAction, "Turned off in System Settings"), "Open Notification Settings")
        XCTAssertEqual(label(.launchAtLogin, .needsAction), "Turn on")
        XCTAssertEqual(label(.launchAtLogin, .waitingApproval), "Open Login Items")
        for id in PermissionID.allCases {
            for st in [PermissionState.granted, .notNeeded, .unknown] {
                XCTAssertNil(label(id, st), "\(id) \(st)")
                XCTAssertEqual(Texts.permissionSteps(PermissionItem(id: id, state: st)), [])
            }
        }
        XCTAssertTrue(Texts.permissionShowsRevealButton(PermissionItem(id: .appFullDisk, state: .needsAction)))
        XCTAssertTrue(Texts.permissionShowsRevealButton(PermissionItem(id: .helperFullDisk, state: .needsAction)))
        XCTAssertFalse(Texts.permissionShowsRevealButton(PermissionItem(id: .appFullDisk, state: .granted)))
        XCTAssertFalse(Texts.permissionShowsRevealButton(PermissionItem(id: .rootHelper, state: .needsAction)))
    }

    func testPermissionStepsNameThePanes() {
        let root = Texts.permissionSteps(PermissionItem(id: .rootHelper, state: .needsAction))
        XCTAssertEqual(root, ["Click Enable.",
                              "In System Settings › General › Login Items & Extensions, turn on CleanMyMini under Background App Activity.",
                              "Enter your password if asked."])
        XCTAssertEqual(Texts.permissionSteps(PermissionItem(id: .rootHelper, state: .waitingApproval)).first, "Click Open Login Items.")
        let disk = Texts.permissionSteps(PermissionItem(id: .appFullDisk, state: .needsAction))
        XCTAssertEqual(disk.count, 3)
        XCTAssertTrue(disk[1].contains("System Settings › Privacy & Security › Full Disk Access"))
        XCTAssertEqual(Texts.permissionSteps(PermissionItem(id: .notifications, state: .needsAction)).first,
                       "Click Allow notifications.")
        XCTAssertEqual(Texts.permissionSteps(PermissionItem(id: .notifications, state: .needsAction, detail: "Turned off in System Settings")).first,
                       "Click Open Notification Settings.")
        // House style: no exclamation marks, no "please".
        for id in PermissionID.allCases {
            for st in [PermissionState.needsAction, .waitingApproval] {
                for line in Texts.permissionSteps(PermissionItem(id: id, state: st)) + [Texts.permissionWhy(id)] {
                    XCTAssertFalse(line.contains("!"), line)
                    XCTAssertFalse(line.lowercased().contains("please"), line)
                }
            }
        }
    }

    func testPermissionStatusNotes() {
        XCTAssertEqual(Texts.permissionStatusNote(PermissionItem(id: .helperFullDisk, state: .unknown)),
                       "Checked once the root helper is enabled.")
        XCTAssertEqual(Texts.permissionStatusNote(PermissionItem(id: .appFullDisk, state: .notNeeded)),
                       "Not needed while the Apple AI data cleaner is off.")
        XCTAssertNil(Texts.permissionStatusNote(PermissionItem(id: .rootHelper, state: .granted)))
        XCTAssertNil(Texts.permissionStatusNote(PermissionItem(id: .rootHelper, state: .needsAction)))
    }

    func testPermissionSummaryAndHeadline() {
        XCTAssertEqual(Texts.permissionSummary(nil), "Not checked yet")
        XCTAssertEqual(Texts.permissionSummary(report([:])), "All permissions granted")
        XCTAssertEqual(Texts.permissionSummary(report([.rootHelper: .needsAction, .appFullDisk: .needsAction])), "2 permissions missing")
        XCTAssertEqual(Texts.permissionSummary(report([.rootHelper: .waitingApproval])), "1 permission missing")
        XCTAssertEqual(Texts.permissionsHeadline(report([:])), "Everything is set up.")
        XCTAssertTrue(Texts.permissionsHeadline(report([.rootHelper: .needsAction])).hasPrefix("1 permission missing."))
    }

    func testCheckedFooter() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(Texts.checkedFooter(nil, now: now), "Not checked yet")
        XCTAssertEqual(Texts.checkedFooter(now.addingTimeInterval(-3), now: now), "Checked just now")
        XCTAssertEqual(Texts.checkedFooter(now.addingTimeInterval(-42), now: now), "Checked 42 s ago")
        XCTAssertEqual(Texts.checkedFooter(now.addingTimeInterval(-180), now: now), "Checked 3 min ago")
        XCTAssertEqual(Texts.checkedFooter(now.addingTimeInterval(-7200), now: now, timeZone: utc), "Checked at 11:46")
    }

    // MARK: Popover footer

    func testQuitControlForEveryPhase() {
        let enabled = Texts.QuitControl(enabled: true, help: "Quit CleanMyMini")
        XCTAssertEqual(Texts.quitControl(.monitoring), enabled)
        XCTAssertEqual(Texts.quitControl(.asking(ActivityReport())), enabled)
        XCTAssertEqual(Texts.quitControl(.cooldown(until: Date())), enabled)
        XCTAssertEqual(Texts.quitControl(.snoozed(until: Date())), enabled)
        let cleaning = Texts.QuitControl(enabled: false, help: "Cleaning in progress. Quit is available when it finishes.")
        XCTAssertEqual(Texts.quitControl(.cleaning(.manual, current: .pnpm)), cleaning)
        XCTAssertEqual(Texts.quitControl(.cleaning(.automatic, current: nil)), cleaning)
    }

    func testFooterCaption() {
        var s = Settings()
        XCTAssertEqual(Texts.footerCaption(s, history: []), "Auto-clean under 5 GB · Never cleaned")
        s.autoCleanEnabled = false
        let rec = RunRecord(date: Date(timeIntervalSince1970: 1_766_750_400), trigger: .manual, freeBytesBefore: 0, freeBytesAfter: 0, results: [])
        XCTAssertEqual(Texts.footerCaption(s, history: [rec], timeZone: utc), "Auto-clean off · Last clean 26 Dec")
    }

    // MARK: History

    func testHistoryText() {
        let r = RunRecord(date: Date(), trigger: .manual, freeBytesBefore: 4 * gb, freeBytesAfter: 18 * gb,
                          results: [CleanerResult(cleaner: .pnpm, outcome: .success, freedBytes: 240 * mb),
                                    CleanerResult(cleaner: .orbstack, outcome: .skipped("in use")),
                                    CleanerResult(cleaner: .powerlog, outcome: .failed("exit 1"))])
        XCTAssertEqual(Texts.triggerName(.manual), "Manual")
        XCTAssertEqual(Texts.triggerName(.automatic), "Low space")
        XCTAssertEqual(Texts.triggerName(.scheduled), "Scheduled")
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
