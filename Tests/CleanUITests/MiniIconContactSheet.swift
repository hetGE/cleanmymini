import XCTest
import AppKit
import CleanCore
@testable import CleanUI

/// Writes a contact sheet of the menu bar icon's key frames for a human to review. Runs only when
/// CLEANUI_ICON_SHEET is set to the PNG path, e.g.
/// `CLEANUI_ICON_SHEET=/tmp/icon/contact.png swift test --filter MiniIconContactSheet`.
/// CLEANUI_ICON_DEVICES picks the Macs: `all`, or a list such as `studio,imac` (default `mini`).
/// CLEANUI_ICON_MARKER=1 draws the update marker on every frame (1.1.1).
/// The Mac mini's sheet keeps the given name; the others get `-<kind>` before the extension
/// (contact-studio.png), and their single frames a `<kind>-` prefix.
///
/// Each column: the frame at 8x on a light and a dark stage, then at real size (1x and 2x pixels)
/// on a light and a dark menu bar strip. Template frames are tinted the way the menu bar tints them.
@MainActor
final class MiniIconContactSheet: XCTestCase {
    func testWriteContactSheet() throws {
        guard let path = ProcessInfo.processInfo.environment["CLEANUI_ICON_SHEET"] else {
            throw XCTSkip("set CLEANUI_ICON_SHEET to write the icon contact sheet")
        }
        let base = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: base.deletingLastPathComponent(), withIntermediateDirectories: true)
        let frames = Self.frames()
        let dir = base.deletingLastPathComponent()
        for device in Self.devices(ProcessInfo.processInfo.environment["CLEANUI_ICON_DEVICES"]) {
            let url = device == .mini ? base : dir.appendingPathComponent(
                base.deletingPathExtension().lastPathComponent + "-\(device.rawValue)." + base.pathExtension)
            try Self.sheet(frames, device: device).write(to: url)
            // Each frame at 8x on its own, for side-by-side comparisons.
            let prefix = device == .mini ? "" : "\(device.rawValue)-"
            for (i, (name, frame)) in frames.enumerated() {
                let file = dir.appendingPathComponent(prefix + String(format: "frame-%02d-%@.png", i + 1,
                                                                      name.split(separator: "\n")[0].lowercased()
                                                                         .replacingOccurrences(of: " ", with: "-")
                                                                         .replacingOccurrences(of: ",", with: "")))
                try Self.single(frame, device: device, scale: 8).write(to: file)
            }
        }
    }

    static func devices(_ raw: String?) -> [MacKind] {
        guard let raw, !raw.isEmpty else { return [.mini] }
        if raw.lowercased() == "all" { return MacKind.allCases }
        return raw.split(separator: ",").compactMap { MacKind(rawValue: $0.trimmingCharacters(in: .whitespaces).lowercased()) }
    }

    // MARK: Frames

    static func frames() -> [(String, MiniIconFrame)] {
        let g = MiniGestures.mockup(time: 1.1)          // the mockup draws its stills at time 1.1
        var out: [(String, MiniIconFrame)] = [
            ("Fine\n(still)", MiniIconFrame(face: MiniMood.normal.params, gestures: g)),
            ("Getting low\n(still)", MiniIconFrame(face: MiniMood.warning.params, gestures: g)),
            ("Critical\n(still)", MiniIconFrame(face: MiniMood.critical.params, gestures: g)),
            ("Cleaning\n(still, ts 0.52)", MiniIconFrame(face: MiniFaceKey(.critical, clean: true).params, stage: .cleaning, ts: 0.52, gestures: g)),
            ("Just cleaned\n(still, ts 0.86)", MiniIconFrame(face: MiniMood.happy.params, stage: .finishing, ts: 0.86, gestures: g)),
            ("Last clean failed\n(still)", MiniIconFrame(face: MiniMood.normal.params, dusty: true, gestures: g)),
        ]
        // Mid-transition frames, produced by the real animator from a critical start.
        out.append(("Starting\nts 0.3", Sim.run { s in s.start(); s.until(.starting, 0.3) }))
        out.append(("Finishing\nts 0.3", Sim.run { s in s.start(); s.run(2); s.end(level: .normal); s.until(.finishing, 0.3) }))
        out.append(("Finishing\nts 0.86", Sim.run { s in s.start(); s.run(2); s.end(level: .normal); s.until(.finishing, 0.86) }))
        out.append(("Failing\nts 0.7", Sim.run { s in s.start(); s.run(2); s.end(failed: true); s.until(.failing, 0.7) }))
        out.append(("After failure,\ncleaning ts 0.3", Sim.run { s in
            s.start(); s.run(2); s.end(failed: true); s.run(2); s.start(); s.until(.cleaning, 0.3)
        }))
        // How the app differs from the mockup's stills: gestures come one at a time.
        out.append(("Getting low, app\nbetween gestures", MiniIconFrame(face: MiniMood.warning.params)))
        out.append(("Getting low, app\nworry gesture 1.1 s", MiniIconFrame(face: MiniMood.warning.params,
                                                                       gestures: MiniIconAnimator.gestures(kind: .warning, at: 1.1))))
        out.append(("Critical, app\nsigh at its deepest", MiniIconFrame(face: MiniMood.critical.params,
                                                                     gestures: MiniIconAnimator.gestures(kind: .critical, at: 0.4725))))
        return out
    }

    /// Drives a real animator with a manual clock in 10 ms steps.
    @MainActor
    final class Sim {
        let clock = ManualClock()
        let icon: MiniIconAnimator
        var inputs = MiniIconAnimator.Inputs(level: .critical)

        init() {
            let c = clock
            icon = MiniIconAnimator(now: { c.t })
            icon.update(inputs)
            run(2)
        }

        static func run(_ script: (Sim) -> Void) -> MiniIconFrame {
            let s = Sim()
            script(s)
            return s.icon.frame
        }

        func run(_ seconds: Double) {
            for _ in 0..<Int((seconds / 0.01).rounded()) { clock.t += 0.01; icon.tick() }
        }

        func start() { inputs.cleaning = true; icon.update(inputs) }

        func end(failed: Bool = false, level: DiskLevel? = nil) {
            inputs.cleaning = false
            if let level { inputs.level = level }
            inputs.lastRun = .init(failed: failed)
            icon.update(inputs)
        }

        /// Runs until the animator is in `stage` at `ts` (to 10 ms).
        func until(_ stage: MiniIconFrame.Stage, _ ts: Double) {
            var guardSteps = 2000
            while !(icon.stage == stage && icon.frame.ts >= ts - 0.005), guardSteps > 0 {
                clock.t += 0.01; icon.tick(); guardSteps -= 1
            }
            precondition(guardSteps > 0, "never reached \(stage) at \(ts)")
        }
    }

    // MARK: Drawing

    static let lightStage = NSColor(srgbRed: 0xe9 / 255.0, green: 0xec / 255.0, blue: 0xea / 255.0, alpha: 1)
    static let darkStage = NSColor(srgbRed: 0x26 / 255.0, green: 0x2b / 255.0, blue: 0x2a / 255.0, alpha: 1)
    static let lightBar = NSColor(srgbRed: 0xe6 / 255.0, green: 0xe3 / 255.0, blue: 0xde / 255.0, alpha: 1)
    static let darkBar = NSColor(srgbRed: 0x2b / 255.0, green: 0x2c / 255.0, blue: 0x30 / 255.0, alpha: 1)

    /// `CLEANUI_ICON_MARKER=1`: every frame with the update marker (1.1.1).
    static let updateMarker = ProcessInfo.processInfo.environment["CLEANUI_ICON_MARKER"] != nil

    /// The icon as the menu bar shows it on `appearance`: template frames tinted with the ink.
    static func draw(_ frame: MiniIconFrame, device: MacKind = .mini, in rect: NSRect, appearance: NSAppearance) {
        let image = MiniIconRenderer.image(frame, device: device, appearance: appearance, updateMarker: updateMarker)
        guard let cg = NSGraphicsContext.current?.cgContext else { return }
        cg.saveGState()
        cg.beginTransparencyLayer(auxiliaryInfo: nil)
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        if image.isTemplate {
            cg.setFillColor(MiniIconRenderer.Palette.resolved(for: appearance).ink)
            cg.setBlendMode(.sourceAtop)
            cg.fill(rect)
        }
        cg.endTransparencyLayer()
        cg.restoreGState()
    }

    static func render(width: Int, height: Int, _ body: () -> Void) throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = NSSize(width: width, height: height)
        let ctx = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
        let cg = ctx.cgContext
        cg.translateBy(x: 0, y: CGFloat(height))
        cg.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
        body()
        NSGraphicsContext.restoreGraphicsState()
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    static func single(_ frame: MiniIconFrame, device: MacKind = .mini, scale: Int) throws -> Data {
        let w = 22 * scale, h = 18 * scale
        return try render(width: w * 2, height: h) {
            lightStage.setFill(); NSRect(x: 0, y: 0, width: w, height: h).fill()
            darkStage.setFill(); NSRect(x: w, y: 0, width: w, height: h).fill()
            draw(frame, device: device, in: NSRect(x: 0, y: 0, width: w, height: h), appearance: NSAppearance(named: .aqua)!)
            draw(frame, device: device, in: NSRect(x: w, y: 0, width: w, height: h), appearance: NSAppearance(named: .darkAqua)!)
        }
    }

    static func sheet(_ frames: [(String, MiniIconFrame)], device: MacKind = .mini) throws -> Data {
        let big = NSSize(width: 176, height: 144), pad: CGFloat = 12
        let colW = big.width + pad, titleH: CGFloat = 36, stripH: CGFloat = 48
        let perRow = 7
        let rows = (frames.count + perRow - 1) / perRow
        let blockH = titleH + big.height * 2 + 8 + stripH * 2 + 8 + pad
        let width = Int(pad + colW * CGFloat(perRow)), height = Int(pad + blockH * CGFloat(rows))
        let light = NSAppearance(named: .aqua)!, dark = NSAppearance(named: .darkAqua)!
        let font = NSFont.systemFont(ofSize: 11, weight: .medium)
        return try render(width: width, height: height) {
            NSColor.white.setFill()
            NSRect(x: 0, y: 0, width: width, height: height).fill()
            for (i, (name, frame)) in frames.enumerated() {
                let x = pad + colW * CGFloat(i % perRow)
                var y = pad + blockH * CGFloat(i / perRow)
                (name as NSString).draw(in: NSRect(x: x, y: y, width: big.width, height: titleH),
                                        withAttributes: [.font: font, .foregroundColor: NSColor.black])
                y += titleH
                for (bg, app) in [(lightStage, light), (darkStage, dark)] {
                    let r = NSRect(origin: NSPoint(x: x, y: y), size: big)
                    bg.setFill(); r.fill()
                    draw(frame, device: device, in: r, appearance: app)
                    y += big.height + 4
                }
                y += 4
                for (bg, app) in [(lightBar, light), (darkBar, dark)] {
                    bg.setFill(); NSRect(x: x, y: y, width: big.width, height: stripH - 4).fill()
                    draw(frame, device: device, in: NSRect(x: x + 14, y: y + 13, width: 22, height: 18), appearance: app)       // 1x
                    draw(frame, device: device, in: NSRect(x: x + 64, y: y + 4, width: 44, height: 36), appearance: app)        // 2x
                    y += stripH
                }
            }
        }
    }
}
