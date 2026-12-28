import Foundation

// The user-facing Preview ("what would be removed"). Not to be confused with the app-wide
// `--dry-run` test mode, which fakes whole runs: a Preview is real, read-only, and runs on demand.

/// How exact a preview figure is.
public enum PreviewBound: String, Codable, Equatable, Sendable {
    /// The tool's or the file system's own measure of what a run removes.
    case about
    /// A run frees at least this much (Mole's preview leaves out some caches).
    case atLeast
    /// What a run can free at most; the real figure could not be measured without changing
    /// something (OrbStack stopped in prune mode: measuring would mean starting it).
    case atMost
}

/// What the preview of one cleaner found.
public struct PreviewResult: Codable, Equatable, Sendable {
    public var cleaner: CleanerID
    /// `.success` when the listing completed; `.skipped` when the step would not run
    /// (root helper off); `.failed` when the listing itself failed.
    public var outcome: CleanerOutcome
    /// What a run would free. nil when unknown.
    public var bytes: Int64?
    public var bound: PreviewBound
    public var seconds: Double
    /// Mole removes everything this step would in the same clean, so the step leaves it to Mole
    /// (`bytes` is 0: the figure is in Mole's).
    public var leftToMole: Bool = false
    public init(cleaner: CleanerID, outcome: CleanerOutcome, bytes: Int64?, bound: PreviewBound = .about, seconds: Double = 0,
                leftToMole: Bool = false) {
        self.cleaner = cleaner; self.outcome = outcome; self.bytes = bytes; self.bound = bound; self.seconds = seconds
        self.leftToMole = leftToMole
    }

    /// Counted in the total: known and not an upper bound.
    public var countsInTotal: Bool { bytes != nil && bound != .atMost && outcome == .success }
}

/// Which cleaners a preview covers.
public enum PreviewScope: Equatable, Sendable {
    /// What "Clean all now" would run: every enabled cleaner that can run here.
    case all
    /// What a row's run button would run.
    case single(CleanerID)
}

/// One Preview: in memory only (never in the run history, never replacing a cleaner's last real log).
public struct PreviewRun: Equatable, Sendable, Identifiable {
    public var id: UUID
    public var scope: PreviewScope
    /// In run order.
    public var cleaners: [CleanerID]
    /// Output of each cleaner's preview; `CleanerLog.freedBytes` holds the would-free figure.
    public var logs: [CleanerID: CleanerLog]
    public var results: [CleanerID: PreviewResult]
    public var startedAt: Date
    public var finishedAt: Date?
    /// Cleaners that looked busy when the preview started (a clean would ask first), with the reason.
    public var busy: [CleanerID: String]
    /// Asked for by the command line or a shortcut (0.7): no window opens for it, and it does not
    /// count as the first preview (only one seen in the app does).
    public var remote: Bool = false

    public init(id: UUID = UUID(), scope: PreviewScope, cleaners: [CleanerID], startedAt: Date,
                logs: [CleanerID: CleanerLog] = [:], results: [CleanerID: PreviewResult] = [:],
                finishedAt: Date? = nil, busy: [CleanerID: String] = [:]) {
        self.id = id; self.scope = scope; self.cleaners = cleaners; self.startedAt = startedAt
        self.logs = logs; self.results = results; self.finishedAt = finishedAt; self.busy = busy
    }

    public var isRunning: Bool { finishedAt == nil }

    /// Sum of the figures that count (known, not upper bounds).
    public var totalBytes: Int64 {
        results.values.filter(\.countsInTotal).reduce(0) { $0 + ($1.bytes ?? 0) }
    }
    /// True when a run can free more than `totalBytes` says (a lower bound is part of it).
    public var totalIsLowerBound: Bool {
        results.values.contains { $0.countsInTotal && $0.bound == .atLeast }
    }
    /// Cleaners whose figure is not in the total (unknown, upper bound, skipped or failed).
    public var notCounted: [CleanerID] {
        cleaners.filter { c in results[c].map { !$0.countsInTotal } ?? false }
    }
}

/// What a built-in step runs, for the read-only "Show script" viewer.
public struct CleanerScript: Equatable, Sendable {
    public var cleaner: CleanerID
    /// One or two sentences: how the step runs, as whom.
    public var summary: String
    /// The exact command line(s), one per line.
    public var command: String
    /// The script's file name ("clean_pnpm.sh"); nil when there is no script (Mole).
    public var fileName: String?
    /// The full text shown in the viewer: the embedded script, or for Mole the whitelist behaviour.
    public var text: String
    public init(cleaner: CleanerID, summary: String, command: String, fileName: String?, text: String) {
        self.cleaner = cleaner; self.summary = summary; self.command = command; self.fileName = fileName; self.text = text
    }
}
