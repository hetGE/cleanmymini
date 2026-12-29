import CleanCore
@testable import CleanRunner
import CleanSweep
import Darwin
import XCTest

/// System leftovers through the runner: the user part on a fixture temporary folder, the root
/// part through a fake helper (the real helper is not installed for tests).
final class SystemLeftoversRunnerTests: XCTestCase {
    var temp: URL!

    override func setUpWithError() throws {
        temp = try makeTempDir()
        try FileManager.default.createDirectory(at: temp.appendingPathComponent("T/TemporaryItems/NSIRD_Finder_x"), withIntermediateDirectories: true)
        let file = temp.appendingPathComponent("T/TemporaryItems/NSIRD_Finder_x/big.bin")
        try Data(repeating: 1, count: 100_000).write(to: file)
        for p in [file.path, file.deletingLastPathComponent().path] { setOld(p) }
    }

    func setOld(_ path: String) {
        var t = [timespec(tv_sec: 1_000_000, tv_nsec: 0), timespec(tv_sec: 1_000_000, tv_nsec: 0)]
        utimensat(AT_FDCWD, path, &t, AT_SYMLINK_NOFOLLOW)
    }

    func runner(_ root: FakeRootClient, open: Set<String>? = []) -> ScriptRunner {
        var c = ScriptRunner.Configuration()
        var e = UserTempSweep.Environment(tempRoot: temp.appendingPathComponent("T").path)
        e.varTmp = temp.appendingPathComponent("vartmp").path
        e.openFiles = { _ in open.map { OpenFiles.OpenSet($0) } }
        // The fixture's status change time is the real now; ages count from a now far ahead of it.
        e.now = Date().addingTimeInterval(1000 * 86_400)
        e.runningNames = { [] }
        e.knownSimulators = { nil }
        c.userTempEnvironment = e
        return ScriptRunner(scriptsDirectory: temp, rootClient: root, configuration: c)
    }

    func report(dryRun: Bool) -> String {
        var r = SystemSweepReport(staleDays: 7, dryRun: dryRun, includeLogStore: false, places: [])
        var p = PlaceReport(id: .varLog, path: "/private/var/log")
        p.files = 3; p.bytes = 2_000_000; p.kept = 1; p.protected = 2; p.protectedReasons = ["sip": 2]
        r.places.append(p)
        var m = PlaceReport(id: .cores, path: "/cores"); m.missing = true
        r.places.append(m)
        return r.json()
    }

    func testPreviewWithoutTheHelperListsTheUserPartAndSaysWhatIsMissing() async throws {
        let root = FakeRootClient(status: .notRegistered)
        let out = Collector()
        let r = await runner(root).preview(.systemLeftovers, settings: Settings(), onOutput: { out.add($0) })
        XCTAssertEqual(r.outcome, .success)
        XCTAssertGreaterThanOrEqual(r.bytes ?? 0, 100_000)
        XCTAssertTrue(out.lines.contains(ScriptRunner.systemNeedsHelperLine), "\(out.lines)")
        XCTAssertTrue(out.lines.contains { $0.contains("NSIRD_Finder_x") }, "names from the temporary folder show")
        XCTAssertFalse(root.recorded.contains { $0.hasPrefix("leftovers") })
        XCTAssertTrue(FileManager.default.fileExists(atPath: temp.appendingPathComponent("T/TemporaryItems/NSIRD_Finder_x").path),
                      "a preview deletes nothing")
    }

    func testPreviewAsksTheHelperForAListOnlyAndAddsItsFigure() async throws {
        let root = FakeRootClient(status: .enabled)
        root.leftoversReply = .success(RootReply(exitCode: 0, output: report(dryRun: true), bytes: 2_000_000))
        var s = Settings()
        s.systemLeftoversStaleDays = 1
        s.systemLeftoversIncludeLogStore = true
        let out = Collector()
        let r = await runner(root).preview(.systemLeftovers, settings: s, onOutput: { out.add($0) })
        XCTAssertEqual(root.recorded.filter { $0.hasPrefix("leftovers") }, ["leftovers days=1 logStore=true dryRun=true"])
        XCTAssertGreaterThanOrEqual(r.bytes ?? 0, 2_100_000)
        XCTAssertTrue(out.lines.contains { $0.hasPrefix("  System logs (/private/var/log): 3 files") && $0.contains("2 protected by System Integrity Protection") },
                      "\(out.lines)")
        XCTAssertTrue(out.lines.contains("  Core dumps (/cores): not on this Mac."))
    }

    func testRunRemovesTheUserPartAndCallsTheHelperForReal() async throws {
        let root = FakeRootClient(status: .enabled)
        root.leftoversReply = .success(RootReply(exitCode: 0, output: report(dryRun: false), bytes: 2_000_000))
        let out = Collector()
        let r = await runner(root).run(.systemLeftovers, settings: Settings(), onOutput: { out.add($0) })
        XCTAssertEqual(r.outcome, .success, "\(out.lines)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: temp.appendingPathComponent("T/TemporaryItems/NSIRD_Finder_x").path))
        XCTAssertEqual(root.recorded.filter { $0.hasPrefix("leftovers") }, ["leftovers days=7 logStore=false dryRun=false"])
        XCTAssertTrue(out.lines.contains { $0.hasPrefix("Finder’s temporary copies: removed 1 item") }, "\(out.lines)")
    }

    func testCouldNotCheckWhatIsInUseRemovesNothing() async throws {
        let out = Collector()
        let r = await runner(FakeRootClient(status: .notRegistered), open: nil).run(.systemLeftovers, settings: Settings(), onOutput: { out.add($0) })
        XCTAssertEqual(r.outcome, .success)
        XCTAssertTrue(out.lines.contains("Your temporary folder: nothing removed: could not check what is in use."), "\(out.lines)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: temp.appendingPathComponent("T/TemporaryItems/NSIRD_Finder_x").path))
    }

    func testEstimateIsReadOnly() async throws {
        let root = FakeRootClient(status: .enabled)
        root.leftoversReply = .success(RootReply(exitCode: 0, output: report(dryRun: true), bytes: 2_000_000))
        let bytes = await runner(root).estimate(.systemLeftovers, settings: Settings())
        XCTAssertGreaterThanOrEqual(bytes ?? 0, 2_100_000)
        XCTAssertEqual(root.recorded.filter { $0.hasPrefix("leftovers") }, ["leftovers days=7 logStore=false dryRun=true"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: temp.appendingPathComponent("T/TemporaryItems/NSIRD_Finder_x").path))
    }

    func testHelperRefusalIsAFailureOfTheRunOnly() async throws {
        let root = FakeRootClient(status: .enabled)
        root.leftoversReply = .success(RootReply(exitCode: 2, output: "Refused: the age must be 1, 7 or 30 days.", bytes: 0))
        let out = Collector()
        let r = await runner(root).run(.systemLeftovers, settings: Settings(), onOutput: { out.add($0) })
        XCTAssertEqual(r.outcome, .failed("system folders: exit code 2"))
    }

    // MARK: Apple AI model bundles on a Mac where SIP protects them

    func appleAIRunner(removable: Bool, root: FakeRootClient) -> ScriptRunner {
        var c = ScriptRunner.Configuration()
        c.homeDirectory = temp.path
        c.modelBundlesRemovable = { removable }
        return ScriptRunner(scriptsDirectory: temp, rootClient: root, configuration: c)
    }

    func testProtectedModelBundlesAreNotCountedOrAskedFor() async throws {
        let root = FakeRootClient(status: .enabled)
        root.assetsReply = .success(RootReply(exitCode: 0, output: "x", bytes: 5_000_000_000))
        let protected = await appleAIRunner(removable: false, root: root).estimate(.appleAI, settings: Settings())
        XCTAssertLessThan(protected ?? 0, 5_000_000_000, "SIP on: the bundles are not in the estimate")
        XCTAssertFalse(root.recorded.contains { $0.hasPrefix("assets") })
        let open = await appleAIRunner(removable: true, root: root).estimate(.appleAI, settings: Settings())
        XCTAssertGreaterThanOrEqual(open ?? 0, 5_000_000_000, "SIP off: they are")
        let out = Collector()
        _ = await appleAIRunner(removable: false, root: root).preview(.appleAI, settings: Settings(), onOutput: { out.add($0) })
        XCTAssertTrue(out.lines.contains(ScriptRunner.bundlesProtectedLine), "\(out.lines)")
    }
}
