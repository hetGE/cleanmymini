// Rewrites PNGs as 8-bit palette images (median cut, up to 256 colours with alpha), in sRGB.
// Used by tools/screenshots.sh to keep the README screenshots small without extra tools.
//
//   swiftc -O tools/quantize-png.swift -o /tmp/quantize-png && /tmp/quantize-png a.png b.png
//
// A file is only replaced when the result is smaller.
import Foundation
import CoreGraphics
import ImageIO
import Compression

struct Bin { var count = 0; var r = 0, g = 0, b = 0, a = 0 }

func key(_ r: Int, _ g: Int, _ b: Int, _ a: Int) -> Int { (r >> 3) << 13 | (g >> 3) << 8 | (b >> 3) << 3 | (a >> 5) }

func quantize(_ path: String) throws {
    let url = URL(fileURLWithPath: path)
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { throw NSError(domain: "read", code: 1) }
    let w = image.width, h = image.height
    var px = [UInt8](repeating: 0, count: w * h * 4)
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw NSError(domain: "ctx", code: 2) }
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    // Unpremultiply.
    for i in stride(from: 0, to: px.count, by: 4) {
        let a = Int(px[i + 3])
        if a == 0 { px[i] = 0; px[i + 1] = 0; px[i + 2] = 0; continue }
        if a < 255 { for c in 0..<3 { px[i + c] = UInt8(min(255, (Int(px[i + c]) * 255 + a / 2) / a)) } }
    }
    // Histogram (transparent pixels get their own palette entry 0).
    var bins = [Bin](repeating: Bin(), count: 1 << 18)
    var hasTransparent = false
    for i in stride(from: 0, to: px.count, by: 4) {
        let r = Int(px[i]), g = Int(px[i + 1]), b = Int(px[i + 2]), a = Int(px[i + 3])
        if a == 0 { hasTransparent = true; continue }
        let k = key(r, g, b, a)
        bins[k].count += 1; bins[k].r += r; bins[k].g += g; bins[k].b += b; bins[k].a += a
    }
    var used = (0..<bins.count).filter { bins[$0].count > 0 }
    func mean(_ k: Int) -> [Int] { let c = bins[k]; return [c.r / c.count, c.g / c.count, c.b / c.count, c.a / c.count] }
    let means = Dictionary(uniqueKeysWithValues: used.map { ($0, mean($0)) })
    // Median cut over the bins, weighted by pixel count.
    var boxes: [[Int]] = [used]
    used = []
    let maxColours = hasTransparent ? 255 : 256
    func spread(_ box: [Int]) -> (channel: Int, score: Double) {
        var best = (0, 0.0)
        let weight = Double(box.reduce(0) { $0 + bins[$1].count })
        for c in 0..<4 {
            var lo = 255, hi = 0
            for k in box { let v = means[k]![c]; lo = min(lo, v); hi = max(hi, v) }
            let s = Double(hi - lo) * (c == 3 ? 2 : 1) * weight.squareRoot()
            if s > best.1 { best = (c, s) }
        }
        return best
    }
    while boxes.count < maxColours {
        var pick = -1, pickChannel = 0, pickScore = 0.0
        for (i, box) in boxes.enumerated() where box.count > 1 {
            let s = spread(box)
            if s.score > pickScore { pick = i; pickChannel = s.channel; pickScore = s.score }
        }
        if pick < 0 { break }
        let sorted = boxes[pick].sorted { means[$0]![pickChannel] < means[$1]![pickChannel] }
        let total = sorted.reduce(0) { $0 + bins[$1].count }
        var acc = 0, cut = 1
        for (i, k) in sorted.enumerated() { acc += bins[k].count; if acc * 2 >= total { cut = max(1, min(sorted.count - 1, i + 1)); break } }
        boxes[pick] = Array(sorted[..<cut])
        boxes.append(Array(sorted[cut...]))
    }
    var palette: [[Int]] = hasTransparent ? [[0, 0, 0, 0]] : []
    var index = [Int: UInt8]()
    for box in boxes {
        var s = [0, 0, 0, 0], n = 0
        for k in box { let c = bins[k]; s[0] += c.r; s[1] += c.g; s[2] += c.b; s[3] += c.a; n += c.count }
        palette.append(s.map { $0 / max(1, n) })
        for k in box { index[k] = UInt8(palette.count - 1) }
    }
    // Pixels -> indices, rows prefixed with filter type 0.
    var raw = [UInt8](); raw.reserveCapacity((w + 1) * h)
    for y in 0..<h {
        raw.append(0)
        for x in 0..<w {
            let i = (y * w + x) * 4
            let a = Int(px[i + 3])
            raw.append(a == 0 ? 0 : index[key(Int(px[i]), Int(px[i + 1]), Int(px[i + 2]), a)]!)
        }
    }
    // zlib stream: header, raw deflate, Adler-32.
    var deflated = [UInt8](repeating: 0, count: raw.count + 1024)
    let n = compression_encode_buffer(&deflated, deflated.count, raw, raw.count, nil, COMPRESSION_ZLIB)
    guard n > 0 else { throw NSError(domain: "deflate", code: 3) }
    var a1: UInt32 = 1, a2: UInt32 = 0
    for b in raw { a1 = (a1 + UInt32(b)) % 65521; a2 = (a2 + a1) % 65521 }
    let adler = a2 << 16 | a1
    let zlib = [0x78, 0x9C] + deflated[..<n] + be(adler)

    var out = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    chunk(&out, "IHDR", be(UInt32(w)) + be(UInt32(h)) + [8, 3, 0, 0, 0])
    chunk(&out, "sRGB", [0])
    chunk(&out, "pHYs", be(144 * 39) + be(144 * 39) + [1])   // 144 dpi: shown at half size (Retina)
    chunk(&out, "PLTE", palette.flatMap { [UInt8($0[0]), UInt8($0[1]), UInt8($0[2])] })
    if let last = palette.lastIndex(where: { $0[3] < 255 }) {
        chunk(&out, "tRNS", palette[...last].map { UInt8($0[3]) })
    }
    chunk(&out, "IDAT", zlib)
    chunk(&out, "IEND", [])

    let before = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? Int.max
    if out.count < before {
        try out.write(to: url)
        print("\(path): \(before / 1024) KB -> \(out.count / 1024) KB, \(palette.count) colours")
    } else {
        print("\(path): kept (\(before / 1024) KB; palette version \(out.count / 1024) KB)")
    }
}

func be(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }

var crcTable: [UInt32] = (0..<256).map { n -> UInt32 in
    var c = UInt32(n)
    for _ in 0..<8 { c = c & 1 == 1 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
    return c
}

func chunk(_ out: inout Data, _ type: String, _ data: [UInt8]) {
    let t = Array(type.utf8)
    out.append(contentsOf: be(UInt32(data.count)))
    out.append(contentsOf: t)
    out.append(contentsOf: data)
    var c: UInt32 = 0xFFFFFFFF
    for b in t + data { c = crcTable[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
    out.append(contentsOf: be(c ^ 0xFFFFFFFF))
}

for path in CommandLine.arguments.dropFirst() {
    do { try quantize(path) } catch { print("\(path): failed (\(error))"); exit(1) }
}
