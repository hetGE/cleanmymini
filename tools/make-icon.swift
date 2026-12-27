// Generates Resources/AppIcon.icns: Apple's Mac mini system icon on a rounded
// square, with a broom sweeping it and a few sparkles.
//
//   DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift tools/make-icon.swift [preview.png]
//
// The Mac mini artwork is read from the running system (CoreTypes.bundle) at run
// time; it is Apple's and is not copied into the repo. The optional argument is a
// path for a 1024 px PNG preview of the master. The .iconset is kept in a temp dir
// whose path is printed, so individual sizes can be inspected.

import AppKit
import UniformTypeIdentifiers

let canvas: CGFloat = 1024

// MARK: - source artwork

func loadMacMini() -> (CGImage, String) {
    let base = "/System/Library/CoreServices/CoreTypes.bundle/Contents"
    let candidates = [
        "\(base)/Library/CoreTypes-0021.bundle/Contents/Resources/com.apple.macmini-2024.icns",
        "\(base)/Resources/com.apple.macmini-2020.icns",
    ]
    for path in candidates {
        if let img = NSImage(contentsOfFile: path), let cg = bestCGImage(img) {
            return (cg, path)
        }
    }
    // Last resort: ask Launch Services for the type's icon, wherever it lives.
    for id in ["com.apple.macmini-2024", "com.apple.macmini-2020"] {
        if let type = UTType(id), let cg = bestCGImage(NSWorkspace.shared.icon(for: type)) {
            return (cg, "UTType \(id)")
        }
    }
    fatalError("no Mac mini icon found on this system")
}

func bestCGImage(_ img: NSImage) -> CGImage? {
    var rect = CGRect(x: 0, y: 0, width: 1024, height: 1024)
    guard let cg = img.cgImage(forProposedRect: &rect, context: nil, hints: nil), cg.width >= 512 else { return nil }
    return cg
}

/// Bounding box of pixels with meaningful alpha, in CG (bottom-left) coordinates.
func opaqueBounds(_ image: CGImage) -> CGRect {
    let w = image.width, h = image.height
    var data = [UInt8](repeating: 0, count: w * h * 4)
    let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    var minX = w, minY = h, maxX = -1, maxY = -1
    for y in 0..<h {
        for x in 0..<w where data[(y * w + x) * 4 + 3] > 24 {
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        }
    }
    // Buffer rows run top to bottom; flip to CG coordinates.
    return CGRect(x: minX, y: h - 1 - maxY, width: maxX - minX + 1, height: maxY - minY + 1)
}

// MARK: - drawing helpers

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
}

/// Four-point star centred at `c` with outer radius `r`.
func sparklePath(center c: CGPoint, radius r: CGFloat) -> CGPath {
    let p = CGMutablePath()
    let inner = r * 0.22
    p.move(to: CGPoint(x: c.x, y: c.y + r))
    p.addQuadCurve(to: CGPoint(x: c.x + r, y: c.y), control: CGPoint(x: c.x + inner, y: c.y + inner))
    p.addQuadCurve(to: CGPoint(x: c.x, y: c.y - r), control: CGPoint(x: c.x + inner, y: c.y - inner))
    p.addQuadCurve(to: CGPoint(x: c.x - r, y: c.y), control: CGPoint(x: c.x - inner, y: c.y - inner))
    p.addQuadCurve(to: CGPoint(x: c.x, y: c.y + r), control: CGPoint(x: c.x - inner, y: c.y + inner))
    p.closeSubpath()
    return p
}

func drawEmoji(_ s: String, in ctx: CGContext, center: CGPoint, size: CGFloat, angle: CGFloat) {
    let font = NSFont(name: "Apple Color Emoji", size: size) ?? NSFont.systemFont(ofSize: size)
    let str = NSAttributedString(string: s, attributes: [.font: font])
    let b = str.size()
    ctx.saveGState()
    ctx.translateBy(x: center.x, y: center.y)
    ctx.rotate(by: angle * .pi / 180)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    str.draw(at: CGPoint(x: -b.width / 2, y: -b.height / 2))
    NSGraphicsContext.restoreGraphicsState()
    ctx.restoreGState()
}

// MARK: - master

func drawMaster(mini: CGImage) -> CGImage {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: Int(canvas), height: Int(canvas), bitsPerComponent: 8, bytesPerRow: 0,
                        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    ctx.setShouldAntialias(true)

    // Rounded square (Apple app icon grid: 824 pt body, centred, ~185 corner radius).
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let squircle = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0, 0, 0, 0.35))
    ctx.addPath(squircle)
    ctx.setFillColor(color(60, 140, 220))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()
    let gradient = CGGradient(colorsSpace: space,
                              colors: [color(132, 214, 248), color(38, 120, 214)] as CFArray,
                              locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 512, y: body.maxY), end: CGPoint(x: 512, y: body.minY), options: [])

    // Mac mini, cropped to its visible pixels and scaled to ~70% of the body width.
    let crop = opaqueBounds(mini)
    let flippedCrop = CGRect(x: crop.minX, y: CGFloat(mini.height) - crop.maxY, width: crop.width, height: crop.height)
    let device = mini.cropping(to: flippedCrop)!
    let dw = body.width * 0.70
    let dh = dw * crop.height / crop.width
    let deviceRect = CGRect(x: 512 - dw / 2 - 20, y: 540 - dh / 2, width: dw, height: dh)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: color(0, 30, 80, 0.40))
    ctx.draw(device, in: deviceRect)
    ctx.restoreGState()

    // Sparkles near the upper left of the device.
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 10, color: color(255, 255, 255, 0.8))
    ctx.setFillColor(color(255, 255, 255))
    for (pt, r) in [(CGPoint(x: deviceRect.minX + 20, y: deviceRect.maxY + 70), CGFloat(62)),
                    (CGPoint(x: deviceRect.minX + 120, y: deviceRect.maxY + 140), CGFloat(34)),
                    (CGPoint(x: deviceRect.minX - 20, y: deviceRect.maxY - 40), CGFloat(26))] {
        ctx.addPath(sparklePath(center: pt, radius: r))
        ctx.fillPath()
    }
    ctx.restoreGState()

    // Broom sweeping across the lower right of the device.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 22, color: color(0, 30, 80, 0.45))
    drawEmoji("\u{1F9F9}", in: ctx, center: CGPoint(x: deviceRect.maxX - 70, y: deviceRect.minY + 40),
              size: 540, angle: 14)
    ctx.restoreGState()

    ctx.restoreGState()
    return ctx.makeImage()!
}

// MARK: - output

func resized(_ image: CGImage, to px: Int) -> CGImage {
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: px, height: px))
    return ctx.makeImage()!
}

func writePNG(_ image: CGImage, to url: URL) throws {
    let rep = NSBitmapImageRep(cgImage: image)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "make-icon", code: 1, userInfo: [NSLocalizedDescriptionKey: "PNG encode failed"])
    }
    try data.write(to: url)
}

let scriptDir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let repoRoot = FileManager.default.fileExists(atPath: root.appendingPathComponent("Package.swift").path)
    ? root : scriptDir.deletingLastPathComponent()
let output = repoRoot.appendingPathComponent("Resources/AppIcon.icns")

let (mini, source) = loadMacMini()
print("source: \(source) (\(mini.width)x\(mini.height))")
let master = drawMaster(mini: mini)

let tmp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("CleanMyMini-icon-\(getpid())")
let iconset = tmp.appendingPathComponent("AppIcon.iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try writePNG(resized(master, to: base), to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try writePNG(resized(master, to: base * 2), to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}

let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", output.path]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else {
    FileHandle.standardError.write("error: iconutil failed (\(iconutil.terminationStatus))\n".data(using: .utf8)!)
    exit(1)
}
print("wrote \(output.path)")
print("iconset: \(iconset.path)")

if CommandLine.arguments.count > 1 {
    let preview = URL(fileURLWithPath: CommandLine.arguments[1])
    try writePNG(master, to: preview)
    print("preview: \(preview.path)")
}
