import Foundation
import CleanCore

/// Which popover layout a phase uses.
public enum PopoverMode: Equatable, Sendable {
    case monitoring, asking, cleaning

    public static func of(_ phase: Phase) -> PopoverMode {
        switch phase {
        case .asking: .asking
        case .cleaning: .cleaning
        case .monitoring, .cooldown, .snoozed: .monitoring
        }
    }
}

/// What the right-hand side of a cleaner row shows.
public struct RowTrailing: Equatable, Sendable {
    public enum Style: Equatable, Sendable { case plain, secondary, success, running, warning, failure }
    public var text: String
    public var style: Style
    public init(_ text: String, _ style: Style) { self.text = text; self.style = style }
}

/// Pure text building for the interface and notifications. Everything here is unit tested.
public enum Texts {

    // MARK: Names

    /// Short name used in buttons and sentences.
    public static func shortName(_ id: CleanerID) -> String {
        switch id {
        case .powerlog: "Power log"
        case .appleAI: "Apple AI"
        case .pnpm: "pnpm"
        case .orbstack: "OrbStack"
        }
    }

    /// "A", "A and B", "A, B and C" in CleanerID order.
    public static func list(_ ids: Set<CleanerID>) -> String {
        let names = CleanerID.allCases.filter(ids.contains).map(shortName)
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        default: return names.dropLast().joined(separator: ", ") + " and " + names.last!
        }
    }

    // MARK: Status line

    /// "OrbStack running · pnpm idle · Agents 2 sessions"; nil when there is no report yet.
    public static func statusLine(_ activity: ActivityReport?) -> String? {
        guard let a = activity else { return nil }
        var parts: [String] = []
        if a.orbStackRunning {
            parts.append(a.runningContainers > 0 ? "OrbStack running (\(a.runningContainers))" : "OrbStack running")
        } else {
            parts.append("OrbStack stopped")
        }
        parts.append(a.pnpmInstalls.isEmpty ? "pnpm idle" : "pnpm installing")
        let n = a.agentSessions.count
        parts.append("Agents \(n) session\(n == 1 ? "" : "s")")
        return parts.joined(separator: " · ")
    }

    // MARK: Rows

    /// The right-hand text of a cleaner row.
    /// - stepNumber/stepCount: position of a running step in the current run ("Step 3 of 4").
    public static func rowTrailing(status: StepStatus,
                                   estimate: Int64?,
                                   mode: PopoverMode,
                                   stepNumber: Int = 0,
                                   stepCount: Int = 0) -> RowTrailing {
        switch status {
        case .idle:
            if mode == .asking { return RowTrailing("ready", .secondary) }
            return RowTrailing(Format.estimate(estimate), .secondary)
        case .pending:
            return RowTrailing(mode == .asking ? "ready" : "next", .secondary)
        case .running:
            return RowTrailing(stepCount > 0 ? "Step \(stepNumber) of \(stepCount)" : "Running", .running)
        case .done(let freed):
            return RowTrailing("freed \(Format.bytes(freed))", .success)
        case .failed(let reason):
            return RowTrailing(reason.isEmpty ? "failed" : "failed: \(short(reason))", .failure)
        case .skipped(let reason):
            return RowTrailing(reason.isEmpty ? "skipped" : "skipped: \(short(reason))", .secondary)
        case .held:
            return RowTrailing("in use", .warning)
        }
    }

    /// Position of `id` among the cleaners taking part in the current run (non-idle), 1-based,
    /// and the count of those cleaners.
    public static func stepPosition(of id: CleanerID, steps: [CleanerID: StepStatus]) -> (number: Int, count: Int) {
        let inRun = CleanerID.allCases.filter { (steps[$0] ?? .idle) != .idle }
        let number = (inRun.firstIndex(of: id) ?? -1) + 1
        return (number, inRun.count)
    }

    /// True when a previous run left results worth showing instead of estimates.
    public static func hasResults(_ steps: [CleanerID: StepStatus]) -> Bool {
        steps.values.contains { s in
            switch s {
            case .done, .failed, .skipped: true
            default: false
            }
        }
    }

    // MARK: Asking

    /// "Skip OrbStack", "Skip OrbStack and pnpm"; "Skip busy" when nothing is named.
    public static func skipLabel(_ busy: Set<CleanerID>) -> String {
        busy.isEmpty ? "Skip busy" : "Skip \(list(busy))"
    }

    /// "OrbStack is in use", "pnpm and OrbStack are in use".
    public static func bannerTitle(_ report: ActivityReport) -> String {
        let n = report.busy.count
        if n == 0 { return "Something is in use" }
        return "\(list(report.busy)) \(n == 1 ? "is" : "are") in use"
    }

    /// What cleaning a busy cleaner will do to the work in progress.
    public static func consequence(_ id: CleanerID) -> String {
        switch id {
        case .orbstack: "Cleaning quits OrbStack and deletes all its data."
        case .pnpm: "Cleaning deletes the package store; the running install may fail."
        case .appleAI: "Cleaning removes Apple AI caches and model bundles while they are in use."
        case .powerlog: "Cleaning resets the energy history while it is being written."
        }
    }

    /// One paragraph per busy cleaner: reason sentence plus consequence.
    public static func bannerLines(_ report: ActivityReport) -> [String] {
        CleanerID.allCases.filter(report.busy.contains).map { id in
            let reason = sentence(report.reasons[id] ?? "\(shortName(id)) is busy")
            return "\(reason) \(consequence(id))"
        }
    }

    /// "Asks again in 30 min if you choose Not now".
    public static func askAgainFooter(_ settings: Settings) -> String {
        "Asks again in \(minutes(settings.snoozeMinutes)) if you choose Not now"
    }

    // MARK: Footer

    public static func autoCleanFooter(_ settings: Settings) -> String {
        settings.autoCleanEnabled ? "Auto-clean under \(Format.gbSetting(settings.thresholdGB))" : "Auto-clean off"
    }

    public static func lastCleanFooter(_ history: [RunRecord], timeZone: TimeZone = .current) -> String {
        guard let last = history.first else { return "Never cleaned" }
        return "Last clean \(Format.day(last.date, timeZone: timeZone))"
    }

    /// Phase-specific footer line, nil for plain monitoring.
    public static func phaseFooter(_ phase: Phase, timeZone: TimeZone = .current) -> String? {
        switch phase {
        case .cooldown(let until): "Auto-clean paused until \(Format.time(until, timeZone: timeZone))"
        case .snoozed(let until): "Snoozed until \(Format.time(until, timeZone: timeZone))"
        default: nil
        }
    }

    // MARK: Root helper

    public enum RootNoticeAction: Equatable, Sendable { case register, openLoginItems }

    public struct RootNotice: Equatable, Sendable {
        public var text: String
        public var button: String
        public var action: RootNoticeAction
    }

    public static let loginItemsURL = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!

    /// nil when the helper is enabled.
    public static func rootNotice(_ status: RootDaemonStatus) -> RootNotice? {
        switch status {
        case .enabled:
            return nil
        case .requiresApproval:
            return RootNotice(text: "Root helper needs approval — Power log and AI model bundles are skipped. Approve in System Settings › Login Items",
                              button: "Open Login Items", action: .openLoginItems)
        case .notRegistered:
            return RootNotice(text: "Root helper not enabled — Power log and AI model bundles are skipped",
                              button: "Enable", action: .register)
        case .unreachable:
            return RootNotice(text: "Root helper not responding — Power log and AI model bundles are skipped",
                              button: "Enable", action: .register)
        }
    }

    public static func rootStatusName(_ status: RootDaemonStatus) -> String {
        switch status {
        case .enabled: "Enabled"
        case .requiresApproval: "Waiting for approval in System Settings › Login Items"
        case .notRegistered: "Not enabled"
        case .unreachable: "Registered but not responding"
        }
    }

    // MARK: Settings

    public static func orbModeTitle(_ mode: OrbMode) -> String {
        switch mode {
        case .fullReset: "Full reset — deletes volumes"
        case .prune: "Prune — keeps volumes"
        case .confirmFirst: "Full reset, always confirm"
        }
    }

    public static func orbModeExplanation(_ mode: OrbMode) -> String {
        switch mode {
        case .fullReset: "Deletes all containers, images, volumes and machines. Dev databases are lost."
        case .prune: "Removes images and build cache only. Volumes and machines are kept, so less space is freed."
        case .confirmFirst: "Full reset, but automatic cleans always ask before the OrbStack step."
        }
    }

    // MARK: History

    public static func triggerName(_ t: RunTrigger) -> String {
        t == .automatic ? "Automatic" : "Manual"
    }

    public static func freedBytes(_ record: RunRecord) -> Int64 {
        let diff = record.freeBytesAfter - record.freeBytesBefore
        if diff > 0 { return diff }
        return max(0, record.results.reduce(0) { $0 + $1.freedBytes })
    }

    /// "Power log: freed 1.9 GB", "OrbStack: skipped (in use)", "pnpm store: failed (exit 1)".
    public static func outcomeLine(_ r: CleanerResult) -> String {
        switch r.outcome {
        case .success: "\(r.cleaner.title): freed \(Format.bytes(r.freedBytes))"
        case .failed(let why): "\(r.cleaner.title): failed (\(why))"
        case .skipped(let why): "\(r.cleaner.title): skipped (\(why))"
        }
    }

    // MARK: Notifications

    public struct NotificationText: Equatable, Sendable {
        public var title: String
        public var body: String
    }

    public static func notificationText(_ n: AppNotification, thresholdGB: Double = Settings().thresholdGB) -> NotificationText {
        switch n {
        case .question(let report, let free):
            let reasons = CleanerID.allCases.filter(report.busy.contains).map { id in
                sentence(report.reasons[id] ?? "\(shortName(id)) is busy")
            }
            var body = reasons.joined(separator: " ")
            if !body.isEmpty { body += " " }
            body += "Clean everything, skip \(report.busy.isEmpty ? "the busy ones" : list(report.busy)), or ask again later?"
            return NotificationText(title: "Disk almost full — \(Format.bytes(free)) free", body: body)
        case .cleaningStarted(let trigger):
            return NotificationText(
                title: "Cleaning disk",
                body: trigger == .automatic
                    ? "Free space fell under \(Format.gbSetting(thresholdGB)). Running the cleaners one by one."
                    : "Running the cleaners one by one.")
        case .cleaningFinished(let record):
            return NotificationText(
                title: "Cleaning finished",
                body: "Freed \(Format.bytes(freedBytes(record))). \(Format.bytes(record.freeBytesAfter)) free now.")
        case .stillLow(let free):
            return NotificationText(
                title: "Disk still almost full",
                body: "Only \(Format.bytes(free)) free after cleaning, still under the \(Format.gbSetting(thresholdGB)) threshold. Something else is using the space.")
        }
    }

    // MARK: Helpers

    static func minutes(_ m: Double) -> String {
        let v = Int(m.rounded())
        if v >= 60 && v % 60 == 0 { let h = v / 60; return "\(h) hour\(h == 1 ? "" : "s")" }
        return "\(v) min"
    }

    /// Capitalise the first letter and make sure the text ends with a full stop.
    static func sentence(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = t.first else { return t }
        t = first.uppercased() + t.dropFirst()
        if let last = t.last, !".!?".contains(last) { t += "." }
        return t
    }

    /// Keeps row reasons short enough for the right-hand column (the full reason is in History).
    static func short(_ s: String, max: Int = 18) -> String {
        guard s.count > max else { return s }
        var cut = String(s.prefix(max - 1))
        if let space = cut.lastIndex(of: " "), cut.distance(from: cut.startIndex, to: space) >= max / 2 {
            cut = String(cut[..<space])   // break at a word when that keeps at least half
        }
        return cut.trimmingCharacters(in: .whitespaces) + "…"
    }
}

/// Settings limits. The interface clamps every change through `validated` before sending it.
public enum SettingsRules {
    public static let thresholdRange: ClosedRange<Double> = 1...100
    public static let warnRange: ClosedRange<Double> = 2...200
    public static let cooldownRange: ClosedRange<Double> = 0...48
    public static let snoozeRange: ClosedRange<Double> = 5...240
    public static let targetRange: ClosedRange<Double> = 2...200

    public static func isValid(_ s: Settings) -> Bool {
        thresholdRange.contains(s.thresholdGB) && warnRange.contains(s.warnGB) && s.thresholdGB < s.warnGB
            && cooldownRange.contains(s.cooldownHours) && snoozeRange.contains(s.snoozeMinutes)
            && (s.stopAtTargetGB.map { targetRange.contains($0) && $0 > s.thresholdGB } ?? true)
    }

    /// Clamps every field into range and keeps threshold < warn (warn is pushed up when needed,
    /// and stopAtTarget above the threshold).
    public static func validated(_ input: Settings) -> Settings {
        var s = input
        s.thresholdGB = clamp(s.thresholdGB, thresholdRange)
        s.warnGB = clamp(s.warnGB, warnRange)
        if s.warnGB <= s.thresholdGB { s.warnGB = min(warnRange.upperBound, s.thresholdGB + 1) }
        s.cooldownHours = clamp(s.cooldownHours, cooldownRange)
        s.snoozeMinutes = clamp(s.snoozeMinutes, snoozeRange)
        if let t = s.stopAtTargetGB {
            var v = clamp(t, targetRange)
            if v <= s.thresholdGB { v = min(targetRange.upperBound, s.thresholdGB + 1) }
            s.stopAtTargetGB = v
        }
        return s
    }

    static func clamp(_ v: Double, _ r: ClosedRange<Double>) -> Double {
        v.isFinite ? min(r.upperBound, max(r.lowerBound, v)) : r.lowerBound
    }
}
