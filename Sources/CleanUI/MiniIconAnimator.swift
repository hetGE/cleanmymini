import Foundation
import CleanCore

/// Decides which frame of the menu bar icon to show, and when the next one is due (the same for every Mac).
///
/// A port of the mockup's state machine (`targetKey` / `retarget` / `enter` / `step` / `DUR`), fed
/// from the app's state instead of buttons: the disk level gives the mood, the phase starts and
/// ends the clean, and the newest history record says how it ended.
///
/// It never runs a timer itself. After every change `schedule` says what the host must do:
/// draw frames continuously (something is moving), wake once at a given time (the next idle
/// gesture, the end of a held smile), or nothing (a static picture costs nothing). Time comes from
/// the injected `now`, so tests drive it without timers.
@MainActor
public final class MiniIconAnimator {
    /// What the icon reacts to.
    public struct Inputs: Equatable {
        public var level: DiskLevel
        public var cleaning: Bool
        public var stopRequested: Bool
        /// The newest run in the history (it is written before the phase leaves cleaning).
        public var lastRun: RunSummary?

        public init(level: DiskLevel, cleaning: Bool = false, stopRequested: Bool = false, lastRun: RunSummary? = nil) {
            self.level = level; self.cleaning = cleaning; self.stopRequested = stopRequested; self.lastRun = lastRun
        }

        @MainActor public init(state: AppState) {
            level = DiskLevel.of(state.disk, settings: state.settings)
            if case .cleaning = state.phase { cleaning = true } else { cleaning = false }
            stopRequested = state.stopRequested
            lastRun = state.history.first.map(RunSummary.init(record:))
        }
    }

    /// How a run ended, as far as the icon cares.
    public struct RunSummary: Equatable, Sendable {
        public var id: UUID
        /// Some cleaner failed (skipped ones do not count).
        public var failed: Bool
        /// The user stopped it: a cleaner was skipped with "stopped".
        public var stopped: Bool

        public init(id: UUID = UUID(), failed: Bool = false, stopped: Bool = false) {
            self.id = id; self.failed = failed; self.stopped = stopped
        }

        public init(record: RunRecord) {
            id = record.id
            failed = record.results.contains { if case .failed = $0.outcome { true } else { false } }
            stopped = record.results.contains { $0.outcome == .skipped("stopped") }
        }
    }

    public enum Schedule: Equatable {
        case none
        case frames
        case wake(at: Double)
    }

    public enum Ending: Equatable { case finished, stopped, failed }

    typealias Stage = MiniIconFrame.Stage

    // Timings from the mockup.
    static let durations: [Stage: Double] = [.starting: 0.6, .finishing: 2.6, .stopping: 0.85, .failing: 1.2]
    static let smileSeconds = 0.9
    static let moodTween = 0.55
    static let cleanTween = 0.3
    /// After this the happy ending is a still picture until it ends (sparkle and hop are over).
    static let finishingMotionEnds = 1.15
    /// The still broom pose used with Reduce Motion (the mockup's "Cleaning" still).
    static let reduceMotionCleaningTs = 0.52

    // Idle gestures. The mockup plays them back to back for ever; in the menu bar they come one at a
    // time, the first shortly after the mood appears, then every `gestureInterval` seconds.
    static let firstGestureDelay = 1.0
    static let gestureInterval = 12.0
    static let worryDuration = 2.9      // tremble 0.58 s, glance, sweat drop 2.2 s, a blink
    static let sighDuration = 1.5       // sigh 0.945 s, then a blink

    public var onChange: (() -> Void)?
    public var trace: ((String) -> Void)?
    public private(set) var frame: MiniIconFrame
    public private(set) var schedule: Schedule = .none

    private let now: () -> Double
    public private(set) var reduceMotion: Bool

    // Mockup state.
    private var mood: MiniMood = .normal
    private(set) var stage: Stage = .idle
    private var ts = 0.0
    private var fromError = false
    private var cleanT = 0.0
    private var prevMood: MiniMood = .normal
    public private(set) var dusty = false
    private var smile = 0.0
    private var time = 0.0
    private var tween: (from: MiniFace, to: MiniFace, key: MiniFaceKey, t0: Double, dur: Double)
    private var lastNow: Double

    // App bookkeeping.
    private var initialised = false
    private var levelKnown = false
    private var wasCleaning = false
    private var runStartID: UUID?
    private var sawStop = false
    private var pendingEnding: Ending?
    private var gesture: (kind: MiniMood, start: Double)?
    private var nextGestureAt: Double?

    public init(now: @escaping () -> Double, reduceMotion: Bool = false) {
        self.now = now
        self.reduceMotion = reduceMotion
        lastNow = now()
        tween = (.zero, .zero, MiniFaceKey(.normal), 0, 0)
        frame = MiniIconFrame(face: .zero)
    }

    var moodForTests: MiniMood { mood }
    var faceKeyForTests: MiniFaceKey { tween.key }

    // MARK: Events

    public func update(_ inputs: Inputs) {
        advance()
        let newMood = mood(for: inputs.level) ?? mood

        if !initialised {
            initialised = true
            dusty = (inputs.lastRun?.failed ?? false) && !inputs.cleaning
            runStartID = inputs.lastRun?.id
            if dusty { trace?("icon: the last clean failed, dust shown") }
        }
        if !levelKnown, inputs.level != .unknown {
            // The first reading: show the mood at once, no tween, no smile.
            levelKnown = true
            mood = newMood
            snapTween()
        }

        if inputs.cleaning {
            if !wasCleaning {
                wasCleaning = true
                runStartID = inputs.lastRun?.id
                sawStop = inputs.stopRequested
                enter(.starting)
            }
            sawStop = sawStop || inputs.stopRequested
        } else if wasCleaning {
            wasCleaning = false
            let ending = Self.ending(lastRun: inputs.lastRun, startID: runStartID, sawStop: sawStop)
            if stage == .starting && !reduceMotion {
                pendingEnding = ending          // let the broom land first
            } else {
                enterEnding(ending, levelNormal: newMood == .normal)
            }
        }
        setMood(newMood)
        refresh()
    }

    /// Called by the host's frame timer or wake-up.
    public func tick() {
        advance()
        refresh()
    }

    public func setReduceMotion(_ on: Bool) {
        guard on != reduceMotion else { return }
        advance()
        reduceMotion = on
        if on {
            gesture = nil
            switch stage {
            case .starting: stage = .cleaning; ts = 0; resolvePending()
            case .stopping, .failing: complete()
            default: break
            }
            snapTween()
        }
        refresh()
    }

    /// How the run that just ended should look. Failed beats stopped beats finished.
    static func ending(lastRun: RunSummary?, startID: UUID?, sawStop: Bool) -> Ending {
        guard let run = lastRun, run.id != startID else { return .stopped }      // no record of this run
        if run.failed { return .failed }
        if run.stopped || sawStop { return .stopped }
        return .finished
    }

    // MARK: State machine (the mockup's)

    private func mood(for level: DiskLevel) -> MiniMood? {
        switch level {
        case .unknown: nil
        case .normal: .normal
        case .warning: .warning
        case .critical: .critical
        }
    }

    private func setMood(_ m: MiniMood) {
        guard m != mood else { return }
        if m == .normal && stage == .idle { smile = Self.smileSeconds }
        mood = m
        gesture = nil
        nextGestureAt = nil
    }

    private func enter(_ next: Stage) {
        switch next {
        case .starting:
            fromError = dusty || stage == .failing
            cleanT = 0
            prevMood = mood
            dusty = false
            smile = 0
            pendingEnding = nil
            gesture = nil
        case .finishing, .stopping, .failing:
            cleanT = ts
        case .idle, .cleaning:
            break
        }
        if next == .finishing { prevMood = mood; mood = .normal }
        stage = next
        ts = 0
        trace?("icon: \(next.rawValue)\(next == .starting && fromError ? " (sweeping off the dust)" : "")")
        if reduceMotion {
            switch next {
            case .starting: stage = .cleaning
            case .stopping, .failing: complete()
            default: break
            }
        }
    }

    private func enterEnding(_ ending: Ending, levelNormal: Bool) {
        switch ending {
        case .failed: enter(.failing)
        case .stopped: enter(.stopping)
        case .finished: enter(levelNormal ? .finishing : .stopping)
        }
    }

    /// The end of a timed stage (the mockup's `step` transition).
    private func complete() {
        if stage == .failing { dusty = true }
        let next: Stage = stage == .starting ? .cleaning : .idle
        stage = next
        ts = 0
        trace?("icon: \(next == .idle ? (dusty ? "idle, dusty" : "idle") : next.rawValue)")
        if next == .cleaning { resolvePending() }
    }

    private func resolvePending() {
        guard let ending = pendingEnding else { return }
        pendingEnding = nil
        enterEnding(ending, levelNormal: mood == .normal)
    }

    private func targetKey() -> MiniFaceKey {
        switch stage {
        case .starting, .cleaning: return MiniFaceKey(mood, clean: true)
        case .finishing: return ts < 0.3 ? MiniFaceKey(prevMood, clean: true) : MiniFaceKey(.happy)
        case .stopping, .failing: return ts < 0.3 ? MiniFaceKey(mood, clean: true) : MiniFaceKey(mood)
        case .idle: return smile > 0 ? MiniFaceKey(.happy) : MiniFaceKey(mood)
        }
    }

    private var currentFace: MiniFace {
        let k = tween.dur > 0 ? ease((time - tween.t0) / tween.dur) : 1
        return MiniFace.blend(tween.from, tween.to, k)
    }

    private func retarget() {
        let key = targetKey()
        guard key != tween.key else { return }
        let dur = reduceMotion ? 0 : (key.clean ? Self.cleanTween : Self.moodTween)
        tween = (currentFace, key.params, key, time, dur)
    }

    private func snapTween() {
        let key = targetKey()
        tween = (key.params, key.params, key, time, 0)
    }

    /// Moves time on to `now` (the mockup's `step(dt)`).
    private func advance() {
        let t = now()
        let dt = max(0, t - lastNow)
        lastNow = t
        guard dt > 0 else { return }
        time += dt
        ts += dt
        if smile > 0 { smile = max(0, smile - dt) }
        if let limit = Self.durations[stage], ts >= limit { complete() }
        retarget()
        stepGestures()
    }

    // MARK: Idle gestures

    private var gestureEligible: Bool {
        !reduceMotion && stage == .idle && mood.hasFace && smile == 0 && tween.key == MiniFaceKey(mood)
    }

    private func stepGestures() {
        guard gestureEligible else { gesture = nil; nextGestureAt = nil; return }
        if let g = gesture, time - g.start >= duration(of: g.kind) {
            gesture = nil
            nextGestureAt = time + Self.gestureInterval
        }
        if gesture == nil {
            if let at = nextGestureAt {
                if time >= at { gesture = (mood, time); nextGestureAt = nil }
            } else {
                nextGestureAt = tween.t0 + Self.firstGestureDelay
                if time >= nextGestureAt! { gesture = (mood, time); nextGestureAt = nil }
            }
        }
    }

    private func duration(of kind: MiniMood) -> Double {
        kind == .warning ? Self.worryDuration : Self.sighDuration
    }

    /// The mockup's gesture formulas, phased so each one starts and ends at rest.
    static func gestures(kind: MiniMood, at tau_: Double) -> MiniGestures {
        switch kind {
        case .warning:
            return MiniGestures(tremble: tau_ < 0.58 ? sin(.pi * tau_ / 0.58) : 0,
                                shake: sin(tau * 9 * tau_),
                                glance: 0.4 * sin(tau * tau_ / 2.9),
                                blink: tau_ >= 2.45 && tau_ < 2.605,
                                sweatQ: tau_ < 2.2 ? tau_ / 2.2 : nil)
        case .critical:
            return MiniGestures(sigh: tau_ < 0.945 ? sin(.pi * tau_ / 0.945) : 0,
                                blink: tau_ >= 1.2 && tau_ < 1.355)
        default:
            return MiniGestures()
        }
    }

    // MARK: Output

    private func refresh() {
        retarget()
        stepGestures()
        let newFrame = makeFrame()
        let newSchedule = makeSchedule()
        let changed = newFrame != frame || newSchedule != schedule
        frame = newFrame
        schedule = newSchedule
        if changed { onChange?() }
    }

    private func makeFrame() -> MiniIconFrame {
        let face = currentFace
        if reduceMotion {
            switch stage {
            case .starting, .cleaning:
                return MiniIconFrame(face: face, stage: .cleaning, ts: Self.reduceMotionCleaningTs)
            case .finishing:
                return MiniIconFrame(face: MiniMood.happy.params)
            case .idle, .stopping, .failing:
                return MiniIconFrame(face: face, dusty: dusty)
            }
        }
        var g = MiniGestures()
        if let gesture { g = Self.gestures(kind: gesture.kind, at: time - gesture.start) }
        // Idle frames do not depend on the stage clock, so a resting icon is one unchanging frame.
        if stage == .idle { return MiniIconFrame(face: face, dusty: dusty, gestures: g) }
        return MiniIconFrame(face: face, stage: stage, ts: ts, fromError: fromError, cleanT: cleanT,
                             dusty: dusty, gestures: g)
    }

    private func makeSchedule() -> Schedule {
        let tweening = tween.dur > 0 && time - tween.t0 < tween.dur
        var deadlines: [Double] = []
        if let limit = Self.durations[stage] { deadlines.append(time + (limit - ts)) }
        if smile > 0 { deadlines.append(time + smile) }
        if let at = nextGestureAt { deadlines.append(at) }

        if !reduceMotion {
            let moving: Bool
            switch stage {
            case .starting, .cleaning, .stopping, .failing: moving = true
            case .finishing: moving = ts < Self.finishingMotionEnds
            case .idle: moving = gesture != nil
            }
            if moving || tweening { return .frames }
        }
        // Deadlines are in animation time; the host needs clock time.
        guard let first = deadlines.min() else { return .none }
        return .wake(at: lastNow + (first - time))
    }

    // MARK: Stills

    /// A still picture for `inputs` (snapshots): the resting mood, the broom pose while cleaning,
    /// the dust after a failed run.
    public static func still(_ inputs: Inputs) -> MiniIconFrame {
        let mood: MiniMood = switch inputs.level {
        case .warning: .warning
        case .critical: .critical
        default: .normal
        }
        if inputs.cleaning {
            return MiniIconFrame(face: MiniFaceKey(mood, clean: true).params, stage: .cleaning, ts: reduceMotionCleaningTs)
        }
        return MiniIconFrame(face: mood.params, dusty: inputs.lastRun?.failed ?? false)
    }
}
