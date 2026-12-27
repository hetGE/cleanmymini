import Foundation
import CleanCore

/// The engine. The only writer of `AppState`.
@MainActor
public final class Coordinator: AppActions {
    public let state: AppState
    private let disk: DiskSpaceReading
    private let probe: ActivityProbing
    private let runner: CleanerRunning
    private let settingsStore: SettingsStoring
    private let historyStore: HistoryStoring
    private let notifier: Notifying
    private let clock: CleanCore.Clock
    private let registerDaemon: () async -> Void
    private let unregisterDaemon: () async -> Void

    public static let logTailLimit = 200
    public static let historyLimit = 50
    public static let normalInterval: Double = 60
    public static let fastInterval: Double = 15

    private struct PendingRun {
        var trigger: RunTrigger
        var candidates: [CleanerID]
        var held: [CleanerID]
    }

    private var loopTask: Task<Void, Never>?
    /// The task executing the current (or last) run started from a synchronous action.
    public private(set) var actionTask: Task<Void, Never>?
    private var lowStreak = 0
    private var diskReadFailed = false
    private var pending: PendingRun?
    private var runInProgress = false
    private var logGeneration = 0

    public init(state: AppState,
                disk: DiskSpaceReading,
                probe: ActivityProbing,
                runner: CleanerRunning,
                settingsStore: SettingsStoring,
                history: HistoryStoring,
                notifier: Notifying,
                clock: CleanCore.Clock,
                registerDaemon: @escaping () async -> Void = {},
                unregisterDaemon: @escaping () async -> Void = {}) {
        self.state = state
        self.disk = disk
        self.probe = probe
        self.runner = runner
        self.settingsStore = settingsStore
        self.historyStore = history
        self.notifier = notifier
        self.clock = clock
        self.registerDaemon = registerDaemon
        self.unregisterDaemon = unregisterDaemon
        state.settings = settingsStore.load()
        state.history = history.recent(limit: Self.historyLimit)
    }

    // MARK: - Lifecycle

    public func start() {
        guard loopTask == nil else { return }
        Task { [weak self] in
            guard let self else { return }
            self.state.rootDaemon = await self.runner.rootDaemonStatus()
            await self.refreshEstimatesNow()
        }
        loopTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.tick()
                if Task.isCancelled { return }
                await self.clock.sleep(seconds: self.nextInterval)
            }
        }
    }

    public func stop() {
        loopTask?.cancel()
        loopTask = nil
    }

    var nextInterval: Double {
        if let d = state.disk, d.freeGB < state.settings.warnGB { return Self.fastInterval }
        return Self.normalInterval
    }

    /// Awaits whatever run a synchronous action (answer, cleanAllNow, runSingle) started.
    public func waitForActions() async {
        while let t = actionTask {
            await t.value
            if actionTask == t { actionTask = nil }
        }
    }

    private var isBusy: Bool {
        if runInProgress { return true }
        switch state.phase {
        case .asking, .cleaning: return true
        default: return false
        }
    }

    // MARK: - Monitoring

    /// One monitoring iteration.
    public func tick() async {
        let now = clock.now()
        switch state.phase {
        case .cooldown(let until), .snoozed(let until):
            if now >= until { state.phase = .monitoring }
        default: break
        }

        let reading: DiskReading
        do {
            reading = try disk.read()
        } catch {
            state.lastError = "Could not read free space: \(error.localizedDescription)"
            diskReadFailed = true
            return
        }
        state.disk = reading
        // Clear only our own disk-read error; other errors (root helper, login item) belong to the app.
        if diskReadFailed { state.lastError = nil; diskReadFailed = false }

        // An unanswered automatic question: if whatever was busy has finished, stop asking and clean.
        if case .asking = state.phase, let p = pending, p.trigger == .automatic, !runInProgress,
           !(state.settings.orbMode == .confirmFirst && p.held.contains(.orbstack)) {
            let report = await probe.probe()
            if case .asking = state.phase, pending != nil, Set(p.candidates).isDisjoint(with: report.busy) {
                pending = nil
                notifier.withdrawQuestion()
                state.activity = report
                await execute(trigger: .automatic, toRun: p.candidates, held: [])
            }
            return
        }

        guard state.phase == .monitoring, !runInProgress else { lowStreak = 0; return }
        if reading.freeGB < state.settings.thresholdGB { lowStreak += 1 } else { lowStreak = 0 }
        guard state.settings.autoCleanEnabled, lowStreak >= 2 else { return }
        lowStreak = 0
        await beginRun(trigger: .automatic, candidates: enabledCandidates)
    }

    private var enabledCandidates: [CleanerID] {
        CleanerID.allCases.filter { state.settings.enabledCleaners.contains($0) }
    }

    // MARK: - Starting a run

    private func beginRun(trigger: RunTrigger, candidates: [CleanerID]) async {
        guard !isBusy, !candidates.isEmpty else { return }
        runInProgress = true
        var report = await probe.probe()

        var heldSet = Set(candidates).intersection(report.busy)
        if trigger == .automatic, state.settings.orbMode == .confirmFirst, candidates.contains(.orbstack) {
            heldSet.insert(.orbstack)
            if !report.busy.contains(.orbstack) {
                report.busy.insert(.orbstack)
                report.reasons[.orbstack] = "OrbStack full reset waits for your OK (confirm-first mode)."
            }
        }
        state.activity = report
        let held = candidates.filter { heldSet.contains($0) }

        if held.isEmpty {
            await execute(trigger: trigger, toRun: candidates, held: [])
            return
        }

        resetSteps()
        for c in candidates {
            state.steps[c] = heldSet.contains(c) ? .held(report.reasons[c] ?? "In use") : .pending
        }
        pending = PendingRun(trigger: trigger, candidates: candidates, held: held)
        state.phase = .asking(report)
        runInProgress = false
        notifier.post(.question(report, freeBytes: currentFree()))
    }

    public func answer(_ answer: UserAnswer) {
        guard case .asking = state.phase, let p = pending else { return }
        pending = nil
        notifier.withdrawQuestion()
        switch answer {
        case .notNow:
            // "Not now" to a manual run is just a cancel; only automatic questions snooze.
            state.phase = p.trigger == .automatic
                ? .snoozed(until: clock.now().addingTimeInterval(state.settings.snoozeMinutes * 60))
                : .monitoring
            resetSteps()
        case .cleanEverything:
            runInProgress = true
            actionTask = Task { await self.execute(trigger: p.trigger, toRun: p.candidates, held: []) }
        case .skipBusy:
            let toRun = p.candidates.filter { !p.held.contains($0) }
            if toRun.isEmpty {
                resetSteps()
                for c in p.held { state.steps[c] = .skipped("in use") }
                state.phase = p.trigger == .automatic
                    ? .cooldown(until: clock.now().addingTimeInterval(state.settings.cooldownHours * 3600))
                    : .monitoring
                return
            }
            runInProgress = true
            actionTask = Task { await self.execute(trigger: p.trigger, toRun: toRun, held: p.held) }
        }
    }

    public func cleanAllNow() {
        guard !isBusy else { return }
        let candidates = enabledCandidates
        actionTask = Task { await self.beginRun(trigger: .manual, candidates: candidates) }
    }

    public func runSingle(_ cleaner: CleanerID) {
        guard !isBusy else { return }
        actionTask = Task { await self.beginRun(trigger: .manual, candidates: [cleaner]) }
    }

    public func stopAfterCurrentStep() {
        if case .cleaning = state.phase { state.stopRequested = true }
    }

    // MARK: - Running

    private func execute(trigger: RunTrigger, toRun: [CleanerID], held: [CleanerID]) async {
        runInProgress = true
        defer { runInProgress = false }
        let settings = state.settings
        let started = clock.now()
        let freeBefore = (try? disk.read())?.freeBytes ?? currentFree()

        resetSteps()
        for c in toRun { state.steps[c] = .pending }
        for c in held { state.steps[c] = .skipped("in use") }
        state.freedThisRun = 0
        state.logTail = []
        state.stopRequested = false
        state.phase = .cleaning(trigger, current: nil)
        notifier.post(.cleaningStarted(trigger))

        var results: [CleanerResult] = []
        var ranAny = false
        for c in CleanerID.allCases {
            if held.contains(c) {
                results.append(CleanerResult(cleaner: c, outcome: .skipped("in use")))
                continue
            }
            guard toRun.contains(c) else { continue }

            if ranAny, let reason = stopReason(settings) {
                state.steps[c] = .skipped(reason)
                results.append(CleanerResult(cleaner: c, outcome: .skipped(reason)))
                continue
            }

            state.phase = .cleaning(trigger, current: c)
            state.steps[c] = .running
            state.logTail = []
            logGeneration += 1
            let gen = logGeneration
            let before = try? disk.read()
            let stepStart = clock.now()

            var result = await runner.run(c, settings: settings) { [weak self] line in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.appendLog(line, generation: gen) }
                }
            }
            ranAny = true

            let after = try? disk.read()
            var freed: Int64 = 0
            if let b = before, let a = after { freed = max(0, a.freeBytes - b.freeBytes) }
            result.cleaner = c
            result.freedBytes = freed
            if result.seconds <= 0 { result.seconds = max(0, clock.now().timeIntervalSince(stepStart)) }
            results.append(result)

            switch result.outcome {
            case .success: state.steps[c] = .done(freedBytes: freed)
            case .failed(let why): state.steps[c] = .failed(why)
            case .skipped(let why): state.steps[c] = .skipped(why)
            }
            state.freedThisRun += freed
            if let a = after { state.disk = a }
        }

        let freeAfter = (try? disk.read())?.freeBytes ?? currentFree()
        if let a = try? disk.read() { state.disk = a }
        let record = RunRecord(date: started, trigger: trigger,
                               freeBytesBefore: freeBefore, freeBytesAfter: freeAfter, results: results)
        historyStore.append(record)
        state.history = historyStore.recent(limit: Self.historyLimit)
        notifier.post(.cleaningFinished(record))

        switch trigger {
        case .automatic:
            state.phase = .cooldown(until: clock.now().addingTimeInterval(settings.cooldownHours * 3600))
            if Double(freeAfter) / 1_073_741_824 < settings.thresholdGB {
                notifier.post(.stillLow(freeBytes: freeAfter))
            }
        case .manual:
            state.phase = .monitoring
        }
        state.stopRequested = false
        lowStreak = 0
    }

    private func stopReason(_ settings: Settings) -> String? {
        if state.stopRequested { return "stopped" }
        if let target = settings.stopAtTargetGB, let d = try? disk.read(), d.freeGB >= target {
            return "target reached"
        }
        return nil
    }

    private func appendLog(_ line: String, generation: Int) {
        guard generation == logGeneration, case .cleaning = state.phase else { return }
        state.logTail.append(line)
        if state.logTail.count > Self.logTailLimit {
            state.logTail.removeFirst(state.logTail.count - Self.logTailLimit)
        }
    }

    private func resetSteps() {
        for c in CleanerID.allCases { state.steps[c] = .idle }
    }

    private func currentFree() -> Int64 { state.disk?.freeBytes ?? 0 }

    // MARK: - Estimates, settings, daemon

    private var lastEstimateRefresh: Date?
    public static let estimateMinInterval: Double = 120

    /// Called by the interface every time the popover opens, so it is throttled
    /// and never runs during a clean (estimates shell out to du and pnpm).
    public func refreshEstimates() {
        refreshEstimates(force: false)
    }

    /// `force` skips the throttle (used after a permission was granted, so rows that were
    /// skipped get estimates at once). Still never runs during a clean.
    public func refreshEstimates(force: Bool) {
        guard !isBusy else { return }
        if !force, let last = lastEstimateRefresh, clock.now().timeIntervalSince(last) < Self.estimateMinInterval { return }
        lastEstimateRefresh = clock.now()
        Task {
            await self.refreshEstimatesNow()
            self.state.rootDaemon = await self.runner.rootDaemonStatus()
        }
    }

    public func refreshEstimatesNow() async {
        if !isBusy { resetSteps() }
        let settings = state.settings
        for c in CleanerID.allCases where settings.enabledCleaners.contains(c) {
            if let bytes = await runner.estimate(c, settings: settings) {
                state.estimates[c] = bytes
            } else {
                state.estimates[c] = nil
            }
        }
    }

    public func updateSettings(_ settings: Settings) {
        settingsStore.save(settings)
        state.settings = settings
    }

    public func registerRootDaemon() {
        Task {
            await self.registerDaemon()
            self.state.rootDaemon = await self.runner.rootDaemonStatus()
        }
    }

    public func unregisterRootDaemon() {
        Task {
            await self.unregisterDaemon()
            self.state.rootDaemon = await self.runner.rootDaemonStatus()
        }
    }
}
