import XCTest
import AppKit
import CleanCore
@testable import CleanUI

/// A clock the tests move by hand.
@MainActor
final class ManualClock {
    var t = 1000.0
}

@MainActor
final class MiniIconAnimatorTests: XCTestCase {
    var clock: ManualClock!
    var icon: MiniIconAnimator!
    var inputs = MiniIconAnimator.Inputs(level: .unknown)

    override func setUp() async throws {
        clock = ManualClock()
        let c = clock!
        icon = MiniIconAnimator(now: { c.t })
        inputs = MiniIconAnimator.Inputs(level: .unknown)
    }

    /// Moves the clock on in frame-sized steps, ticking like the host's timer would.
    func run(_ seconds: Double, dt: Double = 1.0 / 30) {
        var left = seconds
        while left > 1e-9 {
            let step = min(dt, left)
            clock.t += step
            left -= step
            icon.tick()
        }
    }

    func send(_ change: (inout MiniIconAnimator.Inputs) -> Void) {
        change(&inputs)
        icon.update(inputs)
    }

    func start(level: DiskLevel) {
        send { $0.level = level }
        run(1)
        send { $0.cleaning = true }
    }

    func end(failed: Bool = false, stopped: Bool = false, level: DiskLevel? = nil) {
        send {
            $0.cleaning = false
            $0.stopRequested = false
            if let level { $0.level = level }
            $0.lastRun = .init(failed: failed, stopped: stopped)
        }
    }

    // MARK: Moods

    func testFirstReadingSnapsWithoutSmile() {
        send { $0.level = .unknown }
        XCTAssertEqual(icon.frame.face, .zero)
        send { $0.level = .critical }
        XCTAssertEqual(icon.frame.face, MiniMood.critical.params, "the first reading is shown at once")
        XCTAssertNotEqual(icon.schedule, .frames)
        send { $0.level = .normal }
        XCTAssertEqual(icon.faceKeyForTests, MiniFaceKey(.happy), "later recoveries smile")
    }

    func testFirstReadingNormalDoesNotSmile() {
        send { $0.level = .unknown }
        send { $0.level = .normal }
        XCTAssertEqual(icon.faceKeyForTests, MiniFaceKey(.normal))
        XCTAssertEqual(icon.schedule, .none)
    }

    func testMoodChangesTween() {
        send { $0.level = .normal }
        send { $0.level = .warning }
        XCTAssertEqual(icon.schedule, .frames)
        run(0.25)
        XCTAssertGreaterThan(icon.frame.face.o, 0.05)
        XCTAssertLessThan(icon.frame.face.o, 0.95)
        run(0.4)
        XCTAssertEqual(icon.frame.face, MiniMood.warning.params)
        send { $0.level = .critical }
        run(0.6)
        XCTAssertEqual(icon.frame.face, MiniMood.critical.params)
    }

    func testSpaceRecoveringSmilesThenGoesPlain() {
        send { $0.level = .warning }
        run(1)
        send { $0.level = .normal }
        XCTAssertEqual(icon.faceKeyForTests, MiniFaceKey(.happy))
        run(0.85)
        XCTAssertEqual(icon.faceKeyForTests, MiniFaceKey(.happy))
        run(0.1)
        XCTAssertEqual(icon.faceKeyForTests, MiniFaceKey(.normal))
        run(0.6)
        XCTAssertEqual(icon.frame.face, .zero)
        XCTAssertEqual(icon.schedule, .none)
    }

    // MARK: Cleaning

    func testCleanStartsThenLoops() {
        start(level: .critical)
        XCTAssertEqual(icon.stage, .starting)
        XCTAssertEqual(icon.schedule, .frames)
        XCTAssertEqual(icon.faceKeyForTests, MiniFaceKey(.critical, clean: true))
        run(0.65)
        XCTAssertEqual(icon.stage, .cleaning)
        run(30)
        XCTAssertEqual(icon.stage, .cleaning, "loops for as long as the clean runs")
        XCTAssertEqual(icon.schedule, .frames)
        XCTAssertEqual(icon.frame.face, MiniFaceKey(.critical, clean: true).params)
        XCTAssertEqual(icon.frame.face.shut, 1)
    }

    func testMoodFollowsTheDiskDuringTheClean() {
        start(level: .critical)
        run(2)
        send { $0.level = .warning }
        XCTAssertEqual(icon.faceKeyForTests, MiniFaceKey(.warning, clean: true))
    }

    func testFinishedWithSpaceBackIsHappy() {
        start(level: .critical)
        run(2)
        end(level: .normal)
        XCTAssertEqual(icon.stage, .finishing)
        XCTAssertEqual(icon.faceKeyForTests, MiniFaceKey(.critical, clean: true), "the face it had first")
        run(0.5)
        XCTAssertEqual(icon.faceKeyForTests, MiniFaceKey(.happy))
        run(1.0)
        XCTAssertEqual(icon.frame.face, MiniMood.happy.params)
        if case .wake = icon.schedule {} else { XCTFail("the held smile is a still picture, got \(icon.schedule)") }
        run(1.2)
        XCTAssertEqual(icon.stage, .idle)
        XCTAssertEqual(icon.faceKeyForTests, MiniFaceKey(.normal))
        run(0.6)
        XCTAssertEqual(icon.frame.face, .zero)
        XCTAssertEqual(icon.schedule, .none, "nothing moves, no timer")
        XCTAssertFalse(icon.dusty)
    }

    func testFinishedButStillLowSkipsTheHappyEnding() {
        start(level: .critical)
        run(2)
        end(level: .warning)
        XCTAssertEqual(icon.stage, .stopping)
        var sawHappy = false
        for _ in 0..<60 { run(1.0 / 30); if icon.faceKeyForTests.mood == .happy { sawHappy = true } }
        XCTAssertFalse(sawHappy)
        XCTAssertEqual(icon.stage, .idle)
        run(1)
        XCTAssertEqual(icon.frame.face, MiniMood.warning.params)
    }

    func testStoppedByTheUser() {
        start(level: .normal)
        run(2)
        send { $0.stopRequested = true }
        end(stopped: true, level: .normal)
        XCTAssertEqual(icon.stage, .stopping)
        run(0.9)
        XCTAssertEqual(icon.stage, .idle)
        XCTAssertFalse(icon.dusty)
        XCTAssertEqual(icon.faceKeyForTests, MiniFaceKey(.normal))
    }

    func testStopRequestSeenDuringTheRunCountsAsStopped() {
        // Stopped during the last cleaner: no step was skipped, but the user did ask.
        start(level: .normal)
        run(2)
        send { $0.stopRequested = true }
        end(level: .normal)
        XCTAssertEqual(icon.stage, .stopping)
    }

    func testFailureDropsDustThatStaysUntilTheNextClean() {
        start(level: .critical)
        run(2)
        end(failed: true)
        XCTAssertEqual(icon.stage, .failing)
        XCTAssertFalse(icon.dusty)
        run(1.25)
        XCTAssertEqual(icon.stage, .idle)
        XCTAssertTrue(icon.dusty)
        XCTAssertTrue(icon.frame.dusty)
        send { $0.level = .normal }
        run(120)
        XCTAssertTrue(icon.frame.dusty, "dust stays, whatever the space does")
        send { $0.cleaning = true }
        XCTAssertFalse(icon.dusty)
        XCTAssertTrue(icon.frame.fromError, "the first strokes sweep it off")
        run(0.7)
        XCTAssertEqual(icon.stage, .cleaning)
        XCTAssertTrue(icon.frame.fromError)
        end(level: .normal)
        run(4)
        XCTAssertFalse(icon.frame.dusty)
        XCTAssertFalse(icon.frame.fromError || icon.dusty)
    }

    func testFailureBeatsStop() {
        XCTAssertEqual(MiniIconAnimator.ending(lastRun: .init(failed: true, stopped: true), startID: nil, sawStop: true), .failed)
        XCTAssertEqual(MiniIconAnimator.ending(lastRun: .init(stopped: true), startID: nil, sawStop: false), .stopped)
        XCTAssertEqual(MiniIconAnimator.ending(lastRun: .init(), startID: nil, sawStop: true), .stopped)
        XCTAssertEqual(MiniIconAnimator.ending(lastRun: .init(), startID: nil, sawStop: false), .finished)
        let old = MiniIconAnimator.RunSummary(failed: true)
        XCTAssertEqual(MiniIconAnimator.ending(lastRun: old, startID: old.id, sawStop: false), .stopped,
                       "no new record: just go back to the mood")
    }

    func testDustComesFromTheLastRecordAtLaunch() {
        send { $0.level = .normal; $0.lastRun = .init(failed: true) }
        XCTAssertTrue(icon.dusty)
        XCTAssertTrue(icon.frame.dusty)
        XCTAssertEqual(icon.schedule, .none)
    }

    func testEndingDuringStartingWaitsForTheBroom() {
        start(level: .normal)
        run(0.2)
        end(level: .normal)
        XCTAssertEqual(icon.stage, .starting)
        run(0.45)
        XCTAssertEqual(icon.stage, .finishing)
    }

    func testRunSummaryFromRecord() {
        let r = RunRecord(date: Date(), trigger: .manual, freeBytesBefore: 0, freeBytesAfter: 0, results: [
            CleanerResult(cleaner: .pnpm, outcome: .success),
            CleanerResult(cleaner: .orbstack, outcome: .skipped("in use")),
        ])
        XCTAssertEqual(MiniIconAnimator.RunSummary(record: r), .init(id: r.id, failed: false, stopped: false))
        var f = r
        f.results.append(CleanerResult(cleaner: .mole, outcome: .failed("exit 1")))
        XCTAssertTrue(MiniIconAnimator.RunSummary(record: f).failed)
        var s = r
        s.results.append(CleanerResult(cleaner: .mole, outcome: .skipped("stopped")))
        XCTAssertTrue(MiniIconAnimator.RunSummary(record: s).stopped)
        XCTAssertFalse(MiniIconAnimator.RunSummary(record: s).failed)
    }

    // MARK: Idle gestures and energy

    func testIdleGesturesComeOneAtATimeWithNoTimerBetween() {
        send { $0.level = .critical }
        guard case .wake(let first) = icon.schedule else { return XCTFail("expected a wake-up, got \(icon.schedule)") }
        XCTAssertEqual(first, clock.t + MiniIconAnimator.firstGestureDelay, accuracy: 0.001)
        clock.t = first
        icon.tick()
        XCTAssertEqual(icon.schedule, .frames)
        var maxSigh = 0.0
        for _ in 0..<45 { run(1.0 / 30); maxSigh = max(maxSigh, icon.frame.gestures.sigh) }
        XCTAssertGreaterThan(maxSigh, 0.9)
        run(0.1)
        guard case .wake(let next) = icon.schedule else { return XCTFail("expected a wake-up, got \(icon.schedule)") }
        XCTAssertEqual(next - clock.t, MiniIconAnimator.gestureInterval, accuracy: 0.2)
        XCTAssertEqual(icon.frame.gestures, MiniGestures(), "at rest between gestures")
    }

    func testWorriedGestureHasSweatAndTremble() {
        send { $0.level = .warning }
        run(1.05)
        var sweat = false, tremble = false
        for _ in 0..<90 {
            run(1.0 / 30)
            if icon.frame.gestures.sweatQ != nil { sweat = true }
            if icon.frame.gestures.tremble > 0.5 { tremble = true }
        }
        XCTAssertTrue(sweat)
        XCTAssertTrue(tremble)
    }

    func testNormalMoodIsStatic() {
        send { $0.level = .normal }
        run(1)
        XCTAssertEqual(icon.schedule, .none)
        var changes = 0
        icon.onChange = { changes += 1 }
        run(5)
        XCTAssertEqual(changes, 0)
    }

    // MARK: Reduce Motion

    func testReduceMotionSnapsBetweenStills() {
        let c = clock!
        icon = MiniIconAnimator(now: { c.t }, reduceMotion: true)
        send { $0.level = .normal }
        send { $0.level = .critical }
        XCTAssertEqual(icon.frame.face, MiniMood.critical.params, "no tween")
        XCTAssertEqual(icon.schedule, .none, "no idle gestures")

        send { $0.cleaning = true }
        XCTAssertEqual(icon.frame.stage, .cleaning)
        XCTAssertEqual(icon.frame.ts, MiniIconAnimator.reduceMotionCleaningTs)
        XCTAssertEqual(icon.schedule, .none)
        let still = icon.frame
        run(3)
        XCTAssertEqual(icon.frame, still, "the broom pose does not move")

        end(failed: true)
        XCTAssertEqual(icon.frame.stage, .idle)
        XCTAssertTrue(icon.frame.dusty)
        XCTAssertEqual(icon.schedule, .none)

        send { $0.cleaning = true }
        end(level: .normal)
        XCTAssertEqual(icon.frame.face, MiniMood.happy.params)
        guard case .wake = icon.schedule else { return XCTFail("happy is held, then ends") }
        run(2.7, dt: 0.5)
        XCTAssertEqual(icon.frame.face, .zero)
        XCTAssertEqual(icon.schedule, .none)
    }

    func testTurningReduceMotionOnMidAnimation() {
        start(level: .warning)
        run(0.2)
        icon.setReduceMotion(true)
        XCTAssertEqual(icon.frame.stage, .cleaning)
        XCTAssertEqual(icon.schedule, .none)
    }

    // MARK: Tour

    func testTourWalksEveryStep() {
        var shown: [MenuBarLabel.Content] = []
        let tour = MiniIconTour { shown.append($0) }
        for (action, _) in MiniIconTour.steps { tour.apply(action) }
        XCTAssertEqual(shown.count, MiniIconTour.steps.count)
        XCTAssertEqual(shown.filter { $0.icon.cleaning }.count, 4)
        XCTAssertEqual(shown.last?.icon.level, .normal)
        XCTAssertEqual(shown.last?.title, "38 GB")
    }

    func testAccessibilityLabels() {
        let base = MiniIconAnimator.Inputs(level: .critical)
        XCTAssertEqual(MenuBarLabel.Content(icon: base, title: "4.2 GB").accessibilityLabel, "4.2 GB free, low on space")
        XCTAssertEqual(MenuBarLabel.Content(icon: .init(level: .normal), title: "42 GB").accessibilityLabel, "42 GB free")
        XCTAssertEqual(MenuBarLabel.Content(icon: base, title: "4.2 GB", asking: true).accessibilityLabel,
                       "4.2 GB free, waiting for your answer")
        var c = base; c.cleaning = true
        XCTAssertEqual(MenuBarLabel.Content(icon: c, title: "4.2 GB").accessibilityLabel, "4.2 GB free, cleaning")
        var f = base; f.lastRun = .init(failed: true)
        XCTAssertEqual(MenuBarLabel.Content(icon: f, title: "4.2 GB").accessibilityLabel, "4.2 GB free, last clean failed")
    }
}

@MainActor
final class MiniIconRendererTests: XCTestCase {
    let light = NSAppearance(named: .aqua)!
    let dark = NSAppearance(named: .darkAqua)!

    func testImageIsSizedAndNotEmpty() throws {
        for frame in [MiniIconFrame(face: .zero), MiniIconFrame(face: MiniMood.critical.params),
                      MiniIconFrame(face: MiniFaceKey(.warning, clean: true).params, stage: .cleaning, ts: 0.52)] {
            let image = MiniIconRenderer.image(frame, appearance: light)
            XCTAssertEqual(image.size, NSSize(width: 22, height: 18))
            let (pixels, _) = try rasterise(image, scale: 2)
            XCTAssertGreaterThan(pixels, 40, "something is drawn")
        }
    }

    func testTemplateOnlyWhenNothingIsColoured() {
        func template(_ f: MiniIconFrame) -> Bool { MiniIconRenderer.image(f, appearance: light).isTemplate }
        XCTAssertTrue(template(MiniIconFrame(face: .zero)))
        XCTAssertTrue(template(MiniIconFrame(face: MiniMood.happy.params)))
        XCTAssertTrue(template(MiniIconFrame(face: .zero, stage: .cleaning, ts: 0.5)))
        XCTAssertTrue(template(MiniIconFrame(face: MiniMood.happy.params, stage: .finishing, ts: 0.86)))
        XCTAssertFalse(template(MiniIconFrame(face: MiniMood.warning.params)))
        XCTAssertFalse(template(MiniIconFrame(face: MiniMood.critical.params)))
        XCTAssertFalse(template(MiniIconFrame(face: .zero, dusty: true)), "red dust")
        XCTAssertFalse(template(MiniIconFrame(face: .zero, stage: .cleaning, ts: 0.3, fromError: true)), "dust being swept")
        XCTAssertTrue(template(MiniIconFrame(face: .zero, stage: .cleaning, ts: 2, fromError: true)), "dust gone")
        XCTAssertFalse(template(MiniIconFrame(face: .zero, stage: .failing, ts: 0.7)), "dust dropping")
        XCTAssertTrue(template(MiniIconFrame(face: .zero, stage: .failing, ts: 0.2)), "before the dust")
    }

    func testColourFollowsTheMenuBarAppearance() throws {
        let f = MiniIconFrame(face: MiniMood.warning.params)
        let (_, lightInk) = try rasterise(MiniIconRenderer.image(f, appearance: light), scale: 4)
        let (_, darkInk) = try rasterise(MiniIconRenderer.image(f, appearance: dark), scale: 4)
        XCTAssertNotEqual(lightInk, darkInk)
        let lp = MiniIconRenderer.Palette.resolved(for: light), dp = MiniIconRenderer.Palette.resolved(for: dark)
        XCTAssertLessThan(lp.ink.components![0], 0.2)
        XCTAssertGreaterThan(dp.ink.components![0], 0.8)
    }

    func testColourMixMatchesCSS() {
        let p = MiniIconRenderer.Palette(ink: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1),
                                         orange: CGColor(srgbRed: 1, green: 0.5, blue: 0, alpha: 1),
                                         red: CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        let half = MiniIconRenderer.color(.mood(o: 0.5, r: 0), p).components!
        XCTAssertEqual(half[0], 0.5, accuracy: 0.001)
        XCTAssertEqual(half[1], 0.25, accuracy: 0.001)
        XCTAssertEqual(MiniIconRenderer.color(.mood(o: 1, r: 1), p), p.red)
        XCTAssertEqual(MiniIconRenderer.color(.mood(o: 0, r: 0), p), p.ink)
    }

    func testStillsForSnapshots() {
        XCTAssertEqual(MiniIconAnimator.still(.init(level: .warning)).face, MiniMood.warning.params)
        let cleaning = MiniIconAnimator.still(.init(level: .critical, cleaning: true))
        XCTAssertEqual(cleaning.stage, .cleaning)
        XCTAssertEqual(cleaning.face.shut, 1)
        XCTAssertTrue(MiniIconAnimator.still(.init(level: .normal, lastRun: .init(failed: true))).dusty)
    }

    /// Opaque-ish pixel count and the average colour of the drawn pixels.
    private func rasterise(_ image: NSImage, scale: Int) throws -> (Int, [Int]) {
        let w = 22 * scale, h = 18 * scale
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
                                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.restoreGraphicsState()
        var count = 0, sum = [0, 0, 0]
        for y in 0..<h { for x in 0..<w {
            guard let c = rep.colorAt(x: x, y: y), c.alphaComponent > 0.5 else { continue }
            count += 1
            sum[0] += Int(c.redComponent * 255); sum[1] += Int(c.greenComponent * 255); sum[2] += Int(c.blueComponent * 255)
        } }
        return (count, count > 0 ? sum.map { $0 / count } : sum)
    }
}
