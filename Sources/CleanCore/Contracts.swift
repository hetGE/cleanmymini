import Foundation

// MARK: - Identity

public enum AppIdentity {
    public static let bundleID = "com.hetge.CleanMyMini"
    public static let daemonLabel = "com.hetge.CleanMyMini.daemon"      // launchd label and Mach service name
    public static let daemonPlistName = "com.hetge.CleanMyMini.daemon.plist"
    public static let appSupportFolderName = "CleanMyMini"
}

// MARK: - Cleaners

/// The cleaners, in the order they always run (safest first). Mole, a third-party tool that
/// overlaps the pnpm and OrbStack steps, runs last.
public enum CleanerID: String, CaseIterable, Codable, Sendable, Identifiable {
    case powerlog, appleAI, pnpm, orbstack, mole
    public var id: String { rawValue }

    /// The cleaners that existed before `knownCleaners` was saved (used to migrate old settings).
    public static let original: Set<CleanerID> = [.powerlog, .appleAI, .pnpm, .orbstack]

    public var title: String {
        switch self {
        case .powerlog: "Power log"
        case .appleAI: "Apple AI data"
        case .pnpm: "pnpm store"
        case .orbstack: "OrbStack"
        case .mole: "Mole"
        }
    }
    public var subtitle: String {
        switch self {
        case .powerlog: "macOS energy history database"
        case .appleAI: "Siri and model caches, model bundles"
        case .pnpm: "Package store and caches"
        case .orbstack: "Docker images and build cache"
        case .mole: "App, browser and developer caches"
        }
    }
    /// True when part of the cleaner runs through the root daemon.
    public var needsRoot: Bool { self == .powerlog || self == .appleAI }
}

// MARK: - Settings

public enum OrbMode: String, Codable, Sendable, CaseIterable {
    case fullReset      // clean_orb.sh --yes: deletes everything, volumes included (the 0.1 default)
    case prune          // clean_orb.sh --prune --yes (default since 0.2): keeps volumes and machines
    case confirmFirst   // full reset, but an automatic clean always asks before this step

    /// What a settings blob without an `orbMode` key means: it was saved by a version whose
    /// default was the full reset, so it keeps that behaviour. New installs get `Settings().orbMode`.
    public static let legacyDefault: OrbMode = .fullReset

    /// True for the modes that delete volumes and machines.
    public var deletesVolumes: Bool { self != .prune }
}

public struct Settings: Codable, Equatable, Sendable {
    public var thresholdGB: Double = 5          // automatic clean triggers below this
    public var warnGB: Double = 10              // menu bar turns amber below this; polling speeds up
    public var cooldownHours: Double = 6        // minimum gap between automatic cleans
    public var snoozeMinutes: Double = 30       // after "Not now"
    public var enabledCleaners: Set<CleanerID> = Set(CleanerID.allCases)
    /// New installs keep volumes and machines; a full reset is opt-in. A stored blob without this
    /// key decodes as `OrbMode.legacyDefault` (see `init(from:)`).
    public var orbMode: OrbMode = .prune
    public var appleAIIncludeModelBundles: Bool = true
    public var stopAtTargetGB: Double? = nil    // nil = always run every enabled cleaner
    public var launchAtLogin: Bool = true
    public var autoCleanEnabled: Bool = true
    /// Mole empties the Trash unless told not to; the app protects it by default.
    public var moleLeaveTrash: Bool = true
    /// Cleaners this saved settings value has already seen. A cleaner added in a later version is
    /// not in it, so decoding turns it on once (and records it); turning it off afterwards sticks.
    public var knownCleaners: Set<CleanerID> = Set(CleanerID.allCases)
    /// The user has seen what a clean removes: a preview finished, a clean already ran (an install
    /// from before 0.2 with history), or they allowed automatic cleaning without a preview.
    /// Until then a manual clean shows the preview first and automatic cleaning waits.
    public var cleaningReviewed: Bool = false
    public init() {}

    enum CodingKeys: String, CodingKey {
        case thresholdGB, warnGB, cooldownHours, snoozeMinutes, enabledCleaners, orbMode,
             appleAIIncludeModelBundles, stopAtTargetGB, launchAtLogin, autoCleanEnabled,
             moleLeaveTrash, knownCleaners, cleaningReviewed
    }

    /// Every key is optional: a missing key keeps its default, so settings saved by an older
    /// version still load. Unknown cleaner names in the sets are dropped.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Settings()
        thresholdGB = try c.decodeIfPresent(Double.self, forKey: .thresholdGB) ?? d.thresholdGB
        warnGB = try c.decodeIfPresent(Double.self, forKey: .warnGB) ?? d.warnGB
        cooldownHours = try c.decodeIfPresent(Double.self, forKey: .cooldownHours) ?? d.cooldownHours
        snoozeMinutes = try c.decodeIfPresent(Double.self, forKey: .snoozeMinutes) ?? d.snoozeMinutes
        // Missing: saved when the full reset was the default, so it stays a full reset.
        orbMode = try c.decodeIfPresent(OrbMode.self, forKey: .orbMode) ?? OrbMode.legacyDefault
        appleAIIncludeModelBundles = try c.decodeIfPresent(Bool.self, forKey: .appleAIIncludeModelBundles) ?? d.appleAIIncludeModelBundles
        stopAtTargetGB = try c.decodeIfPresent(Double.self, forKey: .stopAtTargetGB)
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? d.launchAtLogin
        autoCleanEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoCleanEnabled) ?? d.autoCleanEnabled
        moleLeaveTrash = try c.decodeIfPresent(Bool.self, forKey: .moleLeaveTrash) ?? d.moleLeaveTrash
        cleaningReviewed = try c.decodeIfPresent(Bool.self, forKey: .cleaningReviewed) ?? d.cleaningReviewed
        let enabled = try Self.cleanerSet(c, .enabledCleaners) ?? d.enabledCleaners
        // Saved before `knownCleaners` existed: it knew the original four.
        let known = try Self.cleanerSet(c, .knownCleaners) ?? CleanerID.original
        enabledCleaners = enabled.union(Set(CleanerID.allCases).subtracting(known))
        knownCleaners = Set(CleanerID.allCases)
    }

    private static func cleanerSet(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) throws -> Set<CleanerID>? {
        guard let names = try c.decodeIfPresent([String].self, forKey: key) else { return nil }
        return Set(names.compactMap(CleanerID.init(rawValue:)))
    }
}

public protocol SettingsStoring: Sendable {
    func load() -> Settings
    func save(_ settings: Settings)
    /// Whether a settings value was ever saved (false on a fresh install, and for an older version's
    /// user who never changed a setting).
    var hasSavedSettings: Bool { get }
}

extension SettingsStoring {
    public var hasSavedSettings: Bool { true }
}

// MARK: - Disk

public struct DiskReading: Equatable, Sendable {
    public var freeBytes: Int64      // real free space as `df` reports it (not Finder's purgeable-inclusive figure)
    public var totalBytes: Int64
    public init(freeBytes: Int64, totalBytes: Int64) { self.freeBytes = freeBytes; self.totalBytes = totalBytes }
    public var freeGB: Double { Double(freeBytes) / 1_073_741_824 }
}

public protocol DiskSpaceReading: Sendable {
    func read() throws -> DiskReading
}

// MARK: - Activity

public struct ProcessSummary: Codable, Equatable, Sendable {
    public var pid: Int32
    public var command: String       // short, human readable, e.g. "pnpm install"
    public var startedBy: String?    // agent or app that is an ancestor, e.g. "Claude Code"; nil if unknown
    public init(pid: Int32, command: String, startedBy: String? = nil) { self.pid = pid; self.command = command; self.startedBy = startedBy }
}

/// What the probe saw. `busy` is the only field the coordinator decides on;
/// the rest is evidence shown to the user.
public struct ActivityReport: Codable, Equatable, Sendable {
    public var orbStackRunning: Bool = false
    public var runningContainers: Int = 0
    public var dockerCommands: [ProcessSummary] = []
    public var pnpmInstalls: [ProcessSummary] = []
    public var agentSessions: [String] = []            // names of agent processes found, e.g. ["Claude Code"]
    public var secondsSinceUserInput: Double? = nil
    /// Cleaners that must not run without the user's say-so.
    /// orbstack: containers running or a docker command in flight.
    /// pnpm: an install/add/update/dlx in flight.
    public var busy: Set<CleanerID> = []
    /// One short sentence per busy cleaner, written for the user,
    /// e.g. "3 containers are running, started by Claude Code".
    public var reasons: [CleanerID: String] = [:]
    public init() {}
    public var isActive: Bool { !busy.isEmpty }
}

public protocol ActivityProbing: Sendable {
    func probe() async -> ActivityReport
}

// MARK: - Running cleaners

public enum CleanerOutcome: Codable, Equatable, Sendable {
    case success
    case failed(String)      // short reason for the user
    case skipped(String)     // e.g. "in use", "disabled", "root daemon not installed"
}

public struct CleanerResult: Codable, Equatable, Sendable {
    public var cleaner: CleanerID
    public var outcome: CleanerOutcome
    public var freedBytes: Int64         // filled in by the coordinator from free-space readings
    public var seconds: Double
    /// What the tool itself said it removed (Mole's "Removed:" line). nil when it reports nothing.
    /// The free-space measurement in `freedBytes` stays the primary figure.
    public var toolReportedBytes: Int64?
    public init(cleaner: CleanerID, outcome: CleanerOutcome, freedBytes: Int64 = 0, seconds: Double = 0,
                toolReportedBytes: Int64? = nil) {
        self.cleaner = cleaner; self.outcome = outcome; self.freedBytes = freedBytes; self.seconds = seconds
        self.toolReportedBytes = toolReportedBytes
    }
}

public protocol CleanerRunning: Sendable {
    /// Bytes the cleaner would free, from a dry run. nil when unknown. Must never delete anything.
    func estimate(_ cleaner: CleanerID, settings: Settings) async -> Int64?
    /// Runs the cleaner to completion. `onOutput` receives output lines as they arrive (any thread).
    /// Must never throw; failures come back in the outcome. `freedBytes` may be left 0.
    func run(_ cleaner: CleanerID, settings: Settings, onOutput: @escaping @Sendable (String) -> Void) async -> CleanerResult
    /// Whether the root daemon is registered and reachable.
    func rootDaemonStatus() async -> RootDaemonStatus
    /// nil when the cleaner can run; otherwise a short reason, e.g. "Mole is not installed".
    /// Unavailable cleaners are never run or estimated. Must be cheap and never delete anything.
    func availability(_ cleaner: CleanerID) async -> String?
    /// The user-facing Preview: lists what a run of `cleaner` would remove, with sizes, through
    /// `onOutput`, and returns the figure. Read-only by construction: it must never delete, quit,
    /// start or stop anything, so it may run while the cleaner's tool is busy.
    func preview(_ cleaner: CleanerID, settings: Settings, onOutput: @escaping @Sendable (String) -> Void) async -> PreviewResult
}

extension CleanerRunning {
    public func availability(_ cleaner: CleanerID) async -> String? { nil }

    /// Fallback: the estimate, without a listing.
    public func preview(_ cleaner: CleanerID, settings: Settings, onOutput: @escaping @Sendable (String) -> Void) async -> PreviewResult {
        let start = Date()
        let bytes = await estimate(cleaner, settings: settings)
        return PreviewResult(cleaner: cleaner, outcome: .success, bytes: bytes, bound: .about,
                             seconds: Date().timeIntervalSince(start))
    }
}

public enum RootDaemonStatus: String, Codable, Sendable {
    case notRegistered, requiresApproval, enabled, unreachable
}

// MARK: - History

public enum RunTrigger: String, Codable, Sendable { case automatic, manual }

public struct RunRecord: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var date: Date
    public var trigger: RunTrigger
    public var freeBytesBefore: Int64
    public var freeBytesAfter: Int64
    public var results: [CleanerResult]
    public init(id: UUID = UUID(), date: Date, trigger: RunTrigger, freeBytesBefore: Int64, freeBytesAfter: Int64, results: [CleanerResult]) {
        self.id = id; self.date = date; self.trigger = trigger
        self.freeBytesBefore = freeBytesBefore; self.freeBytesAfter = freeBytesAfter; self.results = results
    }
}

public protocol HistoryStoring: Sendable {
    func append(_ record: RunRecord)
    func recent(limit: Int) -> [RunRecord]     // newest first
}

// MARK: - Notifications

public enum UserAnswer: String, Codable, Sendable {
    case cleanEverything     // run all enabled cleaners, including the busy ones
    case skipBusy            // run only the cleaners that are not busy
    case notNow              // snooze
}

public enum AppNotification: Equatable, Sendable {
    case question(ActivityReport, freeBytes: Int64)   // needs an answer; delivered with three action buttons
    case cleaningStarted(RunTrigger)
    case cleaningFinished(RunRecord)
    case stillLow(freeBytes: Int64)                   // cleaned but still under the threshold
    /// Space is low, but automatic cleaning waits until the user has seen a preview (fresh install).
    case previewFirst(freeBytes: Int64)
}

public protocol Notifying: Sendable {
    func post(_ notification: AppNotification)
    func withdrawQuestion()
}

// MARK: - Clock (for tests)

public protocol Clock: Sendable {
    func now() -> Date
    func sleep(seconds: Double) async
}
