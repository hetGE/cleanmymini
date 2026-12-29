import Foundation
import CleanCore

/// The engine. The only writer of `AppState`.
@MainActor
public final class Coordinator: AppActions {
    public let state: AppState
    let disk: DiskSpaceReading
    let probe: ActivityProbing
    private let runner: CleanerRunning
    private let settingsStore: SettingsStoring
    private let historyStore: HistoryStoring
    private let logStore: LogStoring
    private let totalsStore: TotalsStoring
    private let trendStore: TrendStoring
    /// The calendar scheduled cleans are reckoned in (time zone and DST rules; follows the Mac's).
    private let calendar: Calendar
    /// Dry run: one line per decision about the schedule and the trend (stderr).
    public var trace: ((String) -> Void)?
    private let notifier: Notifying
    let clock: CleanCore.Clock
    private let registerDaemon: () async -> Void
    private let unregisterDaemon: () async -> Void
    /// What is on this Mac; nil: availability comes from the runner alone.
    private let detector: ToolDetecting?

    public static let logTailLimit = 200
    public static let historyLimit = 50
    public static let normalInterval: Double = 60
    public static let fastInterval: Double = 15
    /// A question about a clean started by hand that nobody answers is withdrawn after this long,
    /// so it cannot hold off low-space and scheduled cleans for good.
    public static let manualQuestionLimit: Double = 3600

    private struct PendingRun {
        var trigger: RunTrigger
        var candidates: [CleanerID]
        var held: [CleanerID]
        var scope: [CleanerID]
        /// Tells this question from a later one (a check made before an await must find the same one after).
        let id = UUID()
        var askedAt: Date
    }

    private var loopTask: Task<Void, Never>?
    /// The task executing the current (or last) run started from a synchronous action.
    public private(set) var actionTask: Task<Void, Never>?
    private var lowStreak = 0
    private var diskReadFailed = false
    private var pending: PendingRun?
    var runInProgress = false
    /// Told about every step, output line and result of the clean or preview a remote request
    /// (command line, Shortcuts) is following; nil otherwise. See `Coordinator+Remote.swift`.
    var runObserver: ((RunEvent) -> Void)?
    /// A remote clean is waiting for busy cleaners (`--wait`); `remoteStop` ends the wait.
    var remoteWaiting = false
    /// A remote clean is checking availability and probing before it starts.
    var remoteStarting = false
    /// `remoteStop` arrived while a remote clean waited or was starting.
    var remoteStopRequested = false
    private var logGeneration = 0
    /// The re-measuring started when the last run finished (tests await it).
    public private(set) var estimateTask: Task<Void, Never>?

    public init(state: AppState,
                disk: DiskSpaceReading,
                probe: ActivityProbing,
                runner: CleanerRunning,
                settingsStore: SettingsStoring,
                history: HistoryStoring,
                logStore: LogStoring = InMemoryLogStore(),
                totals: TotalsStoring = InMemoryTotalsStore(),
                trend: TrendStoring = InMemoryTrendStore(),
                calendar: Calendar = .autoupdatingCurrent,
                notifier: Notifying,
                clock: CleanCore.Clock,
                registerDaemon: @escaping () async -> Void = {},
                unregisterDaemon: @escaping () async -> Void = {},
                detector: ToolDetecting? = nil) {
        self.detector = detector
        self.state = state
        self.disk = disk
        self.probe = probe
        self.runner = runner
        self.settingsStore = settingsStore
        self.historyStore = history
        self.logStore = logStore
        self.totalsStore = totals
        self.trendStore = trend
        self.calendar = calendar
        self.notifier = notifier
        self.clock = clock
        self.registerDaemon = registerDaemon
        self.unregisterDaemon = unregisterDaemon
        state.history = history.recent(limit: Self.historyLimit)
        state.settings = Self.migrated(settingsStore.load(), store: settingsStore, hasHistory: !state.history.isEmpty)
        CleanerRegistry.install(state.settings.customCleaners)
        let logs = Self.recovered(logStore.loadAll())
        state.logs = logs
        state.runCleaners = Self.latestRun(logs)
        state.now = { [clock] in clock.now() }
        state.totals = Self.loadedTotals(totals, history: history)
        state.trend = TrendRules.pruned(trend.load(), now: clock.now())
        updateScheduleNext()
    }

    /// The running totals, caught up with the history (a clean recorded after the totals were last
    /// written), or built from the whole history the first time (an install from before 0.6).
    nonisolated static func loadedTotals(_ store: TotalsStoring, history: HistoryStoring) -> CleaningTotals {
        let all = history.recent(limit: Int.max)
        let totals: CleaningTotals
        if let stored = store.load() {
            totals = stored.catchingUp(with: all)
            if totals != stored { store.save(totals) }
        } else {
            totals = CleaningTotals.of(all)
            store.save(totals)
        }
        return totals
    }

    /// Settings from an install that cleaned before 0.2 (it has history but no review flag): that
    /// user has already seen what a clean does, so the first-preview rule does not apply. If they
    /// never saved settings, their OrbStack step kept 0.1's default, the full reset; it stays so.
    /// Saved once, so later launches decode the flag. A fresh install is left as it is.
    ///
    /// The cleaners added in 0.4 and later are on in a new install's defaults; an install that
    /// cleaned before but never saved settings gets them off (and announced), like an install
    /// whose saved settings predate them (see `Settings.init(from:)`).
    static func migrated(_ loaded: Settings, store: SettingsStoring, hasHistory: Bool) -> Settings {
        guard !loaded.cleaningReviewed, hasHistory else { return loaded }
        var s = loaded
        s.cleaningReviewed = true
        if !store.hasSavedSettings {
            s.orbMode = OrbMode.legacyDefault
            s.applyUpgradeDefaults()
        }
        store.save(s)
        return s
    }

    /// A log saved while its cleaner was still running means the app died mid-run.
    static let interruptedReason = "Interrupted: the app quit during this step"

    static func recovered(_ logs: [CleanerID: CleanerLog]) -> [CleanerID: CleanerLog] {
        logs.mapValues { log in
            guard log.finishedAt == nil else { return log }
            var l = log
            l.finishedAt = l.startedAt
            l.outcome = .failed(interruptedReason)
            return l
        }
    }

    /// Cleaners of the most recently started run among `logs`, in run order.
    static func latestRun(_ logs: [CleanerID: CleanerLog]) -> [CleanerID] {
        guard let newest = logs.values.max(by: { $0.startedAt < $1.startedAt }) else { return [] }
        return CleanerID.allCases.filter { logs[$0]?.runID == newest.runID }
    }

    /// Waits for the estimates being re-measured after the last run (tests).
    public func waitForEstimates() async {
        await estimateTask?.value
    }

    // MARK: - Lifecycle

    public func start() {
        guard loopTask == nil else { return }
        refreshTask = Task { [weak self] in
            guard let self else { return }
            self.state.rootDaemon = await self.runner.rootDaemonStatus()
            await self.refreshEstimatesNow()        // also reads which cleaners are available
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

    /// Set by the updater while it swaps the app bundle (0.9): no clean or preview may start then,
    /// since its scripts would come from a bundle being replaced.
    public var holdForUpdate = false

    var isBusy: Bool {
        if runInProgress || state.previewInProgress || holdForUpdate { return true }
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
            // Ends when due, or at once when it reaches further ahead than it could ever have been
            // set (the clock was ahead when it started and has been set back since).
            let longest = max(state.settings.cooldownHours * 3600, state.settings.snoozeMinutes * 60)
            if now >= until || until.timeIntervalSince(now) > longest { state.phase = .monitoring }
        case .asking:
            // A question about a clean started by hand is the user's; left open, it is withdrawn.
            if let p = pending, !p.trigger.isUnattended, !runInProgress,
               now.timeIntervalSince(p.askedAt) >= Self.manualQuestionLimit || now < p.askedAt {
                answer(.notNow)
            }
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
        recordTrend(reading, clean: false)
        // Clear only our own disk-read error; other errors (root helper, login item) belong to the app.
        if diskReadFailed { state.lastError = nil; diskReadFailed = false }

        // An unanswered automatic question: if whatever was busy has finished, stop asking and clean.
        if case .asking = state.phase, let p = pending, p.trigger.isUnattended, !runInProgress,
           !(state.settings.orbMode == .confirmFirst && p.held.contains(.orbstack)) {
            var report = await probe.probe()
            dropStepsLeftToMole(&report)
            if case .asking = state.phase, pending?.id == p.id, !runInProgress, Set(p.candidates).isDisjoint(with: report.busy) {
                pending = nil
                notifier.withdrawQuestion()
                state.activity = report
                await execute(trigger: p.trigger, toRun: p.candidates, held: [], scope: p.scope)
            }
            return
        }

        guard state.phase == .monitoring, !runInProgress, !state.previewInProgress else { lowStreak = 0; return }
        if reading.freeGB < state.settings.thresholdGB { lowStreak += 1 } else { lowStreak = 0 }
        if state.settings.autoCleanEnabled, lowStreak >= 2 {
            lowStreak = 0
            // Fresh install: the first automatic clean waits until a preview was seen (or the user
            // allowed automatic cleaning). Say so once per launch; the popover keeps saying it.
            guard state.settings.cleaningReviewed else {
                if !previewFirstPosted {
                    previewFirstPosted = true
                    notifier.post(.previewFirst(freeBytes: reading.freeBytes))
                }
                return
            }
            await refreshAvailability()
            await beginRun(trigger: .automatic, candidates: automaticCandidates, scope: availableCleaners)
            return
        }
        await runScheduleIfDue(now: now)
    }

    // MARK: - Schedule

    /// The slot the scheduled clean being started or asked about is for.
    private var scheduledSlot: Date?
    private var lastScheduleTrace: String?

    private func traceSchedule(_ line: String) {
        guard line != lastScheduleTrace else { return }
        lastScheduleTrace = line
        trace?("schedule: " + line)
    }

    /// "2027-01-03T03:00:00+11:00" in the calendar's time zone (dry-run traces).
    private func stamp(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.timeZone = calendar.timeZone
        return f.string(from: d)
    }

    /// A scheduled clean waits until this long after the start of the latest clean (any clean,
    /// also one started by hand): the cooldown.
    private var scheduleNotBefore: Date? {
        // A clean dated in the future (the clock was set back since) holds nothing back.
        guard let last = state.history.first, last.date <= clock.now() else { return nil }
        let seconds = last.results.reduce(0) { $0 + max(0, $1.seconds) }
        return last.date.addingTimeInterval(seconds + state.settings.cooldownHours * 3600)
    }

    /// Records `slot` as dealt with (saved at once, so a quit or crash does not repeat it).
    private func setScheduleLastSlot(_ slot: Date) {
        var s = state.settings
        guard s.scheduleLastSlot != slot else { return }
        s.scheduleLastSlot = slot
        settingsStore.save(s)
        state.settings = s
    }

    /// Recomputes `state.scheduleNext` (the panel and Settings show it).
    func updateScheduleNext() {
        let s = state.settings
        let next = ScheduleCalendar.nextRun(s.schedule, lastSlot: s.scheduleLastSlot, now: clock.now(),
                                            notBefore: scheduleNotBefore, calendar: calendar)
        if state.scheduleNext != next { state.scheduleNext = next }
    }

    /// The scheduled clean, when a slot is owed: through the same path as a low-space clean (first
    /// preview, busy check and question, commands not yet run by hand left out, minimums), never
    /// within the cooldown of another clean. Missed slots (asleep, off, not running) give one clean.
    private func runScheduleIfDue(now: Date) async {
        defer { updateScheduleNext() }
        let s = state.settings
        guard s.schedule.isOn else { return }
        let last = ScheduleCalendar.normalizedLastSlot(s.scheduleLastSlot, now: now)
        if last != s.scheduleLastSlot {
            traceSchedule(s.scheduleLastSlot == nil ? "counting from \(stamp(last))" : "last slot \(stamp(s.scheduleLastSlot!)) is in the future (clock set back); counting from \(stamp(last))")
            setScheduleLastSlot(last)
        }
        guard let slot = ScheduleCalendar.dueSlot(s.schedule, lastSlot: last, now: now, calendar: calendar) else {
            if let next = ScheduleCalendar.nextSlot(after: now, s.schedule, calendar: calendar) { traceSchedule("next slot \(stamp(next))") }
            return
        }
        if let notBefore = scheduleNotBefore, now < notBefore {
            traceSchedule("slot \(stamp(slot)) is owed; waits for the cooldown after the last clean, until \(stamp(notBefore))")
            return
        }
        guard state.settings.cleaningReviewed else {
            traceSchedule("slot \(stamp(slot)) is owed; waits for the first preview")
            return
        }
        await refreshAvailability()
        let candidates = automaticCandidates
        guard !candidates.isEmpty else {
            traceSchedule("slot \(stamp(slot)): no cleaner to run; marked done")
            setScheduleLastSlot(slot)
            return
        }
        traceSchedule("slot \(stamp(slot)) is owed; starting a scheduled clean at \(stamp(now))")
        scheduledSlot = slot
        await beginRun(trigger: .scheduled, candidates: candidates, scope: availableCleaners)
    }

    // MARK: - Free space trend

    /// Adds a reading to the trend (at most hourly, or always right after a clean) and saves it.
    private func recordTrend(_ reading: DiskReading, clean: Bool) {
        let now = clock.now()
        // The clock went back: readings dated later than now are dropped by `appending`.
        guard clean || TrendRules.wantsSample(state.trend, now: now)
                || (state.trend.last.map { $0.date > now } ?? false) else { return }
        state.trend = TrendRules.appending(FreeSpaceSample(date: now, freeBytes: reading.freeBytes, clean: clean), to: state.trend)
        trendStore.save(state.trend)
    }

    /// Busy cleaners whose every pile Mole takes in this clean are not busy for the app: their step
    /// does nothing (Mole's own build check covers what it removes).
    func dropStepsLeftToMole(_ report: inout ActivityReport) {
        let settings = runSettings(report)
        for c in report.busy where c != .mole
            && CleanerRegistry.entirelyLeftToMole(c, settings: settings, moleInstalled: state.moleTakesPiles) {
            report.busy.remove(c)
            report.reasons[c] = nil
        }
    }

    /// The settings a clean (or preview) starting now is handed: the stored ones, plus the piles
    /// Mole will skip because its own activity check trips (Xcode open): the app's step takes those.
    func runSettings(_ report: ActivityReport?) -> Settings {
        var s = state.settings
        if state.moleTakesPiles {
            s.moleSkippedPiles = CleanerRegistry.pilesMoleSkips(runningProcesses: report?.processNames ?? [])
        }
        return s
    }

    /// Enabled cleaners that can run on this Mac, in run order.
    var enabledCandidates: [CleanerID] {
        availableCleaners.filter { state.settings.enabledCleaners.contains($0) }
    }

    /// What an automatic clean may run: a custom command joins only after it ran once by hand.
    private var automaticCandidates: [CleanerID] {
        enabledCandidates.filter { state.settings.custom($0)?.allowedInAutomaticCleaning ?? true }
    }

    /// Why an enabled cleaner is not part of this clean.
    private func notRunReason(_ c: CleanerID, trigger: RunTrigger) -> String {
        if !trigger.isByHand, state.settings.enabledCleaners.contains(c),
           let custom = state.settings.custom(c), !custom.allowedInAutomaticCleaning {
            return LogLines.notRunByHandYet
        }
        return "disabled"
    }

    /// Cleaners that are not unavailable (e.g. Mole when it is not installed), in run order.
    var availableCleaners: [CleanerID] {
        CleanerID.allCases.filter { state.unavailable[$0] == nil }
    }

    /// Looks at what is on this Mac (when a detector was given), asks the runner which cleaners
    /// can run, and publishes both. A cleaner whose tool is not installed is unavailable.
    public func refreshAvailability() async {
        var detected: Detected? = nil
        if let detector {
            let found = await detector.detect()
            detected = found
            if state.detected != found { state.detected = found }
        }
        var out: [CleanerID: String] = [:]
        for c in CleanerID.allCases {
            if let why = await runner.availability(c) ?? detected?.unavailableReason(c) { out[c] = why }
        }
        if state.unavailable != out { state.unavailable = out }
        for c in out.keys { state.estimates[c] = nil }
    }

    // MARK: - Starting a run

    /// - Parameter scope: the cleaners the run is about, shown in the log window: every available
    ///   cleaner for a full clean (disabled ones get a "skipped" log), the one cleaner for a single run.
    private func beginRun(trigger: RunTrigger, candidates: [CleanerID], scope: [CleanerID]) async {
        guard !isBusy, !candidates.isEmpty else { return }
        runInProgress = true
        await settleEstimates()
        var report = await probe.probe()
        // A step that leaves everything to Mole does nothing, so its tool being busy is no reason to ask.
        dropStepsLeftToMole(&report)

        var heldSet = Set(candidates).intersection(report.busy)
        if trigger.isUnattended, state.settings.orbMode == .confirmFirst, candidates.contains(.orbstack) {
            heldSet.insert(.orbstack)
            if !report.busy.contains(.orbstack) {
                report.busy.insert(.orbstack)
                report.reasons[.orbstack] = "OrbStack full reset waits for your OK (confirm-first mode)."
            }
        }
        state.activity = report
        let held = candidates.filter { heldSet.contains($0) }

        if held.isEmpty {
            await execute(trigger: trigger, toRun: candidates, held: [], scope: scope)
            return
        }

        resetSteps()
        for c in candidates {
            state.steps[c] = heldSet.contains(c) ? .held(report.reasons[c] ?? "In use") : .pending
        }
        pending = PendingRun(trigger: trigger, candidates: candidates, held: held, scope: scope, askedAt: clock.now())
        state.askingFor = trigger
        state.phase = .asking(report)
        runInProgress = false
        notifier.post(.question(report, freeBytes: currentFree(), scheduled: trigger == .scheduled))
    }

    public func answer(_ answer: UserAnswer) {
        guard case .asking = state.phase, let p = pending else { return }
        pending = nil
        notifier.withdrawQuestion()
        switch answer {
        case .notNow:
            // "Not now" to a manual run is just a cancel; only automatic questions snooze.
            state.phase = p.trigger.isUnattended
                ? .snoozed(until: clock.now().addingTimeInterval(state.settings.snoozeMinutes * 60))
                : .monitoring
            resetSteps()
        case .cleanEverything:
            runInProgress = true
            actionTask = Task { await self.execute(trigger: p.trigger, toRun: p.candidates, held: [], scope: p.scope) }
        case .skipBusy:
            let toRun = p.candidates.filter { !p.held.contains($0) }
            if toRun.isEmpty {
                resetSteps()
                for c in p.held { state.steps[c] = .skipped("in use") }
                writeNotRunLogs(scope: p.scope, held: p.held, trigger: p.trigger)
                if p.trigger == .scheduled { markScheduledSlotDone() }
                state.phase = p.trigger.isUnattended
                    ? .cooldown(until: clock.now().addingTimeInterval(state.settings.cooldownHours * 3600))
                    : .monitoring
                return
            }
            runInProgress = true
            actionTask = Task { await self.execute(trigger: p.trigger, toRun: toRun, held: p.held, scope: p.scope) }
        }
    }

    public func cleanAllNow() {
        guard !isBusy else { return }
        // Fresh install: the first manual clean shows what it would remove first.
        guard state.settings.cleaningReviewed else { preview(nil); return }
        // Held from the click on, so nothing else starts while availability is read.
        runInProgress = true
        actionTask = Task {
            await self.refreshAvailability()
            self.runInProgress = false
            await self.beginRun(trigger: .manual, candidates: self.enabledCandidates, scope: self.availableCleaners)
        }
    }

    public func runSingle(_ cleaner: CleanerID) {
        guard !isBusy, state.unavailable[cleaner] == nil else { return }
        guard state.settings.cleaningReviewed else { preview(cleaner); return }
        runInProgress = true
        actionTask = Task {
            await self.refreshAvailability()
            self.runInProgress = false
            guard self.state.unavailable[cleaner] == nil else { return }
            await self.beginRun(trigger: .manual, candidates: [cleaner], scope: [cleaner])
        }
    }

    // MARK: - Preview

    /// Posted at most once per launch (see `tick`).
    private var previewFirstPosted = false
    private var previewGeneration = 0

    public func preview(_ cleaner: CleanerID?) {
        guard !isBusy else { return }
        if let cleaner, state.unavailable[cleaner] != nil { return }
        // Marks the preview as running at once, so a second click or a tick cannot start anything.
        let scope: PreviewScope = cleaner.map { .single($0) } ?? .all
        state.preview = PreviewRun(scope: scope, cleaners: cleaner.map { [$0] } ?? [], startedAt: clock.now())
        actionTask = Task { await self.runPreview(scope) }
    }

    public func allowAutomaticCleaning() {
        guard !state.settings.cleaningReviewed else { return }
        var s = state.settings
        s.cleaningReviewed = true
        updateSettings(s)
    }

    /// Lists every cleaner of `scope` through the runner's read-only preview. Nothing is written to
    /// the history or to the cleaners' saved logs; the estimates take the measured figures.
    /// - Parameter only: a remote preview of some cleaners (those of them that can run here).
    func runPreview(_ scope: PreviewScope, only: [CleanerID]? = nil) async {
        guard var run = state.preview, run.isRunning, run.scope == scope else { return }
        await refreshAvailability()
        switch scope {
        case .all: run.cleaners = only.map { list in availableCleaners.filter(list.contains) } ?? enabledCandidates
        case .single(let c): run.cleaners = state.unavailable[c] == nil ? [c] : []
        }
        var report = await probe.probe()
        dropStepsLeftToMole(&report)
        for c in run.cleaners where report.busy.contains(c) {
            run.busy[c] = report.reasons[c] ?? "\(c.title) is in use"
        }
        state.activity = report
        state.preview = run
        let settings = runSettings(report)

        for c in run.cleaners {
            guard state.preview?.id == run.id else { return }
            previewGeneration += 1
            let gen = previewGeneration
            let start = clock.now()
            var log = CleanerLog(cleaner: c, runID: run.id, trigger: .manual, startedAt: start)
            log.append(LogLines.previewStarted(start))
            if let busy = run.busy[c] { log.append(LogLines.previewBusy(busy)) }
            state.preview?.logs[c] = log
            runObserver?(.previewStarted(c))

            var result = await runner.preview(c, settings: settings) { [weak self] line in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.appendPreviewLine(line, generation: gen, cleaner: c) }
                }
            }
            await Self.drainMainQueue()
            result.cleaner = c
            let end = clock.now()
            if result.seconds <= 0 { result.seconds = max(0, end.timeIntervalSince(start)) }
            if var finished = state.preview?.logs[c], state.preview?.id == run.id {
                finished.append(LogLines.previewFinished(result, seconds: end.timeIntervalSince(start)))
                finished.finishedAt = end
                finished.outcome = result.outcome
                finished.freedBytes = result.bytes ?? 0
                state.preview?.logs[c] = finished
                state.preview?.results[c] = result
                runObserver?(.previewFinished(result))
            }
            // The preview measured this cleaner just now: the row shows the same figure.
            if result.outcome == .success, let bytes = result.bytes, result.bound != .atMost {
                state.estimates[c] = bytes
                lastEstimated[c] = end
            }
        }
        guard state.preview?.id == run.id else { return }
        state.preview?.finishedAt = clock.now()
        // A preview was seen. One asked for by a script or a shortcut does not count: the first
        // clean waits until the user has looked at a preview in the app (or allowed it).
        if !run.cleaners.isEmpty, !run.remote { allowAutomaticCleaning() }
    }

    private func appendPreviewLine(_ line: String, generation: Int, cleaner: CleanerID) {
        guard generation == previewGeneration, state.preview?.logs[cleaner]?.isRunning == true else { return }
        state.preview?.logs[cleaner]?.append(line)
        runObserver?(.line(cleaner, line))
    }

    public func stopAfterCurrentStep() {
        if case .cleaning = state.phase { state.stopRequested = true }
    }

    // MARK: - Running

    /// - Parameter leftOut: cleaners of the run that do not run, with the reason (a remote clean:
    ///   OrbStack's full reset without the flag that allows it, a command not yet run by hand).
    @discardableResult
    func execute(trigger: RunTrigger, toRun: [CleanerID], held: [CleanerID], scope: [CleanerID],
                 leftOut: [CleanerID: String] = [:]) async -> RunRecord {
        runInProgress = true
        defer { runInProgress = false }
        if trigger == .scheduled { markScheduledSlotDone() }
        let settings = runSettings(state.activity)
        let runID = UUID()
        // Minimums apply to a clean of several cleaners; a cleaner run on its own always runs.
        let appliesMinimums = Set(scope).union(toRun).count > 1
        let started = clock.now()
        let freeBefore = (try? disk.read())?.freeBytes ?? currentFree()

        resetSteps()
        for c in toRun { state.steps[c] = .pending }
        for c in held { state.steps[c] = .skipped("in use") }
        state.freedThisRun = 0
        state.logTail = []
        state.stopRequested = false
        // Everything the log window lists: the scope plus anything run or held outside it.
        let inRun = Set(scope).union(toRun).union(held).union(leftOut.keys).filter { state.unavailable[$0] == nil }
        state.runCleaners = CleanerID.allCases.filter(inRun.contains)
        state.phase = .cleaning(trigger, current: nil)
        notifier.post(.cleaningStarted(trigger))

        var results: [CleanerResult] = []
        var ran: [CleanerID] = []
        for c in CleanerID.allCases where inRun.contains(c) {
            if held.contains(c) {
                results.append(CleanerResult(cleaner: c, outcome: .skipped("in use"), name: customName(c)))
                writeNotRunLog(c, reason: "in use", runID: runID, trigger: trigger)
                continue
            }
            if let reason = leftOut[c] {
                state.steps[c] = .skipped(reason)
                results.append(CleanerResult(cleaner: c, outcome: .skipped(reason), name: customName(c)))
                writeNotRunLog(c, reason: reason, runID: runID, trigger: trigger)
                continue
            }
            guard toRun.contains(c) else {
                writeNotRunLog(c, reason: notRunReason(c, trigger: trigger), runID: runID, trigger: trigger)
                continue
            }

            if !ran.isEmpty, let reason = stopReason(settings) {
                state.steps[c] = .skipped(reason)
                results.append(CleanerResult(cleaner: c, outcome: .skipped(reason), name: customName(c)))
                writeNotRunLog(c, reason: reason, runID: runID, trigger: trigger)
                continue
            }

            if appliesMinimums, let reason = minimumReason(c, settings: settings) {
                state.steps[c] = .skipped(reason)
                results.append(CleanerResult(cleaner: c, outcome: .skipped(reason), name: customName(c)))
                writeNotRunLog(c, reason: reason, runID: runID, trigger: trigger)
                continue
            }

            state.phase = .cleaning(trigger, current: c)
            state.steps[c] = .running
            state.logTail = []
            logGeneration += 1
            let gen = logGeneration
            let before = try? disk.read()
            let stepStart = clock.now()
            var log = CleanerLog(cleaner: c, runID: runID, trigger: trigger, startedAt: stepStart)
            log.append(LogLines.started(stepStart, trigger: trigger))
            state.logs[c] = log
            runObserver?(.stepStarted(c))

            var result = await runner.run(c, settings: settings) { [weak self] line in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.appendLog(line, generation: gen, cleaner: c) }
                }
            }
            // Lines are delivered through the main queue; let the ones already sent arrive
            // before the log is closed.
            await Self.drainMainQueue()
            ran.append(c)

            let after = try? disk.read()
            var freed: Int64 = 0
            if let b = before, let a = after { freed = max(0, a.freeBytes - b.freeBytes) }
            result.cleaner = c
            result.freedBytes = freed
            result.name = customName(c)
            if result.seconds <= 0 { result.seconds = max(0, clock.now().timeIntervalSince(stepStart)) }
            results.append(result)
            if trigger == .manual, result.outcome == .success { markRanByHand(c) }

            switch result.outcome {
            case .success: state.steps[c] = .done(freedBytes: freed)
            case .failed(let why): state.steps[c] = .failed(why)
            case .skipped(let why): state.steps[c] = .skipped(why)
            }
            state.freedThisRun += freed
            if let a = after { state.disk = a }

            if var finished = state.logs[c], finished.runID == runID {
                // Same span as startedAt…finishedAt, so the line and the window's header agree.
                let end = clock.now()
                let span = end.timeIntervalSince(stepStart)
                finished.append(LogLines.finished(result.outcome, seconds: span > 0 ? span : result.seconds, freedBytes: freed))
                finished.finishedAt = end
                finished.outcome = result.outcome
                finished.freedBytes = freed
                state.logs[c] = finished
                logStore.save(finished)
            }
            runObserver?(.stepFinished(result))
        }

        let freeAfter = (try? disk.read())?.freeBytes ?? currentFree()
        if let a = try? disk.read() { state.disk = a }
        let record = RunRecord(id: runID, date: started, trigger: trigger,
                               freeBytesBefore: freeBefore, freeBytesAfter: freeAfter, results: results)
        // A clean usually frees space: settings that could not be saved before are written now.
        settingsStore.retryPendingSave()
        historyStore.append(record)
        state.history = historyStore.recent(limit: Self.historyLimit)
        var totals = state.totals
        totals.add(record)
        state.totals = totals
        totalsStore.save(totals)
        if let a = try? disk.read() { recordTrend(a, clean: true) }
        notifier.post(.cleaningFinished(record))

        switch trigger {
        case .automatic, .scheduled:
            state.phase = .cooldown(until: clock.now().addingTimeInterval(settings.cooldownHours * 3600))
            if trigger == .automatic, ByteSize.gigabytes(freeAfter) < settings.thresholdGB {
                notifier.post(.stillLow(freeBytes: freeAfter))
            }
        case .manual, .commandLine, .shortcut:
            state.phase = .monitoring
        }
        updateScheduleNext()
        state.stopRequested = false
        lowStreak = 0
        remeasure(ran)
        runObserver?(.finished(record))
        return record
    }

    /// Lets every block already queued on the main queue run (output lines in flight).
    private static func drainMainQueue() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { cont.resume() }
        }
    }

    /// The slot of the scheduled clean that is starting (or was answered "skip" with nothing left)
    /// is done: it does not start again.
    private func markScheduledSlotDone() {
        let slot = scheduledSlot ?? clock.now()
        scheduledSlot = nil
        setScheduleLastSlot(max(slot, state.settings.scheduleLastSlot ?? slot))
    }

    /// A finished log with one line, for a cleaner that was part of a run but did not run.
    private func writeNotRunLog(_ c: CleanerID, reason: String, runID: UUID, trigger: RunTrigger) {
        let now = clock.now()
        var why = LogLines.explanation(for: reason)
        if reason == "in use", trigger.isRemote {
            let busy = state.activity?.reasons[c].map { " (\($0))" } ?? ""
            why = "it was in use\(busy), and a clean from \(trigger == .shortcut ? "a shortcut" : "the command line") skips busy cleaners."
        } else if reason == "in use", let busy = state.activity?.reasons[c], !busy.isEmpty {
            why = "you chose to skip it while it was busy (\(busy))."
        }
        let log = CleanerLog(cleaner: c, runID: runID, trigger: trigger, startedAt: now, finishedAt: now,
                             outcome: .skipped(reason),
                             lines: [LogLines.notRun(why, at: now, trigger: trigger)])
        state.logs[c] = log
        logStore.save(log)
    }

    /// "Skip busy" when every candidate was busy: nothing runs, but the log window explains why.
    func writeNotRunLogs(scope: [CleanerID], held: [CleanerID], trigger: RunTrigger) {
        let runID = UUID()
        let inRun = Set(scope).union(held)
        state.runCleaners = CleanerID.allCases.filter(inRun.contains)
        for c in state.runCleaners {
            let reason = held.contains(c) ? "in use" : "disabled"
            writeNotRunLog(c, reason: reason, runID: runID, trigger: trigger)
        }
    }

    /// The name a history entry keeps for a custom cleaner.
    private func customName(_ c: CleanerID) -> String? {
        state.settings.custom(c)?.name
    }

    /// "would free less than 200 MB" when the cleaner's estimate is known and under its minimum.
    /// An unknown estimate runs; so does a step Mole takes entirely (it skips with its own reason).
    func minimumReason(_ c: CleanerID, settings: Settings) -> String? {
        guard let minimum = settings.minimum(c), let estimate = state.estimates[c], estimate < minimum,
              !(c != .mole && CleanerRegistry.entirelyLeftToMole(c, settings: settings, moleInstalled: state.moleTakesPiles))
        else { return nil }
        return LogLines.underMinimum(minimum)
    }

    /// A custom command that finished well in a run started by hand may join automatic cleaning.
    private func markRanByHand(_ c: CleanerID) {
        guard var custom = state.settings.custom(c), custom.kind == .command, !custom.ranByHand,
              let i = state.settings.customCleaners.firstIndex(where: { $0.id == c }) else { return }
        custom.ranByHand = true
        var s = state.settings
        s.customCleaners[i] = custom
        updateSettings(s)
    }

    private func stopReason(_ settings: Settings) -> String? {
        if state.stopRequested { return "stopped" }
        if let target = settings.stopAtTargetGB, let d = try? disk.read(), d.freeGB >= target {
            return "target reached"
        }
        return nil
    }

    private func appendLog(_ line: String, generation: Int, cleaner: CleanerID) {
        guard generation == logGeneration, case .cleaning = state.phase else { return }
        runObserver?(.line(cleaner, line))
        state.logTail.append(line)
        if state.logTail.count > Self.logTailLimit {
            state.logTail.removeFirst(state.logTail.count - Self.logTailLimit)
        }
        if state.logs[cleaner]?.isRunning == true { state.logs[cleaner]?.append(line) }
    }

    func resetSteps() {
        for c in CleanerID.allCases { state.steps[c] = .idle }
    }

    private func currentFree() -> Int64 { state.disk?.freeBytes ?? 0 }

    // MARK: - Estimates, settings, daemon

    private var lastEstimateRefresh: Date?
    /// The estimate refresh in flight (launch, popover opened); a clean waits for it.
    private var refreshTask: Task<Void, Never>?

    /// Estimates are dry runs of the same tools a clean runs: one in flight finishes before a clean
    /// starts. Call with `runInProgress` set (the estimate loops stop starting new ones then).
    func settleEstimates() async {
        await refreshTask?.value
        await estimateTask?.value
    }
    public static let estimateMinInterval: Double = 120
    /// Cleaners whose estimate is expensive: re-measured at most this often, except right after
    /// a run that included them. Mole's dry run takes ~13 s and leaves an npm debug log each time.
    /// The new tools' estimates ask the tool itself (brew cleanup --dry-run, xcrun simctl list, docker system df).
    public static let estimateMinIntervalPerCleaner: [CleanerID: Double] = [
        .mole: 30 * 60, .homebrew: 30 * 60, .xcode: 10 * 60, .docker: 10 * 60, .trash: 10 * 60,
        .systemLeftovers: 10 * 60,
    ]
    /// A custom folder is walked to measure it (sizes and dates of everything inside).
    public static let customEstimateInterval: Double = 10 * 60
    /// When each cleaner was last estimated.
    private var lastEstimated: [CleanerID: Date] = [:]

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
        refreshTask = Task {
            await self.refreshEstimatesNow()
            self.state.rootDaemon = await self.runner.rootDaemonStatus()
        }
    }

    /// After a run: the estimates of the cleaners that ran are out of date (the space is gone),
    /// so drop them at once and measure those cleaners again, ignoring the throttle.
    private func remeasure(_ cleaners: [CleanerID]) {
        guard !cleaners.isEmpty else { return }
        for c in cleaners { state.estimates[c] = nil }
        lastEstimateRefresh = clock.now()
        let settings = state.settings
        estimateTask = Task {
            for c in cleaners where settings.enabledCleaners.contains(c) && self.state.unavailable[c] == nil {
                if self.runInProgress { return }
                self.lastEstimated[c] = self.clock.now()
                let bytes = await self.runner.estimate(c, settings: settings)
                // A newer run may have started meanwhile; its own re-measure will follow.
                guard !self.runInProgress else { return }
                self.state.estimates[c] = bytes
            }
        }
    }

    public func refreshEstimatesNow() async {
        if !isBusy { resetSteps() }
        await refreshAvailability()
        let settings = state.settings
        for c in availableCleaners where settings.enabledCleaners.contains(c) {
            if runInProgress { return }          // a clean is starting; it waits for this one
            if let interval = Self.estimateMinIntervalPerCleaner[c] ?? (c.isCustom ? Self.customEstimateInterval : nil),
               let last = lastEstimated[c],
               clock.now().timeIntervalSince(last) < interval {
                continue                     // keep the cached figure
            }
            lastEstimated[c] = clock.now()
            if let bytes = await runner.estimate(c, settings: settings) {
                state.estimates[c] = bytes
            } else {
                state.estimates[c] = nil
            }
        }
    }

    public func updateSettings(_ settings: Settings) {
        var s = settings
        s.moleSkippedPiles = []                  // decided per clean, never kept
        s.schedule = s.schedule.validated
        // A schedule switched on or changed starts counting now: slots before it are not owed.
        if s.schedule != state.settings.schedule {
            s.scheduleLastSlot = s.schedule.isOn ? clock.now() : nil
        }
        settingsStore.save(s)
        if s.customCleaners != state.settings.customCleaners {
            CleanerRegistry.install(s.customCleaners)
            // A changed custom cleaner is measured again; a removed one has no estimate or row.
            for c in Set(state.settings.customCleaners.map(\.id)) {
                if s.custom(c) != state.settings.custom(c) { state.estimates[c] = nil; lastEstimated[c] = nil }
            }
        }
        // A changed age or log archive switch changes what System leftovers would remove.
        if s.systemLeftoversStaleDays != state.settings.systemLeftoversStaleDays
            || s.systemLeftoversIncludeLogStore != state.settings.systemLeftoversIncludeLogStore {
            lastEstimated[.systemLeftovers] = nil
        }
        state.settings = s
        updateScheduleNext()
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
