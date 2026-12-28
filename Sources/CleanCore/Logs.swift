import Foundation

/// The full output of one cleaner's most recent run. Live while the cleaner runs, kept afterwards
/// (and across app restarts) so the user can read what happened.
public struct CleanerLog: Equatable, Codable, Sendable, Identifiable {
    /// Lines kept per log. When a run prints more, the oldest lines are dropped and `droppedLines` counts them.
    public static let maxLines = 5_000

    public var cleaner: CleanerID
    public var runID: UUID               // same value as the RunRecord this step belongs to
    public var trigger: RunTrigger
    public var startedAt: Date
    public var finishedAt: Date?         // nil while running
    public var outcome: CleanerOutcome?  // nil while running
    public var freedBytes: Int64
    public var lines: [String]
    public var droppedLines: Int
    public var id: CleanerID { cleaner }

    public init(cleaner: CleanerID, runID: UUID, trigger: RunTrigger, startedAt: Date,
                finishedAt: Date? = nil, outcome: CleanerOutcome? = nil, freedBytes: Int64 = 0,
                lines: [String] = [], droppedLines: Int = 0) {
        self.cleaner = cleaner; self.runID = runID; self.trigger = trigger; self.startedAt = startedAt
        self.finishedAt = finishedAt; self.outcome = outcome; self.freedBytes = freedBytes
        self.lines = lines; self.droppedLines = droppedLines
    }

    public var isRunning: Bool { finishedAt == nil }

    public mutating func append(_ line: String) {
        lines.append(line)
        if lines.count > Self.maxLines {
            let extra = lines.count - Self.maxLines
            lines.removeFirst(extra)
            droppedLines += extra
        }
    }
}

/// Keeps the last log of each cleaner on disk. One file per cleaner; saving replaces it.
public protocol LogStoring: Sendable {
    func loadAll() -> [CleanerID: CleanerLog]
    /// Called when a cleaner finishes (not per line).
    func save(_ log: CleanerLog)
}

/// Which cleaner the log window should show. nil = follow the one that is running, else the first of the last run.
public struct LogWindowRequest: Equatable, Sendable {
    public var cleaner: CleanerID?
    /// Show the current or last Preview (`AppState.preview`) instead of the cleaning runs.
    public var preview: Bool
    public init(cleaner: CleanerID? = nil, preview: Bool = false) { self.cleaner = cleaner; self.preview = preview }
}
