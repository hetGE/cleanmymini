import AppKit
import CoreGraphics

// The menu bar icon: a Mac (mini, Studio, MacBook or iMac) with a mood, a broom while cleaning, red
// dust after a failed clean.
//
// A port of the approved mockups (`draw(v)` in sweep4/index.html for the Mac mini, `draw(v, kind)`
// with its `DEVICES` table in sweep5/index.html for the others): same 22×18 canvas (y down), same
// numbers. The Mac mini is drawn exactly as before the other Macs were added.
// `MiniIconDrawing.items(for:device:)` turns a frame into a list of filled paths, and
// `MiniIconRenderer` paints that list into a vector `NSImage` (sharp at any scale). The animator
// (`MiniIconAnimator`) decides which frame to show; it is the same for every Mac.

// MARK: - Face parameters

/// One set of numbers per mood, blended during changes (`MOODS` / `paramsFor` / `blend` in the mockup).
public struct MiniFace: Equatable, Sendable {
    public var face = 0.0, c = 0.0, wavy = 0.0, arc = 0.0, shut = 0.0, o = 0.0, r = 0.0, sweat = 0.0, sigh = 0.0

    public static let zero = MiniFace()

    public static func blend(_ a: MiniFace, _ b: MiniFace, _ k: Double) -> MiniFace {
        MiniFace(face: lerp(a.face, b.face, k), c: lerp(a.c, b.c, k), wavy: lerp(a.wavy, b.wavy, k),
                 arc: lerp(a.arc, b.arc, k), shut: lerp(a.shut, b.shut, k), o: lerp(a.o, b.o, k),
                 r: lerp(a.r, b.r, k), sweat: lerp(a.sweat, b.sweat, k), sigh: lerp(a.sigh, b.sigh, k))
    }
}

/// The moods. `happy` is shown after a successful clean and briefly when space recovers.
public enum MiniMood: String, Equatable, Sendable {
    case normal, warning, critical, happy

    var params: MiniFace {
        switch self {
        case .normal: MiniFace()
        case .warning: MiniFace(face: 1, wavy: 1, o: 1, sweat: 1)        // worried: wobbly mouth, sweat, orange
        case .critical: MiniFace(face: 1, c: 1, o: 1, r: 1, sigh: 1)     // sad: frown, sighs, red
        case .happy: MiniFace(face: 1, c: -1, arc: 1)                    // smile, eyes as arcs, normal colour
        }
    }

    var hasFace: Bool { self == .warning || self == .critical }
}

/// A mood, optionally with the cleaning modifier ("critical+clean" in the mockup).
public struct MiniFaceKey: Equatable, Sendable {
    public var mood: MiniMood
    public var clean: Bool
    public init(_ mood: MiniMood, clean: Bool = false) { self.mood = mood; self.clean = clean }

    public var params: MiniFace {
        var p = mood.params
        if clean && p.face > 0 { p.shut = 1; p.sweat = 0; p.sigh = 0 }
        return p
    }
}

// MARK: - Frame

/// What the drawing needs to know about one moment (`v` in the mockup's `draw(v)`).
public struct MiniIconFrame: Equatable, Sendable {
    public enum Stage: String, Equatable, Sendable {
        case idle, starting, cleaning, finishing, stopping, failing
        var isEnding: Bool { self == .finishing || self == .stopping || self == .failing }
    }

    public var face: MiniFace
    public var stage: Stage
    /// Seconds since the stage began.
    public var ts: Double
    /// The clean started with red dust on the mini (it is swept off).
    public var fromError: Bool
    /// How long the cleaning loop ran before the ending began.
    public var cleanT: Double
    /// Red dust resting on the mini (shown only when idle).
    public var dusty: Bool
    public var gestures: MiniGestures

    public init(face: MiniFace, stage: Stage = .idle, ts: Double = 0, fromError: Bool = false,
                cleanT: Double = 0, dusty: Bool = false, gestures: MiniGestures = MiniGestures()) {
        self.face = face; self.stage = stage; self.ts = ts; self.fromError = fromError
        self.cleanT = cleanT; self.dusty = dusty; self.gestures = gestures
    }
}

/// The idle gestures' raw values. The drawing gates them by mood exactly as the mockup does
/// (a sigh only with `sigh`, tremble, glance and sweat only with `sweat`, all only when idle).
public struct MiniGestures: Equatable, Sendable {
    /// Sigh envelope, 0…1 (the mini squashes by 9 %).
    public var sigh = 0.0
    /// Tremble envelope, 0…1, and the 9 Hz shake it multiplies (−1…1).
    public var tremble = 0.0
    public var shake = 0.0
    /// Eye glance in units, before the mood's `sweat` weight.
    public var glance = 0.0
    public var blink = false
    /// Sweat drop progress 0…1; nil when no drop is falling.
    public var sweatQ: Double? = nil

    public init(sigh: Double = 0, tremble: Double = 0, shake: Double = 0, glance: Double = 0,
                blink: Bool = false, sweatQ: Double? = nil) {
        self.sigh = sigh; self.tremble = tremble; self.shake = shake; self.glance = glance
        self.blink = blink; self.sweatQ = sweatQ
    }

    /// The mockup's continuous gestures at global time `time` (used for its stills, at time 1.1).
    public static func mockup(time: Double) -> MiniGestures {
        let sq = frac(time / 2.7), tq = frac(time / 2.9)
        return MiniGestures(sigh: sq < 0.35 ? sin(.pi * sq / 0.35) : 0,
                            tremble: tq < 0.2 ? sin(.pi * tq / 0.2) : 0,
                            shake: sin(tau * 9 * time),
                            glance: 0.4 * sin(tau * time / 2.9 + 1),
                            blink: frac(time / 3.1 + 0.55) < 0.05,
                            sweatQ: frac(time / 2.2))
    }
}

// MARK: - The four Macs

/// Each Mac's numbers (`DEVICES` in sweep5/index.html), in its own coordinates: x centred on 0,
/// y = 0 at its bottom, negative upwards.
struct MacGeometry {
    /// Width and height (the Mac mini and Mac Studio grow a little when a face shows).
    var W: Double, H: Double
    /// Centre of the face.
    var fy: Double
    /// Where the dot rests before it becomes the right eye, and its radius.
    var led: (x: Double, y: Double, r: Double)
    /// Size and bottom edge while the broom works.
    var cleanScale: Double, cleanBottom: Double
    /// Broom handle length and the sweep's half-width.
    var handle: Double, amp: Double
    /// The worried sweat drop falls above the Mac (mini) or beside it.
    var sweatAbove: Bool
    /// Where the swept dust starts, from the centre.
    var reach: Double

    init(_ kind: MacKind, face f: Double) {
        switch kind {
        case .mini:
            let H = 5 + 1.5 * f
            self.init(W: 16, H: H, fy: -H / 2, led: (5.4, -H / 2, 0.55), cleanScale: 1, cleanBottom: 16.6,
                      handle: 8, amp: 5, sweatAbove: true, reach: 6.6)
        case .studio:
            let H = 8.2 + 0.4 * f
            self.init(W: 13, H: H, fy: -H / 2 - 0.1, led: (4.2, -1.9, 0.55), cleanScale: 1, cleanBottom: 16.6,
                      handle: 5.5, amp: 3.8, sweatAbove: false)
        case .macbook:
            self.init(W: 14, H: 10.35, fy: -5.85, led: (0, -8.95, 0.45), cleanScale: 0.84, cleanBottom: 16.9,
                      handle: 5.5, amp: 3.9, sweatAbove: false)
        case .imac:
            self.init(W: 15, H: 11.7, fy: -8.0, led: (0, -3.65, 0.45), cleanScale: 0.8, cleanBottom: 16.9,
                      handle: 5, amp: 4, sweatAbove: false)
        }
    }

    init(W: Double, H: Double, fy: Double, led: (Double, Double, Double), cleanScale: Double, cleanBottom: Double,
         handle: Double, amp: Double, sweatAbove: Bool, reach: Double? = nil) {
        self.W = W; self.H = H; self.fy = fy; self.led = led
        self.cleanScale = cleanScale; self.cleanBottom = cleanBottom
        self.handle = handle; self.amp = amp; self.sweatAbove = sweatAbove
        self.reach = reach ?? amp + 1.6
    }
}

// MARK: - Drawing (display list)

/// Ported from the mockup's `draw(v)`. Every stroke is converted to a filled outline, so the list is
/// only fills: a path, a paint and an opacity, or a group drawn with one opacity (the broom).
public enum MiniIconDrawing {
    public enum Paint: Equatable, Sendable {
        /// The menu bar's text colour (`currentColor`).
        case ink
        /// The mini's colour: ink mixed towards orange by `o`, then towards red by `r`.
        case mood(o: Double, r: Double)
        case red
    }

    public indirect enum Item {
        case fill(CGPath, Paint, alpha: Double)
        case group(alpha: Double, [Item])
    }

    public static let size = CGSize(width: 22, height: 18)
    public static let period = 1.4

    static let dust: [(heap: Bool, x: Double, r: Double, launch: Double, dir: Double)] = [
        (true, 13.6, 0, 0.12, 1), (false, 9.2, 0.75, 0.80, -1), (false, 6.9, 0.95, 0.90, -1),
    ]

    /// The frame `v` drawn as `device` (the Mac mini by default).
    public static func items(for v: MiniIconFrame, device: MacKind = .mini) -> [Item] {
        let P = v.face, st = v.stage, ts = v.ts, g = v.gestures
        let resting = st == .idle
        let d: Double
        switch st {
        case .idle: d = 0
        case .starting: d = ease(ts / 0.35)
        case .cleaning: d = 1
        case .finishing, .stopping, .failing: d = 1 - ease((ts - 0.35) / 0.4)
        }
        let geo = MacGeometry(device, face: P.face)

        // where the Mac sits
        let sigh = resting && P.sigh > 0.95 ? g.sigh : 0
        var bottom = lerp(9 + geo.H / 2, geo.cleanBottom, d)
        if st == .finishing { bottom -= 1.1 * sin(.pi * clamp((ts - 0.75) / 0.35)) }
        let tremble = resting && P.sweat > 0.95 ? g.tremble : 0
        let xo = 0.5 * g.shake * tremble
        let glance = g.glance * P.sweat * (resting ? 1 : 0)
        let blink = P.face > 0.9 && g.blink ? 0.25 : 1

        let (mac, top) = device == .mini
            ? miniBody(P, bottom: bottom, sigh: sigh, xo: xo, glance: glance, blink: blink)
            : deviceBody(device, geo, P, bottom: bottom, s: lerp(1, geo.cleanScale, d), sigh: sigh, xo: xo,
                         glance: glance, blink: blink)
        var mini = mac
        if resting && P.sweat > 0.05, let q = g.sweatQ {
            let s = CGMutablePath()
            s.move(to: pt(0, -1.2))
            s.addQuadCurve(to: pt(0, 0.75), control: pt(1, 0.2))
            s.addQuadCurve(to: pt(0, -1.2), control: pt(-1, 0.2))
            s.closeSubpath()
            let (sx, sy) = geo.sweatAbove ? (18.4, top - 3.0) : (11 + geo.W / 2 + 1.75, top + 1.4)
            var t = CGAffineTransform(translationX: sx, y: sy + 1.5 * q)
            mini.append(.fill(s.copy(using: &t)!, .mood(o: P.o, r: P.r), alpha: P.sweat * sin(.pi * q)))
        }

        // what happens on top of it
        var over: [Item] = []
        let a = geo.amp / 5
        func pose(_ w: Double) -> (x: Double, ang: Double) { (11 + geo.amp * sin(w), -22 * cos(w)) }
        func broomAt(_ p: (x: Double, ang: Double), _ lift: Double, _ op: Double) {
            over.append(broom(p.x, top - 0.5 - 3.6 * cos(p.ang * .pi / 180) - lift, p.ang, op, handle: geo.handle))
        }
        switch st {
        case .idle:
            if v.dusty { over += redDust(top, nil, nil, a) }
        case .starting:
            if v.fromError { over += redDust(top, nil, nil, a) }
            let u = (ts - 0.15) / 0.45
            broomAt(pose(0), 9 * (1 - easeOut(u)), u * 3)
        case .cleaning:
            let w = tau * ts / period
            if v.fromError { over += redDust(top, ts, nil, a) }
            over += particles(w, top, reach: geo.reach)
            broomAt(pose(w), 0, 1)
        case .finishing, .stopping, .failing:
            let w = tau * (v.cleanT + min(ts, 0.25)) / period
            let k = ease(ts / 0.25), p = pose(w), up = ease((ts - 0.25) / 0.3)
            if v.fromError { over += redDust(top, v.cleanT + ts, nil, a) }
            if ts < 0.45 { over += particles(tau * (v.cleanT + ts) / period, top, reach: geo.reach) }
            if up < 1 { broomAt((lerp(p.x, 11, k), p.ang * (1 - k)), 10 * up, 1 - up) }
            if st == .failing { over += redDust(top, nil, clamp((ts - 0.3) / 0.75), a) }
            // The Mac mini keeps its original spot; the taller Macs keep the sparkle inside the canvas.
            let (sparkleX, sparkleY) = device == .mini ? (18.9, top - 2.4) : (min(19.3, 11 + geo.W / 2 + 0.9), max(3.2, top - 2.4))
            if st == .finishing, let s = sparkle(sparkleX, sparkleY, 2.7 * sin(.pi * clamp((ts - 0.6) / 0.5))) {
                over.append(s)
            }
        }
        return mini + over
    }

    /// The Mac mini, drawn directly in the 22×18 canvas (the original port; kept as it was).
    private static func miniBody(_ P: MiniFace, bottom: Double, sigh: Double, xo: Double, glance: Double,
                                 blink: Double) -> ([Item], Double) {
        let full = 5 + 1.5 * P.face
        let h = full * (1 - 0.09 * sigh)
        let top = bottom - h, cy = top + h / 2
        let f = P.face, ey = cy - 0.95 * f
        let open = 1 - clamp(P.arc + P.shut), leftIn = clamp(f * 1.4 - 0.2)
        let moodPaint = Paint.mood(o: P.o, r: P.r)

        var mini: [Item] = []
        mini.append(.fill(stroke(CGPath(roundedRect: CGRect(x: 3 + xo, y: top, width: 16, height: h),
                                        cornerWidth: 1.7, cornerHeight: 1.7, transform: nil), 1.3),
                          moodPaint, alpha: 1))
        func eye(_ x: Double, _ vis: Double) {
            let ex = x + xo + glance
            mini.append(.fill(CGPath(ellipseIn: CGRect(x: ex - 0.62, y: ey - 0.62 * blink, width: 1.24, height: 1.24 * blink),
                                     transform: nil), moodPaint, alpha: open * vis))
            if P.arc > 0.02 {
                let p = CGMutablePath()
                p.move(to: pt(ex - 0.8, ey + 0.35))
                p.addQuadCurve(to: pt(ex + 0.8, ey + 0.35), control: pt(ex, ey - 1.0))
                mini.append(.fill(stroke(p, 0.9), moodPaint, alpha: P.arc * vis))
            }
            if P.shut > 0.02 {
                mini.append(.fill(stroke(line(ex - 0.75, ey, ex + 0.75, ey), 0.9), moodPaint, alpha: P.shut * vis))
            }
        }
        eye(16.4 - 3 * f, 1)
        if f > 0.02 {
            eye(8.6, leftIn)
            let my = cy + 1.25, mo = clamp(f * 1.6 - 0.4)
            let m = CGMutablePath()
            m.move(to: pt(9.4 + xo, my + 0.35 * P.c))
            m.addQuadCurve(to: pt(12.6 + xo, my + 0.35 * P.c), control: pt(11 + xo, my - 0.95 * P.c))
            mini.append(.fill(stroke(m, 0.95), moodPaint, alpha: mo * (1 - P.wavy)))
            if P.wavy > 0.02 {
                // M x y q0.55 -0.8 1.1 0 t1.1 0 t1.1 0
                let sx = 9.35 + xo, sy = my + 0.1
                let w = CGMutablePath()
                w.move(to: pt(sx, sy))
                w.addQuadCurve(to: pt(sx + 1.1, sy), control: pt(sx + 0.55, sy - 0.8))
                w.addQuadCurve(to: pt(sx + 2.2, sy), control: pt(sx + 1.65, sy + 0.8))
                w.addQuadCurve(to: pt(sx + 3.3, sy), control: pt(sx + 2.75, sy - 0.8))
                mini.append(.fill(stroke(w, 0.9), moodPaint, alpha: mo * P.wavy))
            }
        }
        return (mini, top)
    }

    /// Mac Studio, MacBook and iMac (`.mini` here is the mockup's generic Mac mini, not used: the app
    /// draws the original `miniBody`): drawn in the Mac's own coordinates (x centred on 0, y = 0 at
    /// its bottom, negative upwards), then placed with translate(11 + xo, bottom) scale(s, s × sigh),
    /// strokes included, as the mockup's SVG group does.
    private static func deviceBody(_ kind: MacKind, _ geo: MacGeometry, _ P: MiniFace, bottom: Double, s: Double,
                                   sigh: Double, xo: Double, glance: Double, blink: Double) -> ([Item], Double) {
        let f = P.face
        let sy = s * (1 - 0.09 * sigh)
        let top = bottom - sy * geo.H
        let paint = Paint.mood(o: P.o, r: P.r)
        var local: [(CGPath, Double)] = []

        // body
        func outline(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ r: Double) {
            local.append((stroke(CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r,
                                        transform: nil), 1.3), 1))
        }
        switch kind {
        case .mini:
            outline(-8, -geo.H, 16, geo.H, 1.7)
        case .studio:
            outline(-6.5, -geo.H, 13, geo.H, 2.2)
            local.append((stroke(line(-4.6, -1.9, -2.5, -1.9), 0.9), clamp(1 - f * 1.6)))       // front slot
        case .macbook:
            outline(-7, -10.35, 14, 8.6, 1.3)
            local.append((stroke(line(-9.2, -0.65, 9.2, -0.65), 1.3), 1))                         // base
        case .imac:
            outline(-7.5, -11.7, 15, 9, 1.4)
            local.append((stroke(line(-6.85, -4.6, 6.85, -4.6), 0.7, cap: .butt), 1))              // chin line
            local.append((CGPath(rect: CGRect(x: -1.1, y: -2.75, width: 2.2, height: 2.1), transform: nil), 1))   // stand
            local.append((stroke(line(-3.2, -0.65, 3.2, -0.65), 1.3), 1))                         // foot
        }

        // face: the dot (power light, camera, chin dot) moves into place as the right eye
        let ey = geo.fy - 0.95
        let open = 1 - clamp(P.arc + P.shut), leftIn = clamp(f * 1.4 - 0.2)
        func eye(_ x: Double, _ y: Double, _ r: Double, _ vis: Double) {
            let ex = x + glance * f
            local.append((CGPath(ellipseIn: CGRect(x: ex - r, y: y - r * blink, width: 2 * r, height: 2 * r * blink),
                                 transform: nil), open * vis))
            if P.arc > 0.02 {
                let p = CGMutablePath()
                p.move(to: pt(ex - 0.8, y + 0.35))
                p.addQuadCurve(to: pt(ex + 0.8, y + 0.35), control: pt(ex, y - 1.0))
                local.append((stroke(p, 0.9), P.arc * vis))
            }
            if P.shut > 0.02 {
                local.append((stroke(line(ex - 0.75, y, ex + 0.75, y), 0.9), P.shut * vis))
            }
        }
        eye(lerp(geo.led.x, 2.4, f), lerp(geo.led.y, ey, f), lerp(geo.led.r, 0.62, f), 1)
        if f > 0.02 {
            eye(-2.4, ey, 0.62, leftIn)
            let my = geo.fy + 1.25, mo = clamp(f * 1.6 - 0.4)
            let m = CGMutablePath()
            m.move(to: pt(-1.6, my + 0.35 * P.c))
            m.addQuadCurve(to: pt(1.6, my + 0.35 * P.c), control: pt(0, my - 0.95 * P.c))
            local.append((stroke(m, 0.95), mo * (1 - P.wavy)))
            if P.wavy > 0.02 {
                let sx = -1.65, sy0 = my + 0.1
                let w = CGMutablePath()
                w.move(to: pt(sx, sy0))
                w.addQuadCurve(to: pt(sx + 1.1, sy0), control: pt(sx + 0.55, sy0 - 0.8))
                w.addQuadCurve(to: pt(sx + 2.2, sy0), control: pt(sx + 1.65, sy0 + 0.8))
                w.addQuadCurve(to: pt(sx + 3.3, sy0), control: pt(sx + 2.75, sy0 - 0.8))
                local.append((stroke(w, 0.9), mo * P.wavy))
            }
        }

        var t = CGAffineTransform(translationX: 11 + xo, y: bottom).scaledBy(x: s, y: sy)
        return (local.map { .fill($0.0.copy(using: &t)!, paint, alpha: $0.1) }, top)
    }

    static func broom(_ x: Double, _ y: Double, _ deg: Double, _ opacity: Double, handle: Double = 8) -> Item {
        var t = CGAffineTransform(translationX: x, y: y).rotated(by: deg * .pi / 180).scaledBy(x: 0.8, y: 0.8)
        let stick = stroke(line(0, -handle, 0, -0.2), 1.5)
        let ferrule = CGPath(roundedRect: CGRect(x: -2, y: -0.7, width: 4, height: 1.5), cornerWidth: 0.5, cornerHeight: 0.5, transform: nil)
        let bristles = CGMutablePath()
        bristles.move(to: pt(-2.1, 1.3))
        bristles.addLine(to: pt(2.1, 1.3))
        bristles.addLine(to: pt(3.4, 4.3))
        bristles.addQuadCurve(to: pt(-3.4, 4.3), control: pt(0, 5))
        bristles.closeSubpath()
        return .group(alpha: clamp(opacity), [stick, ferrule, bristles].map { .fill($0.copy(using: &t)!, .ink, alpha: 1) })
    }

    static func dot(_ x: Double, _ y: Double, _ r: Double, _ o: Double, _ paint: Paint = .ink) -> Item {
        .fill(CGPath(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r), transform: nil), paint, alpha: clamp(o))
    }

    /// `a` narrows the heap on smaller Macs (1 on the Mac mini).
    static func heap(_ x: Double, _ y: Double, _ o: Double, _ a: Double = 1) -> Item {
        let p = CGMutablePath()
        p.move(to: pt(x - 2.9 * a, y))
        p.addQuadCurve(to: pt(x, y - 2.6), control: pt(x - 1.6 * a, y - 2.9))
        p.addQuadCurve(to: pt(x + 2.9 * a, y), control: pt(x + 1.9 * a, y - 2.4))
        p.closeSubpath()
        return .fill(p, .red, alpha: clamp(o))
    }

    /// tc: nil = resting, else seconds since cleaning began. drop: nil, or 0…1 while falling in.
    /// a: the Mac's sweep width over the Mac mini's; the dust is drawn that much closer to the centre.
    static func redDust(_ top: Double, _ tc: Double?, _ drop: Double?, _ a: Double = 1) -> [Item] {
        var out: [Item] = []
        for (i, it) in dust.enumerated() {
            var x = a == 1 ? it.x : 11 + (it.x - 11) * a, lift = 0.0, o = 1.0
            if let drop {
                let u = clamp((drop - Double(i) * 0.18) / 0.6)
                lift = 4.5 * (1 - easeOut(u)); o = u * 2
            }
            if let tc, tc > it.launch {
                let u = (tc - it.launch) / 0.45
                if u >= 1 { continue }
                x += it.dir * 4.5 * u; lift = 4.5 * u - 5.5 * u * u; o = 1 - u
            }
            let base = top - 0.65
            out.append(it.heap ? heap(x, base - lift, o, a) : dot(x, base - it.r - lift, it.r, o, .red))
        }
        return out
    }

    /// reach: how far from the centre the dust starts (the sweep's half-width + 1.6).
    static func particles(_ w: Double, _ top: Double, reach: Double = 6.6) -> [Item] {
        var out: [Item] = []
        for (dir, at) in [(1.0, Double.pi / 2), (-1.0, 3 * Double.pi / 2)] {
            let a = frac((w - at) / tau)
            guard w > at, a < 0.5 else { continue }
            let u = a / 0.5
            for j in 0..<3 {
                let jd = Double(j)
                out.append(dot(11 + dir * (reach + (1.3 + jd * 0.9) * u * 2),
                               top - 1.4 - (2.2 + jd * 1.6) * u + 5.5 * u * u, 0.7 - jd * 0.08, 1 - u))
            }
        }
        return out
    }

    static func sparkle(_ x: Double, _ y: Double, _ s: Double) -> Item? {
        guard s > 0.01 else { return nil }
        let p = CGMutablePath()
        p.move(to: pt(0, -s))
        p.addQuadCurve(to: pt(s, 0), control: .zero)
        p.addQuadCurve(to: pt(0, s), control: .zero)
        p.addQuadCurve(to: pt(-s, 0), control: .zero)
        p.addQuadCurve(to: pt(0, -s), control: .zero)
        p.closeSubpath()
        var t = CGAffineTransform(translationX: x, y: y)
        return .fill(p.copy(using: &t)!, .ink, alpha: 1)
    }

    /// True when anything visible is orange or red (the image then cannot be a template).
    public static func hasColour(_ items: [Item]) -> Bool {
        items.contains { item in
            switch item {
            case .fill(_, let paint, let alpha):
                guard alpha > 0.004 else { return false }
                switch paint {
                case .ink: return false
                case .red: return true
                case .mood(let o, let r): return o > 0.004 || r > 0.004
                }
            case .group(let alpha, let children):
                return alpha > 0.004 && hasColour(children)
            }
        }
    }

    private static func stroke(_ path: CGPath, _ width: Double, cap: CGLineCap = .round) -> CGPath {
        path.copy(strokingWithWidth: width, lineCap: cap, lineJoin: .miter, miterLimit: 4)
    }

    private static func line(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) -> CGPath {
        let p = CGMutablePath()
        p.move(to: pt(x1, y1))
        p.addLine(to: pt(x2, y2))
        return p
    }
}

// MARK: - Renderer

/// Paints a frame of one Mac into a 22×18 pt vector `NSImage`.
///
/// When nothing orange or red is visible the image is a template (macOS tints it like any menu bar
/// icon). Otherwise it is drawn in colour, with the ink in the menu bar's text colour for `appearance`
/// (the menu bar can be dark while the app is light), so it must be re-rendered when that changes.
public enum MiniIconRenderer {
    public struct Palette: Equatable {
        public var ink: CGColor
        public var orange: CGColor
        public var red: CGColor

        /// Template drawing: only the alpha channel matters.
        public static let template = Palette(ink: CGColor(gray: 0, alpha: 1), orange: CGColor(gray: 0, alpha: 1),
                                             red: CGColor(gray: 0, alpha: 1))

        /// Opaque label colour (black or white), system orange and system red, as `appearance` shows them.
        public static func resolved(for appearance: NSAppearance) -> Palette {
            var p = Palette.template
            appearance.performAsCurrentDrawingAppearance {
                p = Palette(ink: srgb(.labelColor, opaque: true), orange: srgb(.systemOrange), red: srgb(.systemRed))
            }
            return p
        }

        private static func srgb(_ color: NSColor, opaque: Bool = false) -> CGColor {
            let c = color.usingColorSpace(.sRGB) ?? color
            return CGColor(srgbRed: c.redComponent, green: c.greenComponent, blue: c.blueComponent,
                           alpha: opaque ? 1 : c.alphaComponent)
        }
    }

    /// - Parameter updateMarker: draw the small update dot at the top right corner (1.1.1).
    public static func image(_ frame: MiniIconFrame, device: MacKind = .mini, appearance: NSAppearance,
                             updateMarker: Bool = false) -> NSImage {
        let items = MiniIconDrawing.items(for: frame, device: device)
        let template = !MiniIconDrawing.hasColour(items)
        return image(items, palette: template ? .template : .resolved(for: appearance), template: template,
                     updateMarker: updateMarker)
    }

    public static func image(_ items: [MiniIconDrawing.Item], palette: Palette, template: Bool,
                             updateMarker: Bool = false) -> NSImage {
        let image = NSImage(size: MiniIconDrawing.size, flipped: true) { _ in
            guard let cg = NSGraphicsContext.current?.cgContext else { return false }
            paint(items, in: cg, palette: palette)
            if updateMarker { paintUpdateMarker(in: cg, palette: palette) }
            return true
        }
        image.isTemplate = template
        return image
    }

    /// The update dot: centre and radius in the 22×18 canvas, and the clear ring around it that
    /// keeps it apart from the drawing under it.
    public static let markerCenter = CGPoint(x: 19.9, y: 2.1)
    public static let markerRadius: CGFloat = 2.0
    public static let markerGap: CGFloat = 0.9

    /// A dot in the ink colour (template: only its alpha counts, so it follows the menu bar's
    /// light or dark text like the rest of the icon), cut out of whatever is drawn beneath.
    static func paintUpdateMarker(in cg: CGContext, palette: Palette) {
        let c = markerCenter, r = markerRadius, outer = r + markerGap
        cg.saveGState()
        cg.setBlendMode(.clear)
        cg.fillEllipse(in: CGRect(x: c.x - outer, y: c.y - outer, width: 2 * outer, height: 2 * outer))
        cg.restoreGState()
        cg.saveGState()
        cg.setFillColor(palette.ink)
        cg.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
        cg.restoreGState()
    }

    /// Paints in the 22×18 canvas, y down (the caller sets up the flip).
    public static func paint(_ items: [MiniIconDrawing.Item], in cg: CGContext, palette: Palette) {
        for item in items {
            switch item {
            case .fill(let path, let paint, let alpha):
                guard alpha > 0.001 else { continue }
                cg.saveGState()
                cg.setAlpha(min(1, alpha))
                cg.setFillColor(color(paint, palette))
                cg.addPath(path)
                cg.fillPath()
                cg.restoreGState()
            case .group(let alpha, let children):
                guard alpha > 0.001 else { continue }
                cg.saveGState()
                cg.setAlpha(min(1, alpha))
                cg.beginTransparencyLayer(auxiliaryInfo: nil)
                paint(children, in: cg, palette: palette)
                cg.endTransparencyLayer()
                cg.restoreGState()
            }
        }
    }

    /// `color-mix(in srgb, red r%, color-mix(in srgb, orange o%, ink))`.
    static func color(_ paint: MiniIconDrawing.Paint, _ palette: Palette) -> CGColor {
        switch paint {
        case .ink: return palette.ink
        case .red: return palette.red
        case .mood(let o, let r): return mix(palette.red, mix(palette.orange, palette.ink, clamp(o)), clamp(r))
        }
    }

    /// `a` weighted by `k`, `b` by 1 − k, in sRGB.
    static func mix(_ a: CGColor, _ b: CGColor, _ k: Double) -> CGColor {
        guard k > 0 else { return b }
        guard k < 1 else { return a }
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ca = a.converted(to: space, intent: .defaultIntent, options: nil)?.components ?? [0, 0, 0, 1]
        let cb = b.converted(to: space, intent: .defaultIntent, options: nil)?.components ?? [0, 0, 0, 1]
        func comp(_ c: [CGFloat], _ i: Int) -> CGFloat { c.count >= 4 ? c[i] : (i == 3 ? (c.last ?? 1) : c[0]) }
        let alpha = comp(ca, 3) * k + comp(cb, 3) * (1 - k)
        // Premultiplied interpolation, like CSS color-mix.
        func channel(_ i: Int) -> CGFloat {
            guard alpha > 0 else { return 0 }
            return (comp(ca, i) * comp(ca, 3) * k + comp(cb, i) * comp(cb, 3) * (1 - k)) / alpha
        }
        return CGColor(srgbRed: channel(0), green: channel(1), blue: channel(2), alpha: alpha)
    }
}

// MARK: - Maths (the mockup's helpers)

let tau = Double.pi * 2
func clamp(_ v: Double) -> Double { max(0, min(1, v)) }
func ease(_ u: Double) -> Double { let u = clamp(u); return u * u * (3 - 2 * u) }
func easeOut(_ u: Double) -> Double { let u = clamp(u); return 1 - (1 - u) * (1 - u) * (1 - u) }
func frac(_ v: Double) -> Double { v - v.rounded(.down) }
func lerp(_ a: Double, _ b: Double, _ k: Double) -> Double { a + (b - a) * k }
private func pt(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }
