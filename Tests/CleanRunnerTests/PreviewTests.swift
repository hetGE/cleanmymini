import CleanCore
@testable import CleanRunner
import Darwin
import XCTest

// MARK: - Plumbing (stub scripts)

final class PreviewRunnerTests: XCTestCase {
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

    func runner(root: RootClient = FakeRootClient(status: .notRegistered)) -> ScriptRunner {
        var config = ScriptRunner.Configuration()
        config.homeDirectory = home.path
        config.previewTimeout = 20
        config.killGrace = 1
        config.moleCandidates = [dir.appendingPathComponent("missing").path]
        return ScriptRunner(scriptsDirectory: dir, rootClient: root, configuration: config)
    }

    func testPreviewArgumentsNeverDelete() {
        var s = Settings()
        for mode in OrbMode.allCases {
            s.orbMode = mode
            for c in CleanerID.allCases {
                let args = ScriptRunner.previewArguments(c, settings: s) ?? []
                XCTAssertFalse(args.contains("--yes"), "\(c) \(mode)")
                XCTAssertFalse(args.contains("--force"), "\(c) \(mode)")
                XCTAssertFalse(args.contains("--assets"), "\(c) \(mode)")
                if !args.isEmpty { XCTAssertTrue(args.contains("--dry-run"), "\(c) \(mode)") }
            }
        }
        s.orbMode = .prune
        XCTAssertEqual(ScriptRunner.previewArguments(.orbstack, settings: s), ["--prune", "--dry-run"])
        s.orbMode = .fullReset
        XCTAssertEqual(ScriptRunner.previewArguments(.orbstack, settings: s), ["--dry-run"])
        s.orbMode = .confirmFirst
        XCTAssertEqual(ScriptRunner.previewArguments(.orbstack, settings: s), ["--dry-run"])
        XCTAssertEqual(ScriptRunner.previewArguments(.pnpm, settings: s), ["--all", "--dry-run"])
        XCTAssertEqual(ScriptRunner.previewArguments(.appleAI, settings: s), ["--dry-run", "--user-only"])
        XCTAssertNil(ScriptRunner.previewArguments(.powerlog, settings: s))
        XCTAssertNil(ScriptRunner.previewArguments(.mole, settings: s))
    }

    func testParseWouldFree() {
        func p(_ l: [String]) -> (Int64?, PreviewBound)? { ScriptRunner.parseWouldFree(l).map { ($0.bytes, $0.bound) } }
        XCTAssertEqual(p(["x", "Would free: about 3.5 GB (3670016 KB)"])?.0, 3_670_016 * 1024)
        XCTAssertEqual(p(["Would free: about 3.5 GB (3670016 KB)"])?.1, .about)
        XCTAssertEqual(p(["Would free: at least 0.3 MB (300 KB)"])?.1, .atLeast)
        XCTAssertEqual(p(["Would free: up to 6.7 GB (7025459 KB)"])?.0, 7_025_459 * 1024)
        XCTAssertEqual(p(["Would free: up to 6.7 GB (7025459 KB)"])?.1, .atMost)
        XCTAssertEqual(p(["  Would free: about 0.0 MB (0 KB)  "])?.0, 0)
        XCTAssertNotNil(p(["Would free: unknown"]))
        XCTAssertNil(p(["Would free: unknown"])?.0 ?? nil)
        XCTAssertNil(p(["nothing here"]))
        // The last summary wins.
        XCTAssertEqual(p(["Would free: about 1 MB (1024 KB)", "Would free: about 2 MB (2048 KB)"])?.0, 2048 * 1024)
    }

    func testScriptPreviewStreamsAndParses() async throws {
        try writeScript(dir, "clean_orb.sh", """
        echo "ARGS:$*"
        echo "listing"
        echo "Would free: about 1.0 GB (1048576 KB)"
        """)
        var s = Settings(); s.orbMode = .prune
        let out = Collector()
        let r = await runner().preview(.orbstack, settings: s) { out.add($0) }
        XCTAssertEqual(r.outcome, .success)
        XCTAssertEqual(r.bytes, 1_073_741_824)
        XCTAssertEqual(r.bound, .about)
        XCTAssertEqual(out.lines.first, "==> clean_orb.sh --prune --dry-run")
        XCTAssertTrue(out.lines.contains("ARGS:--prune --dry-run"), "\(out.lines)")
    }

    func testScriptPreviewFailureAndMissingFigure() async throws {
        try writeScript(dir, "clean_orb.sh", "echo boom; exit 3")
        let failed = await runner().preview(.orbstack, settings: Settings()) { _ in }
        XCTAssertEqual(failed.outcome, .failed("exit code 3: boom"))
        try writeScript(dir, "clean_orb.sh", "echo no figure")
        let unknown = await runner().preview(.orbstack, settings: Settings()) { _ in }
        XCTAssertEqual(unknown.outcome, .success)
        XCTAssertNil(unknown.bytes)
        let missing = await runner().preview(.pnpm, settings: Settings()) { _ in }
        XCTAssertEqual(missing.outcome, .failed("script missing"))
    }

    func testRefusesAsRoot() async throws {
        try writeScript(dir, "clean_orb.sh", "touch '\(dir.appendingPathComponent("ran").path)'")
        let r = runner()
        r.isRunningAsRoot = { true }
        let result = await r.preview(.orbstack, settings: Settings()) { _ in }
        XCTAssertEqual(result.outcome, .failed("refusing to run as root"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("ran").path))
    }

    func testPowerlogPreviewUsesOnlyTheReadOnlyDaemonCall() async {
        let root = FakeRootClient(status: .enabled)
        root.powerlogReply = .success(RootReply(exitCode: 0, output: "powerlog total: 2.1G\nDB size: 1.9G", bytes: 2_000_000_000))
        let out = Collector()
        let r = await runner(root: root).preview(.powerlog, settings: Settings()) { out.add($0) }
        XCTAssertEqual(r.outcome, .success)
        XCTAssertEqual(r.bytes, 2_000_000_000)
        XCTAssertEqual(root.recorded.filter { $0.hasPrefix("powerlog") }, ["powerlog dryRun=true force=false"])
        XCTAssertTrue(out.lines.contains("DB size: 1.9G"))

        let off = await runner(root: FakeRootClient(status: .notRegistered)).preview(.powerlog, settings: Settings()) { _ in }
        XCTAssertEqual(off.outcome, .skipped("root daemon not enabled"))
        XCTAssertNil(off.bytes)
    }

    func testAppleAIPreviewAddsTheBundlesFromTheReadOnlyDaemonCall() async throws {
        try writeScript(dir, "clean-appleai.sh", """
        echo "ARGS:$*"
        echo "Would free: about 1.0 MB (1024 KB)"
        """)
        let root = FakeRootClient(status: .enabled)
        root.assetsReply = .success(RootReply(exitCode: 0, output: "bundle a", bytes: 5_000_000))
        let out = Collector()
        let r = await runner(root: root).preview(.appleAI, settings: Settings()) { out.add($0) }
        XCTAssertEqual(r.outcome, .success)
        XCTAssertEqual(r.bytes, 1024 * 1024 + 5_000_000)
        XCTAssertTrue(out.lines.contains("ARGS:--dry-run --user-only"))
        XCTAssertEqual(root.recorded.filter { $0.hasPrefix("assets") }, ["assets dryRun=true"])

        var bundlesOff = Settings(); bundlesOff.appleAIIncludeModelBundles = false
        let root2 = FakeRootClient(status: .enabled)
        let user = await runner(root: root2).preview(.appleAI, settings: bundlesOff) { _ in }
        XCTAssertEqual(user.bytes, 1024 * 1024)
        XCTAssertTrue(root2.recorded.filter { $0.hasPrefix("assets") }.isEmpty)
    }

    // MARK: Show script

    func testShowScriptTextFollowsTheSettings() throws {
        try writeScript(dir, "clean_orb.sh", "echo orb")
        let r = runner()
        var s = Settings()
        s.orbMode = .prune
        var orb = r.script(.orbstack, settings: s)
        XCTAssertEqual(orb.command, "clean_orb.sh --prune --yes")
        XCTAssertEqual(orb.fileName, "clean_orb.sh")
        XCTAssertEqual(orb.text, "#!/bin/sh\necho orb\n")
        XCTAssertTrue(orb.summary.contains("volumes and Linux machines are kept"))
        s.orbMode = .fullReset
        orb = r.script(.orbstack, settings: s)
        XCTAssertEqual(orb.command, "clean_orb.sh --yes")
        XCTAssertTrue(orb.summary.contains("volumes"))

        XCTAssertTrue(r.script(.pnpm, settings: s).text.contains("is missing"))
        XCTAssertEqual(r.script(.pnpm, settings: s).command, "clean_pnpm.sh --all --yes")
        XCTAssertTrue(r.script(.appleAI, settings: s).command.contains("cleanAppleAIAssets"))
        s.appleAIIncludeModelBundles = false
        XCTAssertFalse(r.script(.appleAI, settings: s).command.contains("cleanAppleAIAssets"))
        XCTAssertTrue(r.script(.powerlog, settings: s).summary.contains("root helper"))

        let mole = r.script(.mole, settings: s)
        XCTAssertNil(mole.fileName)
        XCTAssertEqual(mole.command, "mo clean")
        XCTAssertTrue(mole.text.contains(MoleTrashGuard.entryComment))
        XCTAssertTrue(mole.text.contains("~/.Trash"))
        XCTAssertFalse(mole.text.contains(home.path), "the viewer shows ~, not the home folder")
        s.moleLeaveTrash = false
        XCTAssertTrue(r.script(.mole, settings: s).text.contains("Mole empties the Trash"))
    }
}

// MARK: - Mole preview (fake `mo`)

extension MoleRunnerTests {
    func testPreviewIsTheDryRunWithTheSameProtection() async throws {
        try writeFakeMole("""
        [ "$*" = "clean --dry-run" ] || exit 9
        echo "Dry Run Mode, Preview only, no deletions"
        echo "======================================================================"
        echo "  ○ uv cache · 8 items, 620.1MB dry"
        echo "Potential space: 783.1MB · 160 items"
        """)
        let out = Collector()
        let r = await runner().preview(.mole, settings: settings) { out.add($0) }
        XCTAssertEqual(r.outcome, .success)
        XCTAssertEqual(r.bytes, 783_100_000)
        XCTAssertEqual(r.bound, .atLeast)
        XCTAssertEqual(out.lines.first, "==> \(fake) clean --dry-run (Mole 9.9.9)")
        XCTAssertTrue(out.lines.contains("TRASH-PROTECTED"), "\(out.lines)")
        XCTAssertTrue(out.lines.contains("  ○ uv cache · 8 items, 620.1MB dry"))
        XCTAssertFalse(out.lines.contains { MoleOutput.isRuler($0) })
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".config/mole/whitelist").path))

        try writeFakeMole("exit 4")
        let failed = await runner().preview(.mole, settings: settings) { _ in }
        if case .failed = failed.outcome {} else { XCTFail("\(failed)") }
        let missing = await runner(candidates: [dir.appendingPathComponent("nope").path]).preview(.mole, settings: settings) { _ in }
        XCTAssertEqual(missing.outcome, .failed("Mole is not installed"))
    }
}

// MARK: - The real embedded scripts' preview, in a sandbox

/// Runs the shipped scripts' `--dry-run` with a temporary HOME and fake `orbctl`, `docker`,
/// `pnpm`, `osascript` and `pkill` first on PATH. The fakes answer only the read-only questions
/// (status, list, system df, store/cache path) and record anything else, which must never happen.
final class EmbeddedPreviewTests: XCTestCase {
    var root: URL!
    var home: URL { root.appendingPathComponent("home") }
    var bin: URL { root.appendingPathComponent("bin") }
    var calls: URL { root.appendingPathComponent("calls") }

    override func setUpWithError() throws {
        root = try makeTempDir()
        let fm = FileManager.default
        for d in ["bin", "home/.orbstack/log", "home/Library/Group Containers/ABC.dev.orbstack/data",
                  "home/Library/pnpm/store/v10/files/00", "home/Library/Caches/pnpm/metadata"] {
            try fm.createDirectory(at: root.appendingPathComponent(d), withIntermediateDirectories: true)
        }
        try Data(count: 3 * 1_048_576).write(to: home.appendingPathComponent("Library/Group Containers/ABC.dev.orbstack/data/data.img"))
        try Data(count: 2 * 1_048_576).write(to: home.appendingPathComponent("Library/pnpm/store/v10/files/00/a"))
        try Data(count: 300 * 1024).write(to: home.appendingPathComponent("Library/Caches/pnpm/metadata/b"))
        fm.createFile(atPath: calls.path, contents: nil)
        let log = #"echo "$(basename "$0") $*" >> '\#(calls.path)'; exit 9"#
        try writeScript(bin, "orbctl", """
        case "$1" in status) echo "${FAKE_ORB_STATUS:-Running}";; list) echo "ubuntu  running";; *) \(log);; esac
        """, executable: true)
        // Only OrbStack's own engine may be asked (0.9): a docker command without its socket is recorded.
        try writeScript(bin, "docker", """
        if [ "$1 $2" = "--host unix://\(home.path)/.orbstack/run/docker.sock" ]; then shift 2; else echo "docker without OrbStack's socket: $*" >> '\(calls.path)'; fi
        if [ "$1 $2" = "system df" ]; then printf 'Images\\t5\\t2.5GB\\t1.2GB (48%%)\\nContainers\\t3\\t12.3MB\\t4.1MB (33%%)\\nLocal Volumes\\t2\\t800MB\\t700MB (87%%)\\nBuild Cache\\t20\\t700MB\\t650.5MB\\n'; exit 0; fi
        \(log)
        """, executable: true)
        try writeScript(bin, "pnpm", """
        case "$1 $2" in "store path") echo '\(home.path)/Library/pnpm/store/v10';; "cache path") echo '\(home.path)/Library/Caches/pnpm';; *) \(log);; esac
        """, executable: true)
        for tool in ["osascript", "pkill"] { try writeScript(bin, tool, log, executable: true) }
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    func run(_ shell: String, _ script: String, _ args: [String], env extra: [String: String] = [:]) async -> (ChildExit, [String]) {
        var env = ["HOME": home.path, "PATH": "\(bin.path):/usr/bin:/bin:/usr/sbin:/sbin"]
        env.merge(extra) { $1 }
        let path = EmbeddedScriptTests.embeddedDir.appendingPathComponent(script).path
        let spec = ChildProcess.Spec(executable: shell, arguments: [path] + args, environment: env,
                                     currentDirectory: home.path, timeout: 30)
        return await ChildProcess.capture(spec)
    }

    func assertNothingElseRanOrChanged(file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(try String(contentsOf: calls, encoding: .utf8), "", "unexpected tool calls", file: file, line: line)
        for f in ["Library/Group Containers/ABC.dev.orbstack/data/data.img", "Library/pnpm/store/v10/files/00/a",
                  "Library/Caches/pnpm/metadata/b", ".orbstack/log"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent(f).path), f, file: file, line: line)
        }
    }

    func testOrbPruneWhileRunningSumsWhatPruneRemovesButNotVolumes() async throws {
        let (exit, lines) = await run("/bin/bash", "clean_orb.sh", ["--prune", "--dry-run"])
        XCTAssertEqual(exit, .exited(0), "\(lines)")
        let parsed = try XCTUnwrap(ScriptRunner.parseWouldFree(lines))
        // 1.2 GB + 4.1 MB + 650.5 MB (decimal), volumes left out.
        let kb: Int64 = 1_171_875 + 4_003 + 635_253         // each docker figure in whole KB
        XCTAssertEqual(parsed.bytes, kb * 1024)
        XCTAssertEqual(parsed.bound, .about)
        XCTAssertTrue(lines.contains { $0.contains("Volumes, Kubernetes data and Linux machines are kept") })
        try assertNothingElseRanOrChanged()
    }

    func testOrbPruneWhileStoppedNeverStartsItAndGivesAnUpperBound() async throws {
        let (exit, lines) = await run("/bin/bash", "clean_orb.sh", ["--prune", "--dry-run"], env: ["FAKE_ORB_STATUS": "Stopped"])
        XCTAssertEqual(exit, .exited(0), "\(lines)")
        let parsed = try XCTUnwrap(ScriptRunner.parseWouldFree(lines))
        XCTAssertEqual(parsed.bound, .atMost)
        XCTAssertGreaterThan(parsed.bytes ?? 0, 3_000_000)
        XCTAssertFalse(lines.contains { $0.hasPrefix("Docker data") }, "docker is not asked while OrbStack is stopped")
        try assertNothingElseRanOrChanged()
    }

    func testOrbFullResetPreviewListsFilesAndNeverQuits() async throws {
        let (exit, lines) = await run("/bin/bash", "clean_orb.sh", ["--dry-run"])
        XCTAssertEqual(exit, .exited(0), "\(lines)")
        let parsed = try XCTUnwrap(ScriptRunner.parseWouldFree(lines))
        XCTAssertGreaterThanOrEqual(parsed.bytes ?? 0, 3 * 1_048_576)
        XCTAssertTrue(lines.contains { $0.contains("Mode: full reset") })
        XCTAssertTrue(lines.contains { $0.contains("ubuntu  running") })
        try assertNothingElseRanOrChanged()
    }

    func testPnpmPreviewSizesStoreAndCache() async throws {
        let (exit, lines) = await run("/bin/bash", "clean_pnpm.sh", ["--all", "--dry-run"])
        XCTAssertEqual(exit, .exited(0), "\(lines)")
        let parsed = try XCTUnwrap(ScriptRunner.parseWouldFree(lines))
        XCTAssertGreaterThanOrEqual(parsed.bytes ?? 0, 2_300_000)
        XCTAssertEqual(parsed.bound, .about)
        let partial = await run("/bin/bash", "clean_pnpm.sh", ["--dry-run"])
        XCTAssertEqual(ScriptRunner.parseWouldFree(partial.1)?.bound, .atLeast)
        try assertNothingElseRanOrChanged()
    }

    func testAppleAIUserPreviewNeedsNoRootAndSkipsRedirectedPaths() async throws {
        let fm = FileManager.default
        let caches = home.appendingPathComponent("Library/Caches")
        try fm.createDirectory(at: caches.appendingPathComponent("com.apple.siri.embeddings"), withIntermediateDirectories: true)
        try Data(count: 400 * 1024).write(to: caches.appendingPathComponent("com.apple.siri.embeddings/x"))
        try fm.createSymbolicLink(atPath: caches.appendingPathComponent("com.apple.siri.link").path, withDestinationPath: root.path)
        let (_, lines) = await run("/bin/zsh", "clean-appleai.sh", ["--dry-run", "--user-only"])
        let parsed = try XCTUnwrap(ScriptRunner.parseWouldFree(lines), "\(lines)")
        XCTAssertGreaterThanOrEqual(parsed.bytes ?? 0, 400 * 1024)
        XCTAssertTrue(lines.contains { $0.hasPrefix("Skipping redirected path:") })
        XCTAssertFalse(lines.contains { $0.contains("System model bundles") })
        XCTAssertTrue(fm.fileExists(atPath: caches.appendingPathComponent("com.apple.siri.embeddings/x").path))
    }

    func testPowerlogScriptPreviewAppliesTheThreshold() async throws {
        // A copy pointed at a folder here (the real one is root's); the logic is unchanged.
        let db = root.appendingPathComponent("powerlog")
        try FileManager.default.createDirectory(at: db, withIntermediateDirectories: true)
        let original = try String(contentsOf: EmbeddedScriptTests.embeddedDir.appendingPathComponent("clean-powerlog.sh"), encoding: .utf8)
        let copy = original.replacingOccurrences(of: "/private/var/db/powerlog/Library/PerfPowerTelemetry/BackgroundProcessing", with: db.path)
        let script = root.appendingPathComponent("clean-powerlog.sh")
        try copy.write(to: script, atomically: true, encoding: .utf8)
        try Data(count: 5 * 1_048_576).write(to: db.appendingPathComponent("CurrentBackgroundProcessingDB.BGSQL"))
        func preview(_ args: [String], env: [String: String] = [:]) async -> [String] {
            var e = ["HOME": home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
            e.merge(env) { $1 }
            let spec = ChildProcess.Spec(executable: "/bin/zsh", arguments: [script.path] + args, environment: e, timeout: 30)
            return await ChildProcess.capture(spec).lines
        }
        let small = await preview(["--dry-run"])
        XCTAssertEqual(ScriptRunner.parseWouldFree(small)?.bytes, 0, "\(small)")
        XCTAssertTrue(small.contains { $0.hasPrefix("Below threshold") })
        let forced = await preview(["--dry-run", "--force"])
        XCTAssertGreaterThanOrEqual(ScriptRunner.parseWouldFree(forced)?.bytes ?? 0, 5 * 1_048_576)
        XCTAssertTrue(FileManager.default.fileExists(atPath: db.appendingPathComponent("CurrentBackgroundProcessingDB.BGSQL").path))
        chmod(db.path, 0)
        defer { chmod(db.path, 0o755) }
        let unreadable = await preview(["--dry-run"])
        XCTAssertTrue(unreadable.contains { $0.hasPrefix("Cannot read") }, "\(unreadable)")
        XCTAssertNil(ScriptRunner.parseWouldFree(unreadable)?.bytes ?? nil)
    }
}

// MARK: - Opt-in: the real preview on this Mac (read-only)

final class RealPreviewTests: XCTestCase {
    /// `CLEANMYMINI_REAL_PREVIEW=1 swift test --filter RealPreviewTests`: the shipped scripts'
    /// preview of pnpm and OrbStack, and `mo clean --dry-run`, as the app runs them. Read-only.
    func testRealPreviews() async throws {
        guard ProcessInfo.processInfo.environment["CLEANMYMINI_REAL_PREVIEW"] == "1" else {
            throw XCTSkip("set CLEANMYMINI_REAL_PREVIEW=1 to run the real previews")
        }
        let r = ScriptRunner(scriptsDirectory: EmbeddedScriptTests.embeddedDir, rootClient: FakeRootClient(status: .notRegistered))
        for mode in [OrbMode.prune, .fullReset] {
            var s = Settings(); s.orbMode = mode
            for c in [CleanerID.pnpm, .orbstack, .mole] where !(c != .orbstack && mode == .fullReset) {
                let out = Collector()
                let result = await r.preview(c, settings: s) { out.add($0) }
                print("REAL PREVIEW \(c.rawValue) (\(mode.rawValue)): \(result.outcome) \(result.bytes.map(String.init) ?? "nil") \(result.bound) in \(String(format: "%.1f", result.seconds)) s")
                print(out.lines.suffix(4).map { "    " + $0 }.joined(separator: "\n"))
                XCTAssertEqual(result.outcome, .success, "\(c): \(out.lines)")
            }
        }
    }
}
