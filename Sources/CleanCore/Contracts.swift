import Foundation

// MARK: - Identity

public enum AppIdentity {
    public static let bundleID = "com.hetge.CleanMyMini"
    public static let daemonLabel = "com.hetge.CleanMyMini.daemon"      // launchd label and Mach service name
    public static let daemonPlistName = "com.hetge.CleanMyMini.daemon.plist"
    public static let appSupportFolderName = "CleanMyMini"
}

// MARK: - Cleaners

/// A cleaner's stable identity: a short string ("pnpm", "xcode") that is stored in settings,
/// history and log file names. Built-in cleaners are described in `CleanerRegistry`; an id that
/// no registry entry knows (a cleaner from a newer version, or a user-defined one later) still
/// decodes and round-trips, so stored data written by any version loads.
///
/// Encoded as a plain string, exactly as the 0.1–0.3 enum was.
public struct CleanerID: RawRepresentable, Hashable, Codable, Sendable, Identifiable, Comparable,
                         CustomStringConvertible, ExpressibleByStringLiteral {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }
    /// A registered cleaner's id, or nil (command-line flags, which accept only known names).
    /// A custom cleaner's id (`custom-…`) is accepted too: flags are read before the settings that
    /// define it are loaded.
    public init?(known rawValue: String) {
        guard CleanerRegistry[CleanerID(rawValue)] != nil
                || (rawValue.hasPrefix(CustomCleaner.idPrefix) && rawValue.count > CustomCleaner.idPrefix.count)
        else { return nil }
        self.rawValue = rawValue
    }
    public init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
    public var id: String { rawValue }
    public var description: String { rawValue }

    public static let powerlog = CleanerID("powerlog")
    public static let appleAI = CleanerID("appleAI")
    public static let xcode = CleanerID("xcode")
    public static let homebrew = CleanerID("homebrew")
    public static let pnpm = CleanerID("pnpm")
    public static let orbstack = CleanerID("orbstack")
    public static let docker = CleanerID("docker")
    public static let trash = CleanerID("trash")
    /// 1.1: stale temporary, diagnostic, log and cache items (user part in the app, system part in the root helper).
    public static let systemLeftovers = CleanerID("systemLeftovers")
    public static let mole = CleanerID("mole")

    /// Every registered cleaner, in run order (the registry's order).
    public static var allCases: [CleanerID] { CleanerRegistry.ids }

    /// The cleaners that existed before `knownCleaners` was saved (used to migrate old settings).
    public static let original: Set<CleanerID> = [.powerlog, .appleAI, .pnpm, .orbstack]

    /// Run order; ids the registry does not know sort after the known ones, by name.
    public static func < (a: CleanerID, b: CleanerID) -> Bool {
        let ia = CleanerRegistry.index(of: a) ?? Int.max, ib = CleanerRegistry.index(of: b) ?? Int.max
        return ia != ib ? ia < ib : a.rawValue < b.rawValue
    }

    public var descriptor: CleanerDescriptor? { CleanerRegistry[self] }
    public var title: String { descriptor?.title ?? rawValue }
    /// A user-defined cleaner.
    public var isCustom: Bool { descriptor?.isCustom ?? rawValue.hasPrefix(CustomCleaner.idPrefix) }
    public var subtitle: String { descriptor?.subtitle ?? "" }
    /// True when part of the cleaner runs through the root daemon.
    public var needsRoot: Bool { descriptor?.runsAsRoot ?? false }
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
    /// New installs: every cleaner whose registry entry is on by default (the Trash is opt-in).
    /// A cleaner whose tool is missing stays unavailable whatever this says.
    public var enabledCleaners: Set<CleanerID> = CleanerRegistry.defaultEnabled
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
    public var knownCleaners: Set<CleanerID> = Set(CleanerRegistry.builtIn.map(\.id))
    /// The user has seen what a clean removes: a preview finished, a clean already ran (an install
    /// from before 0.2 with history), or they allowed automatic cleaning without a preview.
    /// Until then a manual clean shows the preview first and automatic cleaning waits.
    public var cleaningReviewed: Bool = false
    /// Trash cleaner: only items that went to the Trash more than this many days ago are removed.
    public var trashMinAgeDays: Int = 30
    /// Cleaners added by an update that were left off for this existing install. The panel and
    /// Settings › Cleaners mention them once; dismissing the note (or switching one on) empties it.
    public var newCleanersNotice: Set<CleanerID> = []

    // 0.5: the user's own cleaners and options for the built-ins.
    /// User-defined cleaners, in run order (after the built-ins, before Mole). Whether each is on is
    /// in `enabledCleaners`, like any cleaner.
    public var customCleaners: [CustomCleaner] = []
    /// Skip a cleaner in a clean of several when its estimate is under this many bytes (decimal).
    /// Keyed by cleaner id; missing: always run. An unknown estimate always runs.
    public var minimumBytes: [String: Int64] = [:]
    /// Xcode: keep the derived data of projects built in the last N days; 0 removes all of it.
    public var xcodeKeepDerivedDays: Int = 0
    /// Homebrew: `brew cleanup --prune=N` (downloads older than N days); 0 is `--prune=all`.
    public var brewPruneDays: Int = 0
    /// pnpm: keep the package store; only prune it and clear the caches.
    public var pnpmKeepStore: Bool = false
    /// Paths Mole keeps: added to Mole's whitelist for each of its runs, then removed.
    public var moleKeepPaths: [String] = []
    /// Not stored: piles Mole will leave alone in the clean these settings are handed to (its own
    /// activity check trips), so the app's step takes them and Mole is told to keep them.
    public var moleSkippedPiles: Set<String> = []

    // 0.6
    /// A clean at a fixed time, alongside the low-space trigger. Off by default.
    public var schedule: CleaningSchedule = CleaningSchedule()
    /// The latest scheduled moment already dealt with (cleaned, or passed before the schedule was
    /// set or changed). Written by the coordinator; nil until a schedule is first switched on.
    public var scheduleLastSlot: Date? = nil

    // 0.8
    /// Ask GitHub once a day whether a newer version is out. On by default.
    public var checkForUpdates: Bool = true

    // 1.1
    /// System leftovers: an item is stale when it was changed and created more than this many
    /// days ago. Only 1, 7 or 30 (`allowedStaleDays`); anything else reads as 7.
    public var systemLeftoversStaleDays: Int = 7
    /// System leftovers: also remove old archives of the unified log (Special, Signpost,
    /// HighVolume `.tracev3` files). Off by default.
    public var systemLeftoversIncludeLogStore: Bool = false
    public static let allowedStaleDays = [1, 7, 30]

    /// Not shown: what this version could not read in the stored blob, written back unchanged on
    /// every save so a later version's settings survive a trip back to this one. Keys this
    /// version does not know, and custom cleaners it cannot read (written after the others).
    public var unknownKeys: [String: JSONValue] = [:]
    public var unreadableCustomCleaners: [JSONValue] = []

    public init() {}

    enum CodingKeys: String, CodingKey {
        case thresholdGB, warnGB, cooldownHours, snoozeMinutes, enabledCleaners, orbMode,
             appleAIIncludeModelBundles, stopAtTargetGB, launchAtLogin, autoCleanEnabled,
             moleLeaveTrash, knownCleaners, cleaningReviewed, trashMinAgeDays, newCleanersNotice,
             customCleaners, minimumBytes, xcodeKeepDerivedDays, brewPruneDays, pnpmKeepStore, moleKeepPaths,
             schedule, scheduleLastSlot, checkForUpdates, systemLeftoversStaleDays, systemLeftoversIncludeLogStore
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(thresholdGB, forKey: .thresholdGB)
        try c.encode(warnGB, forKey: .warnGB)
        try c.encode(cooldownHours, forKey: .cooldownHours)
        try c.encode(snoozeMinutes, forKey: .snoozeMinutes)
        try c.encode(enabledCleaners, forKey: .enabledCleaners)
        try c.encode(orbMode, forKey: .orbMode)
        try c.encode(appleAIIncludeModelBundles, forKey: .appleAIIncludeModelBundles)
        try c.encodeIfPresent(stopAtTargetGB, forKey: .stopAtTargetGB)
        try c.encode(launchAtLogin, forKey: .launchAtLogin)
        try c.encode(autoCleanEnabled, forKey: .autoCleanEnabled)
        try c.encode(moleLeaveTrash, forKey: .moleLeaveTrash)
        try c.encode(knownCleaners, forKey: .knownCleaners)
        try c.encode(cleaningReviewed, forKey: .cleaningReviewed)
        try c.encode(trashMinAgeDays, forKey: .trashMinAgeDays)
        try c.encode(newCleanersNotice, forKey: .newCleanersNotice)
        var customs = c.nestedUnkeyedContainer(forKey: .customCleaners)
        for custom in customCleaners { try customs.encode(custom) }
        for raw in unreadableCustomCleaners { try customs.encode(raw) }
        try c.encode(minimumBytes, forKey: .minimumBytes)
        try c.encode(xcodeKeepDerivedDays, forKey: .xcodeKeepDerivedDays)
        try c.encode(brewPruneDays, forKey: .brewPruneDays)
        try c.encode(pnpmKeepStore, forKey: .pnpmKeepStore)
        try c.encode(moleKeepPaths, forKey: .moleKeepPaths)
        try c.encode(schedule, forKey: .schedule)
        try c.encodeIfPresent(scheduleLastSlot, forKey: .scheduleLastSlot)
        try c.encode(checkForUpdates, forKey: .checkForUpdates)
        try c.encode(systemLeftoversStaleDays, forKey: .systemLeftoversStaleDays)
        try c.encode(systemLeftoversIncludeLogStore, forKey: .systemLeftoversIncludeLogStore)
        if !unknownKeys.isEmpty {
            var extra = encoder.container(keyedBy: AnyCodingKey.self)
            for (k, v) in unknownKeys where CodingKeys(stringValue: k) == nil { try extra.encode(v, forKey: AnyCodingKey(k)) }
        }
    }

    /// The minimum of a cleaner (bytes), nil when it always runs.
    public func minimum(_ c: CleanerID) -> Int64? { minimumBytes[c.rawValue].flatMap { $0 > 0 ? $0 : nil } }
    public mutating func setMinimum(_ c: CleanerID, _ bytes: Int64?) {
        if let bytes, bytes > 0 { minimumBytes[c.rawValue] = bytes } else { minimumBytes[c.rawValue] = nil }
    }

    /// The custom cleaner with this id.
    public func custom(_ id: CleanerID) -> CustomCleaner? { customCleaners.first { $0.id == id } }

    /// Removes a custom cleaner and everything that refers to it (its switch and minimum).
    public mutating func removeCustom(_ id: CleanerID) {
        customCleaners.removeAll { $0.id == id }
        enabledCleaners.remove(id)
        minimumBytes[id.rawValue] = nil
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
        trashMinAgeDays = try c.decodeIfPresent(Int.self, forKey: .trashMinAgeDays) ?? d.trashMinAgeDays
        // 0.5. One unreadable custom cleaner (a later version's kind) does not lose the others.
        let customs = (try? c.decodeIfPresent([LossyCustom].self, forKey: .customCleaners)) ?? []
        customCleaners = customs.compactMap(\.value)
        unreadableCustomCleaners = customs.compactMap(\.raw)
        minimumBytes = (try? c.decodeIfPresent([String: Int64].self, forKey: .minimumBytes)) ?? [:]
        xcodeKeepDerivedDays = (try? c.decodeIfPresent(Int.self, forKey: .xcodeKeepDerivedDays)) ?? d.xcodeKeepDerivedDays
        brewPruneDays = (try? c.decodeIfPresent(Int.self, forKey: .brewPruneDays)) ?? d.brewPruneDays
        pnpmKeepStore = (try? c.decodeIfPresent(Bool.self, forKey: .pnpmKeepStore)) ?? d.pnpmKeepStore
        moleKeepPaths = (try? c.decodeIfPresent([String].self, forKey: .moleKeepPaths)) ?? d.moleKeepPaths
        // 0.6
        schedule = (try? c.decodeIfPresent(CleaningSchedule.self, forKey: .schedule)) ?? d.schedule
        scheduleLastSlot = try? c.decodeIfPresent(Date.self, forKey: .scheduleLastSlot)
        // 0.8
        checkForUpdates = (try? c.decodeIfPresent(Bool.self, forKey: .checkForUpdates)) ?? d.checkForUpdates
        // 1.1
        let stale = (try? c.decodeIfPresent(Int.self, forKey: .systemLeftoversStaleDays)) ?? d.systemLeftoversStaleDays
        systemLeftoversStaleDays = Self.allowedStaleDays.contains(stale) ? stale : d.systemLeftoversStaleDays
        systemLeftoversIncludeLogStore = (try? c.decodeIfPresent(Bool.self, forKey: .systemLeftoversIncludeLogStore))
            ?? d.systemLeftoversIncludeLogStore
        let enabled = try Self.cleanerSet(c, .enabledCleaners) ?? d.enabledCleaners
        // Saved before `knownCleaners` existed: it knew the original four.
        let known = try Self.cleanerSet(c, .knownCleaners) ?? CleanerID.original
        let added = CleanerRegistry.builtIn.filter { !known.contains($0.id) }
        // A cleaner this blob has never seen: Mole (0.1) was turned on for existing installs; the
        // cleaners of 0.4 and later stay off until the user turns them on, and are announced once.
        // (A blob cannot have chosen a cleaner it did not know, so one found in its set came from
        // the defaults of a partial blob: it is left out too.)
        enabledCleaners = enabled.subtracting(added.filter { !$0.onForExistingInstalls }.map(\.id))
            .union(added.filter(\.onForExistingInstalls).map(\.id))
        var notice = try Self.cleanerSet(c, .newCleanersNotice) ?? []
        notice.formUnion(added.filter { !$0.onForExistingInstalls && $0.announceToExistingInstalls }.map(\.id))
        newCleanersNotice = notice
        knownCleaners = Set(CleanerRegistry.builtIn.map(\.id))
        let all = try decoder.container(keyedBy: AnyCodingKey.self)
        var unknown: [String: JSONValue] = [:]
        for k in all.allKeys where CodingKeys(stringValue: k.stringValue) == nil {
            if let v = try? all.decode(JSONValue.self, forKey: k) { unknown[k.stringValue] = v }
        }
        unknownKeys = unknown
    }

    /// Decodes one custom cleaner; one that cannot be read is kept as it was (when it has an id).
    private struct LossyCustom: Decodable {
        var value: CustomCleaner?
        var raw: JSONValue?
        init(from decoder: Decoder) throws {
            value = try? CustomCleaner(from: decoder)
            if value == nil, let r = try? JSONValue(from: decoder), case .object(let o) = r, case .string? = o["id"] { raw = r }
        }
    }

    /// Unknown names are kept (a newer version's or a user-defined cleaner); they simply never run
    /// while no registry entry describes them.
    private static func cleanerSet(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) throws -> Set<CleanerID>? {
        guard let names = try c.decodeIfPresent([String].self, forKey: key) else { return nil }
        return Set(names.map(CleanerID.init(rawValue:)))
    }

    /// For an install that cleaned before but never saved settings (so nothing could be decoded):
    /// what the decoder does to a blob from before 0.4 — the newer cleaners off, and announced.
    public mutating func applyUpgradeDefaults(knownBefore known: Set<CleanerID> = CleanerID.original.union([.mole])) {
        for d in CleanerRegistry.builtIn where !known.contains(d.id) && !d.onForExistingInstalls {
            enabledCleaners.remove(d.id)
            if d.announceToExistingInstalls { newCleanersNotice.insert(d.id) }
        }
    }
}

public protocol SettingsStoring: Sendable {
    func load() -> Settings
    func save(_ settings: Settings)
    /// Whether a settings value was ever saved (false on a fresh install, and for an older version's
    /// user who never changed a setting).
    var hasSavedSettings: Bool { get }
    /// Writes again a save that did not reach the disk (it was full). Called after each clean.
    func retryPendingSave()
}

extension SettingsStoring {
    public var hasSavedSettings: Bool { true }
    public func retryPendingSave() {}
}

// MARK: - Disk

public struct DiskReading: Equatable, Sendable {
    public var freeBytes: Int64      // real free space as `df` reports it (not Finder's purgeable-inclusive figure)
    public var totalBytes: Int64
    public init(freeBytes: Int64, totalBytes: Int64) { self.freeBytes = freeBytes; self.totalBytes = totalBytes }
    public var freeGB: Double { ByteSize.gigabytes(freeBytes) }   // decimal, as Finder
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
    /// Names of the processes that were running (executable names), for rules that look at names:
    /// the custom cleaners' busy rule and Mole's own activity check (`CleanerPile.moleSkipsWhileRunning`).
    public var processNames: Set<String> = []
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
    /// The cleaner's name when the run happened (custom cleaners), so the history keeps it after
    /// the cleaner is renamed or deleted. nil for built-ins.
    public var name: String?
    public init(cleaner: CleanerID, outcome: CleanerOutcome, freedBytes: Int64 = 0, seconds: Double = 0,
                toolReportedBytes: Int64? = nil, name: String? = nil) {
        self.cleaner = cleaner; self.outcome = outcome; self.freedBytes = freedBytes; self.seconds = seconds
        self.toolReportedBytes = toolReportedBytes; self.name = name
    }

    /// The name to show: the one recorded at the time, else the registry's.
    public var title: String { name ?? cleaner.title }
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

/// What started a clean. `automatic` is the low-space trigger (its stored name since 0.1);
/// `scheduled` (0.6) a clean on the schedule. A version before 0.6 skips history lines and logs
/// of scheduled cleans (it cannot decode the trigger); everything else still loads.
/// `commandLine` and `shortcut` (0.7): a clean asked for by the `cleanmymini` command or a Shortcuts
/// action. A version before 0.7 skips those lines the same way.
public enum RunTrigger: String, Codable, Sendable, CaseIterable {
    case automatic, manual, scheduled, commandLine, shortcut

    /// Started by the app rather than by a click: busy tools make it ask and wait, "Not now"
    /// snoozes it, a command of your own joins only after it ran by hand, a cooldown follows it.
    public var isUnattended: Bool { self == .automatic || self == .scheduled }

    /// Asked for from outside the app (the command line or Shortcuts): busy tools never make it
    /// ask; it skips them (or waits, or cleans them with an explicit flag) and says so.
    public var isRemote: Bool { self == .commandLine || self == .shortcut }

    /// A click in the app itself. Only such a run counts as "by hand" for a command of your own:
    /// a script or a shortcut cannot let a command join automatic cleaning, and leaves out a
    /// command that has not been run by hand yet.
    public var isByHand: Bool { self == .manual }
}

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
    /// Needs an answer; delivered with three action buttons. `scheduled`: the question of a
    /// scheduled clean (space need not be low).
    case question(ActivityReport, freeBytes: Int64, scheduled: Bool = false)
    case cleaningStarted(RunTrigger)
    case cleaningFinished(RunRecord)
    case stillLow(freeBytes: Int64)                   // cleaned but still under the threshold
    /// Space is low, but automatic cleaning waits until the user has seen a preview (fresh install).
    case previewFirst(freeBytes: Int64)
    /// A newer version is out (0.8): at most once per version.
    case updateAvailable(version: String)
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
