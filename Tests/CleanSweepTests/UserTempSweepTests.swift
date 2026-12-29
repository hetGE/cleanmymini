@testable import CleanSweep
import Darwin
import XCTest

final class UserTempSweepTests: XCTestCase {
    var f: Fixture!

    override func setUpWithError() throws { f = try Fixture(self) }

    /// An environment over the fixture: `T` stands for the temporary folder, `vartmp` for
    /// /private/var/tmp. Nothing on this Mac is asked unless a test says so.
    func env(open: Set<String>? = [], running: [String] = [], simulators: Set<String>? = []) -> UserTempSweep.Environment {
        let open = open.map { OpenFiles.OpenSet($0) }
        var e = UserTempSweep.Environment(tempRoot: f.path("T"))
        e.varTmp = f.path("vartmp")
        e.varTmpOwner = getuid()
        e.openFiles = { _ in open }
        e.runningNames = { running }
        e.knownSimulators = { simulators }
        e.now = f.now
        return e
    }

    func sweep(_ e: UserTempSweep.Environment, days: Int = 7) -> UserTempSweep { UserTempSweep(staleDays: days, environment: e) }

    func names(_ s: UserTempSweep.Scan, _ rule: UserTempSweep.Rule) -> Set<String> { Set(s.items(rule).map(\.name)) }

    func makeTemp() throws {
        try f.dir("vartmp")
        // U1
        try f.file("T/TemporaryItems/NSIRD_Finder_old/copy/big.bin", bytes: 64 * 1024)
        try f.file("T/TemporaryItems/NSIRD_Finder_fresh/a.bin")
        try f.file("T/TemporaryItems/NSIRD_Finder_fresh/b.bin")
        try f.file("T/TemporaryItems/NSIRD_screencaptureui_busy/shot.png")
        try f.file("T/TemporaryItems/(A Document Being Saved By X)/doc")
        // U2
        try f.file("T/old-file.bin")
        try f.file("T/old-folder/x/y.bin")
        try f.file("T/fresh-file.bin")
        try f.file("T/x.lock"); try f.file("T/.lock"); try f.file("T/y.lck"); try f.file("T/z.pid")
        try f.file("T/store.sqlite"); try f.file("T/cache"); try f.file("T/cache-journal"); try f.file("T/other-wal")
        try f.file("T/com.apple.something/file")
        try f.file("T/MyTool-123/file")
        try f.file("T/CleanMyMini-dryrun/history.jsonl")
        try f.file("T/busy-folder/open.txt")
        try f.file("T/folder-with-fifo/data")
        f.fifo("T/folder-with-fifo/pipe")
        f.fifo("T/top-fifo")
        try f.file("outside/target.bin", bytes: 8192)
        try f.link("T/top-link", to: f.path("outside/target.bin"))
        try f.file("T/folder-with-link/data")
        try f.link("T/folder-with-link/link", to: f.path("outside/target.bin"))
        f.ageTree("T", days: 30)
        f.ageTree("outside", days: 30)
        f.ageTree("T/TemporaryItems/NSIRD_Finder_fresh", days: 30)
        f.age("T/TemporaryItems/NSIRD_Finder_fresh/b.bin", days: 1)       // one fresh file keeps the folder
        f.age("T/fresh-file.bin", days: 0)
    }

    func testRulesAndSkips() throws {
        try makeTemp()
        let busy = f.path("T/busy-folder/open.txt"), busyShot = f.path("T/TemporaryItems/NSIRD_screencaptureui_busy/shot.png")
        let s = sweep(env(open: [busy, busyShot], running: ["MyTool", "sh"])).scan()
        XCTAssertFalse(s.inUseUnknown)
        XCTAssertEqual(names(s, .finderItems), ["NSIRD_Finder_old"])
        XCTAssertEqual(s.skipped[.finderItems]?[.fresh], 1)
        XCTAssertEqual(s.skipped[.finderItems]?[.inUse], 1)
        XCTAssertEqual(names(s, .tempFolder), ["old-file.bin", "old-folder", "folder-with-link"])
        let skips = s.skipped[.tempFolder] ?? [:]
        XCTAssertEqual(skips[.lockOrSocket], 6, "4 lock files, a folder with a FIFO, a FIFO")
        XCTAssertEqual(skips[.database], 4, "store.sqlite, cache-journal and its cache, other-wal")
        XCTAssertEqual(skips[.system], 1)
        XCTAssertEqual(skips[.runningApp], 1)
        XCTAssertEqual(skips[.ownFolder], 1)
        XCTAssertEqual(skips[.inUse], 1)
        XCTAssertEqual(skips[.link], 1)
        XCTAssertEqual(skips[.fresh], 1)
        XCTAssertFalse(names(s, .tempFolder).contains("TemporaryItems"))
        XCTAssertTrue(s.simulatorsUnknown == false)
    }

    func testScanDeletesNothingAndRemoveDeletesOnlyTheItems() throws {
        try makeTemp()
        let all = try FileManager.default.subpathsOfDirectory(atPath: f.root).sorted()
        let sw = sweep(env())
        let s = sw.scan()
        XCTAssertEqual(try FileManager.default.subpathsOfDirectory(atPath: f.root).sorted(), all, "a scan deletes nothing")
        let r = sw.remove(s)
        // Nothing is open and nothing runs in this environment: the busy folders go too.
        XCTAssertEqual(r.removed[.finderItems], 2)
        XCTAssertEqual(r.removed[.tempFolder], 5, "old-file.bin, old-folder, folder-with-link, busy-folder, MyTool-123")
        XCTAssertEqual(r.totalBytes, s.bytes)
        for gone in ["T/TemporaryItems/NSIRD_Finder_old", "T/old-file.bin", "T/old-folder", "T/folder-with-link"] {
            XCTAssertFalse(f.exists(gone), gone)
        }
        for kept in ["T/TemporaryItems/NSIRD_Finder_fresh/a.bin", "T/fresh-file.bin", "T/x.lock", "T/cache", "T/store.sqlite",
                     "T/com.apple.something/file", "T/folder-with-fifo/data", "T/top-link", "T/CleanMyMini-dryrun/history.jsonl",
                     "T/TemporaryItems"] {
            XCTAssertTrue(f.exists(kept), kept)
        }
        // The link inside a removed folder went as a link; its target outside is untouched.
        XCTAssertTrue(f.exists("outside/target.bin"))
        XCTAssertEqual((try? FileManager.default.attributesOfItem(atPath: f.path("outside/target.bin"))[.size] as? Int), 8192)
    }

    func testOpenFilesCheckFailureRemovesNothing() throws {
        try makeTemp()
        let sw = sweep(env(open: nil))
        let s = sw.scan()
        XCTAssertTrue(s.inUseUnknown)
        XCTAssertTrue(s.items.isEmpty)
        // Even a scan made elsewhere is not acted on when it says the check failed.
        var forged = sweep(env()).scan()
        forged.inUseUnknown = true
        XCTAssertEqual(sw.remove(forged), UserTempSweep.Removal())
        XCTAssertTrue(f.exists("T/old-file.bin"))
        XCTAssertTrue(f.exists("T/TemporaryItems/NSIRD_Finder_old"))
    }

    func testSomethingFreshAppearingAfterTheScanKeepsTheFolder() throws {
        try makeTemp()
        let sw = sweep(env())
        let s = sw.scan()
        try f.file("T/old-folder/x/new.bin", days: 0)
        let r = sw.remove(s)
        XCTAssertTrue(f.exists("T/old-folder/x/new.bin"))
        XCTAssertTrue(f.exists("T/old-folder/x/y.bin"), "nothing in it is touched")
        XCTAssertEqual(r.removed[.tempFolder], 4)
        XCTAssertEqual(r.kept[.tempFolder], 1)
    }

    func testSymlinkedTempFolderIsRefused() throws {
        try f.file("real/old.bin", days: 30)
        try f.dir("vartmp")
        try f.link("T", to: f.path("real"))
        let s = sweep(env()).scan()
        XCTAssertTrue(s.refused.contains(.tempFolder))
        XCTAssertTrue(s.items.isEmpty)
        XCTAssertTrue(f.exists("real/old.bin"))
    }

    func testDeletedSimulatorsFolders() throws {
        try f.dir("T")
        let known = UUID().uuidString, gone = UUID().uuidString
        try f.file("vartmp/com.apple.CoreSimulator.SimDevice.\(known)/x", days: 30)
        try f.file("vartmp/com.apple.CoreSimulator.SimDevice.\(gone)/x", days: 30)
        try f.file("vartmp/com.apple.CoreSimulator.SimDevice.not-a-uuid/x", days: 30)
        try f.file("vartmp/other-old-folder/x", days: 30)
        f.fifo("vartmp/com.apple.CoreSimulator.SimDevice.\(gone)/syslogsock")      // a dead simulator's socket
        f.ageTree("vartmp", days: 30)
        let s = sweep(env(simulators: [known.uppercased()])).scan()
        XCTAssertEqual(names(s, .simulatorTemp), ["com.apple.CoreSimulator.SimDevice.\(gone)"])
        XCTAssertEqual(s.skipped[.simulatorTemp]?[.knownSimulator], 1)
        let removed = sweep(env(simulators: [known.uppercased()])).remove(s)
        XCTAssertEqual(removed.removed[.simulatorTemp], 1, "its dead socket goes with it")
        XCTAssertFalse(f.exists("vartmp/com.apple.CoreSimulator.SimDevice.\(gone)"))
        XCTAssertTrue(f.exists("vartmp/com.apple.CoreSimulator.SimDevice.\(known)/x"))
        XCTAssertTrue(f.exists("vartmp/other-old-folder/x"))
        let none = sweep(env(simulators: nil)).scan()
        XCTAssertTrue(none.simulatorsUnknown)
        XCTAssertTrue(none.items(.simulatorTemp).isEmpty, "no simctl: nothing in /private/var/tmp")
        // /private/var/tmp must belong to root in production.
        var e = env(simulators: [])
        e.varTmpOwner = 0
        XCTAssertTrue(sweep(e).scan().refused.contains(.simulatorTemp))
    }

    func testOneDayAndOneMonth() throws {
        try f.dir("vartmp")
        try f.file("T/three-days.bin", days: 3)
        XCTAssertEqual(names(sweep(env(), days: 1).scan(), .tempFolder), ["three-days.bin"])
        XCTAssertTrue(names(sweep(env(), days: 7).scan(), .tempFolder).isEmpty)
        XCTAssertTrue(names(sweep(env(), days: 30).scan(), .tempFolder).isEmpty)
        XCTAssertEqual(UserTempSweep(staleDays: 14, environment: env()).staleDays, 7, "only 1, 7 or 30")
    }

    /// A real file descriptor held open: the real lsof check sees it.
    func testARealOpenFileIsInUse() throws {
        try f.dir("vartmp")
        try f.file("T/held-open.bin", days: 30)
        try f.file("T/closed.bin", days: 30)
        let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: f.path("T/held-open.bin")))
        defer { try? handle.close() }
        var e = env()
        e.openFiles = { OpenFiles.lsof(under: $0) }
        let s = sweep(e).scan()
        XCTAssertFalse(s.inUseUnknown, "lsof answered")
        XCTAssertEqual(names(s, .tempFolder), ["closed.bin"])
        XCTAssertEqual(s.skipped[.tempFolder]?[.inUse], 1)
    }

    func testRunningNameMatching() {
        XCTAssertTrue(UserTempSweep.belongsToRunning("com.google.Chrome.r46C2r", names: ["com.google.Chrome"]))
        XCTAssertTrue(UserTempSweep.belongsToRunning("node-compile-cache", names: ["node"]))
        XCTAssertFalse(UserTempSweep.belongsToRunning("three-paths-X", names: ["sh", "ps"]), "short names only as whole words")
        XCTAssertTrue(UserTempSweep.belongsToRunning("vim-sh-1", names: ["sh"]))
        XCTAssertFalse(UserTempSweep.belongsToRunning("anything", names: [""]))
    }

    func testOpenFilesOutputParsing() {
        let out = "p1\nn/var/folders/ab/T/x/sock\np2\nn/private/var/folders/ab/T/y (deleted)\nn/Users/me/z\nn/private/var/tmp/q\n"
        XCTAssertEqual(OpenFiles.parse(out, under: ["/var/folders/ab/T", "/private/var/tmp"])?.paths,
                       ["/private/var/folders/ab/T/x/sock", "/private/var/folders/ab/T/y", "/private/var/tmp/q"])
        XCTAssertNil(OpenFiles.parse("", under: ["/tmp"]), "no process listed: nothing was checked")
        XCTAssertNil(OpenFiles.lsof(under: ["/tmp"], executable: "/nonexistent/lsof"))
    }

    func testSimctlOutputParsing() {
        let json = #"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-18-0":[{"udid":"abc-1","name":"iPhone"}],"x":[]}}"#
        XCTAssertEqual(Simulators.parse(Data(json.utf8)), ["ABC-1"])
        XCTAssertNil(Simulators.parse(Data("nope".utf8)))
    }

    func testSafeFSRefusesALinkInThePath() throws {
        try f.dir("real/inner")
        try f.link("alias", to: f.path("real"))
        XCTAssertEqual(SafeFS.openDirectory(f.path("alias/inner")).error, ELOOP)
        let ok = SafeFS.openDirectory(f.path("real/inner"))
        XCTAssertGreaterThanOrEqual(ok.fd, 0)
        close(ok.fd)
        XCTAssertEqual(SafeFS.canonical("/var/folders/x/"), "/private/var/folders/x")
        XCTAssertEqual(SafeFS.canonical("/tmp"), "/private/tmp")
    }

    func testSummarizeStopsAtAnotherDevice() throws {
        try f.file("d/x")
        let (fd, _) = SafeFS.openDirectory(f.root)
        defer { close(fd) }
        let t = SafeFS.summarize(fd, "d", device: 12345, deadline: .distantFuture)
        XCTAssertTrue(t.incomplete, "a folder on another device than expected is never walked")
    }
}
