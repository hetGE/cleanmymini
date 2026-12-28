import Foundation
import SwiftUI
import CleanCore

/// Populated states for previews, screenshots and clicking through the interface without the engine.
@MainActor
public enum PreviewFixtures {
    static let gb: Int64 = 1_000_000_000
    static let mb: Int64 = 1_000_000
    static let total: Int64 = 245_107_195_904   // a 256 GB Mac mini, as About This Mac counts it

    static func base(free: Int64) -> AppState {
        let s = AppState()
        s.disk = DiskReading(freeBytes: free, totalBytes: total)
        s.estimates = [.powerlog: 1_932 * mb, .appleAI: Int64(4.6 * Double(gb)), .pnpm: 240 * mb, .orbstack: Int64(8.1 * Double(gb)),
                       .mole: 783_100_000, .xcode: Int64(8.8 * Double(gb)), .homebrew: 1_229 * mb,
                       .docker: Int64(4.4 * Double(gb)), .trash: 1_434 * mb]
        var a = ActivityReport()
        a.orbStackRunning = false
        a.agentSessions = ["Claude Code"]
        s.activity = a
        s.rootDaemon = .enabled
        s.history = [sampleRecord()]
        s.permissions = permissionsAllGranted()
        s.settings.cleaningReviewed = true          // an app that has cleaned before
        return s
    }

    // MARK: Permissions

    static func report(_ items: [PermissionItem]) -> PermissionReport {
        PermissionReport(items: items, checkedAt: Date())
    }

    public static func permissionsAllGranted() -> PermissionReport {
        report(PermissionID.allCases.map { PermissionItem(id: $0, state: .granted) })
    }

    /// Fresh install: nothing set up yet.
    public static func permissionsNothingGranted() -> PermissionReport {
        report([
            PermissionItem(id: .rootHelper, state: .needsAction),
            PermissionItem(id: .helperFullDisk, state: .unknown),
            PermissionItem(id: .appFullDisk, state: .needsAction, detail: "Cannot list ~/Library/Biome"),
            PermissionItem(id: .notifications, state: .needsAction),
            PermissionItem(id: .launchAtLogin, state: .needsAction),
        ])
    }

    /// Helper registered and waiting for the switch in Login Items; app disk access missing.
    public static func permissionsWaiting() -> PermissionReport {
        report([
            PermissionItem(id: .rootHelper, state: .waitingApproval),
            PermissionItem(id: .helperFullDisk, state: .unknown),
            PermissionItem(id: .appFullDisk, state: .needsAction, detail: "Cannot list ~/Library/Biome/streams"),
            PermissionItem(id: .notifications, state: .granted),
            PermissionItem(id: .launchAtLogin, state: .granted),
        ])
    }

    /// Every item outstanding with the longest buttons (layout worst case, not a real combination).
    public static func permissionsAllMissing() -> PermissionReport {
        report([
            PermissionItem(id: .rootHelper, state: .needsAction),
            PermissionItem(id: .helperFullDisk, state: .needsAction, detail: "Cannot read /private/var/db/powerlog"),
            PermissionItem(id: .appFullDisk, state: .needsAction, detail: "Cannot list ~/Library/Biome"),
            PermissionItem(id: .notifications, state: .needsAction, detail: "Turned off in System Settings"),
            PermissionItem(id: .launchAtLogin, state: .waitingApproval),
        ])
    }

    /// Settings with every conditional row shown: all cleaners available, a stop target, the
    /// Trash warning, the root helper registered (its Turn Off row), every permission missing and an error.
    public static func settingsWorstCase() -> AppState {
        let s = base(free: Int64(7.4 * Double(gb)))
        s.settings.stopAtTargetGB = 20
        s.settings.moleLeaveTrash = false
        s.settings.enabledCleaners.remove(.orbstack)
        s.settings.enabledCleaners.insert(.trash)             // shows the Trash age row
        s.settings.enabledCleaners.remove(.docker)
        s.settings.newCleanersNotice = [.docker]              // shows the new-cleaners note
        s.settings.cleaningReviewed = false                   // shows "Before the first clean" too
        s.rootDaemon = .requiresApproval
        s.permissions = permissionsAllMissing()
        s.lastError = "Could not enable the root helper: Operation not permitted"
        s.history = (0..<12).map { sampleRecord(daysAgo: Double($0) + 0.5) }
        // The most own cleaners there can be (their list scrolls inside its own box).
        s.settings.customCleaners = customCleaners(CustomCleaner.maximumCount)
        s.settings.moleKeepPaths = ["~/.cache/huggingface", "~/Projects/datasets"]
        s.settings.setMinimum(.mole, 500_000_000)
        // 0.6: a monthly schedule (both its rows show), totals and a trend.
        s.settings.schedule = CleaningSchedule(kind: .monthly, dayOfMonth: 1, hour: 3, minute: 0)
        s.scheduleNext = Date().addingTimeInterval(3 * 86_400)
        s.totals = sampleTotals()
        s.trend = sampleTrend(endingAt: Date(), free: Int64(7.4 * Double(gb)))
        // 0.8: an offer with long notes whose update failed verification, the longest state.
        s.update = sampleUpdate(failed: true)
        s.whatsNew = sampleWhatsNew()
        return s
    }

    /// A newer version on offer (0.8), its notes as long as a real CHANGELOG entry.
    public static func sampleUpdate(failed: Bool = false, check: UpdateStatus.Check = .available) -> UpdateStatus {
        var u = UpdateStatus()
        u.currentVersion = "0.8.0"
        u.check = check
        u.lastChecked = Date().addingTimeInterval(-2 * 3600)
        u.offer = UpdateOfferInfo(
            version: "0.9.0", shortVersion: "0.9",
            notes: ["Preview is faster: every cleaner lists its piles at the same time, and the total appears as soon as the first one is done.",
                    "The Xcode cleaner finds simulators for runtimes that are no longer installed and offers to remove them, keeping the newest of each kind.",
                    "History can be exported as a CSV file for a spreadsheet.",
                    "Fixes a rare case where the panel showed the previous free space for a few seconds after a clean."],
            pageURL: URL(string: "https://github.com/hetGE/cleanmymini/releases/tag/v0.9.0")!)
        if failed {
            u.install = .failed("The app is not signed by the developer (-67050).", notVerified: true)
        }
        return u
    }

    /// The "What's new" window's content (0.8).
    public static func sampleWhatsNew() -> WhatsNew {
        WhatsNew(version: "0.8.0", title: "Stays fresh",
                 items: ["Checks GitHub for a newer release at launch and once a day (Settings › Updates; on by default, with Check Now).",
                         "A newer version shows a calm line in the panel and in Settings › Updates with its notes: Update, Later or Skip This Version.",
                         "Update downloads the release, checks it, and installs it only if it is signed by the developer and notarised by Apple."])
    }

    /// Totals of about 40 weeks of cleans (0.6).
    public static func sampleTotals(since: Date = Date().addingTimeInterval(-280 * 86_400)) -> CleaningTotals {
        var t = CleaningTotals()
        t.since = since
        t.through = Date().addingTimeInterval(-86_400)
        t.cleans = 44
        t.byTrigger = ["scheduled": 39, "automatic": 1, "manual": 4]
        let shares: [(CleanerID, Double, String?)] = [(.xcode, 72.4, nil), (.orbstack, 38.1, nil), (.pnpm, 31.7, nil),
                                                     (.mole, 25.2, nil), (.docker, 16.9, nil), (.homebrew, 14.8, nil),
                                                     (.appleAI, 8.3, nil), (.powerlog, 4.2, nil), ("custom-gradle", 3.1, "Gradle cache")]
        for (c, g, name) in shares {
            t.perCleaner[c.rawValue] = CleaningTotals.PerCleaner(freedBytes: Int64(g * Double(gb)), runs: c.isCustom ? 6 : 44, name: name)
        }
        t.freedBytes = Int64(212.6 * Double(gb))
        return t
    }

    /// Eight weeks of hourly readings: free space falls during the day and a weekly clean brings it
    /// back (Sundays), ending at `free` (0.6).
    public static func sampleTrend(endingAt end: Date, free: Int64, days: Int = 56) -> [FreeSpaceSample] {
        var out: [FreeSpaceSample] = []
        let hours = days * 24
        var level = Double(free) / Double(gb)
        // Built backwards from the end: before a clean the disk had less free space.
        for h in 0..<hours {
            let t = end.addingTimeInterval(-Double(h) * 3600)
            let weekHour = h % (7 * 24)
            let isClean = weekHour == 7 * 24 - 1 && h > 0
            out.append(FreeSpaceSample(date: t, freeBytes: Int64(level * Double(gb)), clean: isClean))
            level += 0.035 + 0.02 * sin(Double(h) / 5)
            if isClean { level -= 6.5 + Double((h / 168) % 3) }
        }
        return TrendRules.pruned(out.reversed(), now: end)
    }

    /// The panel with eight weeks of free-space readings and totals (0.6).
    public static func monitoringWithTrend() -> AppState {
        let s = base(free: Int64(38.2 * Double(gb)))
        s.trend = sampleTrend(endingAt: Date(), free: s.disk!.freeBytes)
        s.totals = sampleTotals()
        s.settings.schedule = CleaningSchedule(kind: .weekly, weekday: 1, hour: 3, minute: 0)
        s.scheduleNext = Date().addingTimeInterval(2 * 86_400)
        return s
    }

    /// `n` custom cleaners, folders and commands, one not yet run by hand.
    public static func customCleaners(_ n: Int) -> [CustomCleaner] {
        let samples: [CustomCleaner] = [
            CustomCleaner(id: "custom-gradle", name: "Gradle cache", folder: "~/.gradle/caches", olderThanDays: 30,
                          busyProcessNames: ["gradle", "java"]),
            CustomCleaner(id: "custom-hf", name: "Hugging Face models", folder: "~/.cache/huggingface/hub", olderThanDays: 60),
            CustomCleaner(id: "custom-logs", name: "Old build logs", folder: "~/Library/Logs/Builds", namePattern: "*.log"),
            CustomCleaner(id: "custom-cargo", name: "Cargo cache", kind: .command, command: "cargo cache --autoclean",
                          ranByHand: true, busyProcessNames: ["cargo"]),
            CustomCleaner(id: "custom-go", name: "Go build cache", kind: .command, command: "go clean -cache"),
        ]
        return (0..<n).map { i in
            var c = samples[i % samples.count]
            if i >= samples.count {
                c.id = CleanerID("custom-extra\(i)")
                c.name += " \(i / samples.count + 1)"
                if c.kind == .emptyFolder { c.folder += "-\(i)" }
            }
            return c
        }
    }

    public static func permissionsState(_ report: PermissionReport) -> AppState {
        let s = monitoring()
        s.permissions = report
        return s
    }

    /// Monitoring with the helper not enabled: the popover shows the permissions notice.
    public static func monitoringPermissionsMissing() -> AppState {
        let s = base(free: Int64(40.0 * Double(gb)))
        s.rootDaemon = .notRegistered
        s.permissions = report([
            PermissionItem(id: .rootHelper, state: .needsAction),
            PermissionItem(id: .helperFullDisk, state: .unknown),
            PermissionItem(id: .appFullDisk, state: .granted),
            PermissionItem(id: .notifications, state: .granted),
            PermissionItem(id: .launchAtLogin, state: .needsAction),
        ])
        return s
    }

    public static func sampleRecord(daysAgo: Double = 1) -> RunRecord {
        RunRecord(date: Date().addingTimeInterval(-daysAgo * 86_400), trigger: .automatic,
                  freeBytesBefore: Int64(4.1 * Double(gb)), freeBytesAfter: Int64(18.3 * Double(gb)),
                  results: [
                    CleanerResult(cleaner: .powerlog, outcome: .success, freedBytes: 1_900 * mb, seconds: 4),
                    CleanerResult(cleaner: .appleAI, outcome: .success, freedBytes: Int64(4.4 * Double(gb)), seconds: 12),
                    CleanerResult(cleaner: .pnpm, outcome: .skipped("in use"), seconds: 0),
                    CleanerResult(cleaner: .orbstack, outcome: .success, freedBytes: Int64(7.9 * Double(gb)), seconds: 40),
                    CleanerResult(cleaner: .mole, outcome: .success, freedBytes: Int64(1.4 * Double(gb)), seconds: 96,
                                  toolReportedBytes: 1_310_000_000),
                  ])
    }

    public static func monitoring() -> AppState {
        base(free: Int64(56.0 * Double(gb)))
    }

    public static func warning() -> AppState {
        base(free: Int64(8.2 * Double(gb)))
    }

    public static func asking() -> AppState {
        let s = base(free: Int64(3.1 * Double(gb)))
        var a = ActivityReport()
        a.orbStackRunning = true
        a.runningContainers = 3
        a.agentSessions = ["Claude Code", "Codex"]
        a.busy = [.orbstack]
        a.reasons = [.orbstack: "3 containers are running, started by Claude Code"]
        s.activity = a
        s.phase = .asking(a)
        for id in CleanerID.allCases { s.steps[id] = a.busy.contains(id) ? .held(a.reasons[id] ?? "") : .pending }
        return s
    }

    public static func cleaning() -> AppState {
        let s = base(free: Int64(9.4 * Double(gb)))
        s.phase = .cleaning(.automatic, current: .pnpm)
        s.steps = [.powerlog: .done(freedBytes: 1_900 * mb), .appleAI: .done(freedBytes: Int64(4.4 * Double(gb))),
                   .pnpm: .running, .orbstack: .pending, .mole: .pending]
        s.freedThisRun = Int64(6.3 * Double(gb))
        s.logTail = [
            "==> clean-appleai.sh --full",
            "removed /System/Library/AssetsV2/com_apple_MobileAsset_UAF_FM_GenerativeModels (3.9G)",
            "removed ~/Library/Caches/com.apple.siri.inference (412M)",
            "==> clean-pnpm.sh",
            "pnpm store path: /Users/me/Library/pnpm/store/v10",
            "Removed 18,214 files",
            "Removed 1,203 packages",
            "pruning metadata cache…",
        ]
        return s
    }

    public static func cooldown() -> AppState {
        let s = base(free: Int64(21.7 * Double(gb)))
        s.phase = .cooldown(until: Date().addingTimeInterval(3 * 3600))
        s.steps = [.powerlog: .done(freedBytes: 1_900 * mb), .appleAI: .done(freedBytes: Int64(4.4 * Double(gb))),
                   .pnpm: .skipped("in use"), .orbstack: .failed("exit 1"), .mole: .done(freedBytes: Int64(1.4 * Double(gb)))]
        return s
    }

    /// Lines of Mole's own output (a real dry run's lines, as a real run prints them).
    static let moleLines = [
        "==> /opt/homebrew/bin/mo clean (Mole 1.78.0)",
        "Trash left alone: /Users/me/.Trash is added to /Users/me/.config/mole/whitelist for this run.",
        "Clean Your Mac",
        "➤ User essentials",
        "  ✓ User app cache · 11 items, 53.0MB",
        "  ✓ User app logs · 9 items, 119KB",
        "➤ App caches",
        "  ✓ macOS Help system cache · 5 items, 42.1MB",
        "  ✓ Maps geo tile cache · 5 items, 52.8MB",
        "➤ Browsers",
        "  ✓ Firefox cache · 44.3MB",
        "➤ Developer tools",
        "  ✓ npm cache · cleaned",
        "  ✓ uv cache · 8 items, 620.1MB",
    ]

    /// Step 5 of 5: Mole running, its output in the log box.
    public static func cleaningMole() -> AppState {
        let s = base(free: Int64(19.8 * Double(gb)))
        s.phase = .cleaning(.manual, current: .mole)
        s.steps = [.powerlog: .done(freedBytes: 1_900 * mb), .appleAI: .done(freedBytes: Int64(4.4 * Double(gb))),
                   .pnpm: .done(freedBytes: 240 * mb), .orbstack: .done(freedBytes: Int64(7.9 * Double(gb))), .mole: .running]
        s.freedThisRun = Int64(14.4 * Double(gb))
        s.logTail = moleLines
        return s
    }

    /// Mole is not installed: four rows, as before.
    public static func moleNotInstalled() -> AppState {
        let s = monitoring()
        s.unavailable = [.mole: "Mole is not installed"]
        s.estimates[.mole] = nil
        return s
    }

    /// Three busy cleaners: the skip button is shortened.
    public static func askingThreeBusy() -> AppState {
        let s = base(free: Int64(3.1 * Double(gb)))
        var a = ActivityReport()
        a.orbStackRunning = true
        a.runningContainers = 2
        a.agentSessions = ["Claude Code"]
        a.busy = [.pnpm, .orbstack, .mole]
        a.reasons = [.orbstack: "2 containers are running, started by Claude Code",
                     .pnpm: "pnpm install is running, started by Claude Code",
                     .mole: "xcodebuild is running, started by Claude Code"]
        s.activity = a
        s.phase = .asking(a)
        for id in CleanerID.allCases { s.steps[id] = a.busy.contains(id) ? .held(a.reasons[id] ?? "") : .pending }
        return s
    }

    public static func snoozed() -> AppState {
        let s = base(free: Int64(3.4 * Double(gb)))
        s.phase = .snoozed(until: Date().addingTimeInterval(30 * 60))
        return s
    }

    // MARK: Logs

    static let failureReason = "model bundles: 2 could not be removed (operation not permitted) in /System/Library/AssetsV2/com_apple_MobileAsset_UAF_FM_GenerativeModels/purpose_auto; the root daemon ended with exit code 1"

    static func sampleLines(_ c: CleanerID, count: Int) -> [String] {
        (1...count).map { i in
            i % 9 == 0
                ? "removed /Users/me/Library/Caches/\(c.rawValue)/store/v10/files/\(String(format: "%02x", i))/\(String(repeating: "9f2c4e81", count: 7)) (\(i * 13 % 700 + 20) KB)"
                : "removed \(c.rawValue) item \(i)"
        }
    }

    static func finishedLog(_ c: CleanerID, run: UUID, trigger: RunTrigger, start: Date, seconds: Double,
                            outcome: CleanerOutcome, freed: Int64, lines: Int) -> CleanerLog {
        var log = CleanerLog(cleaner: c, runID: run, trigger: trigger, startedAt: start)
        log.append("Started \(Format.dayTime(start)) (\(trigger == .automatic ? "low-space" : "manual") run)")
        for l in sampleLines(c, count: lines) { log.append(l) }
        switch outcome {
        case .success: log.append("Finished in \(Texts.duration(seconds)): freed \(Format.bytes(freed))")
        case .failed(let why): log.append("Failed after \(Texts.duration(seconds)): \(why)")
        case .skipped(let why): log.append("Skipped after \(Texts.duration(seconds)): \(why)")
        }
        log.finishedAt = start.addingTimeInterval(seconds)
        log.outcome = outcome
        log.freedBytes = freed
        return log
    }

    /// Automatic five-stage run on stage 3 (pnpm), with a long live log.
    public static func logRunInProgress() -> AppState {
        let s = cleaning()
        let run = UUID()
        let t = Date().addingTimeInterval(-40)
        s.runCleaners = CleanerID.allCases
        s.logs[.powerlog] = finishedLog(.powerlog, run: run, trigger: .automatic, start: t, seconds: 6.2,
                                        outcome: .success, freed: 1_900 * mb, lines: 12)
        s.logs[.appleAI] = finishedLog(.appleAI, run: run, trigger: .automatic, start: t.addingTimeInterval(7), seconds: 14.8,
                                       outcome: .success, freed: Int64(4.4 * Double(gb)), lines: 40)
        var pnpm = CleanerLog(cleaner: .pnpm, runID: run, trigger: .automatic, startedAt: t.addingTimeInterval(22))
        pnpm.append("Started \(Format.dayTime(pnpm.startedAt)) (low-space run)")
        for l in sampleLines(.pnpm, count: 5_200) { pnpm.append(l) }
        s.logs[.pnpm] = pnpm
        s.logs[.orbstack] = finishedLog(.orbstack, run: UUID(), trigger: .manual, start: t.addingTimeInterval(-86_400),
                                        seconds: 40, outcome: .success, freed: Int64(7.9 * Double(gb)), lines: 20)
        return s
    }

    /// A single manual run of Apple AI data that failed with a long reason, after an older full run.
    public static func logSingleFailed() -> AppState {
        let s = monitoring()
        let old = UUID(), run = UUID()
        let t = Date().addingTimeInterval(-3_600)
        for (i, c) in [CleanerID.powerlog, .pnpm, .orbstack].enumerated() {
            s.logs[c] = finishedLog(c, run: old, trigger: .automatic, start: t.addingTimeInterval(-86_400 + Double(i) * 20),
                                    seconds: 12, outcome: .success, freed: 900 * mb, lines: 10)
        }
        s.logs[.appleAI] = finishedLog(.appleAI, run: run, trigger: .manual, start: t, seconds: 9.4,
                                       outcome: .failed(failureReason), freed: 0, lines: 60)
        s.runCleaners = [.appleAI]
        s.steps[.appleAI] = .failed(failureReason)
        return s
    }

    /// After a full run: every row has a log; Apple AI failed, pnpm was skipped.
    public static func monitoringAfterRun() -> AppState {
        let s = monitoring()
        let run = UUID()
        let t = Date().addingTimeInterval(-600)
        s.runCleaners = CleanerID.allCases
        s.logs[.powerlog] = finishedLog(.powerlog, run: run, trigger: .manual, start: t, seconds: 5, outcome: .success, freed: 1_900 * mb, lines: 8)
        s.logs[.appleAI] = finishedLog(.appleAI, run: run, trigger: .manual, start: t.addingTimeInterval(6), seconds: 9,
                                       outcome: .failed(failureReason), freed: 0, lines: 20)
        s.logs[.pnpm] = CleanerLog(cleaner: .pnpm, runID: run, trigger: .manual, startedAt: t.addingTimeInterval(16),
                                   finishedAt: t.addingTimeInterval(16), outcome: .skipped("in use"),
                                   lines: ["Skipped (manual run): you chose to skip it while it was busy."])
        s.logs[.orbstack] = finishedLog(.orbstack, run: run, trigger: .manual, start: t.addingTimeInterval(17), seconds: 38,
                                        outcome: .success, freed: Int64(12.3 * Double(gb)), lines: 30)
        var mole = CleanerLog(cleaner: .mole, runID: run, trigger: .manual, startedAt: t.addingTimeInterval(56))
        mole.append("Started \(Format.dayTime(mole.startedAt)) (manual run)")
        for l in moleLines { mole.append(l) }
        mole.append("Removed: 1.31GB · 96 items")
        mole.append("Mole reports 1.31GB removed (96 items).")
        mole.append("Finished in 1 min 36 s: freed 1.4 GB")
        mole.finishedAt = mole.startedAt.addingTimeInterval(96)
        mole.outcome = .success
        mole.freedBytes = Int64(1.4 * Double(gb))
        s.logs[.mole] = mole
        s.steps = [.powerlog: .done(freedBytes: 1_900 * mb), .appleAI: .failed(failureReason),
                   .pnpm: .skipped("in use"), .orbstack: .done(freedBytes: Int64(12.3 * Double(gb))),
                   .mole: .done(freedBytes: Int64(1.4 * Double(gb)))]
        s.history = [RunRecord(id: run, date: t, trigger: .manual, freeBytesBefore: Int64(42 * Double(gb)),
                               freeBytesAfter: Int64(56 * Double(gb)), results: [
                                CleanerResult(cleaner: .mole, outcome: .success, freedBytes: Int64(1.4 * Double(gb)),
                                              seconds: 96, toolReportedBytes: 1_310_000_000)])]
        return s
    }

    /// Monitoring where only some cleaners have a log (the log button's space stays reserved).
    public static func monitoringSomeLogs() -> AppState {
        let s = monitoring()
        let run = UUID()
        s.logs[.pnpm] = finishedLog(.pnpm, run: run, trigger: .manual, start: Date().addingTimeInterval(-900), seconds: 4,
                                    outcome: .success, freed: 240 * mb, lines: 6)
        s.runCleaners = [.pnpm]
        return s
    }

    // MARK: Preview

    /// Sample preview output per cleaner, shaped like the real listings.
    static func previewLines(_ c: CleanerID) -> [String] {
        switch c {
        case .powerlog:
            return ["powerlog total: 2.1 GB", "DB size: 1.9 GB  (/private/var/db/powerlog/Library/BatteryLife/CurrentPowerlog.PLSQL)",
                    "Would remove the database and its WAL/SHM files (larger than 1 GB)."]
        case .appleAI:
            return ["User history and caches (4)", "412M\t~/Library/Caches/com.apple.siri.embeddings",
                    "System model bundles (root helper): 6", "4.2G\t/System/Library/AssetsV2/com_apple_MobileAsset_UAF_FM_GenerativeModels"]
        case .pnpm:
            return ["pnpm store: ~/Library/pnpm/store/v10  3.5 GB", "pnpm cache: ~/Library/Caches/pnpm  240 MB",
                    "A clean deletes both (they are downloaded again when needed)."]
        case .orbstack:
            return ["Mode: prune (volumes and machines are kept)", "Images      6.7 GB reclaimable", "Build cache 1.2 GB reclaimable",
                    "Volumes     kept"]
        case .mole:
            return ["➤ Developer tools", "  ○ uv cache · 8 items, 620.1MB dry", "Potential space: 783.1MB · 160 items"]
        case .xcode:
            return ["Derived data: 4.1 GB  (~/Library/Developer/Xcode/DerivedData)", "Unavailable simulators: 3, 2.2 GB",
                    "Old device support: 1.9 GB (keeps the 2 newest OS versions and any used in the last 90 days)",
                    "Simulator caches: 640.0 MB  (~/Library/Developer/CoreSimulator/Caches)", "Archives are never touched."]
        case .homebrew:
            return ["Would remove: ~/Library/Caches/Homebrew/downloads/…--node--25.2.1.arm64_tahoe.bottle.tar.gz (21.4MB)",
                    "Would remove: /opt/homebrew/Cellar/python@3.13/3.13.9 (3,612 files, 66.0MB)",
                    "==> This operation would free approximately 1.2GB of disk space."]
        case .docker:
            return ["Docker Desktop is running.", "  Images            9     5.4GB  3.1GB (57%)", "  Build Cache      41   1.6GB    1.6GB",
                    "  Local Volumes     3   810MB  0B (0%)", "Volumes are kept."]
        case .trash:
            return ["Would remove 12 items, oldest first:", "    1.1 GB  trashed 2026-10-02  Old project.zip",
                    "  220.4 MB  trashed 2026-11-14  Screen Recording.mov", "Kept: 4 newer items (310 MB)."]
        default:
            return []
        }
    }

    /// A preview of `cleaners` with the given estimates as figures; running on the last one unless `finished`.
    public static func previewRun(cleaners: [CleanerID], scope: PreviewScope, estimates: [CleanerID: Int64],
                                  finished: Bool, busy: [CleanerID: String] = [:]) -> PreviewRun {
        let start = Date(timeIntervalSince1970: 1_798_200_000)
        var run = PreviewRun(scope: scope, cleaners: cleaners, startedAt: start, busy: busy)
        for (i, c) in cleaners.enumerated() {
            let t = start.addingTimeInterval(Double(i) * 2)
            let last = i == cleaners.count - 1
            var log = CleanerLog(cleaner: c, runID: run.id, trigger: .manual, startedAt: t,
                                 lines: ["Preview 28 Dec 2026 at 10:40:00: nothing is deleted."] + previewLines(c))
            if finished || !last {
                let bound: PreviewBound = c == .mole ? .atLeast : .about
                let r = PreviewResult(cleaner: c, outcome: .success, bytes: estimates[c] ?? 0, bound: bound, seconds: 2)
                log.finishedAt = t.addingTimeInterval(2)
                log.outcome = .success
                log.freedBytes = r.bytes ?? 0
                log.lines.append("Preview finished in 2.0 s: would free \(bound == .atLeast ? "at least" : "about") \(Format.bytes(r.bytes ?? 0))")
                run.results[c] = r
            }
            run.logs[c] = log
        }
        if finished { run.finishedAt = start.addingTimeInterval(Double(cleaners.count) * 2) }
        return run
    }

    /// Fresh install: never cleaned, automatic cleaning waits for a first preview.
    public static func freshInstall() -> AppState {
        let s = base(free: Int64(38.2 * Double(gb)))
        s.history = []
        s.settings.cleaningReviewed = false
        return s
    }

    /// The preview of every cleaner, finished, in the log window.
    public static func previewFinished() -> AppState {
        let s = freshInstall()
        s.preview = previewRun(cleaners: CleanerID.allCases, scope: .all, estimates: s.estimates, finished: true)
        s.settings.cleaningReviewed = true
        return s
    }

    /// A log window model opened as the given request.
    public static func logModel(_ state: AppState, cleaner: CleanerID?) -> LogWindowModel {
        let m = LogWindowModel()
        m.open(LogWindowRequest(cleaner: cleaner), logs: state.logs)
        return m
    }

    public static func daemonNotEnabled() -> AppState {
        let s = base(free: Int64(12.5 * Double(gb)))
        s.rootDaemon = .notRegistered
        s.permissions = permissionsNothingGranted()
        s.settings.enabledCleaners.remove(.pnpm)
        s.lastError = "Couldn't read OrbStack status: orbctl not found"
        return s
    }
}

/// Fake engine: mutates the state plausibly so the interface can be clicked through.
@MainActor
public final class MockActions: AppActions {
    public let state: AppState
    private var task: Task<Void, Never>?
    /// Seconds per simulated step.
    public var stepSeconds: Double

    public init(state: AppState, stepSeconds: Double = 2) {
        self.state = state
        self.stepSeconds = stepSeconds
    }

    public func cleanAllNow() {
        if let a = state.activity, a.isActive {
            state.phase = .asking(a)
            for id in CleanerID.allCases { state.steps[id] = a.busy.contains(id) ? .held(a.reasons[id] ?? "") : .pending }
            return
        }
        start(state.settings.enabledCleaners, trigger: .manual)
    }

    public func runSingle(_ cleaner: CleanerID) {
        start([cleaner], trigger: .manual)
    }

    public func answer(_ answer: UserAnswer) {
        guard case .asking(let report) = state.phase else { return }
        switch answer {
        case .cleanEverything:
            start(state.settings.enabledCleaners, trigger: .automatic)
        case .skipBusy:
            start(state.settings.enabledCleaners.subtracting(report.busy), trigger: .automatic,
                  skipped: report.busy)
        case .notNow:
            for id in CleanerID.allCases { state.steps[id] = .idle }
            state.phase = .snoozed(until: Date().addingTimeInterval(state.settings.snoozeMinutes * 60))
        }
    }

    public func stopAfterCurrentStep() { state.stopRequested = true }

    public func updateSettings(_ settings: CleanCore.Settings) { state.settings = settings }

    public func refreshEstimates() {}

    public func registerRootDaemon() { state.rootDaemon = .requiresApproval }

    public func unregisterRootDaemon() { state.rootDaemon = .notRegistered }

    public func preview(_ cleaner: CleanerID?) {
        let cleaners = cleaner.map { [$0] } ?? CleanerID.allCases.filter(state.settings.enabledCleaners.contains)
        state.preview = PreviewFixtures.previewRun(cleaners: cleaners, scope: cleaner.map { .single($0) } ?? .all,
                                                   estimates: state.estimates, finished: true)
        state.settings.cleaningReviewed = true
    }

    public func allowAutomaticCleaning() { state.settings.cleaningReviewed = true }

    private func start(_ run: Set<CleanerID>, trigger: RunTrigger, skipped: Set<CleanerID> = []) {
        task?.cancel()
        let order = CleanerID.allCases.filter(run.contains)
        for id in CleanerID.allCases {
            if run.contains(id) { state.steps[id] = .pending }
            else if skipped.contains(id) { state.steps[id] = .skipped("in use") }
            else { state.steps[id] = .idle }
        }
        state.freedThisRun = 0
        state.stopRequested = false
        state.logTail = []
        let before = state.disk?.freeBytes ?? 0
        task = Task { [weak self] in
            guard let self else { return }
            var results: [CleanerResult] = []
            for id in order {
                if self.state.stopRequested { self.state.steps[id] = .skipped("stopped"); continue }
                self.state.phase = .cleaning(trigger, current: id)
                self.state.steps[id] = .running
                for i in 1...4 {
                    self.state.logTail.append("[\(id.rawValue)] working… \(i)/4")
                    try? await Task.sleep(nanoseconds: UInt64(self.stepSeconds / 4 * 1e9))
                    if Task.isCancelled { return }
                }
                let freed = self.state.estimates[id] ?? 500 * PreviewFixtures.mb
                self.state.steps[id] = .done(freedBytes: freed)
                self.state.freedThisRun += freed
                if var d = self.state.disk { d.freeBytes += freed; self.state.disk = d }
                results.append(CleanerResult(cleaner: id, outcome: .success, freedBytes: freed, seconds: self.stepSeconds))
            }
            let record = RunRecord(date: Date(), trigger: trigger, freeBytesBefore: before,
                                   freeBytesAfter: self.state.disk?.freeBytes ?? before, results: results)
            self.state.history.insert(record, at: 0)
            self.state.stopRequested = false
            self.state.phase = .cooldown(until: Date().addingTimeInterval(self.state.settings.cooldownHours * 3600))
        }
    }
}

/// Fake permission centre for previews and snapshots: fixes flip the item one step forward.
@MainActor
public final class MockPermissionActions: PermissionActions {
    public let state: AppState
    public private(set) var log: [String] = []

    public init(state: AppState) { self.state = state }

    public func refreshPermissions() {
        log.append("refresh")
        if var r = state.permissions { r.checkedAt = Date(); state.permissions = r }
    }

    public func fix(_ id: PermissionID) {
        log.append("fix \(id.rawValue)")
        guard var r = state.permissions, let i = r.items.firstIndex(where: { $0.id == id }) else { return }
        r.items[i].state = (id == .rootHelper && r.items[i].state == .needsAction) ? .waitingApproval : .granted
        r.items[i].detail = nil
        state.permissions = r
    }

    public func revealAppInFinder() { log.append("reveal") }
}
