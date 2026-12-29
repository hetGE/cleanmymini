import AppKit
import CleanCore
import CleanSweep
import Foundation

// System leftovers (1.1): stale temporary, diagnostic, log and cache items.
// The user part (the user's temporary folder, deleted simulators' folders in /private/var/tmp)
// runs here, as the user (`UserTempSweep`); the system folders go through the root helper's
// `cleanSystemLeftovers` verb (`SystemSweep`), which takes no paths. A preview and an estimate
// only call `UserTempSweep.scan` (read-only) and the helper with dryRun; only `runSystemLeftovers`
// calls `remove` and the helper without dryRun.

extension ScriptRunner {
    /// Time each place of the user part may take.
    static let leftoversBudget: (preview: TimeInterval, estimate: TimeInterval, run: TimeInterval) = (10, 8, 20)

    func userTempSweep(_ settings: Settings, budget: TimeInterval) -> UserTempSweep? {
        var env: UserTempSweep.Environment
        if let injected = configuration.userTempEnvironment {
            env = injected
        } else {
            guard let temp = UserTempSweep.Environment.userTempFolder() else { return nil }
            env = UserTempSweep.Environment(tempRoot: temp)
            env.runningNames = { RunningProcesses.names() + ScriptRunner.runningAppIdentifiers() }
        }
        env.budgetPerRule = min(env.budgetPerRule, budget)
        return UserTempSweep(staleDays: settings.systemLeftoversStaleDays, environment: env)
    }

    /// Bundle identifiers and executable names of the running apps (NSWorkspace).
    static func runningAppIdentifiers() -> [String] {
        NSWorkspace.shared.runningApplications.flatMap { app -> [String] in
            [app.bundleIdentifier, app.executableURL?.lastPathComponent].compactMap { $0 }
        }
    }

    // MARK: Lines

    static func dayWord(_ n: Int) -> String { n == 1 ? "1 day" : "\(n) days" }

    static func count(_ n: Int, _ one: String, _ many: String? = nil) -> String {
        "\(n) \(n == 1 ? one : (many ?? one + "s"))"
    }

    /// "kept 12: 9 in use, 2 lock file or socket, 1 not stale yet"; nil when nothing was kept.
    static func keptText(_ skips: [UserTempSweep.Skip: Int]?) -> String? {
        guard let skips, !skips.isEmpty else { return nil }
        let total = skips.values.reduce(0, +)
        let parts = skips.sorted { ($1.value, $0.key.rawValue) < ($0.value, $1.key.rawValue) }.map { "\($0.value) \($0.key.text)" }
        return "kept \(total): " + parts.joined(separator: ", ")
    }

    /// One line per user place (and the largest names of the temporary folder's places).
    static func userLines(_ scan: UserTempSweep.Scan, removal: UserTempSweep.Removal?, preview: Bool) -> [String] {
        if scan.inUseUnknown {
            return ["Your temporary folder: \(preview ? "nothing would be removed" : "nothing removed"): could not check what is in use."]
        }
        if scan.clockLooksWrong {
            return ["Your temporary folder: \(preview ? "nothing would be removed" : "nothing removed"). " + ClockCheck.message]
        }
        var out: [String] = []
        for rule in UserTempSweep.Rule.allCases {
            if rule == .simulatorTemp && scan.simulatorsUnknown {
                out.append("\(rule.title): not looked at (Xcode’s simctl is not available).")
                continue
            }
            if scan.refused.contains(rule) {
                out.append("\(rule.title): not looked at (the folder is a link or has an unexpected owner).")
                continue
            }
            let items = scan.items(rule)
            var parts: [String] = []
            if let removal {
                let n = removal.removed[rule] ?? 0
                parts.append("removed \(count(n, "item")), \(LogBytes.human(removal.bytes[rule] ?? 0))")
                if let k = removal.kept[rule], k > 0 { parts.append("\(k) changed since the listing or out of time, kept whole") }
                if let p = removal.partly[rule], p > 0 { parts.append("\(p) partly removed (something in it turned fresh, or time ran out)") }
                if let f = removal.failed[rule], f > 0 { parts.append("\(f) could not be removed") }
            } else {
                parts.append("\(count(items.count, "item")), \(LogBytes.human(items.reduce(0) { $0 + $1.bytes }))")
            }
            if let kept = keptText(scan.skipped[rule]) { parts.append(kept) }
            if scan.budgetRanOut.contains(rule) { parts.append("time limit reached, the rest waits for the next clean") }
            out.append("\(rule.title): " + parts.joined(separator: "; ") + ".")
            // Names only from the user's own temporary folder, largest first.
            if preview, rule != .simulatorTemp {
                for item in items.sorted(by: { $0.bytes > $1.bytes }).prefix(5) {
                    out.append("    \(TrashSweeper.size(item.bytes))  \(item.name)")
                }
                if items.count > 5 { out.append("    … and \(items.count - 5) more") }
            }
        }
        return out
    }

    /// One line per system place of the helper's report.
    static func systemLines(_ report: SystemSweepReport) -> [String] {
        var out: [String] = []
        if report.clockLooksWrong {
            return ["  " + (report.dryRun ? "Nothing would be removed. " : "Nothing removed. ") + ClockCheck.message]
        }
        let titles = Dictionary(uniqueKeysWithValues: SystemSweep.places(includeLogStore: true).map { ($0.id, $0.title) })
        for p in report.places {
            let head = "  \(titles[p.id] ?? p.id.rawValue) (\(p.path)): "
            if p.missing { out.append(head + "not on this Mac."); continue }
            if p.refused { out.append(head + "not looked at (a link, or not a system folder)."); continue }
            var parts = ["\(report.dryRun ? "" : "removed ")\(count(p.files, "file")), \(LogBytes.human(p.bytes))"]
            if p.kept > 0 { parts.append("\(p.kept) not stale yet") }
            if p.protected > 0 {
                let reasons = Dictionary(uniqueKeysWithValues: p.protectedReasons.compactMap { k, v in
                    ProtectionReason(rawValue: k).map { ($0, v) } })
                parts.append(ProtectionReason.summary(reasons).isEmpty ? "\(p.protected) protected by macOS" : ProtectionReason.summary(reasons))
            }
            if p.denied > 0 { parts.append("\(p.denied) without permission") }
            if p.skipped > 0 { parts.append("\(p.skipped) links or special files skipped") }
            if p.failed > 0 { parts.append("\(p.failed) could not be removed") }
            if p.budgetRanOut { parts.append("time limit reached") }
            out.append(head + parts.joined(separator: "; ") + ".")
        }
        return out
    }

    static let systemNeedsHelperLine = "System folders: need the root helper. Enable it in Settings › Permissions to include them."

    // MARK: Preview, estimate, run

    func previewSystemLeftovers(settings: Settings, onOutput: @escaping @Sendable (String) -> Void) async -> PreviewResult {
        let days = settings.systemLeftoversStaleDays
        onOutput("==> System leftovers: items neither changed nor created in the last \(Self.dayWord(days)) (list only)")
        var total: Int64 = 0
        if let sweep = userTempSweep(settings, budget: Self.leftoversBudget.preview) {
            let scan = sweep.scan()
            for line in Self.userLines(scan, removal: nil, preview: true) { onOutput(line) }
            if !scan.inUseUnknown { total += scan.bytes }
        } else {
            onOutput("Your temporary folder: could not be found.")
        }
        switch await root.status() {
        case .notRegistered, .requiresApproval:
            onOutput(Self.systemNeedsHelperLine)
        case .unreachable:
            onOutput("System folders: not listed. The root helper is not responding.")
        case .enabled:
            onOutput("System folders (root helper, list only)\(settings.systemLeftoversIncludeLogStore ? ", log archives included" : ""):")
            switch await root.cleanSystemLeftovers(staleDays: days, includeLogStore: settings.systemLeftoversIncludeLogStore, dryRun: true) {
            case .failure(let error):
                onOutput("  " + error.message)
            case .success(let r):
                if r.exitCode == 0, let report = SystemSweepReport.decode(r.output) {
                    for line in Self.systemLines(report) { onOutput(line) }
                    total += report.bytes
                } else {
                    onOutput("  The root helper did not list them (\(r.output.split(separator: "\n").first.map(String.init) ?? "exit code \(r.exitCode)")).")
                }
            }
        }
        onOutput("Would free: about \(LogBytes.human(total)) (\(total / 1024) KB)")
        return PreviewResult(cleaner: .systemLeftovers, outcome: .success, bytes: total)
    }

    func estimateSystemLeftovers(settings: Settings) async -> Int64? {
        var total: Int64? = nil
        if let sweep = userTempSweep(settings, budget: Self.leftoversBudget.estimate) {
            let scan = sweep.scan()
            if !scan.inUseUnknown { total = scan.bytes }
        }
        if await root.status() == .enabled,
           case .success(let r) = await root.cleanSystemLeftovers(staleDays: settings.systemLeftoversStaleDays,
                                                                  includeLogStore: settings.systemLeftoversIncludeLogStore, dryRun: true),
           r.exitCode == 0 {
            total = (total ?? 0) + r.bytes
        }
        return total
    }

    func runSystemLeftovers(settings: Settings, onOutput: @escaping @Sendable (String) -> Void) async -> CleanerOutcome {
        let days = settings.systemLeftoversStaleDays
        onOutput("==> System leftovers: removing items neither changed nor created in the last \(Self.dayWord(days))")
        var problems: [String] = []
        if let sweep = userTempSweep(settings, budget: Self.leftoversBudget.run) {
            let scan = sweep.scan()
            let removal = sweep.remove(scan)
            for line in Self.userLines(scan, removal: removal, preview: false) { onOutput(line) }
            let failed = removal.failed.values.reduce(0, +)
            if failed > 0 { problems.append("\(Self.count(failed, "item")) in your temporary folder could not be removed") }
        } else {
            onOutput("Your temporary folder: could not be found.")
        }
        switch await root.status() {
        case .notRegistered, .requiresApproval:
            onOutput(Self.systemNeedsHelperLine)
        case .unreachable:
            onOutput("System folders skipped: the root helper is not responding.")
            problems.append("root daemon unreachable")
        case .enabled:
            onOutput("System folders (root helper)\(settings.systemLeftoversIncludeLogStore ? ", log archives included" : ""):")
            switch await root.cleanSystemLeftovers(staleDays: days, includeLogStore: settings.systemLeftoversIncludeLogStore, dryRun: false) {
            case .failure(let error):
                onOutput("  " + error.message)
                problems.append(error == .timedOut ? "timed out" : "root daemon error")
            case .success(let r):
                if r.exitCode == 0, let report = SystemSweepReport.decode(r.output) {
                    for line in Self.systemLines(report) { onOutput(line) }
                    let failed = report.places.reduce(0) { $0 + $1.failed }
                    if failed > 0 { problems.append("\(Self.count(failed, "system file")) could not be removed") }
                } else {
                    onOutput("  " + (r.output.split(separator: "\n").first.map(String.init) ?? "exit code \(r.exitCode)"))
                    problems.append("system folders: exit code \(r.exitCode)")
                }
            }
        }
        return problems.isEmpty ? .success : .failed(problems.joined(separator: "; "))
    }

    /// The read-only "Script…" text.
    static func systemLeftoversScript(_ settings: Settings) -> CleanerScript {
        let days = settings.systemLeftoversStaleDays
        var lines = [
            "System leftovers is built into CleanMyMini. An item is stale only when the time it was",
            "last changed, the time it was created and the time its status last changed are all more",
            "than \(dayWord(days)) ago (never the time it was last opened; a fresh copy or unpacked archive",
            "with old dates is not stale). A folder goes as a whole only when everything inside it is",
            "stale, checked again right before the first item goes.",
            "Links are never followed, other disks are never entered, and each place has a time limit.",
            "",
            "As you, in the app:",
            "  - <your temporary folder>/TemporaryItems/NSIRD_* folders (Finder's temporary copies)",
            "  - other items directly in your temporary folder, except: links, sockets and other",
            "    special files, lock files (*.lock, *.lck, *.pid), SQLite databases and their -wal,",
            "    -shm and -journal files, folders with a socket inside, names starting with com.apple.,",
            "    anything named after a running app or process, and CleanMyMini's own folders",
            "  - /private/var/tmp/com.apple.CoreSimulator.SimDevice.<id> folders of simulators that",
            "    Xcode's simctl no longer lists (skipped when simctl is not available)",
            "  Nothing that any process has open (one lsof pass). If that check fails, nothing here",
            "  is removed.",
            "",
            "By the root helper (it takes only the age, the log archive switch and dry run; the",
            "folders are built into it). Only regular files, never folders:",
            "  - /Library/Logs/DiagnosticReports: crash and hang reports",
            "  - /Library/Logs: *.log, *.log.<n> and compressed rotations (*.log.gz, *.<n>.gz, *.<n>.bz2)",
            "  - /private/var/log: the same and *.asl, *.asl.gz",
            "    (in both: never install.log, wtmp, utmpx, lastlog)",
            "  - /Library/Caches: *.cache, *.tmp, *.log",
            "  - /private/var/db/reportmemoryexception/MemoryLimitViolations (older than 30 days at least)",
            "  - /cores: core.* dumps",
            "  Never databases (*.sqlite, *.db and their side files), property lists, logd's files, or a",
            "  file with other hard links.",
        ]
        if settings.systemLeftoversIncludeLogStore {
            lines += ["  - /private/var/db/diagnostics Special, Signpost and HighVolume: *.tracev3 archives",
                      "    (never Persist, timesync or uuidtext)"]
        } else {
            lines += ["  The system log archives are kept (their option is off)."]
        }
        lines += ["", "Files macOS protects are left alone and counted, never treated as an error.",
                  "The preview lists each place with counts and sizes; names only from your temporary folder."]
        return CleanerScript(cleaner: .systemLeftovers,
                             summary: "Built in. Removes items stale for more than \(dayWord(days)) from your temporary folder (as you) and from fixed system folders (root helper).",
                             command: "built in + root helper: cleanSystemLeftovers (\(dayWord(days))\(settings.systemLeftoversIncludeLogStore ? ", log archives" : ""))",
                             fileName: nil, text: lines.joined(separator: "\n") + "\n")
    }
}
