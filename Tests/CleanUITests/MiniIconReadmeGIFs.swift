import XCTest
import AppKit
import ImageIO
import UniformTypeIdentifiers
import CleanCore
@testable import CleanUI

/// Writes the README's animated menu bar icons, one GIF per Mac, drawn by the real animator and
/// renderer. Runs only when CLEANUI_ICON_GIFS is set to the output directory, e.g.
/// `CLEANUI_ICON_GIFS=docs/images swift test --filter MiniIconReadmeGIFs`
/// (writes icon-mini.gif, icon-studio.gif, icon-macbook.gif, icon-imac.gif).
///
/// Each GIF is a dark rounded tile with the icon in its dark-appearance colours, scaled up as vector
/// art, and the free-space text the menu bar shows next to it. The loop: fine → space getting low
/// (worried, with its gesture) → critical (sad, a sigh) → a clean sweeps → happy ending → fine.
@MainActor
final class MiniIconReadmeGIFs: XCTestCase {
    /// Pixel size of the tile and of one icon point.
    static let size = (w: 360, h: 300)
    static let scale: CGFloat = 11
    /// Where the icon's canvas starts: room above it for the broom, which reaches above the canvas.
    static let iconTop: CGFloat = 42
    static let fps = 20.0
    static let tile = (r: 0x1d, g: 0x21, b: 0x27)
    static let text = NSColor(srgbRed: 0xc9 / 255.0, green: 0xcf / 255.0, blue: 0xd6 / 255.0, alpha: 1)

    /// What happens (seconds from the start of the loop).
    enum Event { case level(DiskLevel), start, finish }
    static let script: [(Double, Event)] = [
        (0.6, .level(.warning)),    // worry gesture from 1.6 s to 4.5 s
        (4.5, .level(.critical)),   // sigh from 5.5 s, blink at 6.7 s
        (6.9, .start),              // broom lands, sweeps
        (8.9, .finish),             // space back to normal: hop, smile, sparkle, then calm
    ]
    static let length = 12.2

    /// The free-space text: consistent with the default thresholds (worried under 10 GB, cleans under 5 GB).
    static func title(_ level: DiskLevel) -> String {
        switch level {
        case .warning: "8.6 GB"
        case .critical: "4.2 GB"
        default: "38 GB"
        }
    }

    func testWriteReadmeGIFs() throws {
        guard let path = ProcessInfo.processInfo.environment["CLEANUI_ICON_GIFS"] else {
            throw XCTSkip("set CLEANUI_ICON_GIFS to the directory for the README's icon GIFs")
        }
        let dir = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let frames = Self.story()
        for device in MacKind.allCases {
            let images = try frames.map { try Self.render($0.frame, title: $0.title, device: device) }
            let url = dir.appendingPathComponent("icon-\(device.rawValue).gif")
            try Self.writeGIF(images, to: url)
        }
    }

    // MARK: Story

    /// The animator's frames, sampled at `fps`, with the menu bar text for each.
    static func story() -> [(frame: MiniIconFrame, title: String)] {
        final class Clock { var t = 1000.0 }
        let clock = Clock()
        let icon = MiniIconAnimator(now: { clock.t })
        var inputs = MiniIconAnimator.Inputs(level: .normal)
        icon.update(inputs)
        func step(_ seconds: Double) {
            for _ in 0..<Int((seconds / 0.01).rounded()) { clock.t += 0.01; icon.tick() }
        }
        step(2)                                         // settle on the calm face

        var out: [(MiniIconFrame, String)] = []
        var pending = script
        let count = Int((length * fps).rounded())
        for i in 0..<count {
            let t = Double(i) / fps
            while let (at, event) = pending.first, at <= t + 1e-9 {
                pending.removeFirst()
                switch event {
                case .level(let l): inputs.level = l
                case .start: inputs.cleaning = true
                case .finish:
                    inputs.cleaning = false
                    inputs.level = .normal
                    inputs.lastRun = .init()
                }
                icon.update(inputs)
            }
            out.append((icon.frame, title(inputs.level)))
            step(1 / fps)
        }
        return out
    }

    // MARK: Drawing

    static func render(_ frame: MiniIconFrame, title: String, device: MacKind) throws -> CGImage {
        let (w, h) = size
        let ctx = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        // y down, like the icon's canvas.
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        let bounds = CGRect(x: 0, y: 0, width: w, height: h)
        ctx.addPath(CGPath(roundedRect: bounds, cornerWidth: 64, cornerHeight: 64, transform: nil))
        ctx.setFillColor(CGColor(srgbRed: CGFloat(tile.r) / 255, green: CGFloat(tile.g) / 255,
                                 blue: CGFloat(tile.b) / 255, alpha: 1))
        ctx.fillPath()

        // The icon: 22×18 pt, centred, above the text.
        let iconW = 22 * scale, iconH = 18 * scale
        ctx.saveGState()
        ctx.translateBy(x: (CGFloat(w) - iconW) / 2, y: iconTop)
        ctx.scaleBy(x: scale, y: scale)
        let palette = MiniIconRenderer.Palette.resolved(for: NSAppearance(named: .darkAqua)!)
        MiniIconRenderer.paint(MiniIconDrawing.items(for: frame, device: device), in: ctx, palette: palette)
        ctx.restoreGState()

        // The free-space text, as the menu bar shows it.
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        let font = NSFont.monospacedDigitSystemFont(ofSize: 30, weight: .semibold)
        let string = NSAttributedString(string: title, attributes: [.font: font, .foregroundColor: text])
        let sz = string.size()
        string.draw(at: NSPoint(x: (CGFloat(w) - sz.width) / 2, y: iconTop + iconH + 6))
        NSGraphicsContext.restoreGraphicsState()
        return try XCTUnwrap(ctx.makeImage())
    }

    // MARK: GIF

    /// Quantises every frame to one shared palette of the most used colours (the art is flat), makes
    /// the tile's corners fully transparent, merges repeated frames and writes a looping GIF.
    static func writeGIF(_ images: [CGImage], to url: URL) throws {
        let (w, h) = size
        var pixels: [[UInt32]] = []
        for image in images {
            var buf = [UInt32](repeating: 0, count: w * h)
            let drawn = buf.withUnsafeMutableBytes { raw -> Bool in
                guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
                return true
            }
            XCTAssertTrue(drawn)
            pixels.append(buf)
        }

        // Alpha: below half is transparent, the rest is the opaque tile colour underneath.
        let bg = UInt32(tile.r) | UInt32(tile.g) << 8 | UInt32(tile.b) << 16
        func opaque(_ p: UInt32) -> UInt32 {
            let a = p >> 24
            if a < 128 { return 0 }
            if a == 255 { return p }
            // premultiplied over the tile
            var out: UInt32 = 0xff00_0000
            for shift in [0, 8, 16] as [UInt32] {
                let c = (p >> shift) & 0xff, b = (bg >> shift) & 0xff
                out |= min(255, c + b * (255 - a) / 255) << shift
            }
            return out
        }
        for i in pixels.indices { pixels[i] = pixels[i].map(opaque) }

        var histogram: [UInt32: Int] = [:]
        for frame in pixels { for p in frame where p != 0 { histogram[p, default: 0] += 1 } }
        let palette = histogram.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(255).map(\.key)
        var nearest: [UInt32: UInt32] = [0: 0]
        for c in palette { nearest[c] = c }
        func channel(_ c: UInt32, _ s: UInt32) -> Int { Int((c >> s) & 0xff) }
        for i in pixels.indices {
            pixels[i] = pixels[i].map { p in
                if let q = nearest[p] { return q }
                let q = palette.min { a, b in
                    let da = (0..<3).reduce(0) { let d = channel(a, UInt32($1 * 8)) - channel(p, UInt32($1 * 8)); return $0 + d * d }
                    let db = (0..<3).reduce(0) { let d = channel(b, UInt32($1 * 8)) - channel(p, UInt32($1 * 8)); return $0 + d * d }
                    return da < db
                }!
                nearest[p] = q
                return q
            }
        }

        // Repeated frames become one longer frame.
        var runs: [(pixels: [UInt32], frames: Int)] = []
        for frame in pixels {
            if let last = runs.last, last.pixels == frame { runs[runs.count - 1].frames += 1 } else { runs.append((frame, 1)) }
        }
        // The loop ends where it starts; fold an identical last run into the first.
        if runs.count > 1, runs[0].pixels == runs[runs.count - 1].pixels {
            runs[0].frames += runs.removeLast().frames
        }

        try? FileManager.default.removeItem(at: url)
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, runs.count, nil))
        CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for run in runs {
            var data = run.pixels
            let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes: &data, count: data.count * 4) as CFData))
            let image = try XCTUnwrap(CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                              provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
            let delay = Double(run.frames) / fps
            CGImageDestinationAddImage(dest, image, [kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFDelayTime: delay, kCGImagePropertyGIFUnclampedDelayTime: delay,
            ]] as CFDictionary)
        }
        XCTAssertTrue(CGImageDestinationFinalize(dest), "could not write \(url.path)")
        // ImageIO labels the file GIF87a although it holds animation extensions, which only
        // GIF89a defines. Strict decoders may show a still, so correct the version bytes.
        var data = try Data(contentsOf: url)
        if data.prefix(6) == Data("GIF87a".utf8) {
            data.replaceSubrange(0..<6, with: Data("GIF89a".utf8))
            try data.write(to: url)
        }
    }
}
