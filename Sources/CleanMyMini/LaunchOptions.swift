import Foundation
import CleanCore
import CleanEngine
import CleanUI

/// Launch flags. Test flags only take effect together with `--dry-run`.
struct LaunchOptions {
    var dryRun = false
    /// `--simulate-free-gb N`. Honoured with or without `--dry-run` (without it, cleaning is REAL).
    var simulatedFreeBytes: Int64? = nil
    /// `--probe-busy orbstack,pnpm` (dry run only).
    var probeBusy: Set<CleanerID> = []
    /// `--tick-seconds N` (dry run only).
    var tickSeconds: Double? = nil
    /// `--fake-permissions rootHelper,appFullDisk` (dry run only): listed items report needsAction,
    /// the rest granted. nil = real (read-only) checks.
    var fakePermissions: Set<PermissionID>? = nil
    /// `--open-popover` (dry run only): show the popover about a second after launch (screenshots).
    var openPopover = false
    /// `--reopen-popover-after N` (dry run only): N seconds after launch, close the popover and
    /// open it again a second later (checks the size of a freshly opened popover).
    var reopenPopoverAfter: Double? = nil
    /// `--open-window settings,permissions` (dry run only): open these windows one after another,
    /// 3 s after launch and 2 s apart, the way the popover's buttons do (screenshots).
    var openWindows: [String] = []
    /// `--dry-run-log-lines N` (dry run only): each cleaner prints N lines at 200 lines/s (log window performance check).
    var dryRunLogLines: Int? = nil
    /// `--dry-run-fail appleAI,pnpm` (dry run only): these cleaners end with a failure.
    var dryRunFail: Set<CleanerID> = []
    /// `--settings-tab cleaners` (dry run only): the Settings window opens on that pane
    /// (`SettingsPane(argument:)`: general, disk, automatic, cleaners, appleAI, orbstack, mole, permissions, history, about).
    var settingsTab: String? = nil
    /// `--settings-search trash` (dry run only): the Settings sidebar search starts with this text.
    var settingsSearch: String? = nil
    /// `--settings-reveal moleLeaveTrash` (dry run only): open that setting's pane and highlight its row
    /// (as choosing a search result does, but held for 30 s for screenshots), after the first `--open-window`.
    var settingsReveal: String? = nil
    /// `--settings-check` (dry run only): after the Settings window opens, measure every pane for
    /// scrolling and drive the search field with synthesized keys (⌘F, typing, arrows, Return); results on stderr.
    var settingsCheck = false
    /// `--window-cycle-check [a,b,c,d,e,f]` (dry run only, 1.1.2): open and close the windows through
    /// the popover's buttons and the close button and check each lands in front; nil: off.
    var windowCycleCheck: Set<String>? = nil
    /// `--appearance light|dark` (dry run only): the app's windows use that appearance (screenshots).
    var appearance: String? = nil
    /// `--dry-run-unavailable mole` (dry run only): these cleaners report "not installed" and are hidden.
    var dryRunUnavailable: Set<CleanerID> = []
    /// `--run-single <cleaner>` (dry run only): run that cleaner alone 3 s after launch (`--run-single-after N` to change).
    var runSingle: CleanerID? = nil
    var runSingleAfter: Double = 3
    /// `--open-window-after N` (dry run only): when `--open-window` opens its first window (default 3 s).
    var openWindowAfter: Double = 3
    /// `--open-log <cleaner>` (dry run only): open the log window on that cleaner, as its row's log button does,
    /// at the `--open-window-after` time.
    var openLog: CleanerID? = nil
    /// `--icon-tour` (dry run only): the menu bar icon plays every state in a loop (the mockup's tour).
    var iconTour = false
    /// `--icon-device auto|mini|studio|macbook|imac` (dry run only): the Icon setting starts on that choice.
    var iconDevice: String? = nil
    /// `--icon-style auto|light|dark` (dry run only): the App icon style setting starts on that choice.
    var iconStyle: String? = nil
    /// `--show-in both|menubar|dock` (dry run only): the Show app in setting starts on that choice.
    var showIn: String? = nil
    /// `--switch-show-in dock,both,menubar` (dry run only): from 2 s after the first `--open-window`,
    /// change Show app in to each value, 5 s apart, as its picker does (with the Settings window key
    /// first, as after a click in it), and report 1 s later whether that window is still in front.
    var switchShowIn: [String] = []
    /// `--simulate-estimates powerlog=1.6,pnpm=2.3` (dry run only): these cleaners show that estimate
    /// (GB, decimal) instead of measuring this Mac (screenshots); Mole's replaces its canned figure.
    var simulatedEstimates: [CleanerID: Int64] = [:]
    /// `--dry-run-hold appleAI` (dry run only): that cleaner pauses 60 s after its first output line
    /// (screenshots of a step in progress).
    var dryRunHold: CleanerID? = nil
    /// `--preview-real systemLeftovers` (dry run only, 1.1): that cleaner's Preview is its real,
    /// read-only listing instead of canned lines (only System leftovers supports it).
    var previewReal: Set<CleanerID> = []
    /// `--apple-ai-protected` (dry run only, 1.1): act as on a Mac whose System Integrity Protection
    /// guards Apple AI's model bundles (Settings › Apple AI Data shows its note).
    var appleAIProtected = false
    /// `--cleaners defaults|all|none|xcode,trash,…` (dry run only): the switched-on cleaners the dry
    /// run starts with (kept in the dry-run suite). `defaults` is a new install's set.
    var cleaners: Set<CleanerID>? = nil
    /// `--new-cleaners-note xcode,homebrew|all|none` (dry run only): stage the note an update shows
    /// for cleaners it left off (an upgrade from 0.3); `all` is every cleaner added in 0.4.
    var newCleanersNote: Set<CleanerID>? = nil
    /// `--mole-leave-trash on|off` (dry run only): Mole's Trash setting the dry run starts with.
    var moleLeaveTrash: Bool? = nil
    /// `--first-preview needed|seen` (dry run only): start as a fresh install (the first clean shows
    /// a preview, automatic cleaning waits) or as an app that has been reviewed. Kept in the dry-run suite.
    var firstPreview: String? = nil
    /// `--open-preview all|<cleaner>` (dry run only): at the `--open-window-after` time, start a Preview
    /// of every enabled cleaner or of one, as the popover's Preview and eye buttons do.
    var openPreview: String? = nil
    /// `--show-script <cleaner>` (dry run only): at the `--open-window-after` time, open Settings ›
    /// Cleaners with that cleaner's read-only script viewer.
    var showScript: CleanerID? = nil
    /// `--orb-mode prune|fullReset|confirmFirst` (dry run only): the OrbStack mode a dry run starts with.
    var orbMode: OrbMode? = nil
    /// `--welcome` (dry run only): open the welcome at launch, as on a fresh install.
    var welcome = false
    /// `--welcome-step N` (dry run only): open the welcome on step N (1 to 4); implies `--welcome`.
    var welcomeStep: Int? = nil
    /// `--welcome-walk N` (dry run only): with the welcome open, press Continue every N s, then Done
    /// once the preview has finished (traces each step).
    var welcomeWalk: Double? = nil
    /// `--welcome-auto` (dry run only, 1.0): decide at launch whether the welcome opens as a real launch
    /// does, from the dry run's own defaults (`welcomeDone.v1`); with it, `--welcome-step` and
    /// `--welcome-walk` no longer force the welcome open (only `--welcome` does).
    var welcomeAuto = false
    /// `--detect xcode,homebrew|none|all` (dry run only): pretend detection found exactly these tools.
    var detect: [DevTool]? = nil
    /// `--custom-cleaners <file>` (dry run only): the user's own cleaners the dry run starts with,
    /// from a recipe or a JSON list of cleaners (kept in the dry-run suite). `none` removes them.
    var customCleaners: String? = nil
    /// `--custom-edit <id>|new|minimums|import:<file>` (dry run only): open Settings › Your Cleaners with
    /// that cleaner's editor, Cleaner Options with the minimums, or the review of a recipe file.
    var customEdit: String? = nil
    /// `--probe-processes Xcode,java` (dry run only): the activity probe reports these processes as
    /// running (busy rules by name; Mole's Xcode check, so the Xcode step takes derived data).
    var probeProcesses: Set<String> = []
    /// `--now <ISO date>` (dry run only): the engine's clock starts at that moment and runs on in
    /// real time (with `--tick-seconds`, checks come that often): scheduled cleans, the trend and
    /// the demo fixtures follow it. `2027-01-03T02:59:30` is local time; a `Z` or offset is honoured.
    var now: Date? = nil
    /// `--schedule weekly:sun:03:00|monthly:1:03:00|off` (dry run only): the schedule a dry run starts with.
    var schedule: CleaningSchedule? = nil
    /// `--schedule-last <ISO date>` (dry run only): the latest scheduled moment already dealt with
    /// (stage a missed clean: a date before the last slot). Without it, `--schedule` counts from now.
    var scheduleLast: Date? = nil
    /// `--history-fixture demo|<file.jsonl>` (dry run only): the history (and totals) the dry run starts
    /// with, in its own folder; `demo` makes up about 40 weeks of cleans ending now.
    var historyFixture: String? = nil
    /// `--trend-fixture demo|<file.json>` (dry run only): the free-space readings the dry run starts with.
    var trendFixture: String? = nil
    /// `--control-socket <path>|off` (dry run only): where the control channel listens (a dry run's
    /// default is its own socket in the per-user temporary folder, never the real app's); `off`: none.
    var controlSocket: String? = nil
    /// `--cli-install-dir <dir>` (dry run only): where Settings › General › Install puts the
    /// `cleanmymini` link (a dry run's default is a folder in the per-user temporary folder).
    var cliInstallDir: String? = nil
    /// `--mole-leftovers-home <dir>` (dry run only, 1.0): run the launch clean-up of Mole whitelist lines
    /// a crashed run left behind against `<dir>/.config/mole/whitelist` (a dry run never touches the real one).
    var moleLeftoversHome: String? = nil
    /// `--show-cli-install` (dry run only): at the `--open-window-after` time, open Settings › General
    /// with the command line tool's Install sheet.
    var showCLIInstall = false
    /// `--update-feed <file.json>|http://127.0.0.1:<port>/<path>` (dry run only, 0.8): read release
    /// information from there instead of GitHub; downloads must come from the same folder or server.
    /// The checks of the download are the same as always.
    var updateFeed: String? = nil
    /// `--update-current-version X.Y.Z` (dry run only): act as if this copy were that version.
    var updateCurrentVersion: String? = nil
    /// `--update-allow-any-location` (dry run only): a copy outside Applications, or a development
    /// build, may still update itself in one click (the download is checked in full).
    var updateAllowAnyLocation = false
    /// `--update-auto-install N` (dry run only): press Update N seconds after an offer appears.
    var updateAutoInstall: Double? = nil
    /// `--update-check-now` (dry run only): press Check Now at the `--open-window-after` time.
    var updateCheckNow = false
    /// `--update-step-delay N` (dry run only): wait N seconds after each step of an update (screenshots).
    var updateStepDelay: Double? = nil
    /// `--update-offer X.Y.Z` (dry run only, 1.1.1): stage an offer of that version without a feed.
    var updateOffer: String? = nil
    /// `--update-fail verify|network` (dry run only, 1.1.1): Update fails at once that way.
    var updateFail: String? = nil
    /// `--whats-new` (dry run only): open the "What's new" window about a second after launch.
    var whatsNew = false
    /// `--print-status`: print a read-only status report and exit (works without `--dry-run`).
    var printStatus = false
    /// `--data-dir <dir>` (dry run only, 0.9): a fresh install's data in a folder of its own: the
    /// settings in `<dir>/defaults.plist` (a defaults suite of its own) and history, totals and trend
    /// in `<dir>`. Starts empty when the folder is new, so fresh-install paths run end to end.
    var dataDir: String? = nil
    /// `--no-stall-monitor` (dry run only, 0.9): no 50 ms main-thread probe, so idle CPU and
    /// wake-ups can be measured as a release build has them.
    var noStallMonitor = false
    /// Test flags given without `--dry-run`, ignored; reported on stderr.
    var ignored: [String] = []

    init(arguments: [String]) {
        dryRun = arguments.contains("--dry-run")
        simulatedFreeBytes = SystemDiskReader.simulatedFreeBytes(from: arguments)

        if let raw = Self.value(after: "--probe-busy", in: arguments) {
            if dryRun {
                probeBusy = Set(raw.split(separator: ",").compactMap {
                    CleanerID(known: $0.trimmingCharacters(in: .whitespaces))
                })
            } else {
                ignored.append("--probe-busy")
            }
        }
        if let raw = Self.value(after: "--tick-seconds", in: arguments) {
            if dryRun {
                if let s = Double(raw), s > 0 { tickSeconds = s }
            } else {
                ignored.append("--tick-seconds")
            }
        }
        if arguments.contains("--icon-tour") {
            if dryRun { iconTour = true } else { ignored.append("--icon-tour") }
        }
        if let raw = Self.value(after: "--icon-device", in: arguments) {
            if dryRun { iconDevice = raw } else { ignored.append("--icon-device") }
        }
        if let raw = Self.value(after: "--icon-style", in: arguments) {
            if dryRun { iconStyle = raw } else { ignored.append("--icon-style") }
        }
        if let raw = Self.value(after: "--show-in", in: arguments) {
            if dryRun { showIn = raw } else { ignored.append("--show-in") }
        }
        if let raw = Self.value(after: "--switch-show-in", in: arguments) {
            if dryRun { switchShowIn = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } } else { ignored.append("--switch-show-in") }
        }
        if arguments.contains("--open-popover") {
            if dryRun { openPopover = true } else { ignored.append("--open-popover") }
        }
        if let raw = Self.value(after: "--open-window", in: arguments) {
            if dryRun {
                openWindows = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            } else {
                ignored.append("--open-window")
            }
        }
        if let raw = Self.value(after: "--reopen-popover-after", in: arguments) {
            if dryRun {
                if let s = Double(raw), s > 0 { reopenPopoverAfter = s }
            } else {
                ignored.append("--reopen-popover-after")
            }
        }
        if let raw = Self.value(after: "--dry-run-log-lines", in: arguments) {
            if dryRun {
                if let n = Int(raw), n > 0 { dryRunLogLines = n }
            } else {
                ignored.append("--dry-run-log-lines")
            }
        }
        if let raw = Self.value(after: "--dry-run-fail", in: arguments) {
            if dryRun {
                dryRunFail = Set(raw.split(separator: ",").compactMap {
                    CleanerID(known: $0.trimmingCharacters(in: .whitespaces))
                })
            } else {
                ignored.append("--dry-run-fail")
            }
        }
        if let raw = Self.value(after: "--settings-tab", in: arguments) {
            if dryRun { settingsTab = raw } else { ignored.append("--settings-tab") }
        }
        if let raw = Self.value(after: "--settings-search", in: arguments) {
            if dryRun { settingsSearch = raw } else { ignored.append("--settings-search") }
        }
        if let raw = Self.value(after: "--settings-reveal", in: arguments) {
            if dryRun { settingsReveal = raw } else { ignored.append("--settings-reveal") }
        }
        if let raw = Self.value(after: "--appearance", in: arguments) {
            if dryRun { appearance = raw } else { ignored.append("--appearance") }
        }
        if arguments.contains("--settings-check") {
            if dryRun { settingsCheck = true } else { ignored.append("--settings-check") }
        }
        if arguments.contains("--window-cycle-check") {
            if dryRun {
                windowCycleCheck = WindowCycleCheck.sequences(Self.value(after: "--window-cycle-check", in: arguments))
            } else {
                ignored.append("--window-cycle-check")
            }
        }
        if let raw = Self.value(after: "--dry-run-unavailable", in: arguments) {
            if dryRun {
                dryRunUnavailable = Set(raw.split(separator: ",").compactMap {
                    CleanerID(known: $0.trimmingCharacters(in: .whitespaces))
                })
            } else {
                ignored.append("--dry-run-unavailable")
            }
        }
        if let raw = Self.value(after: "--run-single", in: arguments) {
            if dryRun { runSingle = CleanerID(known: raw) } else { ignored.append("--run-single") }
        }
        if let raw = Self.value(after: "--run-single-after", in: arguments), dryRun, let s = Double(raw), s >= 0 {
            runSingleAfter = s
        }
        if let raw = Self.value(after: "--open-window-after", in: arguments) {
            if dryRun { if let v = Double(raw), v >= 0 { openWindowAfter = v } } else { ignored.append("--open-window-after") }
        }
        if let raw = Self.value(after: "--open-log", in: arguments) {
            if dryRun { openLog = CleanerID(known: raw) } else { ignored.append("--open-log") }
        }
        if arguments.contains("--apple-ai-protected") {
            if dryRun { appleAIProtected = true } else { ignored.append("--apple-ai-protected") }
        }
        if let raw = Self.value(after: "--preview-real", in: arguments) {
            if dryRun {
                previewReal = Set(raw.split(separator: ",").compactMap { CleanerID(known: String($0)) }.filter { $0 == .systemLeftovers })
            } else { ignored.append("--preview-real") }
        }
        if let raw = Self.value(after: "--dry-run-hold", in: arguments) {
            if dryRun { dryRunHold = CleanerID(known: raw) } else { ignored.append("--dry-run-hold") }
        }
        if let raw = Self.value(after: "--simulate-estimates", in: arguments) {
            if dryRun {
                for pair in raw.split(separator: ",") {
                    let kv = pair.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                    if kv.count == 2, let c = CleanerID(known: kv[0]), let gb = Double(kv[1]), gb >= 0 {
                        simulatedEstimates[c] = Int64(gb * 1_000_000_000)
                    }
                }
            } else {
                ignored.append("--simulate-estimates")
            }
        }
        if let raw = Self.value(after: "--first-preview", in: arguments) {
            if dryRun { firstPreview = raw } else { ignored.append("--first-preview") }
        }
        if let raw = Self.value(after: "--open-preview", in: arguments) {
            if dryRun { openPreview = raw } else { ignored.append("--open-preview") }
        }
        if let raw = Self.value(after: "--orb-mode", in: arguments) {
            if dryRun { orbMode = OrbMode(rawValue: raw) } else { ignored.append("--orb-mode") }
        }
        if arguments.contains("--no-stall-monitor") {
            if dryRun { noStallMonitor = true } else { ignored.append("--no-stall-monitor") }
        }
        if let raw = Self.value(after: "--data-dir", in: arguments) {
            if dryRun, raw.hasPrefix("/") { dataDir = (raw as NSString).standardizingPath } else { ignored.append("--data-dir") }
        }
        if let raw = Self.value(after: "--show-script", in: arguments) {
            if dryRun { showScript = CleanerID(known: raw) } else { ignored.append("--show-script") }
        }
        if let raw = Self.value(after: "--cleaners", in: arguments) {
            if dryRun {
                switch raw {
                case "defaults": cleaners = Settings().enabledCleaners
                case "all": cleaners = Set(CleanerID.allCases)
                case "none": cleaners = []
                default: cleaners = Set(raw.split(separator: ",").compactMap { CleanerID(known: $0.trimmingCharacters(in: .whitespaces)) })
                }
            } else { ignored.append("--cleaners") }
        }
        if let raw = Self.value(after: "--new-cleaners-note", in: arguments) {
            if dryRun {
                switch raw {
                case "all": newCleanersNote = [.xcode, .homebrew, .docker, .trash]
                case "none": newCleanersNote = []
                default: newCleanersNote = Set(raw.split(separator: ",").compactMap { CleanerID(known: $0.trimmingCharacters(in: .whitespaces)) })
                }
            } else { ignored.append("--new-cleaners-note") }
        }
        if let raw = Self.value(after: "--mole-leave-trash", in: arguments) {
            if dryRun { moleLeaveTrash = raw == "on" } else { ignored.append("--mole-leave-trash") }
        }
        if let raw = Self.value(after: "--custom-cleaners", in: arguments) {
            if dryRun { customCleaners = raw } else { ignored.append("--custom-cleaners") }
        }
        if let raw = Self.value(after: "--custom-edit", in: arguments) {
            if dryRun { customEdit = raw } else { ignored.append("--custom-edit") }
        }
        if let raw = Self.value(after: "--probe-processes", in: arguments) {
            if dryRun {
                probeProcesses = Set(raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
            } else {
                ignored.append("--probe-processes")
            }
        }
        printStatus = arguments.contains("--print-status")
        if let raw = Self.value(after: "--now", in: arguments) {
            if dryRun {
                now = Self.parseDate(raw)
                if now == nil { ignored.append("--now (cannot read \(raw))") }
            } else { ignored.append("--now") }
        }
        if let raw = Self.value(after: "--schedule", in: arguments) {
            if dryRun {
                schedule = CleaningSchedule(argument: raw)
                if schedule == nil { ignored.append("--schedule (cannot read \(raw))") }
            } else { ignored.append("--schedule") }
        }
        if let raw = Self.value(after: "--schedule-last", in: arguments) {
            if dryRun { scheduleLast = Self.parseDate(raw) } else { ignored.append("--schedule-last") }
        }
        if let raw = Self.value(after: "--history-fixture", in: arguments) {
            if dryRun { historyFixture = raw } else { ignored.append("--history-fixture") }
        }
        if let raw = Self.value(after: "--trend-fixture", in: arguments) {
            if dryRun { trendFixture = raw } else { ignored.append("--trend-fixture") }
        }
        if arguments.contains("--welcome") {
            if dryRun { welcome = true } else { ignored.append("--welcome") }
        }
        if let raw = Self.value(after: "--welcome-step", in: arguments) {
            if dryRun {
                if let n = Int(raw), (1...WelcomeStep.allCases.count).contains(n) { welcomeStep = n; welcome = true }
            } else {
                ignored.append("--welcome-step")
            }
        }
        if let raw = Self.value(after: "--welcome-walk", in: arguments) {
            if dryRun { if let v = Double(raw), v > 0 { welcomeWalk = v; welcome = true } } else { ignored.append("--welcome-walk") }
        }
        if arguments.contains("--welcome-auto") {
            if dryRun { welcomeAuto = true; welcome = arguments.contains("--welcome") } else { ignored.append("--welcome-auto") }
        }
        if let raw = Self.value(after: "--detect", in: arguments) {
            if dryRun { detect = Self.parseTools(raw) } else { ignored.append("--detect") }
        }
        if let raw = Self.value(after: "--control-socket", in: arguments) {
            if dryRun { controlSocket = raw } else { ignored.append("--control-socket") }
        }
        if let raw = Self.value(after: "--cli-install-dir", in: arguments) {
            if dryRun { cliInstallDir = raw } else { ignored.append("--cli-install-dir") }
        }
        if let raw = Self.value(after: "--mole-leftovers-home", in: arguments) {
            if dryRun { moleLeftoversHome = raw } else { ignored.append("--mole-leftovers-home") }
        }
        if arguments.contains("--show-cli-install") {
            if dryRun { showCLIInstall = true } else { ignored.append("--show-cli-install") }
        }
        if let raw = Self.value(after: "--update-feed", in: arguments) {
            if dryRun { updateFeed = raw } else { ignored.append("--update-feed") }
        }
        if let raw = Self.value(after: "--update-current-version", in: arguments) {
            if dryRun { updateCurrentVersion = raw } else { ignored.append("--update-current-version") }
        }
        if arguments.contains("--update-allow-any-location") {
            if dryRun { updateAllowAnyLocation = true } else { ignored.append("--update-allow-any-location") }
        }
        if let raw = Self.value(after: "--update-auto-install", in: arguments) {
            if dryRun { updateAutoInstall = Double(raw).map { max(0, $0) } } else { ignored.append("--update-auto-install") }
        }
        if arguments.contains("--update-check-now") {
            if dryRun { updateCheckNow = true } else { ignored.append("--update-check-now") }
        }
        if let raw = Self.value(after: "--update-offer", in: arguments) {
            if dryRun { updateOffer = raw } else { ignored.append("--update-offer") }
        }
        if let raw = Self.value(after: "--update-fail", in: arguments) {
            if dryRun { updateFail = raw == "verify" ? "verify" : "network" } else { ignored.append("--update-fail") }
        }
        if let raw = Self.value(after: "--update-step-delay", in: arguments) {
            if dryRun { updateStepDelay = Double(raw).map { min(max(0, $0), 60) } } else { ignored.append("--update-step-delay") }
        }
        if arguments.contains("--whats-new") {
            if dryRun { whatsNew = true } else { ignored.append("--whats-new") }
        }
        if let raw = Self.value(after: "--fake-permissions", in: arguments) {
            if dryRun {
                fakePermissions = Set(raw.split(separator: ",").compactMap {
                    PermissionID(rawValue: $0.trimmingCharacters(in: .whitespaces))
                })
            } else {
                ignored.append("--fake-permissions")
            }
        }
    }

    /// `2027-01-03T02:59:30` (local time), `2027-01-03T02:59:30Z`, `2027-01-03T02:59:30+01:00`, `2027-01-03`.
    static func parseDate(_ raw: String) -> Date? {
        let iso = ISO8601DateFormatter()
        if let d = iso.date(from: raw) { return d }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"] {
            f.dateFormat = format
            if let d = f.date(from: raw) { return d }
        }
        return nil
    }

    /// "xcode,homebrew" → those tools; "none" → none; "all" → every tool. Unknown names are dropped.
    static func parseTools(_ raw: String) -> [DevTool] {
        let names = raw.lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        if names.contains("all") { return DevTool.allCases }
        return DevTool.allCases.filter { names.contains($0.rawValue) }
    }

    static func value(after flag: String, in arguments: [String]) -> String? {
        guard let i = arguments.firstIndex(of: flag), i + 1 < arguments.count else { return nil }
        return arguments[i + 1]
    }
}
