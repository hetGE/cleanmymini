import Foundation
import CleanCore
import CleanEngine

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
    /// `--settings-tab cleaners` (dry run only): the Settings window opens on that tab (general, cleaners, history).
    var settingsTab: String? = nil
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
    /// Test flags given without `--dry-run`, ignored; reported on stderr.
    var ignored: [String] = []

    init(arguments: [String]) {
        dryRun = arguments.contains("--dry-run")
        simulatedFreeBytes = SystemDiskReader.simulatedFreeBytes(from: arguments)

        if let raw = Self.value(after: "--probe-busy", in: arguments) {
            if dryRun {
                probeBusy = Set(raw.split(separator: ",").compactMap {
                    CleanerID(rawValue: $0.trimmingCharacters(in: .whitespaces))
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
                    CleanerID(rawValue: $0.trimmingCharacters(in: .whitespaces))
                })
            } else {
                ignored.append("--dry-run-fail")
            }
        }
        if let raw = Self.value(after: "--settings-tab", in: arguments) {
            if dryRun { settingsTab = raw } else { ignored.append("--settings-tab") }
        }
        if let raw = Self.value(after: "--dry-run-unavailable", in: arguments) {
            if dryRun {
                dryRunUnavailable = Set(raw.split(separator: ",").compactMap {
                    CleanerID(rawValue: $0.trimmingCharacters(in: .whitespaces))
                })
            } else {
                ignored.append("--dry-run-unavailable")
            }
        }
        if let raw = Self.value(after: "--run-single", in: arguments) {
            if dryRun { runSingle = CleanerID(rawValue: raw) } else { ignored.append("--run-single") }
        }
        if let raw = Self.value(after: "--run-single-after", in: arguments), dryRun, let s = Double(raw), s >= 0 {
            runSingleAfter = s
        }
        if let raw = Self.value(after: "--open-window-after", in: arguments) {
            if dryRun { if let v = Double(raw), v >= 0 { openWindowAfter = v } } else { ignored.append("--open-window-after") }
        }
        if let raw = Self.value(after: "--open-log", in: arguments) {
            if dryRun { openLog = CleanerID(rawValue: raw) } else { ignored.append("--open-log") }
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

    static func value(after flag: String, in arguments: [String]) -> String? {
        guard let i = arguments.firstIndex(of: flag), i + 1 < arguments.count else { return nil }
        return arguments[i + 1]
    }
}
