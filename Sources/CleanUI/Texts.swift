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
        id.descriptor?.shortName ?? id.rawValue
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
    /// - estimateIsLowerBound: the cleaner can free more than its estimate ("747 MB+").
    public static func rowTrailing(status: StepStatus,
                                   estimate: Int64?,
                                   mode: PopoverMode,
                                   stepNumber: Int = 0,
                                   stepCount: Int = 0,
                                   estimateIsLowerBound: Bool = false) -> RowTrailing {
        switch status {
        case .idle:
            if mode == .asking { return RowTrailing("ready", .secondary) }
            if estimateIsLowerBound, let estimate, estimate > 0 {
                return RowTrailing(Format.bytes(estimate) + "+", .secondary)
            }
            return RowTrailing(Format.estimate(estimate), .secondary)
        case .pending:
            return RowTrailing(mode == .asking ? "ready" : "next", .secondary)
        case .running:
            return RowTrailing(stepCount > 0 ? "Step \(stepNumber) of \(stepCount)" : "Running", .running)
        case .done(let freed):
            return RowTrailing("freed \(Format.bytes(freed))", .success)
        case .failed:
            return RowTrailing("Failed", .failure)       // the reason is in the tooltip and the log
        case .skipped(let why):
            if why == moleHandlesThis { return RowTrailing(moleHandlesThis, .secondary) }
            // A minimum: "under 200 MB" says why at a glance (the tooltip has the sentence).
            if why.hasPrefix("would free less than ") { return RowTrailing("under " + why.dropFirst("would free less than ".count), .secondary) }
            return RowTrailing("Skipped", .secondary)
        case .held:
            return RowTrailing("in use", .warning)
        }
    }

    /// Mole's preview is a lower bound: it does not count what it frees through npm, pnpm, pip and Docker.
    public static func estimateIsLowerBound(_ id: CleanerID) -> Bool { id.descriptor?.estimateIsLowerBound ?? false }

    public static let moleEstimateHelp =
        "Mole's preview does not count the npm, pnpm, pip and Docker caches it also clears, so a clean usually frees more."

    /// Cleaners the popover and the log window show: the ones that can run on this Mac.
    public static func visibleCleaners(_ unavailable: [CleanerID: String]) -> [CleanerID] {
        CleanerID.allCases.filter { unavailable[$0] == nil }
    }

    /// Tooltip of a row's right-hand text: the full reason of a failure or skip, nil otherwise.
    public static func rowHelp(_ status: StepStatus) -> String? {
        switch status {
        case .failed(let reason): reason.isEmpty ? "Failed" : "Failed: \(reason)"
        case .skipped(let reason): reason.isEmpty ? "Skipped" : "Skipped: \(reason)"
        default: nil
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

    /// "Skip OrbStack", "Skip pnpm and OrbStack"; "Skip the 3 busy" when three or more would not
    /// fit next to "Clean everything"; "Skip busy" when nothing is named.
    public static func skipLabel(_ busy: Set<CleanerID>) -> String {
        if busy.isEmpty { return "Skip busy" }
        if busy.count >= 3 { return "Skip the \(busy.count) busy" }
        // Long names (your own cleaners) would be cut off in the button (0.9).
        let named = "Skip \(list(busy))"
        return named.count > 26 ? "Skip the \(busy.count) busy" : named
    }

    /// "OrbStack is in use", "pnpm and OrbStack are in use"; a scheduled clean's question:
    /// "Scheduled clean: OrbStack is in use".
    public static func bannerTitle(_ report: ActivityReport, scheduled: Bool = false) -> String {
        let n = report.busy.count
        let what = n == 0 ? "Something is in use" : "\(list(report.busy)) \(n == 1 ? "is" : "are") in use"
        return scheduled ? "Scheduled clean: " + (n == 0 ? "something is in use" : what) : what
    }

    /// What cleaning a busy cleaner will do to the work in progress.
    public static func consequence(_ id: CleanerID, orbMode: OrbMode = Settings().orbMode) -> String {
        switch id {
        case .orbstack:
            orbMode == .prune
                ? "Cleaning removes unused images, stopped containers and the build cache; running containers and volumes are kept."
                : "Cleaning quits OrbStack and deletes all its data, volumes included."
        case .pnpm: "Cleaning deletes the package store; the running install may fail."
        case .appleAI: "Cleaning removes Apple AI caches and model bundles while they are in use."
        case .powerlog: "Cleaning resets the energy history while it is being written."
        case .mole: "Cleaning deletes developer caches (derived data, SwiftPM, npm) the build may be using."
        case .xcode: "Cleaning removes derived data the build is writing to; the build may fail."
        case .homebrew: "Cleaning while brew installs or upgrades can remove files it still needs."
        case .docker: "Cleaning removes unused images and the build cache; running containers and volumes are kept."
        default: "Cleaning may disturb the work in progress."
        }
    }

    /// One paragraph per busy cleaner: reason sentence plus consequence.
    public static func bannerLines(_ report: ActivityReport, orbMode: OrbMode = Settings().orbMode) -> [String] {
        CleanerID.allCases.filter(report.busy.contains).map { id in
            let reason = sentence(report.reasons[id] ?? "\(shortName(id)) is busy")
            return "\(reason) \(consequence(id, orbMode: orbMode))"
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
        case .fullReset: "Quits OrbStack and deletes all containers, images, volumes and Linux machines. Dev databases are lost."
        case .prune: "Removes unused images, stopped containers and the build cache. Volumes and Linux machines are kept, so dev databases survive."
        case .confirmFirst: "A full reset, but automatic cleans always ask before the OrbStack step. Volumes are deleted when you agree."
        }
    }

    // MARK: Mole

    public static let moleTrashToggle = "Leave the Trash alone"
    public static let moleTrashExplanation =
        "Mole empties the Trash when it cleans. While this is on, CleanMyMini adds the Trash to Mole's whitelist for its own runs only."
    public static let moleTrashOffWarning =
        "Mole will empty the Trash (~/.Trash) every time CleanMyMini runs it."
    public static let moleNotInstalledCaption = "Not installed — brew install mole"

    /// What a cleaner row shows instead of its switch when the cleaner cannot run here:
    /// "Not installed" for a missing tool ("pnpm is not installed"), else the reason itself.
    public static func unavailableLabel(_ reason: String) -> String {
        reason.hasSuffix(" is not installed") ? "Not installed" : reason
    }

    /// "Mole 1.78.0 · /opt/homebrew/bin/mo", or the install hint when Mole is missing.
    public static func moleCaption(description: String?, unavailable: String?) -> String {
        if unavailable != nil { return moleNotInstalledCaption }
        return description ?? "Installed"
    }

    /// "freed 1.4 GB · Mole reports 1.2 GB". The tool's figure is left out when it is unknown or
    /// reads the same as the app's own measurement.
    public static func freedWithToolReport(_ cleaner: CleanerID, freed: Int64, reported: Int64?) -> String {
        let own = "freed \(Format.bytes(freed))"
        guard let reported, Format.bytes(reported) != Format.bytes(freed) else { return own }
        return "\(own) · \(shortName(cleaner)) reports \(Format.bytes(reported))"
    }

    // MARK: One owner per pile

    public static let moleHandlesThis = "Mole handles this"

    /// "derived data and simulator caches".
    static func pileNames(_ piles: [CleanerPile]) -> String {
        let names = piles.map { $0.title.prefix(1).lowercased() + $0.title.dropFirst() }
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        default: return names.dropLast().joined(separator: ", ") + " and " + names.last!
        }
    }

    /// The helper line of a cleaner's Settings row: root, OrbStack mode, what Mole takes.
    @MainActor
    public static func cleanerSettingNotes(_ id: CleanerID, state: AppState) -> String {
        var notes: [String] = []
        if id.needsRoot { notes.append("needs root helper") }
        if state.unavailable[id] == nil {
            if id == .orbstack {
                notes.append(state.settings.orbMode == .prune ? "keeps volumes" : "full reset, deletes volumes")
            }
            if id == .docker { notes.append("only while Docker Desktop runs") }
            if id == .trash { notes.append("off by default") }
            let toMole = state.pilesLeftToMole(id)
            if state.entirelyLeftToMole(id) {
                notes.append(moleHandlesThis)
            } else if !toMole.isEmpty {
                notes.append("Mole handles " + pileNames(toMole))
            }
        }
        return notes.joined(separator: " · ")
    }

    /// Footer of Settings › Developer Tools.
    @MainActor
    public static func developerToolsFooter(_ state: AppState) -> String {
        let moleOn = state.unavailable[.mole] == nil && state.settings.enabledCleaners.contains(.mole)
        return moleOn
            ? "Each uses the tool’s own commands, as you. Mole is on: what it already removes is left to it, so nothing is cleaned twice."
            : "Each uses the tool’s own commands and runs as you. Archives and Docker volumes are never touched."
    }

    /// New cleaners an update left off, that can run here and are still off.
    @MainActor
    public static func newCleanersToMention(_ state: AppState) -> [CleanerID] {
        CleanerID.allCases.filter {
            state.settings.newCleanersNotice.contains($0) && state.unavailable[$0] == nil
                && !state.settings.enabledCleaners.contains($0)
        }
    }

    /// "New: Xcode, Homebrew and Trash cleaners. They are off until you turn them on."
    public static func newCleanersNote(_ ids: [CleanerID]) -> String {
        let names = ids.map(shortName)
        let list = names.count == 1 ? names[0] : names.dropLast().joined(separator: ", ") + " and " + names.last!
        let noun = ids.count == 1 ? "cleaner" : "cleaners"
        return "New: \(list) \(noun). \(ids.count == 1 ? "It is" : "They are") off until you turn \(ids.count == 1 ? "it" : "them") on."
    }

    /// The second line of a cleaner in the welcome: short, so two columns fit.
    @MainActor
    public static func welcomeCleanerDetail(_ id: CleanerID, state: AppState) -> String {
        if state.entirelyLeftToMole(id) { return moleHandlesThis }
        switch id {
        case .powerlog: return "Energy history"
        case .appleAI: return "Siri and model caches"
        case .xcode: return "Derived data, simulators"
        case .homebrew: return "Old versions, downloads"
        case .pnpm: return "Package store"
        case .orbstack: return state.settings.orbMode == .prune ? "Unused images" : "Full reset"
        case .docker: return "Unused images, build cache"
        case .trash: return "Older than \(state.settings.trashMinAgeDays) days, opt-in"
        case .systemLeftovers: return "Stale temp files, logs, reports"
        case .mole: return "App and browser caches"
        default: return id.subtitle
        }
    }

    /// "Not on this Mac: Docker Desktop and Mole." under the welcome's cleaners; nil when all can run.
    @MainActor
    public static func welcomeNotInstalled(_ state: AppState) -> String? {
        let missing = CleanerID.allCases.filter { state.unavailable[$0] != nil }.map(\.title)
        guard !missing.isEmpty else { return nil }
        let list = missing.count == 1 ? missing[0] : missing.dropLast().joined(separator: ", ") + " and " + missing.last!
        return "Not on this Mac, so left out: \(list)."
    }

    // MARK: History

    /// What started a clean: "Manual", "Low space", "Scheduled", "Command line", "Shortcut".
    public static func triggerName(_ t: RunTrigger) -> String {
        switch t {
        case .manual: "Manual"
        case .automatic: "Low space"
        case .scheduled: "Scheduled"
        case .commandLine: "Command line"
        case .shortcut: "Shortcut"
        }
    }

    public static func freedBytes(_ record: RunRecord) -> Int64 { record.freedBytes }

    /// "Power log: freed 1.9 GB", "OrbStack: skipped (in use)", "pnpm store: failed (exit 1)".
    public static func outcomeLine(_ r: CleanerResult) -> String {
        switch r.outcome {
        // `title`: the name a custom cleaner had when it ran, also after it was renamed or deleted.
        case .success: "\(r.title): \(freedWithToolReport(r.cleaner, freed: r.freedBytes, reported: r.toolReportedBytes))"
        case .failed(let why): "\(r.title): failed (\(why))"
        case .skipped(let why): "\(r.title): skipped (\(why))"
        }
    }

    // MARK: Notifications

    public struct NotificationText: Equatable, Sendable {
        public var title: String
        public var body: String
    }

    public static func notificationText(_ n: AppNotification, thresholdGB: Double = Settings().thresholdGB) -> NotificationText {
        switch n {
        case .question(let report, let free, let scheduled):
            let reasons = CleanerID.allCases.filter(report.busy.contains).map { id in
                sentence(report.reasons[id] ?? "\(shortName(id)) is busy")
            }
            var body = reasons.joined(separator: " ")
            if !body.isEmpty { body += " " }
            body += "Clean everything, skip \(report.busy.isEmpty ? "the busy ones" : list(report.busy)), or ask again later?"
            return NotificationText(title: scheduled ? "Scheduled clean — something is in use" : "Disk almost full — \(Format.bytes(free)) free",
                                    body: body)
        case .cleaningStarted(let trigger):
            let body: String = switch trigger {
            case .automatic: "Free space fell under \(Format.gbSetting(thresholdGB)). Running the cleaners one by one."
            case .scheduled: "Scheduled clean. Running the cleaners one by one."
            case .manual: "Running the cleaners one by one."
            case .commandLine: "Started from the command line. Running the cleaners one by one."
            case .shortcut: "Started by a shortcut. Running the cleaners one by one."
            }
            return NotificationText(title: "Cleaning disk", body: body)
        case .cleaningFinished(let record):
            return NotificationText(
                title: "Cleaning finished",
                body: "Freed \(Format.bytes(freedBytes(record))). \(Format.bytes(record.freeBytesAfter)) free now.")
        case .stillLow(let free):
            return NotificationText(
                title: "Disk still almost full",
                body: "Only \(Format.bytes(free)) free after cleaning, still under the \(Format.gbSetting(thresholdGB)) threshold. Something else is using the space.")
        case .previewFirst(let free):
            return NotificationText(
                title: "Disk almost full — \(Format.bytes(free)) free",
                body: "CleanMyMini has not cleaned this Mac yet. Open it to preview what would be removed; automatic cleaning starts after that.")
        case .updateAvailable(let version):
            return NotificationText(title: "CleanMyMini \(UpdateTexts.short(version)) is available",
                                    body: "Open CleanMyMini to see what is new and update.")
        }
    }

    // MARK: Helpers

    static func minutes(_ m: Double) -> String {
        let v = Int(m.rounded())
        if v >= 60 && v % 60 == 0 { let h = v / 60; return "\(h) hour\(h == 1 ? "" : "s")" }
        return "\(v) min"
    }

    /// Command names that are written in lower case even at the start of a sentence.
    static let lowercaseNames: Set<String> = [
        "pnpm", "npm", "yarn", "xcodebuild", "swift-build", "swift-frontend", "clang", "clang++", "cargo", "rustc",
        "next", "next-server", "vite", "turbo", "webpack", "uv", "pip", "docker",
    ]

    /// Capitalise the first letter (unless the text starts with a command name such as "pnpm")
    /// and make sure the text ends with a full stop.
    static func sentence(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = t.first else { return t }
        let firstWord = String(t.prefix { $0 != " " })
        // A process name ("qemu-system-aarch64 is running") keeps its spelling (0.9).
        let looksLikeCommand = firstWord == firstWord.lowercased()
            && firstWord.contains { $0 == "-" || $0 == "_" || $0 == "." || $0.isNumber }
        if !lowercaseNames.contains(firstWord) && !looksLikeCommand { t = first.uppercased() + t.dropFirst() }
        if let last = t.last, !".!?".contains(last) { t += "." }
        return t
    }
}

/// Settings limits. The interface clamps every change through `validated` before sending it.
public enum SettingsRules {
    public static let thresholdRange: ClosedRange<Double> = 1...100
    public static let warnRange: ClosedRange<Double> = 2...200
    public static let cooldownRange: ClosedRange<Double> = 0...48
    public static let snoozeRange: ClosedRange<Double> = 5...240
    public static let targetRange: ClosedRange<Double> = 2...200
    public static let trashAgeRange: ClosedRange<Double> = 7...365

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
        s.trashMinAgeDays = Int(clamp(Double(s.trashMinAgeDays), trashAgeRange))
        if let t = s.stopAtTargetGB {
            var v = clamp(t, targetRange)
            if v <= s.thresholdGB { v = min(targetRange.upperBound, s.thresholdGB + 1) }
            s.stopAtTargetGB = v
        }
        s.schedule = s.schedule.validated
        return s
    }

    static func clamp(_ v: Double, _ r: ClosedRange<Double>) -> Double {
        v.isFinite ? min(r.upperBound, max(r.lowerBound, v)) : r.lowerBound
    }
}

// MARK: - Permissions

/// Status glyph of a permission row.
public struct PermissionGlyph: Equatable, Sendable {
    public enum Tint: Equatable, Sendable { case green, orange, blue, secondary }
    public var symbol: String
    public var tint: Tint
    public init(_ symbol: String, _ tint: Tint) { self.symbol = symbol; self.tint = tint }
}

/// The one button a permission row offers, and what it does.
public enum PermissionButton: Equatable, Sendable {
    case fix(String)                 // calls PermissionActions.fix with this label

    public var label: String {
        switch self { case .fix(let l): l }
    }
}

extension Texts {
    // Pane names as this macOS version spells them (checked against the System Settings
    // localisation tables on macOS 27).
    static let loginItemsPane = "System Settings › General › Login Items & Extensions"
    static let backgroundSection = "Background App Activity"
    static let fullDiskPane = "System Settings › Privacy & Security › Full Disk Access"
    static let notificationsPane = "System Settings › Notifications › CleanMyMini"

    public static func permissionTitle(_ id: PermissionID) -> String {
        switch id {
        case .rootHelper: "Root helper"
        case .helperFullDisk: "Helper disk access"
        case .appFullDisk: "App disk access"
        case .notifications: "Notifications"
        case .launchAtLogin: "Launch at login"
        }
    }

    /// One sentence on why the app needs it.
    public static func permissionWhy(_ id: PermissionID) -> String {
        switch id {
        case .rootHelper:
            "Runs the parts of cleaners that need administrator rights. Nothing else can use it."
        case .helperFullDisk:
            "Lets the root helper read the power log, the AI model bundles and system logs, which macOS keeps private."
        case .appFullDisk:
            "Lets CleanMyMini clear the Apple Intelligence data in ~/Library/Biome and old items in the Trash, which macOS keeps private."
        case .notifications:
            "Used to ask before cleaning while a tool is busy."
        case .launchAtLogin:
            "Starts CleanMyMini when you log in, so free space is watched without opening it."
        }
    }

    public static func permissionGlyph(_ state: PermissionState) -> PermissionGlyph {
        switch state {
        case .granted, .notNeeded: PermissionGlyph("checkmark.circle.fill", .green)
        case .needsAction: PermissionGlyph("exclamationmark.circle.fill", .orange)
        case .waitingApproval: PermissionGlyph("clock", .blue)
        case .unknown: PermissionGlyph("questionmark.circle", .secondary)
        }
    }

    /// Short state word shown at the right of the row title.
    public static func permissionStateName(_ state: PermissionState) -> String {
        switch state {
        case .granted: "Allowed"
        case .needsAction: "Not set up"
        case .waitingApproval: "Waiting for approval"
        case .notNeeded: "Not needed"
        case .unknown: "Not checked"
        }
    }

    /// True when the row shows steps and a button.
    public static func permissionNeedsSteps(_ item: PermissionItem) -> Bool {
        item.state == .needsAction || item.state == .waitingApproval
    }

    /// The main button of a row; nil when there is nothing to do.
    public static func permissionButton(_ item: PermissionItem) -> PermissionButton? {
        switch (item.id, item.state) {
        case (.rootHelper, .needsAction): .fix("Enable")
        case (.rootHelper, .waitingApproval): .fix("Open Login Items")
        case (.helperFullDisk, .needsAction), (.appFullDisk, .needsAction): .fix("Open Full Disk Access")
        case (.notifications, .needsAction): .fix(item.detail == nil ? "Allow notifications" : "Open Notification Settings")
        case (.launchAtLogin, .needsAction): .fix("Turn on")
        case (.launchAtLogin, .waitingApproval): .fix("Open Login Items")
        default: nil
        }
    }

    /// Whether the row also offers "Show in Finder" (to drag the app into the Full Disk Access list).
    public static func permissionShowsRevealButton(_ item: PermissionItem) -> Bool {
        (item.id == .helperFullDisk || item.id == .appFullDisk) && item.state == .needsAction
    }

    /// Numbered steps (without the numbers) for a row that is not granted.
    public static func permissionSteps(_ item: PermissionItem) -> [String] {
        guard permissionNeedsSteps(item) else { return [] }
        let fullDisk = [
            "Click Open Full Disk Access.",
            "In \(fullDiskPane), turn on CleanMyMini. If it is not listed, click + and choose it, or drag it in from Finder (Show in Finder).",
            "Quit and reopen CleanMyMini if macOS asks.",
        ]
        switch (item.id, item.state) {
        case (.rootHelper, .needsAction):
            return ["Click Enable.",
                    "In \(loginItemsPane), turn on CleanMyMini under \(backgroundSection).",
                    "Enter your password if asked."]
        case (.rootHelper, _):
            return ["Click Open Login Items.",
                    "Turn on CleanMyMini under \(backgroundSection).",
                    "Enter your password if asked."]
        case (.helperFullDisk, _), (.appFullDisk, _):
            return fullDisk
        case (.notifications, _):
            if item.detail == nil {
                return ["Click Allow notifications.", "Choose Allow when macOS asks."]
            }
            return ["Click Open Notification Settings.", "In \(notificationsPane), turn on Allow notifications."]
        case (.launchAtLogin, .needsAction):
            return ["Click Turn on. If macOS asks, turn on CleanMyMini in \(loginItemsPane)."]
        case (.launchAtLogin, _):
            return ["Click Open Login Items and turn on CleanMyMini in \(loginItemsPane)."]
        }
    }

    /// Text for rows that are not outstanding: what was found, or what the check is waiting for.
    public static func permissionStatusNote(_ item: PermissionItem) -> String? {
        switch (item.id, item.state) {
        case (.helperFullDisk, .unknown): "Checked once the root helper is enabled."
        case (.notifications, .unknown): "Checked when CleanMyMini runs as an app."
        case (_, .unknown): "Not checked yet."
        case (.appFullDisk, .notNeeded): "Not needed while the Apple AI data cleaner is off."
        case (.launchAtLogin, .notNeeded): "Launch at login is off in Settings."
        case (_, .notNeeded): "Not needed."
        default: nil
        }
    }

    // MARK: Popover notice

    /// What an outstanding permission stops, in plain words. Order follows PermissionID.
    /// - appleAIOn / trashOn: which cleaners that need the app's Full Disk Access are on.
    static func permissionEffects(_ outstanding: Set<PermissionID>, appleAIOn: Bool = true,
                                  trashOn: Bool = false) -> (skipped: [String], other: [String]) {
        var skipped: [String] = []
        let rootMissing = outstanding.contains(.rootHelper) || outstanding.contains(.helperFullDisk)
        let fullDisk = outstanding.contains(.appFullDisk)
        if rootMissing && fullDisk && appleAIOn {
            skipped = ["Power log", "Apple AI data"]      // model bundles are part of Apple AI data
        } else if rootMissing {
            skipped = ["Power log", "AI model bundles"]
        } else if fullDisk && appleAIOn {
            skipped = ["Apple AI data"]
        }
        if fullDisk && trashOn { skipped.append("Trash") }
        var other: [String] = []
        if outstanding.contains(.notifications) { other.append("can't ask before cleaning") }
        if outstanding.contains(.launchAtLogin) { other.append("won't start at login") }
        return (skipped, other)
    }

    /// "2 permissions missing. Power log and AI model bundles are skipped." nil when nothing is outstanding.
    /// Kept short enough for two lines in the popover; the window has the full story.
    public static func permissionNotice(_ report: PermissionReport?, appleAIOn: Bool = true,
                                        trashOn: Bool = false) -> String? {
        guard let report, !report.outstanding.isEmpty else { return nil }
        let ids = Set(report.outstanding.map(\.id))
        let n = report.outstanding.count
        let head = "\(n) permission\(n == 1 ? "" : "s") missing."
        let effects = permissionEffects(ids, appleAIOn: appleAIOn, trashOn: trashOn)
        let tail: String
        if !effects.skipped.isEmpty {
            let names = effects.skipped
            let joined = names.count == 1 ? names[0] : names.dropLast().joined(separator: ", ") + " and " + names.last!
            tail = "\(joined) \(names.count == 1 ? "is" : "are") skipped."
        } else if effects.other.count == 2 {
            tail = "Can't ask before cleaning or start at login."
        } else {
            tail = sentence(effects.other.first ?? "")
        }
        return "\(head) \(tail)"
    }

    public static let permissionNoticeButton = "Set up…"

    // MARK: Window and settings

    public static func permissionsHeadline(_ report: PermissionReport?) -> String {
        guard let report else { return "Checking permissions…" }
        if report.isComplete { return "Everything is set up." }
        let n = report.outstanding.count
        return "\(n) permission\(n == 1 ? "" : "s") missing. Follow the steps below; this window updates as you go."
    }

    /// Header of the Settings › Permissions list (steps sit behind each row's info button; the list re-checks every 2 s).
    public static func permissionsPaneHeadline(_ report: PermissionReport?) -> String {
        guard let report else { return "Checking permissions…" }
        if report.isComplete { return "Everything is set up." }
        let n = report.outstanding.count
        return "\(n) permission\(n == 1 ? "" : "s") missing"
    }

    /// One line for the Settings window.
    public static func permissionSummary(_ report: PermissionReport?) -> String {
        guard let report else { return "Not checked yet" }
        if report.isComplete { return "All permissions granted" }
        let n = report.outstanding.count
        return "\(n) permission\(n == 1 ? "" : "s") missing"
    }

    /// "Checked just now", "Checked 3 min ago", "Checked at 14:05".
    public static func checkedFooter(_ checkedAt: Date?, now: Date = Date(), timeZone: TimeZone = .current) -> String {
        guard let checkedAt else { return "Not checked yet" }
        let s = max(0, now.timeIntervalSince(checkedAt))
        if s < 10 { return "Checked just now" }
        if s < 60 { return "Checked \(Int(s)) s ago" }
        if s < 3600 { return "Checked \(Int(s / 60)) min ago" }
        return "Checked at \(Format.time(checkedAt, timeZone: timeZone))"
    }

    // MARK: Popover footer

    public struct QuitControl: Equatable, Sendable {
        public var enabled: Bool
        public var help: String
    }

    /// Quit is disabled while a clean runs; no confirmation otherwise.
    public static func quitControl(_ phase: Phase) -> QuitControl {
        if case .cleaning = phase {
            return QuitControl(enabled: false, help: "Cleaning in progress. Quit is available when it finishes.")
        }
        return QuitControl(enabled: true, help: "Quit CleanMyMini")
    }

    public static let settingsHelp = "Settings"
    public static let quitLabel = "Quit CleanMyMini"

    /// The monitoring captions on one line, for the footer between the two icons.
    /// With a schedule: "Auto-clean under 5 GB · Next Sun 03:00" (the last clean is in the trend).
    public static func footerCaption(_ settings: Settings, history: [RunRecord], scheduleNext: Date? = nil,
                                     now: Date = Date(), timeZone: TimeZone = .current) -> String {
        if settings.schedule.isOn, let next = scheduleNext {
            return "\(autoCleanFooter(settings)) · Next \(scheduleWhen(next, now: now, timeZone: timeZone, short: true))"
        }
        return "\(autoCleanFooter(settings)) · \(lastCleanFooter(history, timeZone: timeZone))"
    }
}

// MARK: - Cleaning log window

/// Where one stage of a run stands, as the log window shows it.
public enum StageStatus: Equatable, Sendable {
    case noLog                   // the cleaner has never run
    case waiting                 // part of the running run, not started yet
    case running
    case done(freedBytes: Int64)
    case failed(String)
    case skipped(String)

    /// Status of a log that belongs to the run in view.
    public static func of(_ log: CleanerLog) -> StageStatus {
        switch log.outcome {
        case nil: log.isRunning ? .running : .failed("")
        case .success: .done(freedBytes: log.freedBytes)
        case .failed(let why): .failed(why)
        case .skipped(let why): .skipped(why)
        }
    }
}

extension Texts {
    public static let logWindowTitle = "Cleaning log"
    public static let logEmpty = "No log yet. Run this cleaner to see its output here."
    public static let logWaiting = "This step has not started yet. Its output appears here when it does."
    public static let jumpToLatest = "Jump to latest"
    public static let copyLog = "Copy"
    public static let copyLogHelp = "Copy the whole log of this step"
    public static let openLogHelp = "Open log window"
    public static let showLastLogHelp = "Show last log"
    public static let stagesHeading = "Stages"

    /// Text and colour under a stage's title in the left column.
    public static func stageLabel(_ status: StageStatus) -> RowTrailing {
        switch status {
        case .noLog: RowTrailing("No log yet", .secondary)
        case .waiting: RowTrailing("Waiting", .secondary)
        case .running: RowTrailing("Running", .running)
        case .done(let freed): RowTrailing("freed \(Format.bytes(freed))", .success)
        case .failed: RowTrailing("Failed", .failure)
        case .skipped(let why): RowTrailing(why == moleHandlesThis ? moleHandlesThis : "Skipped", .secondary)
        }
    }

    /// Status sentence in the right pane's header.
    public static func logStatusSentence(_ status: StageStatus) -> String {
        switch status {
        case .noLog: "Never run"
        case .waiting: "Waiting to start"
        case .running: "Running"
        case .done(let freed): "Finished, freed \(Format.bytes(freed))"
        case .failed: "Failed"
        case .skipped: "Skipped"
        }
    }

    /// The full failure or skip reason as a sentence; nil when there is none.
    public static func logReason(_ status: StageStatus) -> String? {
        switch status {
        case .failed(let why), .skipped(let why):
            let t = why.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : sentence(t)
        default: return nil
        }
    }

    /// "Started 27 Dec, 14:35:03 · 7.0 s · freed 2.1 GB", plus "· Mole reports 1.8 GB" when the tool's
    /// own figure differs. While running the duration counts up from `now`.
    public static func logMeta(_ log: CleanerLog, toolReportedBytes: Int64? = nil, now: Date = Date(),
                               timeZone: TimeZone = .current) -> String {
        let end = log.finishedAt ?? now
        var parts = ["Started \(Format.day(log.startedAt, timeZone: timeZone)), \(clock(log.startedAt, timeZone: timeZone))",
                     duration(end.timeIntervalSince(log.startedAt))]
        if log.outcome == .success {
            parts.append(freedWithToolReport(log.cleaner, freed: log.freedBytes, reported: toolReportedBytes))
        }
        return parts.joined(separator: " · ")
    }

    /// "Manual run · 27 Dec, 14:35", heading the stage list.
    public static func logRunCaption(_ log: CleanerLog, timeZone: TimeZone = .current) -> String {
        "\(triggerName(log.trigger)) run · \(Format.dayTime(log.startedAt, timeZone: timeZone))"
    }

    /// "0.4 s", "7.0 s", "1 min 5 s", "1 h 2 min".
    public static func duration(_ seconds: Double) -> String {
        let s = max(0, seconds.isFinite ? seconds : 0)
        if s < 60 { return String(format: "%.1f s", (s * 10 + 1e-6).rounded(.down) / 10) }   // 9.4 stays 9.4
        let total = Int(s)
        if total < 3600 { return "\(total / 60) min \(total % 60) s" }
        return "\(total / 3600) h \((total % 3600) / 60) min"
    }

    /// First line of a log that lost its oldest lines: "… 1,204 earlier lines not kept". nil when none were dropped.
    public static func droppedLinesLine(_ dropped: Int) -> String? {
        guard dropped > 0 else { return nil }
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US")
        f.numberStyle = .decimal
        let n = f.string(from: NSNumber(value: dropped)) ?? "\(dropped)"
        return "… \(n) earlier line\(dropped == 1 ? "" : "s") not kept"
    }

    /// Everything the Copy button puts on the clipboard.
    public static func logCopyText(_ log: CleanerLog) -> String {
        var lines = log.lines
        if let first = droppedLinesLine(log.droppedLines) { lines.insert(first, at: 0) }
        return lines.joined(separator: "\n") + "\n"
    }

    /// "14:35:03".
    static func clock(_ date: Date, timeZone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "HH:mm:ss"
        return f.string(from: date)
    }
}

// MARK: - About

extension Texts {
    public static let appName = "CleanMyMini"
    public static let companyName = "hetGE"
    public static let byline = "by hetGE"
    public static let copyright = "© 2026 hetGE. All rights reserved."
    public static let aboutDescription = "Keeps free space on your Mac in check by clearing caches and leftovers that build up over time."
    public static let acknowledgementsText =
        "The optional Mole step runs your own installed copy of Mole, an open-source tool licensed under GPL-3.0. Mole is not bundled with CleanMyMini."

    /// "Version 0.1.0 (1)" from the bundle's Info.plist; "Version unknown" without one (tests).
    public static func versionLine(_ info: [String: Any]?) -> String {
        let version = info?["CFBundleShortVersionString"] as? String
        let build = info?["CFBundleVersion"] as? String
        switch (version, build) {
        case let (v?, b?): return "Version \(v) (\(b))"
        case let (v?, nil): return "Version \(v)"
        default: return "Version unknown"
        }
    }
}

// MARK: - Preview

extension Texts {
    public static let previewButton = "Preview"
    public static let previewingButton = "Previewing…"
    public static let previewBanner = "Preview — nothing is deleted"
    public static let previewBannerDetail = "What a clean would remove on this Mac, step by step. Tools are not quit or stopped."
    public static let previewHelp = "List what a clean would remove, with sizes. Nothing is deleted."
    public static let previewEmpty = "No cleaner is turned on, so a clean would remove nothing."
    /// Popover notice on a fresh install.
    public static let firstPreviewNotice = "First, preview what a clean would remove. Automatic cleaning waits until you have."
    public static let firstPreviewNoticeManual = "Your first clean starts with a preview of what it would remove."

    public static func previewRowHelp(_ id: CleanerID) -> String { "Preview \(id.title): what it would remove" }

    /// "3.5 GB", "783 MB+", "up to 6.7 GB", "not measured".
    public static func previewAmount(_ r: PreviewResult) -> String {
        if r.leftToMole { return moleHandlesThis }
        guard let b = r.bytes else { return "not measured" }
        switch r.bound {
        case .about: return Format.bytes(b)
        case .atLeast: return Format.bytes(b) + "+"
        case .atMost: return "up to \(Format.bytes(b))"
        }
    }

    /// Under a stage's title in the preview's left column.
    public static func previewStageLabel(_ status: StageStatus, result: PreviewResult?) -> RowTrailing {
        switch status {
        case .noLog, .waiting: return RowTrailing("Waiting", .secondary)
        case .running: return RowTrailing("Previewing", .running)
        case .skipped: return RowTrailing("A clean would skip it", .secondary)
        case .failed: return RowTrailing("Preview failed", .failure)
        case .done:
            guard let r = result else { return RowTrailing("Done", .secondary) }
            if r.leftToMole { return RowTrailing(moleHandlesThis, .secondary) }
            return RowTrailing("would free \(previewAmount(r))", r.bytes == nil ? .secondary : .plain)
        }
    }

    /// Status sentence in the preview's right pane header.
    public static func previewStatusSentence(_ status: StageStatus, result: PreviewResult?) -> String {
        switch status {
        case .noLog, .waiting: return "Waiting to start"
        case .running: return "Previewing"
        case .skipped: return "A clean would skip it"
        case .failed: return "Preview failed"
        case .done:
            if result?.leftToMole == true { return "Mole removes all of it in the same clean" }
            guard let r = result, let b = r.bytes else { return "Could not measure what it would free" }
            switch r.bound {
            case .about: return "Would free about \(Format.bytes(b))"
            case .atLeast: return "Would free at least \(Format.bytes(b))"
            case .atMost: return "Would free up to \(Format.bytes(b))"
            }
        }
    }

    /// "Previewed 28 Dec, 10:40:00 · 2.0 s".
    public static func previewMeta(_ log: CleanerLog, now: Date = Date(), timeZone: TimeZone = .current) -> String {
        let end = log.finishedAt ?? now
        return "Previewed \(Format.day(log.startedAt, timeZone: timeZone)), \(clock(log.startedAt, timeZone: timeZone)) · \(duration(end.timeIntervalSince(log.startedAt)))"
    }

    /// The footer's total: "A clean would free about 10.2 GB", "… at least 10.2 GB", plus what is not counted.
    public static func previewTotal(_ p: PreviewRun) -> String {
        if p.cleaners.isEmpty { return previewEmpty }
        if p.isRunning {
            let done = p.results.count
            return "Previewing \(min(done + 1, p.cleaners.count)) of \(p.cleaners.count)…"
        }
        let total = Format.bytes(p.totalBytes)
        var line = p.totalIsLowerBound ? "A clean would free at least \(total)" : "A clean would free about \(total)"
        let missing = p.notCounted
        if !missing.isEmpty {
            line += " · \(list(Set(missing))) not counted"
        }
        return line
    }

    /// The footer's button: "Clean all now", "Clean OrbStack now".
    public static func previewCleanButton(_ scope: PreviewScope) -> String {
        switch scope {
        case .all: "Clean all now"
        case .single(let c): "Clean \(shortName(c)) now"
        }
    }

    /// Shown in the preview's footer while the app waits for an answer about busy tools.
    public static let previewAskingFooter = "Something is in use. Answer in the CleanMyMini panel."
    public static let previewAskingButton = "Show panel"

    // MARK: Show script

    public static let showScriptButton = "Script…"
    public static func showScriptHelp(_ id: CleanerID) -> String { "Show what \(id.title) runs (read-only)" }
    public static let scriptReadOnly = "Read-only"
    public static let scriptCommandHeading = "Command"
    public static let scriptCopyHelp = "Copy the whole text"
    public static func scriptTitle(_ id: CleanerID) -> String { "What \(id.title) runs" }
    public static func scriptTextHeading(_ s: CleanerScript) -> String { s.fileName ?? "How it runs" }
}

// MARK: - OrbStack mode wording

extension Texts {
    // MARK: Your cleaners

    public static let customEmptyHint =
        "Add one to empty a cache folder, like ~/.gradle/caches, or to run a command of your own. Recipes from others are shown in full before anything is added."
    public static let customFolderRulesSummary =
        "Empty a folder: only inside your home folder, two levels down or more. Never Desktop, Documents, Downloads or other personal folders, ~/Library itself (only its Caches, Logs and Developer folders), iCloud Drive, the Trash, key folders, git working trees or what another cleaner already handles. Checked again on the real path before every run; links are never followed."
    public static let customCommandRulesSummary =
        "Run a command: runs as you with zsh, never as root. It cannot be previewed and joins automatic cleaning once you have run it by hand."
    public static let commandWarning =
        "A command runs as you, with your permissions. CleanMyMini cannot check or preview what it removes. It joins automatic cleaning only after you have run it once by hand."
    /// A command of your own outside an automatic clean (it has not run by hand yet).
    public static let byHandOnly = "by hand only"
    public static let notRunByHandHelp =
        "Left out of automatic cleaning until you run it once from its row in the panel and it finishes without an error."
    public static let importedCommandNote =
        "Added switched off. It runs only when you turn it on, and joins automatic cleaning after you have run it once by hand."

    /// The second line of a custom cleaner in Settings: what it does, and its minimum.
    public static func customRowDetail(_ c: CustomCleaner, minimum: Int64?) -> String {
        var s = c.summary
        if let minimum { s += " · skipped under \(MinimumChoice.title(minimum))" }
        if !c.busyProcessNames.isEmpty { s += " · busy while \(c.busyProcessNames.joined(separator: ", ")) runs" }
        return s
    }

    /// "Off", "Xcode, Mole" (the cleaners with a minimum).
    public static func minimumsSummary(_ settings: Settings) -> String {
        let ids = CleanerID.allCases.filter { settings.minimum($0) != nil }
        switch ids.count {
        case 0: return "Off"
        case 1, 2: return ids.map { shortName($0) }.joined(separator: ", ")
        default: return "\(ids.count) cleaners"
        }
    }

    /// "1 day", "1 week", "1 month" (System leftovers' age).
    public static func staleAfterTitle(_ days: Int) -> String {
        switch days {
        case 1: "1 day"
        case 7: "1 week"
        case 30: "1 month"
        default: "\(days) days"
        }
    }

    /// Settings › Apple AI Data, when this Mac's System Integrity Protection guards the bundles.
    public static let appleAIBundlesProtectedNote =
        "macOS protects these on this Mac (System Integrity Protection); only your own history and caches are cleaned."

    /// The extra helper text of an option row: what the option does right now.
    @MainActor
    public static func optionNote(_ id: SettingID, state: AppState) -> String? {
        let s = state.settings
        switch id {
        case .xcodeKeepDerived:
            if state.pilesLeftToMole(.xcode).contains(where: { $0.id == "derived-data" }) { return "Mole handles derived data while Xcode is closed" }
            return nil
        case .brewPruneAge:
            if state.entirelyLeftToMole(.homebrew) { return moleHandlesThis }
            return s.brewPruneDays == 0 ? "Every cached download goes" : nil
        default:
            return nil
        }
    }

    public static let moleKeepExplanation =
        "Mole has no option that is safe to add to its command line, so these paths are added to its whitelist for each run, next to the Trash entry, and removed right after. A path here can only make Mole remove less."

    /// "None", "1 path", "3 paths".
    public static func moleKeepSummary(_ paths: [String]) -> String {
        let n = MoleKeepPaths.cleaned(paths).count
        return n == 0 ? "None" : "\(n) path\(n == 1 ? "" : "s")"
    }

    /// The order the Settings picker lists the modes in (gentlest first).
    public static let orbModesInMenu: [OrbMode] = [.prune, .fullReset, .confirmFirst]

    /// Popover row subtitle: what this OrbStack mode removes.
    public static func subtitle(_ id: CleanerID, settings: Settings) -> String {
        if let custom = settings.custom(id) {
            return custom.allowedInAutomaticCleaning ? custom.summary : "Not in automatic cleaning until run by hand · " + custom.summary
        }
        switch id {
        case .orbstack:
            return settings.orbMode == .prune ? "Unused images and build cache" : "Everything: images, volumes, machines"
        case .trash:
            return "Items trashed more than \(settings.trashMinAgeDays) days ago"
        default:
            return id.subtitle
        }
    }

    /// The row subtitle, with what Mole takes from this cleaner in the same clean.
    @MainActor
    public static func subtitle(_ id: CleanerID, state: AppState) -> String {
        let toMole = state.pilesLeftToMole(id)
        guard !toMole.isEmpty else { return subtitle(id, settings: state.settings) }
        if state.entirelyLeftToMole(id) { return moleHandlesThis }
        return subtitle(id, settings: state.settings) + " · Mole handles " + pileNames(toMole)
    }

    /// The popover's inline confirmation for a single OrbStack run.
    public static func orbConfirmQuestion(_ mode: OrbMode) -> String {
        mode == .prune ? "Remove unused OrbStack images?" : "Delete all OrbStack data?"
    }
    public static func orbConfirmButton(_ mode: OrbMode) -> String {
        mode == .prune ? "Remove" : "Delete"
    }
}
