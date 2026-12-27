@testable import CleanRunner
import Darwin
import XCTest

/// Runs the built CleanMyMiniDaemon binary with `--self-test <fixture>` (as the
/// current, non-root user) and checks what its path rules select. Nothing is deleted.
final class DaemonSelfTests: XCTestCase {
    var fixture: URL!
    let fm = FileManager.default

    override func setUpWithError() throws { fixture = try makeTempDir() }
    override func tearDownWithError() throws { try? fm.removeItem(at: fixture) }

    var daemonBinary: String? {
        if let p = ProcessInfo.processInfo.environment["CLEANMYMINI_DAEMON_BINARY"] { return p }
        // .build-xxx/debug/CleanRunnerPackageTests.xctest -> .build-xxx/debug/CleanMyMiniDaemon
        var dir = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
        for _ in 0..<3 {
            let candidate = dir.appendingPathComponent("CleanMyMiniDaemon").path
            if fm.isExecutableFile(atPath: candidate) { return candidate }
            dir = dir.deletingLastPathComponent()
        }
        return nil
    }

    func selfTest(_ root: String) async throws -> (ChildExit, [String]) {
        guard let bin = daemonBinary else {
            XCTFail("CleanMyMiniDaemon binary not found; run `swift build --product CleanMyMiniDaemon` first")
            return (.launchFailed("missing"), [])
        }
        return await ChildProcess.capture(.init(executable: bin, arguments: ["--self-test", root],
                                                environment: ["PATH": "/usr/bin:/bin"], timeout: 30))
    }

    func dir(_ rel: String, bytes: Int = 0) throws {
        let u = fixture.appendingPathComponent(rel)
        try fm.createDirectory(at: u, withIntermediateDirectories: true)
        if bytes > 0 { try Data(repeating: 9, count: bytes).write(to: u.appendingPathComponent("payload")) }
    }
    func file(_ rel: String, bytes: Int) throws {
        let u = fixture.appendingPathComponent(rel)
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 9, count: bytes).write(to: u)
    }
    func link(_ rel: String, to target: String) throws {
        let u = fixture.appendingPathComponent(rel)
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: u.path, withDestinationPath: target)
    }

    func testAssetSelectionAndSymlinkTraps() async throws {
        let A = "AssetsV2/"
        try dir(A + "com_apple_MobileAsset_UAF_Siri_TTS/a.asset", bytes: 64 * 1024)
        try dir(A + "com_apple_MobileAsset_UAF_Siri_TTS/purpose_auto/b.asset", bytes: 64 * 1024)
        try dir(A + "com_apple_MobileAsset_UAF_Siri_TTS/notasset", bytes: 1024)
        try dir(A + "com_apple_MobileAsset_UAF_Siri_TTS/deep/x/c.asset", bytes: 1024)            // too deep
        try file(A + "com_apple_MobileAsset_UAF_Siri_TTS/file.asset", bytes: 1024)                 // not a directory
        try dir(A + "com_apple_MobileAsset_UAF_FM_CodeLM/d.asset", bytes: 1024)
        try dir(A + "com_apple_MobileAsset_UAF_IF_PlannerX/i.asset", bytes: 1024)
        try dir(A + "com_apple_MobileAsset_UAF_Photos_MagicCleanup/e.asset", bytes: 1024)
        try dir(A + "com_apple_MobileAsset_UAF_Photos_MagicCleanupX/f.asset", bytes: 1024)        // exact name only
        try dir(A + "com_apple_MobileAsset_UAF_DeviceCheck/g.asset", bytes: 1024)                 // not in list
        try dir(A + "com_apple_MobileAsset_MacinTalkVoiceAssets/h.asset", bytes: 1024)            // not UAF

        // Symlink traps pointing outside the root.
        try dir("outside/victim", bytes: 1024)
        try dir("outside/group/x.asset", bytes: 1024)
        try dir("outside/purpose/y.asset", bytes: 1024)
        let out = fixture.appendingPathComponent("outside").path
        try link(A + "com_apple_MobileAsset_UAF_Siri_Link/evil.asset", to: out + "/victim")      // symlinked item
        try link(A + "com_apple_MobileAsset_UAF_FM_Linked", to: out + "/group")                  // symlinked group dir
        try link(A + "com_apple_MobileAsset_UAF_Siri_TTS/purpose_link", to: out + "/purpose")    // symlinked purpose dir

        let (exit, lines) = try await selfTest(fixture.path)
        XCTAssertEqual(exit, .exited(0), "\(lines)")
        let root = fixture.path + "/AssetsV2/"
        let selected = lines.filter { $0.hasPrefix("SELECT ") }.map { String($0.dropFirst(7)) }
        let skipped = Set(lines.filter { $0.hasPrefix("SKIP ") }.map { String($0.dropFirst(5)) })

        XCTAssertEqual(selected, [
            root + "com_apple_MobileAsset_UAF_FM_CodeLM/d.asset",
            root + "com_apple_MobileAsset_UAF_IF_PlannerX/i.asset",
            root + "com_apple_MobileAsset_UAF_Photos_MagicCleanup/e.asset",
            root + "com_apple_MobileAsset_UAF_Siri_TTS/a.asset",
            root + "com_apple_MobileAsset_UAF_Siri_TTS/purpose_auto/b.asset",
        ])
        XCTAssertEqual(skipped, [
            root + "com_apple_MobileAsset_UAF_FM_Linked/x.asset",
            root + "com_apple_MobileAsset_UAF_Siri_Link/evil.asset",
            root + "com_apple_MobileAsset_UAF_Siri_TTS/purpose_link/y.asset",
        ])
        XCTAssertTrue(lines.contains("ASSETS_EXIT 1"), "skips make the run report failure, like the script")
        let bytes = lines.first { $0.hasPrefix("ASSETS_BYTES ") }.flatMap { Int64($0.dropFirst(13)) } ?? 0
        XCTAssertGreaterThanOrEqual(bytes, 128 * 1024 + 3 * 1024)
        XCTAssertLessThan(bytes, 1024 * 1024)

        // Nothing deleted anywhere.
        for rel in ["outside/victim/payload", "AssetsV2/com_apple_MobileAsset_UAF_Siri_TTS/a.asset/payload"] {
            XCTAssertTrue(fm.fileExists(atPath: fixture.appendingPathComponent(rel).path), rel)
        }
        XCTAssertTrue(lines.contains("POWERLOG missing"))
    }

    func testCleanTreeExitsZero() async throws {
        try dir("AssetsV2/com_apple_MobileAsset_UAF_Siri_TTS/a.asset", bytes: 1024)
        let (exit, lines) = try await selfTest(fixture.path)
        XCTAssertEqual(exit, .exited(0))
        XCTAssertTrue(lines.contains("ASSETS_EXIT 0"), "\(lines)")
    }

    func testPowerlogRegularFileThreshold() async throws {
        try file("powerlog/CurrentBackgroundProcessingDB.BGSQL", bytes: 4096)
        try file("powerlog/CurrentBackgroundProcessingDB.BGSQL-wal", bytes: 1000)
        let (_, lines) = try await selfTest(fixture.path)
        XCTAssertTrue(lines.contains("POWERLOG regular 4096"), "\(lines)")
        XCTAssertTrue(lines.contains("POWERLOG_WOULD_REMOVE 0"), "under 1 GB: nothing without force")
        XCTAssertTrue(lines.contains("POWERLOG_WOULD_REMOVE_FORCE 5096"))
    }

    func testPowerlogOverThresholdUsingSparseFile() async throws {
        let path = fixture.appendingPathComponent("powerlog/CurrentBackgroundProcessingDB.BGSQL")
        try fm.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        XCTAssertTrue(fm.createFile(atPath: path.path, contents: nil))
        XCTAssertEqual(truncate(path.path, 1 << 30), 0)   // sparse: 1 GiB apparent, ~0 on disk
        let (_, lines) = try await selfTest(fixture.path)
        XCTAssertTrue(lines.contains("POWERLOG_WOULD_REMOVE \(1 << 30)"), "\(lines)")
    }

    func testPowerlogSymlinkIsRefused() async throws {
        try file("elsewhere/target", bytes: 10)
        try link("powerlog/CurrentBackgroundProcessingDB.BGSQL", to: fixture.appendingPathComponent("elsewhere/target").path)
        let (_, lines) = try await selfTest(fixture.path)
        XCTAssertTrue(lines.contains("POWERLOG symlink"), "\(lines)")
    }

    func testAccessCheckMissingDirectoriesCountAsReadable() async throws {
        let (_, lines) = try await selfTest(fixture.path)
        XCTAssertTrue(lines.contains("ACCESS powerlog=true assets=true"), "\(lines)")
        XCTAssertFalse(lines.contains { $0.hasPrefix("ACCESS_DETAIL") })
    }

    func testAccessCheckReportsUnlistableDirectory() async throws {
        try dir("powerlog")
        try dir("AssetsV2/com_apple_MobileAsset_UAF_Siri_TTS")
        let locked = fixture.appendingPathComponent("AssetsV2").path
        XCTAssertEqual(chmod(locked, 0), 0)
        defer { chmod(locked, 0o755) }
        let (_, lines) = try await selfTest(fixture.path)
        XCTAssertTrue(lines.contains("ACCESS powerlog=true assets=false"), "\(lines)")
        XCTAssertTrue(lines.contains { $0.hasPrefix("ACCESS_DETAIL Cannot list \(locked):") }, "\(lines)")
    }

    func testSelfTestRefusesSystemPathsAndMissingDirs() async throws {
        let (e1, l1) = try await selfTest("/System/Library")
        XCTAssertEqual(e1, .exited(2), "\(l1)")
        let (e2, _) = try await selfTest(fixture.path + "/does-not-exist")
        XCTAssertEqual(e2, .exited(2))
    }
}
