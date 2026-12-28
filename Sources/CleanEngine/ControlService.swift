import Foundation
import CleanCore
import CleanControl

/// Answers control requests (the `cleanmymini` command through the socket, the Shortcuts actions
/// directly) inside the running app, through the coordinator: one place for the cleaning rules.
@MainActor
public final class ControlService {
    public struct AppInfo: Equatable, Sendable {
        public var version: String
        public var build: String
        public var dryRun: Bool
        public init(version: String, build: String, dryRun: Bool) {
            self.version = version; self.build = build; self.dryRun = dryRun
        }
    }

    public let coordinator: Coordinator
    public let info: AppInfo
    private var state: AppState { coordinator.state }

    public init(coordinator: Coordinator, info: AppInfo) {
        self.coordinator = coordinator
        self.info = info
    }

    public var hello: ControlEvent {
        .hello(version: info.version, build: info.build, dryRun: info.dryRun, pid: ProcessInfo.processInfo.processIdentifier)
    }

    /// Runs one request. `emit` gets the progress events (steps, output lines, waiting); the reply
    /// carries the result and the exit code. `trigger` is what the history will say started a clean.
    public func perform(_ request: ControlRequest, trigger: RunTrigger = .commandLine,
                        emit: @escaping (ControlEvent) -> Void = { _ in }) async -> ControlReply {
        switch request.cmd {
        case .status:
            return ControlReply(exit: .ok, result: statusResult())
        case .free:
            var r = base("free")
            if let d = coordinator.readDiskNow() { r.freeBytes = d.freeBytes; r.totalBytes = d.totalBytes }
            return ControlReply(exit: .ok, result: r)
        case .list:
            var r = base("list")
            r.cleaners = cleanerRows()
            return ControlReply(exit: .ok, result: r)
        case .last:
            var r = base("last")
            r.lastClean = state.history.first.map(Self.clean)
            if r.lastClean == nil { r.message = "No clean yet." }
            return ControlReply(exit: .ok, result: r)
        case .stop:
            var r = base("stop")
            r.message = coordinator.remoteStop()
            return ControlReply(exit: .ok, result: r)
        case .preview:
            return await preview(request, emit: emit)
        case .clean:
            return await clean(request, trigger: trigger, emit: emit)
        }
    }

    // MARK: Preview and clean

    private func ids(_ raw: [String]?) -> [CleanerID]? {
        guard let raw, !raw.isEmpty else { return nil }
        return raw.map { CleanerID(rawValue: $0) }
    }

    private func preview(_ request: ControlRequest, emit: @escaping (ControlEvent) -> Void) async -> ControlReply {
        let outcome = await coordinator.remotePreview(ids(request.cleaners)) { event in
            Self.forward(event, preview: true, emit: emit)
        }
        switch outcome {
        case .failure(let refusal):
            return Self.reply(refusal, command: "preview", base: base("preview"))
        case .success(let run):
            var r = base("preview")
            r.cleaners = run.cleaners.map { c in
                var row = Self.row(c, settings: state.settings)
                if let result = run.results[c] { Self.fill(&row, preview: result) }
                if let busy = run.busy[c] { row.reason = row.reason ?? "busy now: \(busy)" }
                return row
            }
            r.bytes = run.totalBytes
            r.bound = run.totalIsLowerBound ? "atLeast" : "about"
            r.freeBytes = state.disk?.freeBytes
            r.totalBytes = state.disk?.totalBytes
            if run.cleaners.isEmpty { r.message = "No cleaner to preview." }
            return ControlReply(exit: .ok, result: r)
        }
    }

    private func clean(_ request: ControlRequest, trigger: RunTrigger, emit: @escaping (ControlEvent) -> Void) async -> ControlReply {
        let busy: RemoteBusyPolicy
        switch request.busy ?? .skip {
        case .skip: busy = .skip
        case .force: busy = .force
        case .wait: busy = .wait(seconds: request.waitSeconds ?? 60)
        }
        let remote = RemoteCleanRequest(cleaners: ids(request.cleaners), busy: busy,
                                        forceOrbStackReset: request.forceOrbStackReset ?? false, trigger: trigger)
        let watch = ControlClientWatch.current
        let outcome = await coordinator.remoteClean(remote, abandoned: { watch?.isGone ?? false }) { event in
            Self.forward(event, preview: false, emit: emit)
        }
        switch outcome {
        case .failure(let refusal):
            return Self.reply(refusal, command: "clean", base: base("clean"))
        case .success(let done):
            var r = base("clean")
            let summary = Self.clean(done.record)
            r.lastClean = summary
            r.cleaners = summary.cleaners
            r.bytes = done.record.freedBytes
            r.freeBytes = done.record.freeBytesAfter
            r.totalBytes = state.disk?.totalBytes
            if !done.leftOut.isEmpty {
                r.skipped = CleanerID.allCases.filter { done.leftOut[$0] != nil }.map {
                    ControlCleaner(id: $0.rawValue, title: state.settings.custom($0)?.name ?? $0.title,
                                   outcome: "skipped", reason: done.leftOut[$0])
                }
            }
            let failed = done.record.results.filter { if case .failed = $0.outcome { return true }; return false }
            if !failed.isEmpty {
                let names = failed.map { $0.title }.joined(separator: ", ")
                return .failure(.error, "failed", "\(names) failed; see the Cleaning log in CleanMyMini.", result: r)
            }
            return ControlReply(exit: .ok, result: r)
        }
    }

    /// Turns the coordinator's events into protocol events.
    static func forward(_ event: RunEvent, preview: Bool, emit: (ControlEvent) -> Void) {
        switch event {
        case .stepStarted(let c), .previewStarted(let c):
            var e = ControlEvent(type: .step)
            e.id = c.rawValue; e.title = c.title; e.preview = preview
            emit(e)
        case .line(let c, let text):
            var e = ControlEvent(type: .line)
            e.id = c.rawValue; e.text = String(text.prefix(4000)); e.preview = preview
            emit(e)
        case .stepFinished(let result):
            var e = ControlEvent(type: .stepDone)
            var row = ControlCleaner(id: result.cleaner.rawValue, title: result.title)
            fill(&row, result: result)
            e.id = row.id; e.cleaner = row; e.preview = false
            emit(e)
        case .previewFinished(let result):
            var e = ControlEvent(type: .stepDone)
            var row = ControlCleaner(id: result.cleaner.rawValue, title: result.cleaner.title)
            fill(&row, preview: result)
            e.id = row.id; e.cleaner = row; e.preview = true
            emit(e)
        case .waiting(let busy, let left):
            var e = ControlEvent(type: .waiting)
            e.busy = CleanerID.allCases.filter { busy[$0] != nil }.map {
                ControlCleaner(id: $0.rawValue, title: $0.title, reason: busy[$0])
            }
            e.secondsLeft = left
            emit(e)
        case .finished:
            break
        }
    }

    static func reply(_ refusal: RemoteRefusal, command: String, base: ControlResult) -> ControlReply {
        var r = base
        switch refusal {
        case .appBusy(let why):
            return .failure(.busy, "busy", "Nothing ran: \(why).", result: r)
        case .notReviewed:
            return .failure(.gate, "notReviewed",
                            "CleanMyMini has not shown a preview yet. Open it and click Preview once (or Settings › Automatic Cleaning › Allow now); a preview from the command line does not count.",
                            result: r)
        case .unknownCleaner(let id):
            return .failure(.usage, "unknownCleaner", "Unknown cleaner: \(id). See: cleanmymini list", result: r)
        case .unavailable(let c, let why):
            return .failure(.error, "unavailable", "\(c.title) cannot run here: \(why).", result: r)
        case .turnedOff(let c):
            return .failure(.gate, "turnedOff", "\(c.title) is turned off in Settings.", result: r)
        case .allBusy(let reasons):
            r.cleaners = CleanerID.allCases.filter { reasons[$0] != nil }.map {
                ControlCleaner(id: $0.rawValue, title: $0.title, outcome: "skipped", reason: reasons[$0])
            }
            return .failure(.busy, "busy", "Nothing ran: everything asked for is in use. Try --wait 600, or --force.", result: r)
        case .nothingToRun(let reasons):
            r.cleaners = CleanerID.allCases.filter { reasons[$0] != nil }.map {
                ControlCleaner(id: $0.rawValue, title: $0.title, outcome: "skipped", reason: reasons[$0])
            }
            let why = reasons.isEmpty ? "no cleaner is turned on" : "every cleaner asked for was left out by a rule"
            return .failure(.gate, "nothingToRun", "Nothing ran: \(why).", result: r)
        case .stoppedWhileWaiting:
            return .failure(.error, "stopped", "Stopped while waiting for busy tools; nothing was cleaned.", result: r)
        }
    }

    // MARK: Results

    private func base(_ command: String) -> ControlResult {
        var r = ControlResult(command: command, running: true)
        r.version = info.version
        r.build = info.build
        r.dryRun = info.dryRun
        return r
    }

    func statusResult() -> ControlResult {
        var r = base("status")
        if let d = coordinator.readDiskNow() { r.freeBytes = d.freeBytes; r.totalBytes = d.totalBytes }
        switch state.phase {
        case .monitoring: r.phase = "monitoring"
        case .asking: r.phase = "asking"
        case .cleaning(_, let current):
            r.phase = "cleaning"
            r.currentCleaner = current?.rawValue
        case .cooldown: r.phase = "cooldown"
        case .snoozed: r.phase = "snoozed"
        }
        if state.previewInProgress, r.phase == "monitoring" { r.phase = "previewing" }
        r.reviewed = state.settings.cleaningReviewed
        r.automaticCleaning = state.settings.autoCleanEnabled
        r.nextScheduledClean = state.scheduleNext
        r.lastClean = state.history.first.map(Self.clean)
        r.cleaners = cleanerRows()
        return r
    }

    private func cleanerRows() -> [ControlCleaner] {
        CleanerID.allCases.map { c in
            var row = Self.row(c, settings: state.settings)
            row.available = state.unavailable[c] == nil
            row.unavailableReason = state.unavailable[c]
            row.estimateBytes = state.estimates[c]
            return row
        }
    }

    /// A cleaner's identity and switch.
    nonisolated public static func row(_ c: CleanerID, settings: Settings) -> ControlCleaner {
        var row = ControlCleaner(id: c.rawValue, title: settings.custom(c)?.name ?? c.title)
        if let custom = settings.custom(c) {
            row.kind = custom.kind == .command ? "command" : "folder"
            if custom.kind == .command, !custom.ranByHand { row.reason = "runs from outside the app once run by hand in it" }
        } else {
            row.kind = "builtin"
        }
        row.enabled = settings.enabledCleaners.contains(c)
        return row
    }

    nonisolated static func fill(_ row: inout ControlCleaner, result: CleanerResult) {
        switch result.outcome {
        case .success: row.outcome = "success"
        case .failed(let why): row.outcome = "failed"; row.reason = why
        case .skipped(let why): row.outcome = "skipped"; row.reason = why
        }
        row.bytes = result.freedBytes
        row.seconds = result.seconds
    }

    nonisolated static func fill(_ row: inout ControlCleaner, preview result: PreviewResult) {
        switch result.outcome {
        case .success: row.outcome = "success"
        case .failed(let why): row.outcome = "failed"; row.reason = why
        case .skipped(let why): row.outcome = "skipped"; row.reason = why
        }
        if result.leftToMole { row.reason = "left to Mole" }
        row.bytes = result.bytes
        if result.bytes == nil {
            row.bound = "unknown"
        } else {
            switch result.bound {
            case .about: row.bound = "about"
            case .atLeast: row.bound = "atLeast"
            case .atMost: row.bound = "atMost"
            }
        }
        row.seconds = result.seconds
    }

    nonisolated public static func clean(_ record: RunRecord) -> ControlClean {
        ControlClean(date: record.date, trigger: record.trigger.rawValue, freedBytes: record.freedBytes,
                     freeBytesBefore: record.freeBytesBefore, freeBytesAfter: record.freeBytesAfter,
                     cleaners: record.results.map { r in
                         var row = ControlCleaner(id: r.cleaner.rawValue, title: r.title)
                         fill(&row, result: r)
                         return row
                     })
    }
}
