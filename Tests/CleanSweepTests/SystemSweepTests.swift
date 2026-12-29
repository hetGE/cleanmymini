@testable import CleanSweep
import Darwin
import XCTest

final class StaleRuleTests: XCTestCase {
    func testBothTimesMustBeOld() throws {
        let f = try Fixture(self)
        try f.file("old", days: 10)
        try f.file("newBirthOldChange", days: 10, birthDays: 1)
        try f.file("oldBirthNewChange", days: 1, birthDays: 10)
        try f.file("oldButJustOpened", days: 10)
        f.age("oldButJustOpened", days: 10, accessDays: 0)       // access time never counts
        let rule = StaleRule(days: 7, now: f.now)
        func st(_ n: String) -> stat { var s = stat(); lstat(f.path(n), &s); return s }
        XCTAssertTrue(rule.isStale(st("old")))
        XCTAssertFalse(rule.isStale(st("newBirthOldChange")), "created recently: not stale")
        XCTAssertFalse(rule.isStale(st("oldBirthNewChange")), "changed recently: not stale")
        XCTAssertTrue(rule.isStale(st("oldButJustOpened")))
        XCTAssertFalse(StaleRule(days: 30, now: f.now).isStale(st("old")))
    }

    func testOnlyOneSevenOrThirtyDays() {
        for bad in [0, 2, -1, 31, 6, 8, 365, Int.max, Int.min] {
            XCTAssertNil(StaleDays.validated(bad), "\(bad)")
            XCTAssertEqual(StaleDays.sanitized(bad), 7)
        }
        for good in [1, 7, 30] { XCTAssertEqual(StaleDays.validated(good), good) }
        for bad in [0, 2, -1, 31] {
            XCTAssertNil(SystemSweep.run(staleDays: bad, includeLogStore: false, dryRun: true), "the helper refuses \(bad)")
        }
    }
}

final class SystemPlaceNameTests: XCTestCase {
    func place(_ id: SystemPlace.ID, logStore: Bool = true) -> SystemPlace {
        SystemSweep.places(includeLogStore: logStore).first { $0.id == id }!
    }

    func testPatternsOfEachPlace() {
        let reports = place(.diagnosticReports)
        XCTAssertTrue(reports.matches("Safari_2026-12-01-101010_Mac.ips"))
        XCTAssertTrue(reports.matches("x.diag"))
        XCTAssertFalse(reports.matches("Info.plist"))
        XCTAssertEqual(reports.maxDepth, 2)

        let logs = place(.libraryLogs)
        for n in ["a.log", "a.log.0", "a.log.12", "a.0.gz", "a.log.gz", "a.log.3.gz", "a.log.3.bz2", "b.7.bz2", "A.LOG", "x.asl.gz"] {
            XCTAssertTrue(logs.matches(n), n)
        }
        for n in ["a.txt", "a.log.x", "a.log.", "settings.plist", "a.sqlite", "a.db-wal", "b.bz2", "x.db.gz", "payload.pkg.gz",
                  "a.tar.gz", "a.log.bz2x", "install.log", "Install.Log.0.gz", "WTMP"] {
            XCTAssertFalse(logs.matches(n), n)
        }
        XCTAssertEqual(logs.skipTopFolders, ["DiagnosticReports"])

        let varLog = place(.varLog)
        for n in ["system.log.0.gz", "wifi.log.3.bz2", "keybagd.log.0", "x.asl", "fsck_apfs.log"] { XCTAssertTrue(varLog.matches(n), n) }
        for n in ["install.log", "install.log.0.gz", "INSTALL.LOG", "wtmp", "wtmp.0.gz", "Wtmp", "utmpx", "lastlog", "LastLog",
                  "com.apple.xpc.launchd", "x.plist", "X.PLIST", "data.db.gz"] {
            XCTAssertFalse(varLog.matches(n), n)
        }

        let caches = place(.libraryCaches)
        for n in ["a.cache", "b.tmp", "c.log"] { XCTAssertTrue(caches.matches(n), n) }
        for n in ["store.db", "cache.sqlite", "a.plist", "image.png"] { XCTAssertFalse(caches.matches(n), n) }
        XCTAssertEqual(caches.maxDepth, 5)

        for n in ["DRSDataModel.sqlite", "DRSDataModel.sqlite-wal", "DRSDataModel.sqlite-shm", "x-journal", "config.plist"] {
            XCTAssertFalse(reports.matches(n), "databases are never removed: \(n)")
        }
        XCTAssertFalse(SystemSweep.places(includeLogStore: true).contains { $0.path.contains("DiagnosticPipeline") })

        XCTAssertEqual(place(.memoryViolations).minDays, 30)
        XCTAssertTrue(place(.cores).matches("core.1234"))
        XCTAssertFalse(place(.cores).matches("kernel.core"))

        let special = place(.logStoreSpecial)
        XCTAssertTrue(special.matches("0000000000000123.tracev3"))
        for n in ["logd.0.log", "logdata.statistics.0.txt", "logd_helper.tracev3", "roles.plist", "x.timesync"] {
            XCTAssertFalse(special.matches(n), n)
        }
    }

    func testLogStoreOnlyWhenAskedAndNeverPersistOrTimesync() {
        XCTAssertFalse(SystemSweep.places(includeLogStore: false).contains { $0.logStore })
        let store = SystemSweep.places(includeLogStore: true).filter(\.logStore).map(\.path)
        XCTAssertEqual(store, ["/private/var/db/diagnostics/Special", "/private/var/db/diagnostics/Signpost",
                               "/private/var/db/diagnostics/HighVolume"])
        for p in SystemSweep.places(includeLogStore: true).map(\.path) {
            XCTAssertFalse(p.contains("Persist") || p.contains("timesync") || p.contains("uuidtext"), p)
        }
    }
}

final class SystemSweepTests: XCTestCase {
    var f: Fixture!

    override func setUpWithError() throws { f = try Fixture(self) }

    func options(owner: Bool = true) -> SystemSweep.Options {
        var o = SystemSweep.Options()
        o.root = f.root
        o.ownerAllowed = { _ in owner }
        o.sipProtects = true
        o.probeWritable = false
        o.now = f.now
        o.budgetPerPlace = 10
        return o
    }

    func makeTree() throws {
        try f.file("Library/Logs/DiagnosticReports/old.ips", days: 20)
        try f.file("Library/Logs/DiagnosticReports/new.ips", days: 1)
        try f.file("Library/Logs/DiagnosticReports/Retired/older.diag", days: 40)
        try f.file("Library/Logs/DiagnosticReports/Retired/deep/too-deep.diag", days: 40)
        try f.file("Library/Logs/App/old.log", days: 20)
        try f.file("Library/Logs/App/keep.txt", days: 20)
        try f.file("private/var/log/system.log.3.gz", days: 20)
        try f.file("private/var/log/install.log", days: 200)
        try f.file("private/var/log/wtmp", days: 200)
        try f.file("Library/Caches/com.x/a/b/c/old.cache", days: 20)
        try f.file("Library/Caches/com.x/old.db", days: 20)
        try f.file("Library/Logs/App/install.log", days: 200)
        try f.file("Library/Logs/App/payload.pkg.gz", days: 200)
        // A file with another hard link is never unlinked.
        try f.file("cores/core.linked", days: 200)
        XCTAssertEqual(link(f.path("cores/core.linked"), f.path("outside-hardlink")), 0)
        f.age("cores/core.linked", days: 200)
        try f.file("private/var/db/reportmemoryexception/MemoryLimitViolations/ten-days.json", days: 10)
        try f.file("private/var/db/reportmemoryexception/MemoryLimitViolations/forty-days.json", days: 40)
        try f.file("cores/core.123", days: 20)
        try f.file("private/var/db/diagnostics/Special/0001.tracev3", days: 20)
        try f.file("private/var/db/diagnostics/Persist/0001.tracev3", days: 200)
        try f.file("private/var/db/diagnostics/timesync/0001.timesync", days: 200)
        try f.file("private/var/db/diagnostics/Special/logd.0.log", days: 200)
        // A link in a place, to an old log outside: never followed, never removed.
        try f.file("outside/victim.log", days: 200)
        try f.link("Library/Logs/App/link.log", to: f.path("outside/victim.log"))
        try f.link("Library/Logs/App/linkdir", to: f.path("outside"))
        f.ageTree("Library", days: 20)
        f.age("Library/Logs/DiagnosticReports/new.ips", days: 1)
    }

    func report(_ r: SystemSweepReport, _ id: SystemPlace.ID) -> PlaceReport { r.places.first { $0.id == id }! }

    func testDryRunListsAndDeletesNothing() throws {
        try makeTree()
        let before = try FileManager.default.subpathsOfDirectory(atPath: f.root).sorted()
        let r = try XCTUnwrap(SystemSweep.run(staleDays: 7, includeLogStore: true, dryRun: true, options: options()))
        XCTAssertEqual(try FileManager.default.subpathsOfDirectory(atPath: f.root).sorted(), before, "a dry run deletes nothing")
        XCTAssertEqual(report(r, .diagnosticReports).files, 2, "old.ips and Retired/older.diag; depth 3 is too deep")
        XCTAssertEqual(report(r, .diagnosticReports).kept, 1)
        XCTAssertEqual(report(r, .libraryLogs).files, 1, "App/old.log only: links skipped, DiagnosticReports not walked twice")
        XCTAssertEqual(report(r, .libraryLogs).skipped, 2)
        XCTAssertEqual(report(r, .varLog).files, 1, "never install.log or wtmp")
        XCTAssertEqual(report(r, .libraryCaches).files, 1)
        XCTAssertEqual(report(r, .memoryViolations).files, 1, "at least 30 days")
        XCTAssertEqual(report(r, .memoryViolations).kept, 1)
        XCTAssertEqual(report(r, .cores).files, 1, "core.123; never core.linked, which has another hard link")
        XCTAssertEqual(report(r, .cores).kept, 1)
        XCTAssertEqual(report(r, .logStoreSpecial).files, 1, "never logd's own files")
        XCTAssertTrue(report(r, .logStoreHighVolume).missing)
        XCTAssertGreaterThan(r.bytes, 0)
        // The JSON the helper sends back decodes to the same report.
        XCTAssertEqual(SystemSweepReport.decode(r.json()), r)
    }

    func testRunRemovesOnlyStaleMatchingFilesNeverFoldersOrLinkTargets() throws {
        try makeTree()
        let r = try XCTUnwrap(SystemSweep.run(staleDays: 7, includeLogStore: true, dryRun: false, options: options()))
        XCTAssertEqual(r.files, 8)
        for gone in ["Library/Logs/DiagnosticReports/old.ips", "Library/Logs/DiagnosticReports/Retired/older.diag",
                     "Library/Logs/App/old.log", "private/var/log/system.log.3.gz", "Library/Caches/com.x/a/b/c/old.cache",
                     "private/var/db/reportmemoryexception/MemoryLimitViolations/forty-days.json", "cores/core.123",
                     "private/var/db/diagnostics/Special/0001.tracev3"] {
            XCTAssertFalse(f.exists(gone), gone)
        }
        for kept in ["Library/Logs/DiagnosticReports/new.ips", "Library/Logs/DiagnosticReports/Retired/deep/too-deep.diag",
                     "Library/Logs/App/keep.txt", "Library/Logs/App/link.log", "Library/Logs/App/linkdir", "outside/victim.log",
                     "private/var/log/install.log", "private/var/log/wtmp", "Library/Caches/com.x/old.db",
                     "Library/Logs/App/install.log", "Library/Logs/App/payload.pkg.gz", "cores/core.linked", "outside-hardlink",
                     "private/var/db/reportmemoryexception/MemoryLimitViolations/ten-days.json",
                     "private/var/db/diagnostics/Persist/0001.tracev3", "private/var/db/diagnostics/timesync/0001.timesync",
                     "private/var/db/diagnostics/Special/logd.0.log",
                     // Folders are never removed, even when emptied.
                     "Library/Logs/DiagnosticReports/Retired", "Library/Caches/com.x/a/b/c", "cores"] {
            XCTAssertTrue(f.exists(kept), kept)
        }
    }

    func testWithoutTheLogStoreSwitchTheArchivesStay() throws {
        try makeTree()
        let r = try XCTUnwrap(SystemSweep.run(staleDays: 7, includeLogStore: false, dryRun: false, options: options()))
        XCTAssertFalse(r.places.contains { $0.id == .logStoreSpecial })
        XCTAssertTrue(f.exists("private/var/db/diagnostics/Special/0001.tracev3"))
    }

    func testSymlinkedBaseOrUnexpectedOwnerIsRefused() throws {
        try f.file("elsewhere/old.log", days: 200)
        try f.dir("Library")
        try f.link("Library/Logs", to: f.path("elsewhere"))
        try f.file("cores/core.1", days: 200)
        let r = try XCTUnwrap(SystemSweep.run(staleDays: 1, includeLogStore: false, dryRun: false, options: options()))
        XCTAssertTrue(report(r, .libraryLogs).refused)
        XCTAssertTrue(f.exists("elsewhere/old.log"))
        // A link higher up the path is refused as well.
        try f.dir("private/var/log")
        try FileManager.default.moveItem(atPath: f.path("private"), toPath: f.path("realprivate"))
        try f.link("private", to: f.path("realprivate"))
        try f.file("realprivate/var/log/old.log", days: 200)
        let r2 = try XCTUnwrap(SystemSweep.run(staleDays: 1, includeLogStore: false, dryRun: false, options: options()))
        XCTAssertTrue(report(r2, .varLog).refused)
        XCTAssertTrue(f.exists("realprivate/var/log/old.log"))
        // A folder not owned by a system account is not looked at.
        try f.file("cores/core.1", days: 200)
        let r3 = try XCTUnwrap(SystemSweep.run(staleDays: 1, includeLogStore: false, dryRun: false, options: options(owner: false)))
        XCTAssertTrue(report(r3, .cores).refused)
        XCTAssertTrue(f.exists("cores/core.1"))
    }

    func testProductionOwnerRuleRefusesUserFolders() {
        XCTAssertTrue(SystemSweep.Options().ownerAllowed(0))
        XCTAssertTrue(SystemSweep.Options().ownerAllowed(269))
        XCTAssertFalse(SystemSweep.Options().ownerAllowed(501))
        XCTAssertEqual(SystemSweep.Options().root, "/")
    }

    func testUnreadableFolderCountsAsDenied() throws {
        try f.file("private/var/log/sub/old.log", days: 200)
        XCTAssertEqual(chmod(f.path("private/var/log/sub"), 0), 0)
        let r = try XCTUnwrap(SystemSweep.run(staleDays: 1, includeLogStore: false, dryRun: true, options: options()))
        XCTAssertGreaterThanOrEqual(report(r, .varLog).denied, 1)
        XCTAssertEqual(report(r, .varLog).failed, 0)
    }

    /// Another volume mounted inside a place (a small disk image): never entered.
    func testAnotherVolumeIsNeverEntered() throws {
        try f.file("private/var/log/old.log", days: 200)
        let mount = try f.dir("private/var/log/mounted")
        let image = f.path("img.dmg")
        let create = Process.run("/usr/bin/hdiutil", ["create", "-size", "2m", "-fs", "HFS+", "-volname", "cmmtest", image])
        guard create == 0 else { throw XCTSkip("hdiutil create failed") }
        let attach = Process.run("/usr/bin/hdiutil", ["attach", "-nobrowse", "-mountpoint", mount, image])
        guard attach == 0 else { throw XCTSkip("hdiutil attach failed") }
        defer { _ = Process.run("/usr/bin/hdiutil", ["detach", "-force", mount]) }
        let inner = mount + "/inner.log"
        FileManager.default.createFile(atPath: inner, contents: Data("x".utf8))
        var times = [timespec(tv_sec: 1_000_000, tv_nsec: 0), timespec(tv_sec: 1_000_000, tv_nsec: 0)]
        utimensat(AT_FDCWD, inner, &times, 0)
        let r = try XCTUnwrap(SystemSweep.run(staleDays: 1, includeLogStore: false, dryRun: false, options: options()))
        XCTAssertTrue(FileManager.default.fileExists(atPath: inner), "a file on another volume stays")
        XCTAssertFalse(f.exists("private/var/log/old.log"))
        XCTAssertGreaterThanOrEqual(report(r, .varLog).skipped, 1)
    }

    func testDryRunCountsProtectedFilesApartAndNotInTheFigure() throws {
        try f.file("cores/core.1", days: 200)
        try f.file("cores/core.2", days: 200)
        // A locked file stands for one macOS protects (the restricted flag cannot be set here).
        XCTAssertEqual(chflags(f.path("cores/core.2"), UInt32(UF_IMMUTABLE)), 0)
        defer { chflags(f.path("cores/core.2"), 0) }
        let r = try XCTUnwrap(SystemSweep.run(staleDays: 1, includeLogStore: false, dryRun: true, options: options()))
        XCTAssertEqual(report(r, .cores).files, 1)
        XCTAssertEqual(report(r, .cores).protected, 1)
        XCTAssertEqual(report(r, .cores).protectedReasons, [ProtectionReason.locked.rawValue: 1])
        let run = try XCTUnwrap(SystemSweep.run(staleDays: 1, includeLogStore: false, dryRun: false, options: options()))
        XCTAssertEqual(report(run, .cores).files, 1)
        XCTAssertEqual(report(run, .cores).failed, 0, "a protected file is counted, never an error")
        XCTAssertEqual(report(run, .cores).protected, 1)
        XCTAssertTrue(f.exists("cores/core.2"))
    }
}

extension Process {
    static func run(_ tool: String, _ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }
}

final class ProtectionTests: XCTestCase {
    let restricted = UInt32(SF_RESTRICTED)

    func testSIPOnAndOff() {
        XCTAssertEqual(ProtectionReason.decide(accessError: EPERM, flags: restricted, secureMarker: false, sipProtects: true), .sip)
        XCTAssertEqual(ProtectionReason.decide(accessError: 0, flags: restricted, secureMarker: false, sipProtects: true), .sip)
        XCTAssertNil(ProtectionReason.decide(accessError: 0, flags: restricted, secureMarker: false, sipProtects: false),
                     "SIP off: a restricted folder can be cleaned")
        XCTAssertEqual(ProtectionReason.decide(accessError: 0, flags: restricted, secureMarker: true, sipProtects: true), .secureImage)
        XCTAssertEqual(ProtectionReason.decide(accessError: EROFS, flags: 0, secureMarker: false, sipProtects: false), .readOnly)
        XCTAssertEqual(ProtectionReason.decide(accessError: EPERM, flags: 0, secureMarker: false, sipProtects: true), .other)
        XCTAssertEqual(ProtectionReason.decide(accessError: 0, flags: UInt32(SF_IMMUTABLE), secureMarker: false, sipProtects: false), .locked)
        XCTAssertNil(ProtectionReason.decide(accessError: 0, flags: 0, secureMarker: false, sipProtects: true))
        XCTAssertEqual(ProtectionReason.fromRemovalError(EPERM, flags: restricted, sipProtects: true), .sip)
        XCTAssertEqual(ProtectionReason.fromRemovalError(EPERM, flags: 0, sipProtects: true), .other)
        XCTAssertNil(ProtectionReason.fromRemovalError(EACCES, flags: 0, sipProtects: true))
    }

    func testOneLinePerReason() {
        XCTAssertEqual(ProtectionReason.summary([.secureImage: 4, .sip: 95]),
                       "95 protected by System Integrity Protection, 4 secure model images mounted read-only by macOS")
        XCTAssertEqual(ProtectionReason.summary([:]), "")
    }

    func testModelBundlesRemovable() {
        XCTAssertFalse(SystemIntegrity.modelBundlesRemovable(sipProtects: true, flags: restricted))
        XCTAssertTrue(SystemIntegrity.modelBundlesRemovable(sipProtects: false, flags: restricted))
        XCTAssertTrue(SystemIntegrity.modelBundlesRemovable(sipProtects: true, flags: 0))
        XCTAssertFalse(SystemIntegrity.modelBundlesRemovable(sipProtects: nil, flags: restricted), "unknown SIP: assume on")
    }

    func testCsrutilStatusParsing() {
        XCTAssertEqual(SystemIntegrity.parseStatus("System Integrity Protection status: enabled."), true)
        XCTAssertEqual(SystemIntegrity.parseStatus("System Integrity Protection status: disabled."), false)
        XCTAssertEqual(SystemIntegrity.parseStatus("System Integrity Protection status: unknown (Custom Configuration).\n\tFilesystem Protections: disabled"), false)
        XCTAssertNil(SystemIntegrity.parseStatus("nonsense"))
    }

    /// This Mac's own answer agrees with csrutil (read-only: csr_check and `csrutil status`).
    func testThisMacAgreesWithCsrutil() throws {
        guard let tool = SystemIntegrity.statusFromTool() else { throw XCTSkip("csrutil did not answer") }
        XCTAssertEqual(SystemIntegrity.filesystemProtected(), tool)
    }
}
