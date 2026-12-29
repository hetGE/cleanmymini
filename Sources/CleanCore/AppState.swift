import Foundation
import Observation

/// What one row in the popover shows.
public enum StepStatus: Equatable, Sendable {
    case idle                    // not part of a run; `estimate` may be shown
    case pending                 // queued in the current run
    case running
    case done(freedBytes: Int64)
    case failed(String)
    case skipped(String)
    case held(String)            // busy; waiting for the user's answer. Text is the reason.
}

public enum Phase: Equatable, Sendable {
    case monitoring
    case asking(ActivityReport)                  // waiting for a UserAnswer
    case cleaning(RunTrigger, current: CleanerID?)
    case cooldown(until: Date)                   // cleaned recently; automatic cleans paused
    case snoozed(until: Date)                    // user said "Not now"
}

/// The single source of truth the interface renders. The engine (coordinator) is the only writer.
@MainActor @Observable
public final class AppState {
    public var disk: DiskReading? = nil
    public var phase: Phase = .monitoring
    public var steps: [CleanerID: StepStatus] = Dictionary(uniqueKeysWithValues: CleanerID.allCases.map { ($0, .idle) })
    public var estimates: [CleanerID: Int64] = [:]
    /// Cleaners that cannot run on this Mac, with a short reason ("Mole is not installed").
    /// They are hidden, never run or estimated. Written by the coordinator from `CleanerRunning.availability`.
    public var unavailable: [CleanerID: String] = [:]
    /// What is on this Mac (developer tools), nil until the first detection. Written by the
    /// coordinator together with `unavailable`.
    public var detected: Detected? = nil
    public var activity: ActivityReport? = nil
    public var logTail: [String] = []            // last lines of the running script's output (cap ~200)
    /// Last log of each cleaner: live during its run, kept afterwards. Written by the coordinator.
    public var logs: [CleanerID: CleanerLog] = [:]
    /// Cleaners of the current run, or of the most recent one, in run order (one entry for a single-cleaner run).
    public var runCleaners: [CleanerID] = []
    public var freedThisRun: Int64 = 0
    public var stopRequested: Bool = false
    public var history: [RunRecord] = []         // newest first
    public var settings: Settings = Settings()
    public var rootDaemon: RootDaemonStatus = .notRegistered
    public var lastError: String? = nil
    /// Written by the app's permission centre (not the coordinator). nil until the first check.
    public var permissions: PermissionReport? = nil
    /// The current or last Preview (in memory only). Written by the coordinator.
    public var preview: PreviewRun? = nil
    /// Everything freed so far (0.6), from the running totals kept next to the history.
    public var totals: CleaningTotals = CleaningTotals()
    /// Free space over time (0.6), oldest first, bounded (`TrendRules`).
    public var trend: [FreeSpaceSample] = []
    /// When the next scheduled clean will be tried; nil while the schedule is off. Written by the coordinator.
    public var scheduleNext: Date? = nil
    /// What started the clean the current question is about (meaningful while `phase` is `.asking`).
    public var askingFor: RunTrigger = .automatic
    /// Update check and one-click update (0.8). Written by the app's updater.
    public var update: UpdateStatus = UpdateStatus()
    /// The running version's CHANGELOG entry, for the "What's new" window; nil when unknown.
    public var whatsNew: WhatsNew? = nil
    /// System Integrity Protection guards Apple AI's system model bundles on this Mac (1.1): even
    /// the root helper cannot remove them, so they are never counted or listed as removable.
    public var appleAIBundlesProtected: Bool = false
    /// The engine's clock (a dry run can move it); the interface reads "now" from it.
    @ObservationIgnored public var now: @Sendable () -> Date = { Date() }
    public init() {}

    /// Mole is installed (not unavailable) and on: it takes the piles it also removes.
    public var moleTakesPiles: Bool {
        unavailable[.mole] == nil && detected.map { $0.isInstalled(.mole) } != false
            && settings.enabledCleaners.contains(.mole)
    }

    /// The piles of `cleaner` that Mole removes in the same clean ("Mole handles this").
    public func pilesLeftToMole(_ cleaner: CleanerID) -> [CleanerPile] {
        CleanerRegistry.pilesLeftToMole(cleaner, settings: settings, moleInstalled: moleTakesPiles)
    }

    /// Mole removes everything `cleaner` would: the step has nothing left to do.
    public func entirelyLeftToMole(_ cleaner: CleanerID) -> Bool {
        CleanerRegistry.entirelyLeftToMole(cleaner, settings: settings, moleInstalled: moleTakesPiles)
    }

    /// A Preview is listing right now.
    public var previewInProgress: Bool { preview?.isRunning ?? false }

    /// Automatic cleaning is on but waits for the user's first look (fresh install).
    public var automaticCleaningWaitsForPreview: Bool {
        settings.autoCleanEnabled && !settings.cleaningReviewed
    }
}

/// Everything the interface can ask the engine to do. Implemented by the coordinator.
@MainActor
public protocol AppActions: AnyObject {
    func cleanAllNow()                           // manual run of every enabled cleaner (asks first if something is busy)
    func runSingle(_ cleaner: CleanerID)         // manual run of one cleaner
    func answer(_ answer: UserAnswer)            // reply to Phase.asking
    func stopAfterCurrentStep()                  // never interrupts a running script
    func updateSettings(_ settings: Settings)
    func refreshEstimates()
    func registerRootDaemon()
    func unregisterRootDaemon()
    /// Lists what a clean would remove, deleting nothing: every enabled cleaner (nil) or one.
    /// Read-only, so it runs even when a tool is busy; not while a clean runs or asks.
    func preview(_ cleaner: CleanerID?)
    /// Lets automatic cleaning start without a preview (sets `Settings.cleaningReviewed`).
    func allowAutomaticCleaning()
}
