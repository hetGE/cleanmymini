import Foundation
import CleanCore

/// What a remote request (the `cleanmymini` command, a Shortcuts action) is told while the clean or
/// preview it asked for runs.
public enum RunEvent: Sendable {
    case stepStarted(CleanerID)
    case line(CleanerID, String)
    case stepFinished(CleanerResult)
    case finished(RunRecord)
    case previewStarted(CleanerID)
    case previewFinished(PreviewResult)
    /// `--wait`: these cleaners are busy; the request checks again until `secondsLeft` runs out.
    case waiting(busy: [CleanerID: String], secondsLeft: Int)
}

/// From outside the app a busy tool never opens a question.
public enum RemoteBusyPolicy: Equatable, Sendable {
    /// Busy cleaners are left out and reported (the default).
    case skip
    /// Wait up to this long for the busy cleaners to become idle, then leave out the ones still busy.
    case wait(seconds: Double)
    /// Clean busy cleaners too (OrbStack's full reset needs `forceOrbStackReset` as well).
    case force
}

public struct RemoteCleanRequest: Equatable, Sendable {
    /// nil: every enabled cleaner that can run here (what "Clean all now" runs).
    public var cleaners: [CleanerID]?
    public var busy: RemoteBusyPolicy
    /// Allows OrbStack's full reset (modes Full reset and Confirm first) from outside the app.
    public var forceOrbStackReset: Bool
    /// `.commandLine` or `.shortcut`.
    public var trigger: RunTrigger

    public init(cleaners: [CleanerID]? = nil, busy: RemoteBusyPolicy = .skip, forceOrbStackReset: Bool = false,
                trigger: RunTrigger = .commandLine) {
        self.cleaners = cleaners; self.busy = busy; self.forceOrbStackReset = forceOrbStackReset; self.trigger = trigger
    }
}

/// Why a remote request did not run. Each maps to one exit code of the command.
public enum RemoteRefusal: Error, Equatable, Sendable {
    /// The app is cleaning, asking, previewing, or another remote clean is waiting. (3)
    case appBusy(String)
    /// A new install: the first clean waits until a preview was seen in the app. (4)
    case notReviewed
    /// Not a cleaner of this app. (2)
    case unknownCleaner(String)
    /// The cleaner cannot run on this Mac ("Mole is not installed"). (1)
    case unavailable(CleanerID, String)
    /// Switched off in Settings; a clean from outside runs only what the app would. (4)
    case turnedOff(CleanerID)
    /// Every cleaner asked for was busy, so nothing ran. (3)
    case allBusy([CleanerID: String])
    /// Every cleaner asked for was left out by a rule (a command not yet run by hand, OrbStack's
    /// full reset without the flag). (4)
    case nothingToRun([CleanerID: String])
    /// `stop` arrived while the request waited for busy cleaners. (1)
    case stoppedWhileWaiting
}

/// The result of a remote clean that ran.
public struct RemoteCleanOutcome: Equatable, Sendable {
    public var record: RunRecord
    /// The cleaners left out before the run, with why (busy, a rule).
    public var leftOut: [CleanerID: String]
}

/// Reasons a remote clean gives for what it left out.
public enum RemoteReasons {
    public static let orbConfirmFirst = "OrbStack’s full reset waits for your OK (confirm-first mode)"
    public static let orbBusyReset = "in use, and a full reset of a busy OrbStack needs --force-orbstack-reset"
    public static func busy(_ reason: String?) -> String {
        guard let r = reason, !r.isEmpty else { return "in use" }
        return "in use (\(r.hasSuffix(".") ? String(r.dropLast()) : r))"
    }
}

extension Coordinator {
    /// How often `--wait` looks again.
    public static let remoteWaitStep: Double = 5
    public static let remoteWaitLimit: Double = 3600

    /// A clean asked for from outside the app (command line or Shortcuts). Every rule of a clean
    /// started in the app applies, except that a busy tool never opens a question:
    /// - the first clean waits for a preview seen in the app (`Settings.cleaningReviewed`);
    /// - only cleaners that are on and can run here; a command of your own that has not been run by
    ///   hand is left out, and this run does not count as by hand;
    /// - busy cleaners are left out and reported (`.skip`), waited for (`.wait`), or cleaned (`.force`);
    /// - OrbStack's full reset (Full reset or Confirm first mode) never runs without `forceOrbStackReset`
    ///   in Confirm first mode, nor on a busy OrbStack;
    /// - minimums, the target and Stop work as in the app; the cooldown does not block it, and a
    ///   cooldown or snooze in progress is kept afterwards.
    public func remoteClean(_ request: RemoteCleanRequest,
                            abandoned: @escaping () -> Bool = { false },
                            observer: ((RunEvent) -> Void)? = nil) async -> Result<RemoteCleanOutcome, RemoteRefusal> {
        if let why = busyDescription { return .failure(.appBusy(why)) }
        guard state.settings.cleaningReviewed else { return .failure(.notReviewed) }
        runInProgress = true
        remoteStarting = true
        remoteStopRequested = false
        defer { remoteStarting = false }
        await settleEstimates()
        await refreshAvailability()
        // Early answers (unknown, off, not here) before probing anything.
        if case .failure(let refusal) = remotePlan(request) { runInProgress = false; return .failure(refusal) }

        var report = await probe.probe()
        dropStepsLeftToMole(&report)
        if remoteStopRequested { runInProgress = false; return .failure(.stoppedWhileWaiting) }
        // Decided after the last await, so a setting changed meanwhile (a cleaner switched off, a
        // command edited, OrbStack's mode) is what counts.
        var plan: RemotePlan
        switch remotePlan(request) {
        case .failure(let refusal): runInProgress = false; return .failure(refusal)
        case .success(let p): plan = p
        }
        var busy = Set(plan.candidates).intersection(report.busy).subtracting(plan.leftOut.keys)

        if case .wait(let seconds) = request.busy, !busy.isEmpty {
            // Waiting does not hold the app: clicks and automatic cleans may start meanwhile, and
            // then this request gives way.
            runInProgress = false
            remoteWaiting = true
            let total = min(max(0, seconds), Self.remoteWaitLimit)
            var waited: Double = 0
            while !busy.isEmpty, waited < total {
                observer?(.waiting(busy: report.reasons.filter { busy.contains($0.key) }, secondsLeft: Int((total - waited).rounded(.up))))
                let step = min(Self.remoteWaitStep, total - waited)
                await clock.sleep(seconds: step)
                waited += step
                // `stop`, or the command that asked went away (nobody is waiting for this clean).
                if remoteStopRequested || abandoned() || Task.isCancelled { remoteWaiting = false; return .failure(.stoppedWhileWaiting) }
                if runInProgress || isBusy {
                    remoteWaiting = false
                    return .failure(.appBusy(busyDescription ?? "the app started a clean"))
                }
                report = await probe.probe()
                dropStepsLeftToMole(&report)
                busy = Set(plan.candidates).intersection(report.busy).subtracting(plan.leftOut.keys)
            }
            remoteWaiting = false
            if let why = busyDescription { return .failure(.appBusy(why)) }
            runInProgress = true
            // The app was usable while this waited: look again at what is here and what the
            // settings say now, and probe once more.
            await settleEstimates()
            await refreshAvailability()
            report = await probe.probe()
            dropStepsLeftToMole(&report)
            guard state.settings.cleaningReviewed else { runInProgress = false; return .failure(.notReviewed) }
            if remoteStopRequested || abandoned() || Task.isCancelled { runInProgress = false; return .failure(.stoppedWhileWaiting) }
            switch remotePlan(request) {
            case .failure(let refusal): runInProgress = false; return .failure(refusal)
            case .success(let p): plan = p
            }
            busy = Set(plan.candidates).intersection(report.busy).subtracting(plan.leftOut.keys)
        }
        let candidates = plan.candidates
        let scope = plan.scope
        var leftOut = plan.leftOut

        var held: [CleanerID] = []
        switch request.busy {
        case .skip, .wait:
            held = candidates.filter(busy.contains)
        case .force:
            if busy.contains(.orbstack), state.settings.orbMode.deletesVolumes, !request.forceOrbStackReset {
                leftOut[.orbstack] = RemoteReasons.orbBusyReset
            }
        }
        let toRun = candidates.filter { !held.contains($0) && leftOut[$0] == nil }
        state.activity = report

        guard !toRun.isEmpty else {
            runInProgress = false
            if !held.isEmpty {
                var reasons: [CleanerID: String] = [:]
                for c in held { reasons[c] = RemoteReasons.busy(report.reasons[c]) }
                resetSteps()
                for c in held { state.steps[c] = .skipped("in use") }
                writeNotRunLogs(scope: scope, held: held, trigger: request.trigger)
                return .failure(.allBusy(reasons))
            }
            return .failure(.nothingToRun(leftOut))
        }

        let before = state.phase
        runObserver = observer
        let record = await execute(trigger: request.trigger, toRun: toRun, held: held, scope: scope, leftOut: leftOut)
        runObserver = nil
        // A script cannot bring the next automatic clean closer: a cooldown or snooze goes on.
        switch before {
        case .cooldown(let until), .snoozed(let until):
            if clock.now() < until, state.phase == .monitoring { state.phase = before }
        default: break
        }
        var reasons = leftOut
        for c in held { reasons[c] = RemoteReasons.busy(report.reasons[c]) }
        return .success(RemoteCleanOutcome(record: record, leftOut: reasons))
    }

    /// A preview asked for from outside the app: read-only, so it runs while tools are busy and
    /// before the first clean; it opens no window and does not count as the first preview.
    /// - Parameter cleaners: nil for every enabled cleaner; otherwise those (on or off), in run order.
    public func remotePreview(_ cleaners: [CleanerID]?,
                              observer: ((RunEvent) -> Void)? = nil) async -> Result<PreviewRun, RemoteRefusal> {
        if let why = busyDescription { return .failure(.appBusy(why)) }
        var list: [CleanerID]? = nil
        if let asked = cleaners {
            runInProgress = true
            await refreshAvailability()
            runInProgress = false
            var l: [CleanerID] = []
            for c in asked where !l.contains(c) {
                guard CleanerRegistry[c] != nil else { return .failure(.unknownCleaner(c.rawValue)) }
                if let why = state.unavailable[c] { return .failure(.unavailable(c, why)) }
                l.append(c)
            }
            list = l
            if let why = busyDescription { return .failure(.appBusy(why)) }
        }
        let scope: PreviewScope = list.flatMap { $0.count == 1 ? .single($0[0]) : nil } ?? .all
        var run = PreviewRun(scope: scope, cleaners: list ?? [], startedAt: clock.now())
        run.remote = true
        state.preview = run
        runObserver = observer
        await runPreview(scope, only: list)
        runObserver = nil
        guard let finished = state.preview, finished.id == run.id else { return .failure(.appBusy("the preview was replaced")) }
        return .success(finished)
    }

    struct RemotePlan {
        var candidates: [CleanerID]
        var scope: [CleanerID]
        var leftOut: [CleanerID: String]
    }

    /// Which cleaners a remote clean runs and which it leaves out, from the settings and
    /// availability as they are now (no await inside, so nothing changes while it decides).
    func remotePlan(_ request: RemoteCleanRequest) -> Result<RemotePlan, RemoteRefusal> {
        let candidates: [CleanerID]
        let scope: [CleanerID]
        if let asked = request.cleaners {
            var list: [CleanerID] = []
            for c in asked where !list.contains(c) {
                guard CleanerRegistry[c] != nil else { return .failure(.unknownCleaner(c.rawValue)) }
                if let why = state.unavailable[c] { return .failure(.unavailable(c, why)) }
                guard state.settings.enabledCleaners.contains(c) else { return .failure(.turnedOff(c)) }
                list.append(c)
            }
            candidates = CleanerID.allCases.filter(list.contains)
            scope = candidates
        } else {
            candidates = enabledCandidates
            scope = availableCleaners
        }
        var leftOut: [CleanerID: String] = [:]
        for c in candidates {
            if let custom = state.settings.custom(c), !custom.allowedInAutomaticCleaning {
                leftOut[c] = LogLines.notRunByHandYet
            }
        }
        if candidates.contains(.orbstack), state.settings.orbMode == .confirmFirst, !request.forceOrbStackReset {
            leftOut[.orbstack] = RemoteReasons.orbConfirmFirst
        }
        return .success(RemotePlan(candidates: candidates, scope: scope, leftOut: leftOut))
    }

    /// `cleanmymini stop`: the running clean stops after its current step (a running script is
    /// never interrupted); a remote clean waiting for busy cleaners gives up. A question the app
    /// asked is left for the user to answer.
    public func remoteStop() -> String {
        if case .cleaning = state.phase {
            stopAfterCurrentStep()
            return "Stopping after the current step."
        }
        if remoteWaiting || remoteStarting {
            remoteStopRequested = true
            return "Stopped waiting; nothing was cleaned."
        }
        if case .asking = state.phase { return "CleanMyMini is asking about busy tools; answer in the app." }
        return "Nothing to stop."
    }

    /// Reads the free space now (and shows it).
    public func readDiskNow() -> DiskReading? {
        guard let reading = try? disk.read() else { return state.disk }
        state.disk = reading
        return reading
    }

    /// Whether an update may swap the app and quit now: nothing cleans, asks, previews, starts or
    /// waits for busy tools (a command-line or Shortcuts clean included).
    /// (The update's own hold does not count: the updater asks this to know when to go on.)
    public var isIdleForUpdate: Bool { activityDescription == nil }

    /// Why a remote request cannot start now, or nil.
    var busyDescription: String? {
        if holdForUpdate { return "CleanMyMini is installing an update" }
        return activityDescription
    }

    /// What the app is doing that a remote request or an update must wait for, or nil.
    private var activityDescription: String? {
        if remoteWaiting { return "another clean from the command line is waiting for busy tools" }
        if state.previewInProgress { return "a preview is running" }
        switch state.phase {
        case .cleaning: return "a clean is running"
        case .asking: return "CleanMyMini is asking about busy tools"
        default: break
        }
        if runInProgress { return "a clean is starting" }
        return nil
    }
}
