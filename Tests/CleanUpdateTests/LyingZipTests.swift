import XCTest
@testable import CleanUpdate

/// Zips whose local headers disagree with the central directory (what `check` reads).
/// `ditto` extracts by the local headers, so the central-directory checks can be sidestepped.
enum LyingZip {
    struct Entry { var cdName: String; var localName: String; var data: Data; var mode: UInt32; var cdSize: UInt32? }
    static func make(_ entries: [Entry]) -> Data {
        var out = Data(), central = Data()
        func le16(_ v: Int, _ d: inout Data) { d.append(UInt8(v & 0xff)); d.append(UInt8((v >> 8) & 0xff)) }
        func le32(_ v: UInt32, _ d: inout Data) { for i in 0..<4 { d.append(UInt8((v >> (8 * UInt32(i))) & 0xff)) } }
        for e in entries {
            let ln = Data(e.localName.utf8), cn = Data(e.cdName.utf8)
            let crc = ZipWriter.crc32(e.data), offset = UInt32(out.count), size = UInt32(e.data.count)
            le32(0x0403_4b50, &out); le16(20, &out); le16(0, &out); le16(0, &out); le16(0, &out); le16(0x21, &out)
            le32(crc, &out); le32(size, &out); le32(size, &out); le16(ln.count, &out); le16(0, &out); out.append(ln); out.append(e.data)
            le32(0x0201_4b50, &central); le16(0x0314, &central); le16(20, &central); le16(0, &central)
            le16(0, &central); le16(0, &central); le16(0x21, &central)
            le32(crc, &central); le32(e.cdSize ?? size, &central); le32(e.cdSize ?? size, &central)
            le16(cn.count, &central); le16(0, &central); le16(0, &central); le16(0, &central); le16(0, &central)
            le32(e.mode << 16, &central); le32(offset, &central); central.append(cn)
        }
        let cdOffset = UInt32(out.count)
        out.append(central)
        le32(0x0605_4b50, &out); le16(0, &out); le16(0, &out); le16(entries.count, &out); le16(entries.count, &out)
        le32(UInt32(central.count), &out); le32(cdOffset, &out); le16(0, &out)
        return out
    }
    static var base: [Entry] {
        [Entry(cdName: "CleanMyMini.app/", localName: "CleanMyMini.app/", data: Data(), mode: 0o040755, cdSize: nil),
         Entry(cdName: "CleanMyMini.app/Contents/", localName: "CleanMyMini.app/Contents/", data: Data(), mode: 0o040755, cdSize: nil),
         Entry(cdName: "CleanMyMini.app/Contents/Info.plist", localName: "CleanMyMini.app/Contents/Info.plist",
               data: Data("<plist/>".utf8), mode: 0o100644, cdSize: nil)]
    }
}

/// 0.9 bug hunt: what `ditto` would write must be what the central directory announced.
final class LyingZipTests: XCTestCase {
    /// The central directory announces 10 bytes; ditto writes what the local header says (8 MiB here,
    /// up to ~1000x the download with deflate) before `checkTree` looks at anything.
    func testUnpackedSizeMustNotExceedTheCentralDirectory() throws {
        let dir = try Fixtures.tempDir("bomb")
        defer { try? FileManager.default.removeItem(at: dir) }
        let big = Data(count: 8 * 1024 * 1024)
        let zip = LyingZip.make(LyingZip.base + [.init(cdName: "CleanMyMini.app/Contents/big", localName: "CleanMyMini.app/Contents/big",
                                                         data: big, mode: 0o100644, cdSize: 10)])
        let url = dir.appendingPathComponent("a.zip"); try zip.write(to: url)
        let entries = try ZipArchive.entries(of: url)
        XCTAssertNoThrow(try ZipArchive.check(entries), "the central directory looks fine: 10 bytes")
        let dest = dir.appendingPathComponent("out"); try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: false)
        XCTAssertThrowsError(try ZipArchive.unpack(url, into: dest), "an entry larger than announced must be refused")
        let written = (try? FileManager.default.attributesOfItem(atPath: dest.appendingPathComponent("CleanMyMini.app/Contents/big").path)[.size] as? Int) ?? 0
        XCTAssertLessThanOrEqual(written, 10, "ditto wrote \(written) bytes for an entry announced as 10")
    }

    /// The name checked is the central directory's; the file written is the local header's.
    func testLocalNamesMustMatchTheCentralDirectory() throws {
        let dir = try Fixtures.tempDir("names")
        defer { try? FileManager.default.removeItem(at: dir) }
        let zip = LyingZip.make(LyingZip.base + [.init(cdName: "CleanMyMini.app/Contents/x", localName: "CleanMyMini.app/Contents/MacOS/other",
                                                         data: Data("x".utf8), mode: 0o100644, cdSize: nil)])
        let url = dir.appendingPathComponent("a.zip"); try zip.write(to: url)
        XCTAssertNoThrow(try ZipArchive.check(try ZipArchive.entries(of: url)))
        let dest = dir.appendingPathComponent("out"); try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: false)
        XCTAssertThrowsError(try ZipArchive.unpack(url, into: dest), "a local header naming another file must be refused")
    }
}

final class ReleaseZipLocalRecordTests: XCTestCase {
    func testEveryRealReleaseZipPassesTheLocalRecordCheck() throws {
        let zips = try FileManager.default.contentsOfDirectory(at: Fixtures.releaseFolder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "zip" }
        XCTAssertGreaterThan(zips.count, 0)
        for z in zips { XCTAssertNoThrow(try ZipArchive.checkLocalRecords(of: z), z.lastPathComponent) }
    }
    /// A real deflated zip (made by /usr/bin/zip) whose central directory then says 10 bytes for an
    /// 8 MB entry: refused by inflating it in memory, before ditto could write anything.
    func testADeflateBombIsRefusedBeforeUnpacking() throws {
        let dir = try Fixtures.tempDir("deflate-bomb")
        defer { try? FileManager.default.removeItem(at: dir) }
        let contents = dir.appendingPathComponent("CleanMyMini.app/Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        try Data("<plist/>".utf8).write(to: contents.appendingPathComponent("Info.plist"))
        try Data(count: 8 * 1024 * 1024).write(to: contents.appendingPathComponent("big"))
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = dir
        zip.arguments = ["-q", "-r", "-X", "t.zip", "CleanMyMini.app"]
        try zip.run(); zip.waitUntilExit()
        XCTAssertEqual(zip.terminationStatus, 0)
        let url = dir.appendingPathComponent("t.zip")
        var bytes = [UInt8](try Data(contentsOf: url))
        // Every central directory record of "…/big": uncompressed size (offset 24) := 10.
        var i = 0, patched = 0
        while i + 46 < bytes.count {
            if bytes[i] == 0x50, bytes[i + 1] == 0x4b, bytes[i + 2] == 0x01, bytes[i + 3] == 0x02 {
                let nameLength = Int(bytes[i + 28]) | Int(bytes[i + 29]) << 8
                let name = String(decoding: bytes[(i + 46)..<(i + 46 + nameLength)], as: UTF8.self)
                if name.hasSuffix("/big") { bytes[i + 24] = 10; bytes[i + 25] = 0; bytes[i + 26] = 0; bytes[i + 27] = 0; patched += 1 }
            }
            i += 1
        }
        XCTAssertEqual(patched, 1)
        try Data(bytes).write(to: url)
        XCTAssertNoThrow(try ZipArchive.check(try ZipArchive.entries(of: url)), "the central directory alone looks fine")
        XCTAssertThrowsError(try ZipArchive.checkLocalRecords(of: url))
    }
}
