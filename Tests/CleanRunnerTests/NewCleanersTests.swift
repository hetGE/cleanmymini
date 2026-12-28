import CleanCore
@testable import CleanRunner
import Darwin
import XCTest

// The cleaners of 0.4 (Xcode, Homebrew, Docker Desktop, Trash). Every destructive path runs only
// against temporary folders and fake tools that record their calls.

// MARK: - Arguments and the Mole rule in the runner

final class NewCleanerRunnerTests: XCTestCase {
    var dir: URL!
    var home: URL!

    override func setUpWithError() throws {
        dir = try makeTempDir()
        home = try makeTempDir()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.removeItem(at: home)
    }

    /// A runner whose Mole is a fake `mo` when `mole` is true.
    func runner(mole: Bool) throws -> ScriptRunner {
        var config = ScriptRunner.Configuration()
        config.homeDirectory = home.path
        config.previewTimeout = 20
        config.estimateTimeout = 20
        config.killGrace = 1
        let mo = dir.appendingPathComponent(mole ? "mo" : "no-mo")
        if mole { try writeScript(dir, "mo", "echo 'Mole version 9.9.9'", executable: true) }
        config.moleCandidates = [mo.path]
        config.trashDirectory = home.appendingPathComponent(".Trash").path
        return ScriptRunner(scriptsDirectory: dir, rootClient: FakeRootClient(status: .notRegistered), configuration: config)
    }

    func testArgumentsPassThePilesMoleTakes() {
        let s = Settings()
        XCTAssertEqual(ScriptRunner.userScriptArguments(.xcode, settings: s), ["--yes"])
        XCTAssertEqual(ScriptRunner.userScriptArguments(.xcode, settings: s, moleActive: true),
                       ["--yes", "--skip", "derived-data", "--skip", "unavailable-simulators",
                        "--skip", "device-support", "--skip", "simulator-caches"])
        XCTAssertEqual(ScriptRunner.userScriptArguments(.homebrew, settings: s, moleActive: true), ["--yes", "--skip", "cleanup"])
        XCTAssertEqual(ScriptRunner.userScriptArguments(.docker, settings: s), ["--yes"])
        XCTAssertEqual(ScriptRunner.userScriptArguments(.docker, settings: s, moleActive: true), ["--yes", "--skip", "build-cache"])
        XCTAssertEqual(ScriptRunner.previewArguments(.docker, settings: s, moleActive: true), ["--skip", "build-cache", "--dry-run"])
        XCTAssertNil(ScriptRunner.userScriptArguments(.trash, settings: s))
        // The 0.3 cleaners are unchanged, with or without Mole.
        for active in [false, true] {
            XCTAssertEqual(ScriptRunner.userScriptArguments(.pnpm, settings: s, moleActive: active), ["--all", "--yes"])
            XCTAssertEqual(ScriptRunner.userScriptArguments(.orbstack, settings: s, moleActive: active), ["--prune", "--yes"])
            XCTAssertEqual(ScriptRunner.userScriptArguments(.appleAI, settings: s, moleActive: active), ["--force", "--user-only"])
        }
        for c in CleanerID.allCases {
            for active in [false, true] {
                let args = ScriptRunner.previewArguments(c, settings: s, moleActive: active) ?? []
                XCTAssertFalse(args.contains("--yes"), "\(c)")
                if !args.isEmpty { XCTAssertTrue(args.contains("--dry-run"), "\(c)") }
            }
        }
    }

    func testAStepThatMoleCoversEntirelyNeverRunsItsScript() async throws {
        let marker = dir.appendingPathComponent("ran")
        try writeScript(dir, "clean_xcode.sh", "touch '\(marker.path)'; echo 'Would free: about 1.0 MB (1024 KB)'")
        let r = try runner(mole: true)
        let out = Collector()
        let result = await r.run(.xcode, settings: Settings()) { out.add($0) }
        XCTAssertEqual(result.outcome, .skipped("Mole handles this"))
        XCTAssertTrue(out.lines.first?.contains("leaves them to Mole") ?? false, "\(out.lines)")
        let preview = await r.preview(.xcode, settings: Settings()) { _ in }
        XCTAssertEqual(preview.outcome, .success)
        XCTAssertEqual(preview.bytes, 0)
        let estimate = await r.estimate(.xcode, settings: Settings())
        XCTAssertEqual(estimate, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))

        // Mole turned off: the step runs its script.
        var s = Settings(); s.enabledCleaners.remove(.mole)
        try writeScript(dir, "clean_xcode.sh", "\(argvEcho); touch '\(marker.path)'")
        let own = Collector()
        let ran = await r.run(.xcode, settings: s) { own.add($0) }
        XCTAssertEqual(ran.outcome, .success)
        XCTAssertTrue(own.lines.contains("ARGS:--yes"), "\(own.lines)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
    }

    func testPartlyCoveredStepRunsWithSkips() async throws {
        try writeScript(dir, "clean_docker.sh", argvEcho)
        let out = Collector()
        _ = try await runner(mole: true).run(.docker, settings: Settings()) { out.add($0) }
        XCTAssertTrue(out.lines.contains("ARGS:--yes --skip build-cache"), "\(out.lines)")
        let alone = Collector()
        _ = try await runner(mole: false).run(.docker, settings: Settings()) { alone.add($0) }
        XCTAssertTrue(alone.lines.contains("ARGS:--yes"), "\(alone.lines)")
    }

    func testShowScriptOfTheNewCleaners() throws {
        for name in ["clean_xcode.sh", "clean_brew.sh", "clean_docker.sh"] { try writeScript(dir, name, "echo \(name)") }
        let r = try runner(mole: false)
        var s = Settings(); s.enabledCleaners.remove(.mole)
        let xcode = r.script(.xcode, settings: s)
        XCTAssertEqual(xcode.command, "clean_xcode.sh --yes")
        XCTAssertTrue(xcode.summary.contains("Archives are never touched"))
        XCTAssertEqual(r.script(.homebrew, settings: s).command, "clean_brew.sh --yes")
        XCTAssertTrue(r.script(.docker, settings: s).summary.contains("volumes are never touched"))
        let trash = r.script(.trash, settings: s)
        XCTAssertNil(trash.fileName)
        XCTAssertTrue(trash.text.contains("more than 30 days ago"))
        XCTAssertTrue(trash.text.contains("NSURLAddedToDirectoryDateKey"))
        let withMole = try runner(mole: true).script(.xcode, settings: Settings())
        XCTAssertTrue(withMole.command.contains("--skip derived-data"))
        XCTAssertTrue(withMole.summary.contains("to Mole"))
    }

    func testTrashPreviewAndRunThroughTheRunner() async throws {
        let trash = home.appendingPathComponent(".Trash")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        try Data(count: 64 * 1024).write(to: trash.appendingPathComponent("fresh.txt"))
        var s = Settings(); s.enabledCleaners.insert(.trash)
        let r = try runner(mole: false)
        let out = Collector()
        let p = await r.preview(.trash, settings: s) { out.add($0) }
        XCTAssertEqual(p.outcome, .success)
        XCTAssertEqual(p.bytes, 0, "a file trashed just now is not old")
        XCTAssertTrue(out.lines.contains { $0.hasPrefix("Kept: 1 newer item") }, "\(out.lines)")
        let run = await r.run(.trash, settings: s) { _ in }
        XCTAssertEqual(run.outcome, .success)
        XCTAssertTrue(FileManager.default.fileExists(atPath: trash.appendingPathComponent("fresh.txt").path))

        // Mole empties the Trash (Leave the Trash alone off): the Trash step leaves it to Mole.
        s.moleLeaveTrash = false
        let moleRun = try await runner(mole: true).run(.trash, settings: s) { _ in }
        XCTAssertEqual(moleRun.outcome, .skipped("Mole handles this"))
    }
}

// MARK: - Trash sweeper

final class TrashSweeperTests: XCTestCase {
    var root: URL!
    var trash: URL { root.appendingPathComponent(".Trash") }

    override func setUpWithError() throws {
        root = try makeTempDir()
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    func testOnlyOldItemsGoAndLinksAreNotFollowed() throws {
        let fm = FileManager.default
        let outside = root.appendingPathComponent("outside")
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data(count: 10_000).write(to: outside.appendingPathComponent("keep-me"))
        try Data(count: 200_000).write(to: trash.appendingPathComponent("old.bin"))
        try fm.createDirectory(at: trash.appendingPathComponent("old folder/sub"), withIntermediateDirectories: true)
        try Data(count: 300_000).write(to: trash.appendingPathComponent("old folder/sub/a"))
        try Data(count: 50_000).write(to: trash.appendingPathComponent("new.bin"))
        try fm.createSymbolicLink(atPath: trash.appendingPathComponent("old link").path, withDestinationPath: outside.path)
        try Data(count: 10).write(to: trash.appendingPathComponent(".DS_Store"))
        try Data(count: 10).write(to: trash.appendingPathComponent("no date"))

        let now = Date()
        let dates: [String: Date] = ["old.bin": now.addingTimeInterval(-40 * 86_400),
                                     "old folder": now.addingTimeInterval(-31 * 86_400),
                                     "old link": now.addingTimeInterval(-90 * 86_400),
                                     "new.bin": now.addingTimeInterval(-29 * 86_400),
                                     ".DS_Store": now.addingTimeInterval(-900 * 86_400)]
        let sweeper = TrashSweeper(trash: trash.path, minAgeDays: 30, now: { now },
                                   dateOf: { dates[($0 as NSString).lastPathComponent] })
        let scan = try sweeper.scan()
        XCTAssertEqual(scan.old.map(\.name), ["old link", "old.bin", "old folder"], "oldest first")
        XCTAssertEqual(scan.keptCount, 2, "new.bin and the item without a date")
        XCTAssertGreaterThanOrEqual(scan.oldBytes, 500_000)

        let failed = sweeper.remove(scan.old) { _ in }
        XCTAssertEqual(failed, [])
        for gone in ["old.bin", "old folder", "old link"] {
            XCTAssertFalse(fm.fileExists(atPath: trash.appendingPathComponent(gone).path) ||
                           (try? fm.destinationOfSymbolicLink(atPath: trash.appendingPathComponent(gone).path)) != nil, gone)
        }
        for kept in ["new.bin", ".DS_Store", "no date"] {
            XCTAssertTrue(fm.fileExists(atPath: trash.appendingPathComponent(kept).path), kept)
        }
        XCTAssertTrue(fm.fileExists(atPath: outside.appendingPathComponent("keep-me").path), "the link's target stays")
    }

    func testAnItemThatChangedSinceTheListingIsKept() throws {
        try Data(count: 10).write(to: trash.appendingPathComponent("x"))
        let now = Date()
        let box = DateBox(now.addingTimeInterval(-60 * 86_400))
        let sweeper = TrashSweeper(trash: trash.path, minAgeDays: 30, now: { now }, dateOf: { _ in box.value })
        let scan = try sweeper.scan()
        XCTAssertEqual(scan.old.count, 1)
        box.value = now                                  // put back and trashed again meanwhile
        let out = Collector()
        _ = sweeper.remove(scan.old) { out.add($0) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: trash.appendingPathComponent("x").path))
        XCTAssertTrue(out.lines.contains { $0.contains("kept (changed since the listing)") })
    }

    func testTheRealDateIsWhenTheItemWasMovedIn() throws {
        // A file made, then moved into the folder now: its trashed date is the move, not older.
        let file = root.appendingPathComponent("doc.txt")
        try Data("x".utf8).write(to: file)
        var times = [timespec(tv_sec: 1_000_000_000, tv_nsec: 0), timespec(tv_sec: 1_000_000_000, tv_nsec: 0)]
        XCTAssertEqual(utimensat(AT_FDCWD, file.path, &times, 0), 0)          // modified in 2001
        let moved = trash.appendingPathComponent("doc.txt")
        try FileManager.default.moveItem(at: file, to: moved)
        let date = try XCTUnwrap(TrashSweeper.trashedDate(moved.path))
        XCTAssertLessThan(abs(date.timeIntervalSinceNow), 120, "trashed date \(date)")
        XCTAssertNil(TrashSweeper.trashedDate(trash.appendingPathComponent("missing").path))
        // A missing Trash folder is empty, not an error.
        XCTAssertEqual(try TrashSweeper(trash: root.appendingPathComponent("none").path, minAgeDays: 30).scan().old, [])
    }

    func testUnreadableTrashIsAnError() throws {
        chmod(trash.path, 0)
        defer { chmod(trash.path, 0o755) }
        XCTAssertThrowsError(try TrashSweeper(trash: trash.path, minAgeDays: 30).scan())
    }
}

final class DateBox: @unchecked Sendable {
    private let lock = NSLock()
    private var v: Date
    init(_ v: Date) { self.v = v }
    var value: Date {
        get { lock.lock(); defer { lock.unlock() }; return v }
        set { lock.lock(); v = newValue; lock.unlock() }
    }
}

// MARK: - The shipped scripts, in a sandbox with fake tools

/// Runs the embedded clean_xcode.sh, clean_brew.sh and clean_docker.sh with a temporary HOME and
/// fake `xcrun`, `brew`, `docker` and `pgrep` first on PATH. The fakes record every call that would
/// change something; read-only questions are answered and not recorded.
final class NewEmbeddedScriptTests: XCTestCase {
    var root: URL!
    var home: URL { root.appendingPathComponent("home") }
    var bin: URL { root.appendingPathComponent("bin") }
    var calls: URL { root.appendingPathComponent("calls") }
    var dev: URL { home.appendingPathComponent("Library/Developer") }
    let udid = "6A1F0C2E-1B7D-4C55-9E21-3F0B8E1C2D44"

    override func setUpWithError() throws {
        root = try makeTempDir()
        let fm = FileManager.default
        for d in ["bin", "home/Library/Developer/Xcode/DerivedData/App-abc/Build",
                  "home/Library/Developer/Xcode/Archives/2026-01-01/App.xcarchive",
                  "home/Library/Developer/CoreSimulator/Caches/dyld/x",
                  "home/Library/Developer/CoreSimulator/Devices/\(udid)/data"] {
            try fm.createDirectory(at: root.appendingPathComponent(d), withIntermediateDirectories: true)
        }
        try Data(count: 1_048_576).write(to: dev.appendingPathComponent("Xcode/DerivedData/App-abc/Build/big"))
        try Data(count: 1_048_576).write(to: dev.appendingPathComponent("Xcode/Archives/2026-01-01/App.xcarchive/app"))
        try Data(count: 512 * 1024).write(to: dev.appendingPathComponent("CoreSimulator/Caches/dyld/x/cache"))
        try Data(count: 256 * 1024).write(to: dev.appendingPathComponent("CoreSimulator/Devices/\(udid)/data/disk"))
        // Device support: 15.0 and 16.0 old, 16.0 used recently; 17.0 and 18.1 the newest two.
        let ds = dev.appendingPathComponent("Xcode/iOS DeviceSupport")
        for (name, old) in [("15.0 (19A346)", true), ("iPhone14,2 16.0 (20A362)", false), ("17.0 (21A329)", true),
                            ("iPhone15,2 18.1 (22B83)", true), ("iPhone13,1 15.0 (19A346)", true)] {
            let d = ds.appendingPathComponent(name)
            try fm.createDirectory(at: d.appendingPathComponent("Symbols"), withIntermediateDirectories: true)
            try Data(count: 100 * 1024).write(to: d.appendingPathComponent("Symbols/s"))
            if old {
                var t = [timespec(tv_sec: 1_600_000_000, tv_nsec: 0), timespec(tv_sec: 1_600_000_000, tv_nsec: 0)]
                utimensat(AT_FDCWD, d.path, &t, 0)
            }
        }
        fm.createFile(atPath: calls.path, contents: nil)
        let log = #"echo "$(basename "$0") $*" >> '\#(calls.path)'"#
        try writeScript(bin, "xcrun", """
        case "$*" in
          "--find simctl") echo /fake/simctl ;;
          "simctl list devices unavailable") echo "-- Unavailable: com.apple.CoreSimulator.SimRuntime.iOS-16-0 --"; echo "    iPhone 14 (\(udid)) (Shutdown) (unavailable, runtime profile not found)" ;;
          *) \(log) ;;
        esac
        """, executable: true)
        try writeScript(bin, "pgrep", "exit 1", executable: true)
        try writeScript(bin, "brew", """
        case "$*" in
          "--cache") echo '\(home.path)/Library/Caches/Homebrew' ;;
          "cleanup --prune=all --dry-run") echo "Would remove: /opt/homebrew/Cellar/node/25.1.0 (2,014 files, 81.2MB)"; echo "==> This operation would free approximately 12.7MB of disk space." ;;
          *) \(log) ;;
        esac
        """, executable: true)
        try writeScript(bin, "docker", """
        # Read-only questions are answered; everything else is recorded.
        orig="$*"
        if [ "$1" = "context" ]; then echo "${FAKE_CONTEXT_HOST:-unix:///elsewhere.sock}"; exit 0; fi
        if [ "$1" = "--host" ]; then shift 2; fi
        case "$1 $2" in
          "info --format") echo 29.0.0; exit 0 ;;
          "system df") printf 'Images\\t5\\t2.5GB\\t1.2GB (48%%)\\nContainers\\t3\\t12.3MB\\t4.1MB (33%%)\\nLocal Volumes\\t2\\t800MB\\t700MB (87%%)\\nBuild Cache\\t20\\t700MB\\t650.5MB\\n'; exit 0 ;;
        esac
        echo "docker $orig" >> '\(calls.path)'
        """, executable: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    func run(_ script: String, _ args: [String], env extra: [String: String] = [:]) async -> (ChildExit, [String]) {
        var env = ["HOME": home.path, "PATH": "\(bin.path):/usr/bin:/bin:/usr/sbin:/sbin"]
        env.merge(extra) { $1 }
        let path = EmbeddedScriptTests.embeddedDir.appendingPathComponent(script).path
        let spec = ChildProcess.Spec(executable: "/bin/bash", arguments: [path] + args, environment: env,
                                     currentDirectory: home.path, timeout: 30)
        return await ChildProcess.capture(spec)
    }

    var recorded: [String] {
        ((try? String(contentsOf: calls, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    func exists(_ rel: String) -> Bool { FileManager.default.fileExists(atPath: dev.appendingPathComponent(rel).path) }

    // MARK: Xcode

    func testXcodePreviewSizesEveryPileAndChangesNothing() async throws {
        let (exit, lines) = await run("clean_xcode.sh", ["--dry-run"])
        XCTAssertEqual(exit, .exited(0), "\(lines)")
        let parsed = try XCTUnwrap(ScriptRunner.parseWouldFree(lines), "\(lines)")
        // 1 MB derived data + 0.25 MB simulator + 2 × 0.1 MB old device support + 0.5 MB caches, roughly.
        XCTAssertGreaterThan(parsed.bytes ?? 0, 1_900_000)
        XCTAssertLessThan(parsed.bytes ?? 0, 2_400_000, "Archives and kept device support are not counted")
        XCTAssertTrue(lines.contains { $0.contains("Unavailable simulators: 1") }, "\(lines)")
        XCTAssertTrue(lines.contains { $0.contains("iOS DeviceSupport/15.0 (19A346)") })
        XCTAssertFalse(lines.contains { $0.hasPrefix("    ") && $0.contains("17.0 (21A329)") })
        XCTAssertTrue(lines.contains("Archives are never touched."))
        XCTAssertEqual(recorded, [])
        XCTAssertTrue(exists("Xcode/DerivedData/App-abc/Build/big"))
        XCTAssertTrue(exists("CoreSimulator/Caches/dyld/x/cache"))
    }

    func testXcodeCleanRemovesOnlyRegenerableDataAndKeepsArchives() async throws {
        let (exit, lines) = await run("clean_xcode.sh", ["--yes"])
        XCTAssertEqual(exit, .exited(0), "\(lines)")
        XCTAssertFalse(exists("Xcode/DerivedData/App-abc"))
        XCTAssertTrue(exists("Xcode/DerivedData"), "the folder itself stays")
        XCTAssertFalse(exists("CoreSimulator/Caches/dyld"))
        XCTAssertTrue(exists("Xcode/Archives/2026-01-01/App.xcarchive/app"))
        XCTAssertFalse(exists("Xcode/iOS DeviceSupport/15.0 (19A346)"))
        XCTAssertFalse(exists("Xcode/iOS DeviceSupport/iPhone13,1 15.0 (19A346)"))
        XCTAssertTrue(exists("Xcode/iOS DeviceSupport/iPhone14,2 16.0 (20A362)"), "used recently")
        XCTAssertTrue(exists("Xcode/iOS DeviceSupport/17.0 (21A329)"), "one of the two newest")
        XCTAssertTrue(exists("Xcode/iOS DeviceSupport/iPhone15,2 18.1 (22B83)"), "the newest")
        XCTAssertEqual(recorded, ["xcrun simctl delete unavailable"])
    }

    func testXcodeLeavesMolesPilesAlone() async throws {
        let args = ["--yes", "--skip", "derived-data", "--skip", "unavailable-simulators", "--skip", "device-support",
                    "--skip", "simulator-caches"]
        let (exit, lines) = await run("clean_xcode.sh", args)
        XCTAssertEqual(exit, .exited(0), "\(lines)")
        XCTAssertEqual(lines.filter { $0.contains("Mole handles this") }.count, 4)
        XCTAssertTrue(exists("Xcode/DerivedData/App-abc/Build/big"))
        XCTAssertTrue(exists("Xcode/iOS DeviceSupport/15.0 (19A346)"))
        XCTAssertTrue(exists("CoreSimulator/Caches/dyld/x/cache"))
        XCTAssertEqual(recorded, [])
        let preview = await run("clean_xcode.sh", args.filter { $0 != "--yes" } + ["--dry-run"])
        XCTAssertEqual(ScriptRunner.parseWouldFree(preview.1)?.bytes, 0)
    }

    func testXcodeKeepsSimulatorCachesWhileASimulatorRuns() async throws {
        try writeScript(bin, "pgrep", #"[ "$2" = "Simulator" ] && exit 0; exit 1"#, executable: true)
        let (_, lines) = await run("clean_xcode.sh", ["--yes"])
        XCTAssertTrue(exists("CoreSimulator/Caches/dyld/x/cache"), "\(lines)")
        XCTAssertFalse(exists("Xcode/DerivedData/App-abc"))
    }

    // MARK: Homebrew

    func testBrewPreviewUsesBrewsOwnDryRun() async throws {
        let (exit, lines) = await run("clean_brew.sh", ["--dry-run"])
        XCTAssertEqual(exit, .exited(0), "\(lines)")
        let parsed = try XCTUnwrap(ScriptRunner.parseWouldFree(lines))
        XCTAssertEqual(parsed.bytes, 13_004 * 1024)           // 12.7 MB in Homebrew's 1024-based units
        XCTAssertTrue(lines.contains { $0.contains("Would remove: /opt/homebrew/Cellar/node/25.1.0") })
        XCTAssertEqual(recorded, [])
    }

    func testBrewCleanRunsCleanupPruneAll() async throws {
        let (exit, lines) = await run("clean_brew.sh", ["--yes"])
        XCTAssertEqual(exit, .exited(0), "\(lines)")
        XCTAssertEqual(recorded, ["brew cleanup --prune=all"])
        let skipped = await run("clean_brew.sh", ["--yes", "--skip", "cleanup"])
        XCTAssertTrue(skipped.1.contains("Homebrew cleanup: Mole handles this."))
        XCTAssertEqual(recorded, ["brew cleanup --prune=all"], "nothing more with --skip cleanup")
    }

    // MARK: Docker Desktop

    /// A listening Unix socket standing in for Docker Desktop's engine (only its existence is checked).
    func makeSocket() throws -> String {
        let path = NSTemporaryDirectory() + "cmm-\(UUID().uuidString.prefix(8)).sock"
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        _ = withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            path.utf8CString.withUnsafeBytes { src in memcpy(buf.baseAddress!, src.baseAddress!, min(buf.count - 1, src.count)) }
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let rc = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, size) } }
        XCTAssertEqual(rc, 0)
        addTeardownBlock { close(fd); unlink(path) }
        return path
    }

    func dockerEnv(_ socket: String, context: String? = nil) -> [String: String] {
        var e = ["CLEANMYMINI_DOCKER": bin.appendingPathComponent("docker").path, "CLEANMYMINI_DOCKER_SOCKET": socket]
        if let context { e["FAKE_CONTEXT_HOST"] = context }
        return e
    }

    func testDockerDoesNothingWhileDockerDesktopIsNotRunning() async throws {
        let (exit, lines) = await run("clean_docker.sh", ["--yes"], env: dockerEnv(root.appendingPathComponent("none.sock").path))
        XCTAssertEqual(exit, .exited(0), "\(lines)")
        XCTAssertTrue(lines.contains { $0.contains("Docker Desktop is not running") })
        XCTAssertEqual(recorded, [])
        let preview = await run("clean_docker.sh", ["--dry-run"], env: dockerEnv(root.appendingPathComponent("none.sock").path))
        XCTAssertEqual(ScriptRunner.parseWouldFree(preview.1)?.bytes, 0)
    }

    func testDockerPreviewCountsImagesAndCacheButNeverVolumes() async throws {
        let sock = try makeSocket()
        let (exit, lines) = await run("clean_docker.sh", ["--dry-run"], env: dockerEnv(sock))
        XCTAssertEqual(exit, .exited(0), "\(lines)")
        let kb: Int64 = 1_171_875 + 4_003 + 635_253
        XCTAssertEqual(ScriptRunner.parseWouldFree(lines)?.bytes, kb * 1024)
        XCTAssertTrue(lines.contains("Volumes are kept."))
        XCTAssertEqual(recorded, [])
    }

    func testDockerCleanPrunesAgainstDockerDesktopsSocketOnly() async throws {
        let sock = try makeSocket()
        let (exit, lines) = await run("clean_docker.sh", ["--yes"], env: dockerEnv(sock))
        XCTAssertEqual(exit, .exited(0), "\(lines)")
        XCTAssertEqual(recorded, ["docker --host unix://\(sock) system prune -af",
                                  "docker --host unix://\(sock) builder prune -af"])
        XCTAssertFalse(recorded.contains { $0.contains("volume") })
    }

    func testDockerLeavesTheBuildCacheToMoleOnlyWhenMoleReachesDockerDesktop() async throws {
        let sock = try makeSocket()
        // Current context is Docker Desktop: Mole prunes its build cache, so this step does not.
        let (_, lines) = await run("clean_docker.sh", ["--yes", "--skip", "build-cache"], env: dockerEnv(sock, context: "unix://\(sock)"))
        XCTAssertTrue(lines.contains("Build cache: Mole handles this."), "\(lines)")
        XCTAssertEqual(recorded, ["docker --host unix://\(sock) container prune -f",
                                  "docker --host unix://\(sock) image prune -af",
                                  "docker --host unix://\(sock) network prune -f"])
        let preview = await run("clean_docker.sh", ["--dry-run", "--skip", "build-cache"], env: dockerEnv(sock, context: "unix://\(sock)"))
        XCTAssertEqual(ScriptRunner.parseWouldFree(preview.1)?.bytes, (1_171_875 + 4_003) * 1024)

        // Context elsewhere (OrbStack): Mole would not reach Docker Desktop, so this step prunes it.
        try Data().write(to: calls)
        let (_, other) = await run("clean_docker.sh", ["--yes", "--skip", "build-cache"], env: dockerEnv(sock))
        XCTAssertEqual(recorded, ["docker --host unix://\(sock) system prune -af",
                                  "docker --host unix://\(sock) builder prune -af"], "\(other)")
    }
}

// MARK: - Opt-in: the real previews of the new cleaners on this Mac (read-only)

final class RealNewPreviewTests: XCTestCase {
    /// `CLEANMYMINI_REAL_PREVIEW=1 swift test --filter RealNewPreviewTests`: the shipped scripts'
    /// `--dry-run` for Xcode, Homebrew and Docker Desktop, and the Trash listing, as the app runs
    /// them, with Mole treated as off so every pile is listed. Read-only.
    func testRealPreviewsOfTheNewCleaners() async throws {
        guard ProcessInfo.processInfo.environment["CLEANMYMINI_REAL_PREVIEW"] == "1" else {
            throw XCTSkip("set CLEANMYMINI_REAL_PREVIEW=1 to run the real previews")
        }
        var config = ScriptRunner.Configuration()
        config.moleCandidates = ["/nonexistent/mo"]         // list every pile, as without Mole
        let r = ScriptRunner(scriptsDirectory: EmbeddedScriptTests.embeddedDir, rootClient: FakeRootClient(status: .notRegistered),
                             configuration: config)
        var s = Settings(); s.enabledCleaners.insert(.trash)
        for c in [CleanerID.xcode, .homebrew, .docker, .trash] {
            let out = Collector()
            let result = await r.preview(c, settings: s) { out.add($0) }
            print("REAL PREVIEW \(c.rawValue): \(result.outcome) \(result.bytes.map(String.init) ?? "nil") \(result.bound) in \(String(format: "%.1f", result.seconds)) s")
            print(out.lines.map { "    " + $0 }.joined(separator: "\n"))
            let dockerMissing = c == .docker && !FileManager.default.fileExists(atPath: "/Applications/Docker.app")
            if c != .trash && !dockerMissing { XCTAssertEqual(result.outcome, .success, "\(c): \(out.lines)") }
        }
    }
}
