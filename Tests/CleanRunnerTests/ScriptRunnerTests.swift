import CleanCore
@testable import CleanRunner
import Darwin
import XCTest

// MARK: - Helpers

final class FakeRootClient: RootClient, @unchecked Sendable {
    private let lock = NSLock()
    var statusValue: RootDaemonStatus
    var powerlogReply: Result<RootReply, RootClientError> = .success(RootReply(exitCode: 0, output: "powerlog ok", bytes: 123))
    var assetsReply: Result<RootReply, RootClientError> = .success(RootReply(exitCode: 0, output: "assets line 1\nassets line 2", bytes: 456))
    var accessReply: Result<RootAccess, RootClientError> = .success(RootAccess(powerlogReadable: true, assetsReadable: true, detail: ""))
    var versionReply: Result<String, RootClientError> = .success("3")
    private(set) var calls: [String] = []

    init(status: RootDaemonStatus) { statusValue = status }
    private func record(_ s: String) { lock.lock(); calls.append(s); lock.unlock() }
    var recorded: [String] { lock.lock(); defer { lock.unlock() }; return calls }

    func status() async -> RootDaemonStatus { statusValue }
    func cleanPowerlog(dryRun: Bool, force: Bool) async -> Result<RootReply, RootClientError> {
        record("powerlog dryRun=\(dryRun) force=\(force)"); return powerlogReply
    }
    func cleanAppleAIAssets(dryRun: Bool) async -> Result<RootReply, RootClientError> {
        record("assets dryRun=\(dryRun)"); return assetsReply
    }
    func checkAccess() async -> Result<RootAccess, RootClientError> { record("checkAccess"); return accessReply }
    func daemonVersion() async -> Result<String, RootClientError> { record("version"); return versionReply }
    var leftoversReply: Result<RootReply, RootClientError> = .success(RootReply(exitCode: 0, output: "{}", bytes: 0))
    func cleanSystemLeftovers(staleDays: Int, includeLogStore: Bool, dryRun: Bool) async -> Result<RootReply, RootClientError> {
        record("leftovers days=\(staleDays) logStore=\(includeLogStore) dryRun=\(dryRun)"); return leftoversReply
    }
}

final class Collector: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [(Date, String)] = []
    func add(_ s: String) { lock.lock(); items.append((Date(), s)); lock.unlock() }
    var lines: [String] { lock.lock(); defer { lock.unlock() }; return items.map(\.1) }
    var timed: [(Date, String)] { lock.lock(); defer { lock.unlock() }; return items }
}

/// Removes the folders `makeTempDir` made when the test that made them ends (1.1).
final class TempFolders: NSObject, XCTestObservation, @unchecked Sendable {
    static let shared = TempFolders()
    private let lock = NSLock()
    private var folders: [URL] = []
    private var registered = false

    func track(_ url: URL) {
        lock.lock()
        folders.append(url)
        let register = !registered
        registered = true
        lock.unlock()
        guard register else { return }
        if Thread.isMainThread { XCTestObservationCenter.shared.addTestObserver(self) }
        else { DispatchQueue.main.sync { XCTestObservationCenter.shared.addTestObserver(self) } }
    }

    func testCaseDidFinish(_ testCase: XCTestCase) { removeAll() }
    func testBundleDidFinish(_ testBundle: Bundle) { removeAll() }

    func removeAll() {
        lock.lock(); let list = folders; folders = []; lock.unlock()
        let fm = FileManager.default
        for url in list where (try? fm.removeItem(at: url)) == nil && fm.fileExists(atPath: url.path) {
            chmod(url.path, 0o755)
            if let e = fm.enumerator(atPath: url.path) {
                for case let rel as String in e { chmod(url.appendingPathComponent(rel).path, 0o755) }
            }
            try? fm.removeItem(at: url)
        }
    }
}

func makeTempDir() throws -> URL {
    let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("CleanRunnerTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    TempFolders.shared.track(base)
    // Resolve /var -> /private/var so "redirected path" checks see real paths.
    return URL(fileURLWithPath: realpath(base.path, nil).map { p in defer { free(p) }; return String(cString: p) }!)
}

func writeScript(_ dir: URL, _ name: String, _ body: String, executable: Bool = false) throws {
    let url = dir.appendingPathComponent(name)
    try ("#!/bin/sh\n" + body + "\n").write(to: url, atomically: true, encoding: .utf8)
    if executable { chmod(url.path, 0o755) }
}

let argvEcho = #"echo "ARGS:$*""#

// MARK: - Tests

final class ScriptRunnerTests: XCTestCase {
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

    func runner(root: RootClient = FakeRootClient(status: .notRegistered), timeout: TimeInterval = 20, grace: TimeInterval = 5) -> ScriptRunner {
        var config = ScriptRunner.Configuration()
        config.homeDirectory = home.path
        config.timeouts = [.pnpm: timeout, .orbstack: timeout, .appleAI: timeout]
        config.killGrace = grace
        config.estimateTimeout = 10
        return ScriptRunner(scriptsDirectory: dir, rootClient: root, configuration: config)
    }

    func testStreamsLinesInOrderAsTheyArrive() async throws {
        try writeScript(dir, "clean_pnpm.sh", """
        echo one
        sleep 1
        echo two
        echo err >&2
        printf 'tail-without-newline'
        """)
        let c = Collector()
        let start = Date()
        let result = await runner().run(.pnpm, settings: Settings()) { c.add($0) }
        let end = Date()
        XCTAssertEqual(result.outcome, .success)
        XCTAssertEqual(c.lines, ["one", "two", "err", "tail-without-newline"])
        let first = try XCTUnwrap(c.timed.first?.0)
        XCTAssertLessThan(first.timeIntervalSince(start), end.timeIntervalSince(start) - 0.7, "first line must arrive before the script ends")
        XCTAssertGreaterThan(result.seconds, 0.9)
        XCTAssertEqual(result.freedBytes, 0)
    }

    func testStderrIsCaptured() async throws {
        try writeScript(dir, "clean_orb.sh", "echo 'to stderr' >&2")
        let c = Collector()
        _ = await runner().run(.orbstack, settings: Settings()) { c.add($0) }
        XCTAssertEqual(c.lines, ["to stderr"])
    }

    func testNonUTF8AndCRLFDoNotCrash() async throws {
        try writeScript(dir, "clean_pnpm.sh", #"printf '\377\376abc\r\n'; printf 'x\n'"#)
        let c = Collector()
        let r = await runner().run(.pnpm, settings: Settings()) { c.add($0) }
        XCTAssertEqual(r.outcome, .success)
        XCTAssertEqual(c.lines.count, 2)
        XCTAssertTrue(c.lines[0].hasSuffix("abc"))
        XCTAssertFalse(c.lines[0].contains("\r"))
        XCTAssertEqual(c.lines[1], "x")
    }

    func testNonZeroExitMapsToFailedWithLastLine() async throws {
        try writeScript(dir, "clean_pnpm.sh", "echo working\necho 'pnpm not found in PATH.' >&2\nexit 3")
        let r = await runner().run(.pnpm, settings: Settings()) { _ in }
        XCTAssertEqual(r.outcome, .failed("exit code 3: pnpm not found in PATH."))
    }

    func testTimeoutKillsProcessGroupEvenWhenTermIsIgnored() async throws {
        let pidFile = dir.appendingPathComponent("child.pid").path
        try writeScript(dir, "clean_pnpm.sh", """
        trap '' TERM
        sleep 60 &
        echo $! > '\(pidFile)'
        echo started
        wait
        """)
        let start = Date()
        let r = await runner(timeout: 1, grace: 1).run(.pnpm, settings: Settings()) { _ in }
        XCTAssertEqual(r.outcome, .failed("timed out"))
        XCTAssertLessThan(Date().timeIntervalSince(start), 8)
        let pid = try XCTUnwrap(Int32(String(contentsOfFile: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertNotEqual(kill(pid, 0), 0, "grandchild sleep must be gone")
    }

    func testMissingScript() async {
        let r = await runner().run(.orbstack, settings: Settings()) { _ in }
        XCTAssertEqual(r.outcome, .failed("script missing"))
    }

    func testStdinIsDevNullSoPromptsNeverBlock() async throws {
        try writeScript(dir, "clean_pnpm.sh", #"read -r reply || echo "eof"; echo "reply=[$reply]""#)
        let c = Collector()
        let r = await runner(timeout: 5).run(.pnpm, settings: Settings()) { c.add($0) }
        XCTAssertEqual(r.outcome, .success)
        XCTAssertEqual(c.lines, ["eof", "reply=[]"])
    }

    func testEnvironmentIsExplicitAndMinimal() async throws {
        try writeScript(dir, "clean_pnpm.sh", #"echo "PATH=$PATH"; echo "HOME=$HOME"; env | cut -d= -f1 | sort | sed 's/^/KEY:/'"#)
        let c = Collector()
        _ = await runner().run(.pnpm, settings: Settings()) { c.add($0) }
        let h = home.path
        XCTAssertTrue(c.lines.contains("PATH=/opt/homebrew/bin:/usr/local/bin:\(h)/.orbstack/bin:\(h)/Library/pnpm:/usr/bin:/bin:/usr/sbin:/sbin"), "\(c.lines)")
        XCTAssertTrue(c.lines.contains("HOME=\(h)"))
        let keys = Set(c.lines.filter { $0.hasPrefix("KEY:") }.map { String($0.dropFirst(4)) })
        let allowed: Set<String> = ["PATH", "HOME", "USER", "LOGNAME", "LANG", "TMPDIR", "PWD", "SHLVL", "_", "OLDPWD"]
        XCTAssertTrue(keys.isSubset(of: allowed), "unexpected env keys: \(keys.subtracting(allowed))")
        XCTAssertTrue(keys.contains("USER") && keys.contains("LANG"))
    }

    func testRunsWithoutExecutableBitViaShebang() async throws {
        try writeScript(dir, "clean_pnpm.sh", "echo ok", executable: false)
        let r = await runner().run(.pnpm, settings: Settings()) { _ in }
        XCTAssertEqual(r.outcome, .success)
    }

    func testFlagsPerCleanerAndOrbMode() async throws {
        for name in ["clean_pnpm.sh", "clean_orb.sh", "clean-appleai.sh"] { try writeScript(dir, name, argvEcho) }
        let r = runner()
        func args(_ cleaner: CleanerID, _ settings: Settings) async -> [String] {
            let c = Collector()
            _ = await r.run(cleaner, settings: settings) { c.add($0) }
            return c.lines.filter { $0.hasPrefix("ARGS:") }
        }
        var s = Settings()
        let pnpm = await args(.pnpm, s)
        XCTAssertEqual(pnpm, ["ARGS:--all --yes"])
        s.orbMode = .fullReset
        let orbFull = await args(.orbstack, s)
        XCTAssertEqual(orbFull, ["ARGS:--yes"])
        s.orbMode = .confirmFirst
        let orbConfirm = await args(.orbstack, s)
        XCTAssertEqual(orbConfirm, ["ARGS:--yes"])
        s.orbMode = .prune
        let orbPrune = await args(.orbstack, s)
        XCTAssertEqual(orbPrune, ["ARGS:--prune --yes"])
        let ai = await args(.appleAI, s)
        XCTAssertEqual(ai, ["ARGS:--force --user-only"])
    }

    func testAppleAIWithDaemonEnabledCallsAssets() async throws {
        try writeScript(dir, "clean-appleai.sh", argvEcho)
        let root = FakeRootClient(status: .enabled)
        let c = Collector()
        let r = await runner(root: root).run(.appleAI, settings: Settings()) { c.add($0) }
        XCTAssertEqual(r.outcome, .success)
        XCTAssertEqual(root.recorded, ["assets dryRun=false"])
        XCTAssertEqual(c.lines.first, "ARGS:--force --user-only")
        XCTAssertTrue(c.lines.contains("assets line 1") && c.lines.contains("assets line 2"))
    }

    func testAppleAIWithoutDaemonSkipsBundlesButSucceeds() async throws {
        try writeScript(dir, "clean-appleai.sh", argvEcho)
        for status in [RootDaemonStatus.notRegistered, .requiresApproval] {
            let root = FakeRootClient(status: status)
            let c = Collector()
            let r = await runner(root: root).run(.appleAI, settings: Settings()) { c.add($0) }
            XCTAssertEqual(r.outcome, .success)
            XCTAssertTrue(root.recorded.isEmpty)
            XCTAssertTrue(c.lines.contains { $0.contains("skipped") && $0.contains("root daemon is not enabled") }, "\(c.lines)")
        }
    }

    func testAppleAIModelBundlesOffDoesNotCallDaemon() async throws {
        try writeScript(dir, "clean-appleai.sh", argvEcho)
        let root = FakeRootClient(status: .enabled)
        var s = Settings()
        s.appleAIIncludeModelBundles = false
        let r = await runner(root: root).run(.appleAI, settings: s) { _ in }
        XCTAssertEqual(r.outcome, .success)
        XCTAssertTrue(root.recorded.isEmpty)
    }

    func testAppleAIDaemonFailureAndUnreachable() async throws {
        try writeScript(dir, "clean-appleai.sh", argvEcho)
        let root = FakeRootClient(status: .enabled)
        root.assetsReply = .success(RootReply(exitCode: 1, output: "Cleanup incomplete.", bytes: 0))
        let r1 = await runner(root: root).run(.appleAI, settings: Settings()) { _ in }
        XCTAssertEqual(r1.outcome, .failed("model bundles: exit code 1: Cleanup incomplete."))

        root.assetsReply = .failure(.timedOut)
        let r2 = await runner(root: root).run(.appleAI, settings: Settings()) { _ in }
        XCTAssertEqual(r2.outcome, .failed("timed out"))

        let r3 = await runner(root: FakeRootClient(status: .unreachable)).run(.appleAI, settings: Settings()) { _ in }
        XCTAssertEqual(r3.outcome, .failed("root daemon unreachable"))
    }

    func testPowerlogSkippedWithoutDaemon() async {
        for status in [RootDaemonStatus.notRegistered, .requiresApproval] {
            let root = FakeRootClient(status: status)
            let r = await runner(root: root).run(.powerlog, settings: Settings()) { _ in }
            XCTAssertEqual(r.outcome, .skipped("root daemon not enabled"))
            XCTAssertTrue(root.recorded.isEmpty)
        }
    }

    func testPowerlogThroughDaemon() async {
        let root = FakeRootClient(status: .enabled)
        let c = Collector()
        let r = await runner(root: root).run(.powerlog, settings: Settings()) { c.add($0) }
        XCTAssertEqual(r.outcome, .success)
        XCTAssertEqual(root.recorded, ["powerlog dryRun=false force=false"])
        XCTAssertEqual(c.lines, ["powerlog ok"])
    }

    func testRefusesToRunAsRoot() async throws {
        try writeScript(dir, "clean_pnpm.sh", "echo should-not-run")
        let r = runner()
        r.isRunningAsRoot = { true }
        let c = Collector()
        let result = await r.run(.pnpm, settings: Settings()) { c.add($0) }
        XCTAssertEqual(result.outcome, .failed("refusing to run as root"))
        XCTAssertTrue(c.lines.isEmpty)
    }

    func testEstimatesThroughDaemon() async {
        let enabled = FakeRootClient(status: .enabled)
        let p = await runner(root: enabled).estimate(.powerlog, settings: Settings())
        XCTAssertEqual(p, 123)
        XCTAssertEqual(enabled.recorded, ["powerlog dryRun=true force=false"])
        let none = await runner(root: FakeRootClient(status: .notRegistered)).estimate(.powerlog, settings: Settings())
        XCTAssertNil(none)
    }

    func testOrbStackEstimateMeasuresDataDirsAndLog() async throws {
        let data = home.appendingPathComponent("Library/Group Containers/HUAQ24HBR6.dev.orbstack/data")
        let log = home.appendingPathComponent(".orbstack/log")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: log, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 512 * 1024).write(to: data.appendingPathComponent("data.img"))
        try Data(repeating: 1, count: 256 * 1024).write(to: log.appendingPathComponent("vmgr.log"))
        // A decoy that must not be measured.
        let decoy = home.appendingPathComponent("OrbStack")
        try FileManager.default.createDirectory(at: decoy, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 4 * 1024 * 1024).write(to: decoy.appendingPathComponent("big"))

        let maybe = await runner().estimate(.orbstack, settings: Settings())
        let est = try XCTUnwrap(maybe)
        XCTAssertGreaterThanOrEqual(est, 768 * 1024)
        XCTAssertLessThan(est, 2 * 1024 * 1024)
    }

    func testAppleAIUserPathsMatchScriptGlobs() throws {
        let fm = FileManager.default
        let lib = home.appendingPathComponent("Library")
        func mk(_ rel: String, file: Bool = false) throws {
            let u = lib.appendingPathComponent(rel)
            if file {
                try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(repeating: 7, count: 8192).write(to: u)
            } else {
                try fm.createDirectory(at: u, withIntermediateDirectories: true)
                try Data(repeating: 7, count: 8192).write(to: u.appendingPathComponent("f"))
            }
        }
        try mk("Biome/streams/Siri.Thing")
        try mk("Biome/streams/restricted/GenerativeModels.X")
        try mk("Biome/streams/SiriNoDot")                       // no: needs "Siri." prefix
        try mk("Caches/com.apple.siri")
        try mk("Caches/com.apple.Siri.foo")
        try mk("Caches/com.apple.siriX")                         // no
        try mk("Logs/com.apple.assistantd")
        try mk("Logs/DiagnosticReports/assistantd-2026-01-01.ips", file: true)
        try mk("Logs/DiagnosticReports/assistantd-2026-01-01.txt", file: true)   // no
        try mk("Caches/com.apple.Safari")                        // no
        let outside = home.appendingPathComponent("outside")
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: lib.appendingPathComponent("Caches/com.apple.sirittsd").path, withDestinationPath: outside.path)

        let r = AppleAIUserPaths.collect(home: home.path)
        let sel = Set(r.selected.map { String($0.dropFirst(lib.path.count + 1)) })
        XCTAssertEqual(sel, [
            "Biome/streams/Siri.Thing", "Biome/streams/restricted/GenerativeModels.X",
            "Caches/com.apple.siri", "Caches/com.apple.Siri.foo", "Logs/com.apple.assistantd",
            "Logs/DiagnosticReports/assistantd-2026-01-01.ips",
        ])
        XCTAssertEqual(r.skipped, [lib.appendingPathComponent("Caches/com.apple.sirittsd").path])
    }

    func testAppleAIEstimateSumsUserAndDaemon() async throws {
        let cache = home.appendingPathComponent("Library/Caches/com.apple.siri")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 100 * 1024).write(to: cache.appendingPathComponent("blob"))
        let root = FakeRootClient(status: .enabled)
        let maybe = await runner(root: root).estimate(.appleAI, settings: Settings())
        let est = try XCTUnwrap(maybe)
        XCTAssertGreaterThanOrEqual(est, 100 * 1024 + 456)
        XCTAssertEqual(root.recorded, ["assets dryRun=true"])

        let maybeUser = await runner(root: FakeRootClient(status: .notRegistered)).estimate(.appleAI, settings: Settings())
        let userOnly = try XCTUnwrap(maybeUser)
        XCTAssertEqual(userOnly, est - 456)
    }

    func testResumeOnceGuardsDoubleResume() {
        var count = 0
        let once = ResumeOnce<Int> { _ in count += 1 }
        once.resume(1); once.resume(2); once.resume(3)
        XCTAssertEqual(count, 1)
    }
}

// MARK: - Embedded scripts (syntax only; never executed here)

final class EmbeddedScriptTests: XCTestCase {
    static var embeddedDir: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Scripts/embedded")
    }

    func testScriptsParse() async throws {
        for (name, shell) in [("clean_pnpm.sh", "/bin/bash"), ("clean_orb.sh", "/bin/bash"),
                              ("clean-appleai.sh", "/bin/zsh"), ("clean-powerlog.sh", "/bin/zsh")] {
            let path = Self.embeddedDir.appendingPathComponent(name).path
            XCTAssertTrue(FileManager.default.fileExists(atPath: path), name)
            let spec = ChildProcess.Spec(executable: shell, arguments: ["-n", path], environment: ["PATH": "/usr/bin:/bin"], timeout: 10)
            let (exit, lines) = await ChildProcess.capture(spec)
            XCTAssertEqual(exit, .exited(0), "\(name): \(lines)")
        }
    }

    func testOrbScriptAdvertisesPrune() throws {
        let text = try String(contentsOf: Self.embeddedDir.appendingPathComponent("clean_orb.sh"), encoding: .utf8)
        XCTAssertTrue(text.contains("-p|--prune)   PRUNE=1 ;;"))
        // Always at OrbStack's own engine, never the current docker context (0.9).
        XCTAssertTrue(text.contains(#"run "$DOCKER" --host "unix://$ORB_SOCKET" system prune -af"#))
        XCTAssertTrue(text.contains(#"run "$DOCKER" --host "unix://$ORB_SOCKET" builder prune -af"#))
        XCTAssertFalse(text.contains(#"run "$DOCKER" system"#))
        XCTAssertFalse(text.contains("volume prune"))
    }
}
