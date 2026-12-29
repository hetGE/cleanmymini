import Darwin
import Foundation
import XCTest

/// A fixture folder (removed when the test ends) with helpers that set modification AND creation
/// (birth) times explicitly.
final class Fixture {
    let root: String
    /// The fixtures' "now", far ahead of the real clock: a test cannot set an item's status change
    /// time (ctime), which is always the real moment it was made, so ages are measured from a now
    /// that lies 1000 days after it. A test of the real ctime uses `Date()` itself.
    let now = Date().addingTimeInterval(1000 * 86_400)
    let fm = FileManager.default

    init(_ test: XCTestCase) throws {
        let base = NSTemporaryDirectory() + "CleanSweepTests-\(UUID().uuidString)"
        try fm.createDirectory(atPath: base, withIntermediateDirectories: true)
        guard let real = realpath(base, nil) else { throw XCTSkip("realpath failed") }
        root = String(cString: real)
        free(real)
        let path = root
        test.addTeardownBlock {
            // Undo any permission a test changed, then remove everything it made.
            let fm = FileManager.default
            chmod(path, 0o755)
            if let e = fm.enumerator(atPath: path) {
                for case let rel as String in e { chmod(path + "/" + rel, 0o755) }
            }
            try? fm.removeItem(atPath: path)
        }
    }

    func path(_ rel: String) -> String { rel.isEmpty ? root : root + "/" + rel }

    @discardableResult
    func file(_ rel: String, bytes: Int = 4096, days: Double = 0, birthDays: Double? = nil) throws -> String {
        let p = path(rel)
        try fm.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(repeating: 7, count: bytes).write(to: URL(fileURLWithPath: p))
        age(rel, days: days, birthDays: birthDays ?? days)
        return p
    }

    @discardableResult
    func dir(_ rel: String) throws -> String {
        let p = path(rel)
        try fm.createDirectory(atPath: p, withIntermediateDirectories: true)
        return p
    }

    func link(_ rel: String, to target: String) throws {
        let p = path(rel)
        try fm.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: p, withDestinationPath: target)
    }

    func fifo(_ rel: String) {
        XCTAssertEqual(mkfifo(path(rel), 0o600), 0)
    }

    /// Sets the modification time (and access time) to `days` ago, then the creation time to
    /// `birthDays` ago, without following a link. (Setting a modification time older than the
    /// creation time moves the creation time back too, so the creation time is set last.)
    func age(_ rel: String, days: Double, birthDays: Double? = nil, accessDays: Double? = nil) {
        let p = path(rel)
        let m = now.timeIntervalSince1970 - days * 86_400
        let a = now.timeIntervalSince1970 - (accessDays ?? days) * 86_400
        var times = [timespec(tv_sec: Int(a), tv_nsec: 0), timespec(tv_sec: Int(m), tv_nsec: 0)]
        XCTAssertEqual(utimensat(AT_FDCWD, p, &times, AT_SYMLINK_NOFOLLOW), 0, "utimensat \(p)")
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.commonattr = attrgroup_t(ATTR_CMN_CRTIME)
        var birth = timespec(tv_sec: Int(now.timeIntervalSince1970 - (birthDays ?? days) * 86_400), tv_nsec: 0)
        XCTAssertEqual(setattrlist(p, &list, &birth, MemoryLayout<timespec>.size, UInt32(FSOPT_NOFOLLOW)), 0, "setattrlist \(p)")
    }

    /// Ages a whole tree, deepest first (the folders last, since changing a child changes them).
    func ageTree(_ rel: String, days: Double) {
        let top = path(rel)
        var all = [String]()
        if let e = fm.enumerator(atPath: top) { for case let r as String in e { all.append(r) } }
        for r in all.sorted(by: { $0.split(separator: "/").count > $1.split(separator: "/").count }) {
            age(rel.isEmpty ? r : rel + "/" + r, days: days)
        }
        age(rel, days: days)
    }

    func exists(_ rel: String) -> Bool {
        var st = stat()
        return lstat(path(rel), &st) == 0
    }
}
