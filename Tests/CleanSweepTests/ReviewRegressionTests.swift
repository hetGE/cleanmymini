@testable import CleanSweep
import Darwin
import XCTest

/// Regressions for what the 1.1 review reproduced: names lsof escapes, fresh copies with old
/// dates, folders partly emptied, hard links, and a clock that went back.
final class ReviewRegressionTests: XCTestCase {
    var f: Fixture!
    override func setUpWithError() throws { f = try Fixture(self) }

    func env(open: OpenFiles.OpenSet? = OpenFiles.OpenSet(), now: Date? = nil) -> UserTempSweep.Environment {
        var e = UserTempSweep.Environment(tempRoot: f.path("T"))
        e.varTmp = f.path("vartmp")
        e.varTmpOwner = getuid()
        e.openFiles = { _ in open }
        e.runningNames = { [] }
        e.knownSimulators = { [] }
        e.now = now ?? f.now
        return e
    }

    // MARK: 1. Names lsof escapes

    static let oddNames = ["Build (1)", "Café", "a\nb", "back\\slash", "tab\tx", "caret^A", "x (deleted)"]

    /// A real open descriptor inside each odd name, the real lsof: none of them is listed.
    func testOpenFilesInNamesLsofEscapesAreNeverRemoved() throws {
        try f.dir("vartmp")
        var handles: [FileHandle] = []
        for n in Self.oddNames {
            try f.file("T/\(n)/f", days: 30)
            f.ageTree("T/\(n)", days: 30)
            handles.append(try FileHandle(forReadingFrom: URL(fileURLWithPath: f.path("T/\(n)/f"))))
        }
        try f.file("T/closed-folder/f", days: 30)
        f.ageTree("T/closed-folder", days: 30)
        defer { for h in handles { try? h.close() } }
        var e = env()
        e.openFiles = { OpenFiles.lsof(under: $0) }
        let sw = UserTempSweep(staleDays: 7, environment: e)
        let s = sw.scan()
        XCTAssertFalse(s.inUseUnknown)
        XCTAssertEqual(Set(s.items(.tempFolder).map(\.name)), ["closed-folder"], "\(s.skipped)")
        _ = sw.remove(s)
        for n in Self.oddNames { XCTAssertTrue(f.exists("T/\(n)/f"), n) }
        XCTAssertFalse(f.exists("T/closed-folder"))
    }

    func testDecodingLsofEscapes() {
        func d(_ s: String) -> (String, Bool) { let r = OpenFiles.decode(Array(s.utf8)); return (r.path, r.exact) }
        XCTAssertTrue(d("/x/Caf\\xc3\\xa9") == ("/x/Café", true))
        XCTAssertTrue(d("/x/a\\nb") == ("/x/a\nb", true))
        XCTAssertTrue(d("/x/t\\tx") == ("/x/t\tx", true))
        XCTAssertTrue(d("/x/back\\\\slash") == ("/x/back\\slash", true))
        XCTAssertTrue(d("/x/Build (1)") == ("/x/Build (1)", true))
        XCTAssertFalse(d("/x/c^A").1, "^A may be a control character or a literal caret")
        XCTAssertFalse(d("/x/\\q").1, "unknown escape")
        XCTAssertFalse(d("/x/\\xzz").1)
        XCTAssertFalse(d("/x/\\xff").1, "not UTF-8")
        // Only an exact trailing " (deleted)" is dropped; "Build (1)" keeps its name.
        let set = OpenFiles.parse("p1\nn/r/Build (1)/f\nn/r/gone (deleted)\nn/r/Caf\\xc3\\xa9/g\n", under: ["/r"])
        XCTAssertEqual(set?.paths, ["/r/Build (1)/f", "/r/gone", "/r/Café/g"])
        XCTAssertEqual(set?.ambiguous, false)
        XCTAssertEqual(OpenFiles.parse("p1\nn/r/c^Ax/f\n", under: ["/r"])?.ambiguous, true)
    }

    /// An open path that cannot be read back exactly keeps every name it might stand for.
    func testAnAmbiguousOrUnmatchedOpenPathKeepsRiskyNames() throws {
        try f.dir("vartmp")
        for n in ["plain", "Café", "Build (1)", "x^Y"] {
            try f.file("T/\(n)/f", days: 30)
            f.ageTree("T/\(n)", days: 30)
        }
        let ambiguous = UserTempSweep(staleDays: 7, environment: env(open: OpenFiles.OpenSet([], ambiguous: true))).scan()
        XCTAssertEqual(Set(ambiguous.items(.tempFolder).map(\.name)), ["plain"])
        XCTAssertEqual(ambiguous.skipped[.tempFolder]?[.couldNotCheck], 3)
        // A decoded path whose top name is not exactly an entry here (an NFC/NFD or escape mismatch).
        let unmatched = UserTempSweep(staleDays: 7, environment: env(open: OpenFiles.OpenSet([f.path("T/Cafe\u{301}X/f")]))).scan()
        XCTAssertEqual(Set(unmatched.items(.tempFolder).map(\.name)), ["plain"])
        // Everything matched exactly: nothing extra is held back.
        let clean = UserTempSweep(staleDays: 7, environment: env()).scan()
        XCTAssertEqual(clean.items(.tempFolder).count, 4)
    }

    // MARK: 2. Fresh copies with old dates

    /// What tar, unzip, cp -p, ditto and rsync -t make: old modification and creation dates, but a
    /// status change time of now. Not stale, in the user part and the root part.
    func testAFreshCopyWithOldDatesIsNotStale() throws {
        let realNow = Date()
        try f.file("T/unpacked/old.bin", days: 0)
        try f.dir("vartmp")
        // Dates 40 days before the REAL now; the ctime stays now.
        let old = realNow.addingTimeInterval(-40 * 86_400).timeIntervalSince1970
        for p in ["T/unpacked/old.bin", "T/unpacked"] {
            var t = [timespec(tv_sec: Int(old), tv_nsec: 0), timespec(tv_sec: Int(old), tv_nsec: 0)]
            XCTAssertEqual(utimensat(AT_FDCWD, f.path(p), &t, AT_SYMLINK_NOFOLLOW), 0)
        }
        var st = stat(); lstat(f.path("T/unpacked/old.bin"), &st)
        XCTAssertLessThan(Double(st.st_birthtimespec.tv_sec), realNow.timeIntervalSince1970 - 30 * 86_400,
                          "APFS moved the creation date back with the modification date")
        XCTAssertFalse(StaleRule(days: 7, now: realNow).isStale(st), "its status changed just now")
        let s = UserTempSweep(staleDays: 1, environment: env(now: realNow)).scan()
        XCTAssertTrue(s.items.isEmpty)
        try f.file("cores/core.9", days: 0)
        var t = [timespec(tv_sec: Int(old), tv_nsec: 0), timespec(tv_sec: Int(old), tv_nsec: 0)]
        utimensat(AT_FDCWD, f.path("cores/core.9"), &t, AT_SYMLINK_NOFOLLOW)
        var o = SystemSweep.Options()
        o.root = f.root; o.ownerAllowed = { _ in true }; o.probeWritable = false; o.now = realNow
        let r = try XCTUnwrap(SystemSweep.run(staleDays: 1, includeLogStore: false, dryRun: false, options: o))
        XCTAssertEqual(r.places.first { $0.id == .cores }?.files, 0)
        XCTAssertTrue(f.exists("cores/core.9"))
    }

    // MARK: 3. Folders removed as a whole or not at all

    func makeOldFolder() throws {
        try f.dir("vartmp")
        try f.file("T/tree/a/one.bin", days: 30)
        try f.file("T/tree/b/two.bin", days: 30)
        f.ageTree("T/tree", days: 30)
    }

    func testSomethingFreshDeepInsideKeepsTheWholeFolder() throws {
        try makeOldFolder()
        let sw = UserTempSweep(staleDays: 7, environment: env())
        let s = sw.scan()
        XCTAssertEqual(s.items(.tempFolder).map(\.name), ["tree"])
        try f.file("T/tree/b/new.bin", days: 0)          // appears after the scan
        f.age("T/tree/b", days: 30)                       // even with its folder's dates put back
        let r = sw.remove(s)
        XCTAssertEqual(r.kept[.tempFolder], 1)
        XCTAssertNil(r.partly[.tempFolder])
        XCTAssertTrue(f.exists("T/tree/a/one.bin"), "nothing is touched: the re-check sees the fresh file first")
        XCTAssertTrue(f.exists("T/tree/b/two.bin"))
    }

    func testNotEnoughTimeLeftTouchesNothing() throws {
        try makeOldFolder()
        let (fd, _) = SafeFS.openDirectory(f.path("T"))
        defer { close(fd) }
        let st = try XCTUnwrap(SafeFS.lstatAt(fd, "tree"))
        let r = SafeFS.removeTree(fd, "tree", device: st.st_dev, inode: st.st_ino, rule: StaleRule(days: 7, now: f.now),
                                  deadline: Date().addingTimeInterval(0.2))
        XCTAssertEqual(r.error, ETIMEDOUT)
        XCTAssertFalse(r.partly)
        XCTAssertTrue(f.exists("T/tree/a/one.bin"))
        XCTAssertTrue(f.exists("T/tree/b/two.bin"))
    }

    func testAStopHalfwayIsReportedAsPartlyRemoved() throws {
        try makeOldFolder()
        let sw = UserTempSweep(staleDays: 7, environment: env())
        let s = sw.scan()
        // b cannot be emptied (no write permission; chmod keeps its dates but not its ctime: put
        // the dates back and rely on the far "now").
        XCTAssertEqual(chmod(f.path("T/tree/b"), 0o555), 0)
        let r = sw.remove(s)
        XCTAssertEqual(r.partly[.tempFolder], 1)
        XCTAssertNil(r.removed[.tempFolder])
        XCTAssertFalse(f.exists("T/tree/a"))
        XCTAssertTrue(f.exists("T/tree/b/two.bin"))
        XCTAssertGreaterThan(r.bytes[.tempFolder] ?? 0, 0, "what went is counted")
    }

    // MARK: 5. Hard links

    func testHardLinkedFilesFreeNothing() throws {
        try f.dir("vartmp")
        try f.file("T/linked.bin", bytes: 64 * 1024, days: 30)
        XCTAssertEqual(link(f.path("T/linked.bin"), f.path("elsewhere.bin")), 0)
        f.age("T/linked.bin", days: 30)
        try f.file("T/folder/linked2.bin", bytes: 64 * 1024, days: 30)
        XCTAssertEqual(link(f.path("T/folder/linked2.bin"), f.path("elsewhere2.bin")), 0)
        f.ageTree("T/folder", days: 30)
        let s = UserTempSweep(staleDays: 7, environment: env()).scan()
        XCTAssertEqual(s.items.first { $0.name == "linked.bin" }?.bytes, 0)
        XCTAssertLessThan(s.items.first { $0.name == "folder" }?.bytes ?? .max, 64 * 1024)
    }

    // MARK: 6. Clock

    func testAClockThatWentBackStopsEverything() throws {
        try makeOldFolder()
        try f.file("cores/core.1", days: 30)
        // "Now" three days before the files' real status change: the clock went back.
        let past = Date().addingTimeInterval(-3 * 86_400)
        let sw = UserTempSweep(staleDays: 1, environment: env(now: past))
        let s = sw.scan()
        XCTAssertTrue(s.clockLooksWrong)
        XCTAssertTrue(s.items.isEmpty)
        XCTAssertEqual(sw.remove(s), UserTempSweep.Removal())
        var o = SystemSweep.Options()
        o.root = f.root; o.ownerAllowed = { _ in true }; o.probeWritable = false; o.now = past
        let r = try XCTUnwrap(SystemSweep.run(staleDays: 1, includeLogStore: false, dryRun: false, options: o))
        XCTAssertTrue(r.clockLooksWrong)
        XCTAssertEqual(r.files, 0)
        XCTAssertTrue(f.exists("cores/core.1"))
        XCTAssertTrue(f.exists("T/tree/a/one.bin"))
        // Within a day ahead is fine.
        XCTAssertFalse(ClockCheck.looksWrong(newestStatusChange: Date().timeIntervalSince1970 + 3600, now: Date()))
    }
}
