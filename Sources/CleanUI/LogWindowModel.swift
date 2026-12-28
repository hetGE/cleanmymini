import Foundation
import Observation
import CleanCore

/// One row of the log window's left column.
public struct LogStage: Equatable, Identifiable, Sendable {
    public var cleaner: CleanerID
    public var status: StageStatus
    /// The log of this stage in the run in view; nil when it has not started (or never ran).
    public var log: CleanerLog?
    public var id: CleanerID { cleaner }
}

/// What the log window shows: the stages of one run and the selected one.
public struct LogWindowContent: Equatable, Sendable {
    public var runID: UUID?
    public var stages: [LogStage]
    public var selected: CleanerID?
    /// True while the selection follows the running stage.
    public var followingRun: Bool

    public var selectedStage: LogStage? { stages.first { $0.cleaner == selected } }

    /// The stage `offset` rows from the selected one (arrow keys in the stage list), clamped to the
    /// first and last; the first stage when none is selected. nil without stages.
    public func stage(movedBy offset: Int) -> CleanerID? {
        guard !stages.isEmpty else { return nil }
        guard let selected, let i = stages.firstIndex(where: { $0.cleaner == selected }) else { return stages.first?.cleaner }
        return stages[min(max(i + offset, 0), stages.count - 1)].cleaner
    }
}

/// Which logs belong to which run. Pure; unit tested.
public enum LogRuns {
    /// The current (or most recent) run: the newest-started log among `runCleaners`.
    public static func currentRunID(logs: [CleanerID: CleanerLog], runCleaners: [CleanerID]) -> UUID? {
        runCleaners.compactMap { logs[$0] }.max(by: { $0.startedAt < $1.startedAt })?.runID
    }

    /// Cleaners of run `runID`, in run order. For the current run that is `runCleaners`, including
    /// steps that have not started yet; for an older run, the cleaners whose stored log is still
    /// from that run (a cleaner that ran again since belongs to the newer run).
    public static func stages(runID: UUID?, logs: [CleanerID: CleanerLog], runCleaners: [CleanerID]) -> [CleanerID] {
        guard let runID else { return [] }
        if runID == currentRunID(logs: logs, runCleaners: runCleaners) { return runCleaners }
        return CleanerID.allCases.filter { logs[$0]?.runID == runID }
    }

    /// Status of `cleaner` as a stage of run `runID`.
    public static func status(_ cleaner: CleanerID, runID: UUID?, logs: [CleanerID: CleanerLog]) -> StageStatus {
        guard let log = logs[cleaner] else { return .noLog }
        guard let runID, log.runID == runID else { return .waiting }
        return StageStatus.of(log)
    }

    /// What the tool itself reported removing in the run `log` belongs to (Mole's "Removed:" figure),
    /// read from the run history. nil when unknown.
    public static func toolReportedBytes(_ log: CleanerLog, history: [RunRecord]) -> Int64? {
        history.first { $0.id == log.runID }?.results.first { $0.cleaner == log.cleaner }?.toolReportedBytes
    }

    /// The stage of the current run that is running now, if any.
    public static func runningCleaner(logs: [CleanerID: CleanerLog], runCleaners: [CleanerID]) -> CleanerID? {
        guard let current = currentRunID(logs: logs, runCleaners: runCleaners) else { return nil }
        return runCleaners.first { logs[$0]?.runID == current && logs[$0]?.isRunning == true }
    }
}

/// The log window's selection rules.
///
/// - Opened with a cleaner: that cleaner's last log, among the other stages of the same run.
/// - Opened without one: the current or most recent run; the first stage when nothing runs.
/// - While a run is in progress and nothing was picked by hand, the selection follows the running stage.
///   Picking a stage stops that until the run ends or the window is opened again.
@MainActor @Observable
public final class LogWindowModel {
    public struct Pin: Equatable, Sendable {
        public var cleaner: CleanerID
        public var runID: UUID?
    }

    /// What the window shows: the cleaning runs, or the Preview (nothing deleted).
    public enum Mode: Equatable, Sendable { case runs, preview }

    public private(set) var mode: Mode = .runs
    public private(set) var pin: Pin?
    public private(set) var pickedDuringRun = false
    /// Last stage seen running; where the selection stays when the run ends.
    public private(set) var lastFollowed: CleanerID?

    public init() {}

    /// Called every time the window is opened.
    public func open(_ request: LogWindowRequest, logs: [CleanerID: CleanerLog]) {
        mode = request.preview ? .preview : .runs
        pin = request.preview ? nil : request.cleaner.map { Pin(cleaner: $0, runID: logs[$0]?.runID) }
        pickedDuringRun = false
        lastFollowed = nil
    }

    /// The user clicked a stage.
    public func pick(_ cleaner: CleanerID, in content: LogWindowContent, runInProgress: Bool) {
        pin = Pin(cleaner: cleaner, runID: content.runID)
        pickedDuringRun = runInProgress
    }

    /// The running stage changed (nil between steps and after the run).
    public func observeRunning(_ cleaner: CleanerID?) {
        if let cleaner { lastFollowed = cleaner }
    }

    /// A preview started or ended: the selection follows it, as during a run.
    public func previewInProgressChanged(_ running: Bool, preview: PreviewRun?) {
        guard mode == .preview else { return }
        if running {
            pin = nil
            pickedDuringRun = false
            lastFollowed = nil
        } else {
            if !pickedDuringRun, let last = lastFollowed {
                pin = Pin(cleaner: last, runID: preview?.id)
            }
            pickedDuringRun = false
        }
    }

    /// A run started or ended.
    public func runInProgressChanged(_ running: Bool, logs: [CleanerID: CleanerLog], runCleaners: [CleanerID]) {
        if running {
            // A new run takes over the window unless the user is reading something they picked in it.
            // A preview on screen gives way to the clean it led to.
            mode = .runs
            pin = nil
            pickedDuringRun = false
            lastFollowed = nil
        } else {
            if !pickedDuringRun, let last = lastFollowed {
                pin = Pin(cleaner: last, runID: LogRuns.currentRunID(logs: logs, runCleaners: runCleaners))
            }
            pickedDuringRun = false
        }
    }

    public func content(logs: [CleanerID: CleanerLog], runCleaners: [CleanerID], runInProgress: Bool) -> LogWindowContent {
        let runID: UUID?
        var cleaners: [CleanerID]
        let selected: CleanerID?
        let following: Bool
        if let pin, !runInProgress || pickedDuringRun {
            runID = pin.runID
            cleaners = LogRuns.stages(runID: runID, logs: logs, runCleaners: runCleaners)
            if !cleaners.contains(pin.cleaner) {
                cleaners = CleanerID.allCases.filter { $0 == pin.cleaner || cleaners.contains($0) }
            }
            selected = pin.cleaner
            following = false
        } else {
            runID = LogRuns.currentRunID(logs: logs, runCleaners: runCleaners)
            cleaners = LogRuns.stages(runID: runID, logs: logs, runCleaners: runCleaners)
            let running = runInProgress ? LogRuns.runningCleaner(logs: logs, runCleaners: runCleaners) : nil
            selected = running ?? lastFollowed.flatMap { cleaners.contains($0) ? $0 : nil } ?? cleaners.first
            following = runInProgress
        }
        let isCurrent = runID != nil && runID == LogRuns.currentRunID(logs: logs, runCleaners: runCleaners)
        let stages = cleaners.map { c -> LogStage in
            let log = logs[c].flatMap { $0.runID == runID && runID != nil ? $0 : nil }
            var status = LogRuns.status(c, runID: runID, logs: logs)
            // A queued step of the running run that has never run before is waiting, not log-less.
            if status == .noLog && isCurrent && runInProgress && runCleaners.contains(c) { status = .waiting }
            return LogStage(cleaner: c, status: status, log: log)
        }
        return LogWindowContent(runID: runID, stages: stages, selected: selected, followingRun: following)
    }
}

/// Whether the log body follows new lines. Scrolling up stops it; returning to the bottom or
/// "Jump to latest" resumes it. Selecting another stage starts at the bottom again.
public struct LogFollow: Equatable, Sendable {
    public private(set) var following = true
    public init() {}

    public var showsJumpButton: Bool { !following }

    /// The user scrolled; `atBottom` says whether the end of the log is in view.
    public mutating func scrolled(atBottom: Bool) { following = atBottom }
    public mutating func jumpToLatest() { following = true }
    public mutating func reset() { following = true }
}
