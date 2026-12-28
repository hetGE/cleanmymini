// Generates the app icons from original line drawings (no system artwork is read):
//
//   Resources/AppIcon.icns                                the Finder icon: the Mac mini, light
//   Resources/DeviceIcons/AppIcon-<kind>-<light|dark>.png the icon the app shows inside itself
//                                                         (About pane, alerts) for the Mac chosen in
//                                                         Settings > General > Icon, per appearance
//
// Each icon is a rounded square ("Paper" for light, "Night" for dark) with a soft gradient, a floor
// shadow and a monochrome drawing: the Mac with a smiling face, a solid broom leaning across its
// lower right corner (separated from the Mac by a hairline of background) and a few dust dots.
// Geometry is in a 100-unit box, as in the mockup the drawing was approved from. The 16 and 32 px
// representations use a simplified, heavier drawing so they stay legible.
//
//   DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift tools/make-icon.swift [preview-dir]
//
// With a preview directory, every PNG of the iconset is also copied there.

import AppKit

// MARK: - palette

struct Mode {
    let id: String
    let top, bottom, ink, edge, highlight, floor: CGColor
}

func rgba(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: a)
}

let modes = [
    Mode(id: "light", top: rgba(0xfcfaf4), bottom: rgba(0xeae6d9), ink: rgba(0x19191b),
         edge: rgba(0x000000, 0.16), highlight: rgba(0xffffff, 0.9), floor: rgba(0x000000, 0.10)),
    Mode(id: "dark", top: rgba(0x2c2c31), bottom: rgba(0x131315), ink: rgba(0xf4f3ee),
         edge: rgba(0xffffff, 0.10), highlight: rgba(0xffffff, 0.10), floor: rgba(0x000000, 0.45)),
]

let kinds = ["mini", "studio", "macbook", "imac"]

/// How much detail the drawing carries. `full` is the approved mockup; the small styles are for the
/// 16 and 32 px icns representations.
struct Detail {
    var line: CGFloat = 4.3          // outline width
    var thinLine: CGFloat = 2.6      // ports, chin line
    var handle: CGFloat = 3.7        // broom handle width
    var gap: CGFloat = 1.7           // background hairline around the broom
    var slit: CGFloat = 1.5          // bristle cuts
    var face = true
    var smallFace = false            // face drawn bolder for small sizes
    var statusLight = true
    var dust = true
    var zoom: CGFloat = 1            // scales the drawing about its centre
    var pad: CGFloat = 0.065         // inset of the drawing in the rounded square, of its width

    static let full = Detail()
    static let px32 = Detail(line: 7.0, handle: 7.0, gap: 3.0, slit: 0, smallFace: true,
                             statusLight: false, dust: false, zoom: 1.0, pad: 0.035)
    /// 16 px: drawn on the pixel grid instead (see `tinyInkLayer`); only `face` and `dust` matter.
    static let px16 = Detail(face: false, statusLight: false, dust: false)
}

// MARK: - drawing helpers (y-down, like the mockup's canvas)

func roundRect(_ c: CGContext, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) {
    let r = min(r, w / 2, h / 2)
    c.beginPath()
    c.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil))
}

func dot(_ c: CGContext, _ x: CGFloat, _ y: CGFloat, _ r: CGFloat) {
    c.fillEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
}

func face(_ c: CGContext, _ cx: CGFloat, _ cy: CGFloat, _ d: Detail) {
    guard d.face else { return }
    if d.smallFace {
        dot(c, cx - 9.5, cy - 2.5, 4.0); dot(c, cx + 9.5, cy - 2.5, 4.0)
    } else {
        dot(c, cx - 9, cy - 2, 3.1); dot(c, cx + 9, cy - 2, 3.1)
    }
    c.beginPath()
    c.addArc(center: CGPoint(x: cx, y: cy + 0.5), radius: 7, startAngle: .pi * 0.17, endAngle: .pi * 0.83, clockwise: false)
    c.strokePath()
}

func line(_ c: CGContext, _ pts: [(CGFloat, CGFloat, CGFloat, CGFloat)]) {
    c.beginPath()
    for (x1, y1, x2, y2) in pts {
        c.move(to: CGPoint(x: x1, y: y1)); c.addLine(to: CGPoint(x: x2, y: y2))
    }
    c.strokePath()
}

func device(_ c: CGContext, _ kind: String, _ d: Detail) {
    c.setLineWidth(d.line)
    switch kind {
    case "mini":
        roundRect(c, 10, 50, 62, 25, 7.5); c.strokePath()
        face(c, 41, 62.5, d)
        if d.statusLight { dot(c, 63.5, 69.5, 1.25) }
    case "studio":
        roundRect(c, 16, 35, 50, 40, 8.5); c.strokePath()
        face(c, 41, 50.5, d)
        if d.statusLight {
            c.setLineWidth(d.thinLine)
            line(c, [(25, 66.5, 29, 66.5), (33.5, 66.5, 37.5, 66.5), (46, 66.5, 52, 66.5)])
            dot(c, 57.5, 66.5, 1.3)
            c.setLineWidth(d.line)
        }
    case "macbook":
        roundRect(c, 15, 29, 52, 39, 5.5); c.strokePath()
        face(c, 41, 50, d)
        if d.statusLight { dot(c, 41, 34.6, 1.15) }
        roundRect(c, 6, 71.6, 70, 5.2, 2.6); c.fillPath()
        c.saveGState(); c.setBlendMode(.destinationOut)
        roundRect(c, 35, 71, 12, 2.3, 1.1); c.fillPath()
        c.restoreGState()
    case "imac":
        roundRect(c, 11, 21, 60, 42, 5.5); c.strokePath()
        face(c, 41, 37.5, d)
        c.setLineWidth(d.thinLine); line(c, [(12, 53, 70, 53)]); c.setLineWidth(d.line)
        c.beginPath()
        c.move(to: CGPoint(x: 35.5, y: 64)); c.addLine(to: CGPoint(x: 46.5, y: 64))
        c.addLine(to: CGPoint(x: 48.5, y: 74)); c.addLine(to: CGPoint(x: 33.5, y: 74)); c.closePath()
        c.fillPath()
        roundRect(c, 27, 73.4, 28, 4.2, 2.1); c.fillPath()
    default:
        fatalError("unknown kind \(kind)")
    }
}

/// Solid broom, upright, origin at the top of the ferrule. `grow` > 0 fattens the silhouette.
func broomSilhouette(_ c: CGContext, grow g: CGFloat, _ d: Detail) {
    c.setLineWidth(d.handle + 2 * g)
    line(c, [(0, -52, 0, 1)])
    c.setLineWidth(max(0.01, 2 * g))
    roundRect(c, -7.6, -1, 15.2, 6.2, 1.6)
    c.drawPath(using: g > 0 ? .fillStroke : .fill)
    c.beginPath()
    c.move(to: CGPoint(x: -7, y: 7.6)); c.addLine(to: CGPoint(x: 7, y: 7.6)); c.addLine(to: CGPoint(x: 12.6, y: 22.4))
    c.addQuadCurve(to: CGPoint(x: 11.4, y: 24), control: CGPoint(x: 13, y: 24))
    c.addLine(to: CGPoint(x: -11.4, y: 24))
    c.addQuadCurve(to: CGPoint(x: -12.6, y: 22.4), control: CGPoint(x: -13, y: 24))
    c.closePath()
    c.drawPath(using: g > 0 ? .fillStroke : .fill)
}

func broom(_ c: CGContext, _ x: CGFloat, _ y: CGFloat, _ rot: CGFloat, _ d: Detail) {
    c.saveGState()
    c.translateBy(x: x, y: y); c.rotate(by: rot)
    if d.gap > 0 {
        c.setBlendMode(.destinationOut); broomSilhouette(c, grow: d.gap, d); c.setBlendMode(.normal)
    }
    broomSilhouette(c, grow: 0, d)
    if d.slit > 0 {
        c.setBlendMode(.destinationOut); c.setLineWidth(d.slit); c.setLineCap(.butt)
        line(c, [(-2.4, 11.5, -4.3, 24.5), (2.4, 11.5, 4.3, 24.5)])
    }
    c.restoreGState()
}

let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func bitmap(_ n: Int) -> CGContext {
    let c = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.interpolationQuality = .high
    c.setShouldAntialias(true)
    // y-down, like the mockup.
    c.translateBy(x: 0, y: CGFloat(n)); c.scaleBy(x: 1, y: -1)
    return c
}

/// The drawing alone (Mac, broom, dust) in `ink`, `n` px square.
func inkLayer(_ n: Int, kind: String, ink: CGColor, _ d: Detail) -> CGImage {
    let c = bitmap(n)
    c.scaleBy(x: CGFloat(n) / 100, y: CGFloat(n) / 100)
    if d.zoom != 1 {
        c.translateBy(x: 50, y: 50); c.scaleBy(x: d.zoom, y: d.zoom); c.translateBy(x: -50, y: -50)
    }
    c.setStrokeColor(ink); c.setFillColor(ink)
    c.setLineCap(.round); c.setLineJoin(.round)
    device(c, kind, d)
    broom(c, 79.5, 61, 0.25, d)
    if d.dust { dot(c, 57, 86, 1.9); dot(c, 50, 82.5, 1.45); dot(c, 62.5, 81.5, 1.2) }
    return c.makeImage()!
}

/// The 16 px Mac mini, drawn on the pixel grid (pixel centres at .5) so its outline stays crisp:
/// a one-pixel rounded outline and a solid broom with a sub-pixel gap, no face, no dust. Covers the
/// whole 16 px icon; only the Mac mini is ever drawn this small (the icns).
func tinyInkLayer(ink: CGColor) -> CGImage {
    let c = bitmap(16)
    c.setStrokeColor(ink); c.setFillColor(ink)
    c.setLineCap(.round); c.setLineJoin(.round)
    roundRect(c, 2.5, 7.5, 8, 4, 1.5); c.setLineWidth(1); c.strokePath()
    func broomPath(grow g: CGFloat, blend: CGBlendMode) {
        c.saveGState(); c.setBlendMode(blend)
        c.setLineWidth(1.15 + 2 * g)
        line(c, [(12.9, 2.9, 11.35, 8.7)])
        c.beginPath()
        c.move(to: CGPoint(x: 10.1, y: 9.1)); c.addLine(to: CGPoint(x: 12.5, y: 9.1))
        c.addLine(to: CGPoint(x: 13.6, y: 13.0)); c.addLine(to: CGPoint(x: 9.0, y: 13.0)); c.closePath()
        c.setLineWidth(max(0.01, 2 * g))
        c.drawPath(using: g > 0 ? .fillStroke : .fill)
        c.restoreGState()
    }
    broomPath(grow: 0.75, blend: .destinationOut)
    broomPath(grow: 0, blend: .normal)
    return c.makeImage()!
}

func icon(_ s: Int, mode: Mode, kind: String, _ d: Detail = .full) -> CGImage {
    let c = bitmap(s)
    let S = CGFloat(s)
    let m = S * 0.098, b = S - 2 * m, r = b * 0.225
    let body = CGRect(x: m, y: m, width: b, height: b)
    func bodyPath(inset: CGFloat = 0) -> CGPath {
        let rect = body.insetBy(dx: inset, dy: inset)
        return CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
    }

    // Body with drop shadow (offset is in device space, which is y-up).
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -S * 0.012), blur: S * 0.03, color: rgba(0, 0.30))
    c.addPath(bodyPath()); c.setFillColor(mode.bottom); c.fillPath()
    c.restoreGState()

    c.saveGState()
    c.addPath(bodyPath()); c.clip()
    let g = CGGradient(colorsSpace: sRGB, colors: [mode.top, mode.bottom] as CFArray, locations: [0, 1])!
    c.drawLinearGradient(g, start: CGPoint(x: 0, y: m), end: CGPoint(x: 0, y: m + b), options: [])

    let pad = b * d.pad, dsz = b - 2 * pad, ox = m + pad, oy = m + pad
    // Soft floor shadow under the drawing.
    let fy = oy + dsz * 0.83
    c.saveGState()
    c.translateBy(x: 0, y: fy); c.scaleBy(x: 1, y: 0.16); c.translateBy(x: 0, y: -fy)
    let fg = CGGradient(colorsSpace: sRGB, colors: [mode.floor, rgba(0, 0)] as CFArray, locations: [0, 1])!
    c.drawRadialGradient(fg, startCenter: CGPoint(x: S * 0.5, y: fy), startRadius: 0,
                         endCenter: CGPoint(x: S * 0.5, y: fy), endRadius: dsz * 0.46, options: [])
    c.restoreGState()

    if s <= 16 {
        let ink = tinyInkLayer(ink: mode.ink)
        c.saveGState()
        c.translateBy(x: 0, y: S); c.scaleBy(x: 1, y: -1)
        c.draw(ink, in: CGRect(x: 0, y: 0, width: S, height: S))
        c.restoreGState()
    } else {
        let n = Int(dsz.rounded())
        let ink = inkLayer(n, kind: kind, ink: mode.ink, d)
        c.saveGState()
        c.translateBy(x: ox, y: oy + CGFloat(n)); c.scaleBy(x: 1, y: -1)
        c.draw(ink, in: CGRect(x: 0, y: 0, width: n, height: n))
        c.restoreGState()
    }
    c.restoreGState()

    // Edge highlight and edge line.
    c.addPath(CGPath(roundedRect: body.insetBy(dx: S / 512, dy: S / 512), cornerWidth: r, cornerHeight: r, transform: nil))
    c.setStrokeColor(mode.highlight); c.setLineWidth(S / 360); c.strokePath()
    c.addPath(bodyPath()); c.setStrokeColor(mode.edge); c.setLineWidth(max(1, S / 400)); c.strokePath()
    return c.makeImage()!
}

/// The drawing for an icns representation of `px` pixels.
func detail(forPixels px: Int) -> Detail {
    px <= 16 ? .px16 : px <= 32 ? .px32 : .full
}

// MARK: - output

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

let devicePixels = 512
let deviceDir = repoRoot.appendingPathComponent("Resources/DeviceIcons", isDirectory: true)
try FileManager.default.createDirectory(at: deviceDir, withIntermediateDirectories: true)
for kind in kinds {
    for mode in modes {
        let file = deviceDir.appendingPathComponent("AppIcon-\(kind)-\(mode.id).png")
        try writePNG(icon(devicePixels, mode: mode, kind: kind), to: file)
        print("wrote \(file.path)")
    }
}

let tmp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("CleanMyMini-icon-\(getpid())")
let iconset = tmp.appendingPathComponent("AppIcon.iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
let light = modes[0]
for base in [16, 32, 128, 256, 512] {
    for (scale, suffix) in [(1, ""), (2, "@2x")] {
        let px = base * scale
        try writePNG(icon(px, mode: light, kind: "mini", detail(forPixels: px)),
                     to: iconset.appendingPathComponent("icon_\(base)x\(base)\(suffix).png"))
    }
}

let output = repoRoot.appendingPathComponent("Resources/AppIcon.icns")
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

if CommandLine.arguments.count > 1 {
    let preview = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    try FileManager.default.createDirectory(at: preview, withIntermediateDirectories: true)
    for name in try FileManager.default.contentsOfDirectory(atPath: iconset.path) {
        let dest = preview.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.copyItem(at: iconset.appendingPathComponent(name), to: dest)
    }
    print("iconset copied to \(preview.path)")
}
try? FileManager.default.removeItem(at: tmp)
