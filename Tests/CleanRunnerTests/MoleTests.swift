import CleanCore
@testable import CleanRunner
import Darwin
import XCTest

// Nothing here runs the real `mo` except `testRealEstimateDryRunOnly`, which runs only
// `mo clean --dry-run` and only when CLEANMYMINI_REAL_MOLE_ESTIMATE=1.

final class MoleOutputTests: XCTestCase {
    func testSummaryLines() {
        let dry = MoleOutput.summary(in: ["x", "Potential space: 783.1MB · 160 items", "Detailed file list: /x"])
        XCTAssertEqual(dry, .init(kind: .potential, bytes: 783_100_000, lowerBound: false, items: 160, sizeText: "783.1MB"))
        let plus = MoleOutput.summary(in: ["Potential space: 3.27GB+ · 1 item"])
        XCTAssertEqual(plus?.bytes, 3_270_000_000)
        XCTAssertEqual(plus?.lowerBound, true)
        XCTAssertEqual(plus?.items, 1)
        let removed = MoleOutput.summary(in: ["Removed: 20.76GB · 381 items", "Free space: 73.10GB (+20.90GB)"])
        XCTAssertEqual(removed, .init(kind: .removed, bytes: 20_760_000_000, lowerBound: false, items: 381, sizeText: "20.76GB"))
        let partial = MoleOutput.summary(in: ["Removed: Partially measured · 12 items"])
        XCTAssertEqual(partial?.kind, .removed)
        XCTAssertNil(partial?.bytes)
        XCTAssertEqual(partial?.items, 12)
        XCTAssertEqual(MoleOutput.summary(in: ["Removed: 512B"])?.bytes, 512)
        XCTAssertEqual(MoleOutput.summary(in: ["Potential space: 0.00GB"])?.bytes, 0)
        // Coloured output from a terminal still parses.
        XCTAssertEqual(MoleOutput.summary(in: ["Removed: \u{1B}[0;31m1.5GB\u{1B}[0m · 3 items"])?.bytes, 1_500_000_000)
        XCTAssertNil(MoleOutput.summary(in: ["  ○ Removed: something else", "Potential space: lots"]))
        XCTAssertNil(MoleOutput.summary(in: []))
    }

    func testAlreadyClean() {
        XCTAssertTrue(MoleOutput.saysAlreadyClean(["No significant reclaimable space detected, system already clean."]))
        XCTAssertTrue(MoleOutput.saysAlreadyClean(["System was already clean; no additional space freed."]))
        XCTAssertTrue(MoleOutput.saysAlreadyClean(["No additional space freed."]))
        XCTAssertFalse(MoleOutput.saysAlreadyClean(["Removed: 1GB"]))
    }

    func testCleaningLines() {
        XCTAssertEqual(MoleOutput.clean("\u{1B}[0;32m✓\u{1B}[0m Done"), "✓ Done")
        XCTAssertEqual(MoleOutput.clean("\u{1B}]7501;working\u{07}Scanning"), "Scanning")
        XCTAssertEqual(MoleOutput.clean("Measuring 10%\rMeasuring 90%\r"), "Measuring 90%")
        XCTAssertEqual(MoleOutput.clean("  ○ npm cache · would clean   "), "  ○ npm cache · would clean")
        XCTAssertTrue(MoleOutput.isRuler(String(repeating: "=", count: 70)))
        XCTAssertFalse(MoleOutput.isRuler("==> step"))
        XCTAssertEqual(MoleOutput.version(from: ["", "Mole version 1.78.0", "macOS: 27.0"]), "1.78.0")
        XCTAssertNil(MoleOutput.version(from: ["mole"]))
        XCTAssertEqual(MoleOutput.lastMeaningfulLine(["Cannot read your whitelist", String(repeating: "=", count: 70), "  "]),
                       "Cannot read your whitelist")
    }

    func testUnitsAreDecimal() {
        XCTAssertEqual(MoleOutput.bytes("1", unit: "KB"), 1_000)
        XCTAssertEqual(MoleOutput.bytes("1.5", unit: "MB"), 1_500_000)
        XCTAssertEqual(MoleOutput.bytes("2", unit: "TB"), 2_000_000_000_000)
        XCTAssertNil(MoleOutput.bytes("1", unit: "PB"))
    }

    func testOperationsLog() {
        let log = """
        # ========== clean-dry-run run=20261227151950-26308-3353-28700 session ended at 2026-12-27 15:20:01, 160 items, 783.1MB ==========
        [2026-12-27 15:30:00] clean REMOVED /x
        # ========== clean run=20261227153000-4242-1-2 session ended at 2026-12-27 15:33:00, 381 items, 20.76GB ==========
        # ========== clean session ended at 2026-12-27 15:40:00, 3 items, 1MB ==========
        """
        XCTAssertEqual(MoleOutput.sessionEnd(inOperationsLog: log, pid: 4242, dryRun: false)?.bytes, 20_760_000_000)
        XCTAssertEqual(MoleOutput.sessionEnd(inOperationsLog: log, pid: 4242, dryRun: false)?.items, 381)
        XCTAssertNil(MoleOutput.sessionEnd(inOperationsLog: log, pid: 26308, dryRun: false))     // that one was a dry run
        XCTAssertEqual(MoleOutput.sessionEnd(inOperationsLog: log, pid: 26308, dryRun: true)?.bytes, 783_100_000)
        XCTAssertNil(MoleOutput.sessionEnd(inOperationsLog: log, pid: 1, dryRun: false))
    }

    func testReportLine() {
        XCTAssertEqual(MoleOutput.reportLine(.init(kind: .removed, bytes: 1, lowerBound: false, items: 381, sizeText: "20.76GB")),
                       "Mole reports 20.76GB removed (381 items).")
        XCTAssertEqual(MoleOutput.reportLine(.init(kind: .removed, bytes: 1, lowerBound: false, items: 1, sizeText: "1KB")),
                       "Mole reports 1KB removed (1 item).")
        XCTAssertEqual(MoleOutput.reportLine(.init(kind: .removed, bytes: nil, lowerBound: true, items: nil, sizeText: "Partially measured")),
                       "Mole reports the removed size as partially measured.")
    }

    func testLocator() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertEqual(MoleLocator.defaultCandidates(home: "/Users/me"),
                       ["/opt/homebrew/bin/mo", "/usr/local/bin/mo", "/Users/me/.local/bin/mo",
                        "/opt/homebrew/bin/mole", "/usr/local/bin/mole", "/Users/me/.local/bin/mole"])
        try writeScript(dir, "mole", "exit 0", executable: true)
        try writeScript(dir, "plain", "exit 0", executable: false)
        let mole = dir.appendingPathComponent("mole").path
        XCTAssertEqual(MoleLocator.locate([dir.appendingPathComponent("mo").path, dir.appendingPathComponent("plain").path, mole]), mole)
        XCTAssertNil(MoleLocator.locate([dir.path]))           // a folder is not an executable
    }
}

final class MoleTrashGuardTests: XCTestCase {
    var home: URL!
    var guardian: MoleTrashGuard!
    var whitelist: String { guardian.whitelistPath }

    override func setUpWithError() throws {
        home = try makeTempDir()
        guardian = MoleTrashGuard(home: home.path, moleBaseScript: nil)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    func read() -> String? { try? String(contentsOfFile: whitelist, encoding: .utf8) }

    func testNoFileCreatesOneWithMoleDefaultsAndDeletesItAfterwards() throws {
        XCTAssertFalse(guardian.isProtected())
        let change = try guardian.protect()
        guard case .created(_, _, let dir) = change else { return XCTFail("\(change)") }
        XCTAssertEqual(dir, home.appendingPathComponent(".config/mole").path)
        XCTAssertTrue(guardian.isProtected())
        let text = try XCTUnwrap(read())
        XCTAssertTrue(text.contains("# mole_whitelist_format=2\n"))
        // Mole's optional defaults are repeated, so a terminal run during the app's run behaves the same.
        for entry in MoleTrashGuard.builtInDefaults(home: home.path) { XCTAssertTrue(text.contains("\n\(entry)\n"), entry) }
        XCTAssertTrue(text.hasSuffix("\(MoleTrashGuard.entryComment)\n\(home.path)/.Trash\n"))

        guardian.restore(change)
        XCTAssertFalse(FileManager.default.fileExists(atPath: whitelist))
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".config/mole").path))
    }

    func testExistingFolderIsKept() throws {
        let dir = home.appendingPathComponent(".config/mole")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "x".write(to: dir.appendingPathComponent("clean-list.txt"), atomically: true, encoding: .utf8)
        let change = try guardian.protect()
        guardian.restore(change)
        XCTAssertFalse(FileManager.default.fileExists(atPath: whitelist))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("clean-list.txt").path))
    }

    func testUserFileGetsTwoLinesAndExactlyItsBytesBack() throws {
        try FileManager.default.createDirectory(atPath: (whitelist as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let original = "# my list\n~/Projects/keep\n/Users/someone/Library/Caches/thing*"      // no final newline
        try original.write(toFile: whitelist, atomically: true, encoding: .utf8)
        chmod(whitelist, 0o600)
        let change = try guardian.protect()
        guard case .appended = change else { return XCTFail("\(change)") }
        XCTAssertEqual(read(), original + "\n" + MoleTrashGuard.entryComment + "\n" + home.path + "/.Trash\n")
        XCTAssertTrue(guardian.isProtected())
        guardian.restore(change)
        XCTAssertEqual(read(), original)
        let mode = (try FileManager.default.attributesOfItem(atPath: whitelist)[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(mode, 0o600)
    }

    func testUserWhoAlreadyProtectsTheTrashIsLeftAlone() throws {
        try FileManager.default.createDirectory(atPath: (whitelist as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        for form in ["~/.Trash", "$HOME/.Trash/", "\(home.path)/.Trash", "  ${HOME}/.Trash  "] {
            let text = "# mine\n\(form)\n"
            try text.write(toFile: whitelist, atomically: true, encoding: .utf8)
            XCTAssertTrue(guardian.isProtected(), form)
            XCTAssertEqual(try guardian.protect(), .none, form)
            XCTAssertEqual(read(), text)
        }
        try "# ~/.Trash\n~/.Trash2\n".write(toFile: whitelist, atomically: true, encoding: .utf8)
        XCTAssertFalse(guardian.isProtected())
    }

    func testFileEditedDuringTheRunLosesOnlyTheAppsLines() throws {
        try FileManager.default.createDirectory(atPath: (whitelist as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try "~/a\n".write(toFile: whitelist, atomically: true, encoding: .utf8)
        let change = try guardian.protect()
        let edited = try XCTUnwrap(read()) + "~/b\n"
        try edited.write(toFile: whitelist, atomically: true, encoding: .utf8)
        guardian.restore(change)
        XCTAssertEqual(read(), "~/a\n~/b\n")
    }

    func testSymlinkedWhitelistIsWrittenThroughAndStaysALink() throws {
        let real = home.appendingPathComponent("dotfiles/mole-whitelist")
        try FileManager.default.createDirectory(at: real.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "~/keep\n".write(to: real, atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(atPath: (whitelist as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: whitelist, withDestinationPath: real.path)
        let change = try guardian.protect()
        XCTAssertTrue(guardian.isProtected())
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: whitelist))
        guardian.restore(change)
        XCTAssertEqual(try String(contentsOf: real, encoding: .utf8), "~/keep\n")
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: whitelist))
    }

    func testUnreadableOrFolderWhitelistFails() throws {
        try FileManager.default.createDirectory(atPath: whitelist, withIntermediateDirectories: true)
        XCTAssertThrowsError(try guardian.protect())
        try FileManager.default.removeItem(atPath: whitelist)
        try "~/a\n".write(toFile: whitelist, atomically: true, encoding: .utf8)
        chmod(whitelist, 0)
        defer { chmod(whitelist, 0o644) }
        XCTAssertThrowsError(try guardian.protect())
    }

    func testLeftoversAreRemovedButNothingElse() throws {
        try FileManager.default.createDirectory(atPath: (whitelist as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let text = "~/a\n\(MoleTrashGuard.entryComment)\n\(home.path)/.Trash\n~/b\n"
        try text.write(toFile: whitelist, atomically: true, encoding: .utf8)
        guardian.removeLeftovers()
        XCTAssertEqual(read(), "~/a\n~/b\n")
        // A whole file the app created and never deleted (it quit mid-run) is deleted.
        try FileManager.default.removeItem(atPath: whitelist)
        _ = try guardian.protect()
        guardian.removeLeftovers()
        XCTAssertFalse(FileManager.default.fileExists(atPath: whitelist))
        // A user file without the app's lines is not rewritten.
        try "~/c\n".write(toFile: whitelist, atomically: true, encoding: .utf8)
        let before = try FileManager.default.attributesOfItem(atPath: whitelist)[.modificationDate] as? Date
        guardian.removeLeftovers()
        XCTAssertEqual(read(), "~/c\n")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: whitelist)[.modificationDate] as? Date, before)
    }

    func testDefaultsAreReadFromMolesSource() {
        let script = """
        readonly X=1
        declare -a DEFAULT_WHITELIST_PATTERNS=(
            # comment
            "$HOME/Library/Caches/ms-playwright"
            "$HOME/.gradle/caches/*"
            "$FINDER_METADATA_SENTINEL"
            "$DS_STORE_SENTINEL"
        )
        """
        XCTAssertEqual(MoleTrashGuard.parseDefaults(script, home: "/H"),
                       ["/H/Library/Caches/ms-playwright", "/H/.gradle/caches/*", "FINDER_METADATA", "DS_STORE"])
        XCTAssertNil(MoleTrashGuard.parseDefaults("declare -a DEFAULT_WHITELIST_PATTERNS=(\n  \"$(whoami)\"\n)", home: "/H"))
        XCTAssertNil(MoleTrashGuard.parseDefaults("nothing here", home: "/H"))
    }

    /// The built-in list matches the installed Mole when it is 1.78.0 (skipped otherwise).
    func testBuiltInDefaultsMatchInstalledMole() throws {
        let base = "/opt/homebrew/Cellar/mole/1.78.0/libexec/lib/core/base.sh"
        guard let text = try? String(contentsOfFile: base, encoding: .utf8) else { throw XCTSkip("Mole 1.78.0 not installed") }
        XCTAssertEqual(MoleTrashGuard.parseDefaults(text, home: "/H"), MoleTrashGuard.builtInDefaults(home: "/H"))
        XCTAssertEqual(MoleLocator.baseScript(forExecutable: "/opt/homebrew/bin/mo").map { ($0 as NSString).standardizingPath },
                       ("/opt/homebrew/Cellar/mole/1.78.0/libexec/lib/core/base.sh" as NSString).standardizingPath)
    }
}

/// The real-run path against a fake `mo` written here. It prints canned Mole output, its
/// arguments and environment, and whether the Trash was in the whitelist when it started.
final class MoleRunnerTests: XCTestCase {
    var dir: URL!
    var home: URL!
    var fake: String { dir.appendingPathComponent("mo").path }
    var ranMarker: String { dir.appendingPathComponent("ran").path }

    override func setUpWithError() throws {
        dir = try makeTempDir()
        home = try makeTempDir()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.removeItem(at: home)
    }

    func runner(timeout: TimeInterval = 20, candidates: [String]? = nil) -> ScriptRunner {
        var config = ScriptRunner.Configuration()
        config.homeDirectory = home.path
        config.timeouts[.mole] = timeout
        config.killGrace = 1
        config.moleEstimateTimeout = 10
        config.moleCandidates = candidates ?? [dir.appendingPathComponent("missing").path, fake]
        return ScriptRunner(scriptsDirectory: dir, rootClient: FakeRootClient(status: .notRegistered), configuration: config)
    }

    /// `body` runs after the common preamble; `$WL` is the whitelist path.
    func writeFakeMole(_ body: String) throws {
        let script = """
        if [ "$1" = "--version" ]; then echo "Mole version 9.9.9"; echo "macOS: 27.0"; exit 0; fi
        touch '\(ranMarker)'
        echo "ARGS:$*"
        echo "ENV:NO_COLOR=$NO_COLOR TERM=$TERM"
        echo "PATH:$PATH"
        echo "CWD:$(pwd -P)"
        WL="$HOME/.config/mole/whitelist"
        if grep -qx "$HOME/.Trash" "$WL" 2>/dev/null; then echo "TRASH-PROTECTED"; else echo "TRASH-UNPROTECTED"; fi
        \(body)
        """
        try writeScript(dir, "mo", script, executable: true)
    }

    let settings = Settings()

    func testAvailability() async throws {
        let r = runner(candidates: [dir.appendingPathComponent("nope").path])
        let unavailable = await r.availability(.mole)
        XCTAssertEqual(unavailable, "Mole is not installed")
        let other = await r.availability(.pnpm)
        XCTAssertNil(other)
        try writeFakeMole("exit 0")
        let available = await runner().availability(.mole)
        XCTAssertNil(available)
        let description = await runner().moleDescription()
        XCTAssertEqual(description, "Mole 9.9.9 · \(fake)")
    }

    func testNotInstalledRunFailsWithoutStarting() async {
        let r = runner(candidates: [dir.appendingPathComponent("nope").path])
        let result = await r.run(.mole, settings: settings) { _ in }
        XCTAssertEqual(result.outcome, .failed("Mole is not installed"))
    }

    func testSuccessfulRunParsesRemovedAndKeepsTheTrashProtected() async throws {
        try writeFakeMole("""
        printf '\\033[0;32m✓\\033[0m Cleaned\\n'
        echo ""
        echo ""
        echo "======================================================================"
        echo "Cleanup complete"
        echo "Removed: 20.76GB · 381 items"
        echo "Free space: 73.10GB (+20.90GB)"
        echo "======================================================================"
        exit 0
        """)
        let out = Collector()
        let result = await runner().run(.mole, settings: settings) { out.add($0) }
        XCTAssertEqual(result.outcome, .success)
        XCTAssertEqual(result.toolReportedBytes, 20_760_000_000)
        let lines = out.lines
        // The command line is fixed: exactly `clean`, never `--dry-run`, nothing else.
        XCTAssertTrue(lines.contains("ARGS:clean"), "\(lines)")
        XCTAssertTrue(lines.contains("TRASH-PROTECTED"), "\(lines)")
        XCTAssertTrue(lines.contains("ENV:NO_COLOR=1 TERM=dumb"))
        XCTAssertTrue(lines.contains { $0.hasPrefix("PATH:") && $0.hasSuffix(":\(home.path)/.local/bin") })
        XCTAssertTrue(lines.contains("CWD:\(home.path)"))
        XCTAssertEqual(lines.first, "==> \(fake) clean (Mole 9.9.9)")
        XCTAssertTrue(lines.contains("✓ Cleaned"))                     // escape codes stripped
        XCTAssertFalse(lines.contains { MoleOutput.isRuler($0) })
        XCTAssertFalse(zip(lines, lines.dropFirst()).contains { $0.isEmpty && $1.isEmpty })   // no runs of blank lines
        XCTAssertEqual(lines.last, "Mole reports 20.76GB removed (381 items).")
        // The whitelist the app created for the run is gone again.
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".config/mole/whitelist").path))
    }

    func testArgumentsAreFixed() {
        XCTAssertEqual(ScriptRunner.moleArguments(dryRun: false), ["clean"])
        XCTAssertEqual(ScriptRunner.moleArguments(dryRun: true), ["clean", "--dry-run"])
    }

    func testAlreadyClean() async throws {
        try writeFakeMole("""
        echo "System was already clean; no additional space freed."
        echo "Free space: 73.10GB"
        """)
        let out = Collector()
        let result = await runner().run(.mole, settings: settings) { out.add($0) }
        XCTAssertEqual(result.outcome, .success)
        XCTAssertEqual(result.toolReportedBytes, 0)
        XCTAssertEqual(out.lines.last, "Mole reports nothing to remove: already clean.")
    }

    func testFigureFromTheOperationsLogWhenTheSummaryIsMissing() async throws {
        try writeFakeMole("""
        mkdir -p "$HOME/Library/Logs/mole"
        echo "# ========== clean run=20261227153000-$$-1-2 session ended at 2026-12-27 15:33:00, 7 items, 1.5GB ==========" >> "$HOME/Library/Logs/mole/operations.log"
        echo "# ========== clean run=20261227153000-1-1-2 session ended at 2026-12-27 15:33:00, 9 items, 9GB ==========" >> "$HOME/Library/Logs/mole/operations.log"
        echo "done"
        """)
        let out = Collector()
        let result = await runner().run(.mole, settings: settings) { out.add($0) }
        XCTAssertEqual(result.outcome, .success)
        XCTAssertEqual(result.toolReportedBytes, 1_500_000_000)
        XCTAssertEqual(out.lines.last, "Mole's operations log reports 1.50GB removed (7 items).")
    }

    func testNonZeroExitQuotesMolesLastLine() async throws {
        try writeFakeMole("""
        echo "Cannot read your whitelist: /x" >&2
        echo "======================================================================"
        exit 3
        """)
        let result = await runner().run(.mole, settings: settings) { _ in }
        XCTAssertEqual(result.outcome, .failed("exit code 3: Cannot read your whitelist: /x"))
        XCTAssertNil(result.toolReportedBytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".config/mole/whitelist").path))
    }

    func testTimeoutStopsMoleAndRestoresTheWhitelist() async throws {
        try writeFakeMole("echo started; sleep 30; echo never")
        let start = Date()
        let out = Collector()
        let result = await runner(timeout: 1).run(.mole, settings: settings) { out.add($0) }
        XCTAssertEqual(result.outcome, .failed("Timed out after 1 s"))
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
        XCTAssertFalse(out.lines.contains("never"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".config/mole/whitelist").path))
    }

    func testSigtermExit() async throws {
        try writeFakeMole("exit 143")
        let result = await runner().run(.mole, settings: settings) { _ in }
        XCTAssertEqual(result.outcome, .failed("Mole was stopped (terminated)"))
    }

    func testTrashProtectionFailureMeansMoleIsNotRun() async throws {
        try writeFakeMole("exit 0")
        // A folder where the whitelist file should be: the entry cannot be written.
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".config/mole/whitelist"), withIntermediateDirectories: true)
        let out = Collector()
        let result = await runner().run(.mole, settings: settings) { out.add($0) }
        XCTAssertEqual(result.outcome, .failed("Could not protect the Trash; Mole was not run"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: ranMarker))
        XCTAssertTrue(out.lines.contains { $0.hasPrefix("Could not protect the Trash: ") }, "\(out.lines)")
    }

    func testFailedVerificationJustBeforeTheRunMeansMoleIsNotRun() async throws {
        try writeFakeMole("exit 0")
        let r = runner()
        r.verifyTrashProtection = { _ in false }
        let result = await r.run(.mole, settings: settings) { _ in }
        XCTAssertEqual(result.outcome, .failed("Could not protect the Trash; Mole was not run"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: ranMarker))
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".config/mole/whitelist").path))
    }

    func testSettingOffLetsMoleEmptyTheTrashAndDropsLeftovers() async throws {
        try writeFakeMole("echo \"Removed: 1KB · 1 item\"")
        let wl = home.appendingPathComponent(".config/mole/whitelist")
        try FileManager.default.createDirectory(at: wl.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "~/mine\n\(MoleTrashGuard.entryComment)\n\(home.path)/.Trash\n".write(to: wl, atomically: true, encoding: .utf8)
        var s = settings
        s.moleLeaveTrash = false
        let out = Collector()
        let result = await runner().run(.mole, settings: s) { out.add($0) }
        XCTAssertEqual(result.outcome, .success)
        XCTAssertTrue(out.lines.contains("TRASH-UNPROTECTED"))
        XCTAssertTrue(out.lines.contains("Leave the Trash alone is off in Settings: Mole empties the Trash."))
        XCTAssertEqual(try String(contentsOf: wl, encoding: .utf8), "~/mine\n")
    }

    func testUserWhitelistIsUntouchedByARun() async throws {
        try writeFakeMole("exit 0")
        let wl = home.appendingPathComponent(".config/mole/whitelist")
        try FileManager.default.createDirectory(at: wl.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = "# Mole Whitelist\n# mole_whitelist_format=2\n\n\(home.path)/Library/Caches/keep*\n"
        try original.write(to: wl, atomically: true, encoding: .utf8)
        let out = Collector()
        _ = await runner().run(.mole, settings: settings) { out.add($0) }
        XCTAssertTrue(out.lines.contains("TRASH-PROTECTED"))
        XCTAssertEqual(try String(contentsOf: wl, encoding: .utf8), original)
    }

    func testEstimateUsesDryRunAndTheSameProtection() async throws {
        try writeFakeMole("""
        echo "Dry Run Mode, Preview only, no deletions"
        echo "Potential space: 783.1MB · 160 items"
        """)
        let bytes = await runner().estimate(.mole, settings: settings)
        XCTAssertEqual(bytes, 783_100_000)
        // The fake saw the arguments; check them through a second script that fails unless they are right.
        try writeFakeMole("""
        [ "$*" = "clean --dry-run" ] || exit 9
        [ -n "$(grep -x "$HOME/.Trash" "$WL")" ] || exit 8
        echo "No significant reclaimable space detected, system already clean."
        """)
        let zero = await runner().estimate(.mole, settings: settings)
        XCTAssertEqual(zero, 0)
        try writeFakeMole("echo nothing useful")
        let unknown = await runner().estimate(.mole, settings: settings)
        XCTAssertNil(unknown)
        try writeFakeMole("exit 1")
        let failed = await runner().estimate(.mole, settings: settings)
        XCTAssertNil(failed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".config/mole/whitelist").path))
    }

    func testEstimateAndRunNeverOverlap() async throws {
        try writeFakeMole("""
        if [ -e "$HOME/busy" ]; then echo OVERLAP; fi
        touch "$HOME/busy"; sleep 1; rm -f "$HOME/busy"
        echo "Potential space: 1MB · 1 item"
        echo "Removed: 1MB · 1 item"
        """)
        let r = runner()
        let out = Collector()
        async let estimate = r.estimate(.mole, settings: settings)
        async let run = r.run(.mole, settings: settings) { out.add($0) }
        let (e, result) = await (estimate, run)
        XCTAssertEqual(e, 1_000_000)
        XCTAssertEqual(result.outcome, .success)
        XCTAssertFalse(out.lines.contains("OVERLAP"))
        XCTAssertTrue(out.lines.contains("TRASH-PROTECTED"))
    }

    func testRefusesAsRoot() async throws {
        try writeFakeMole("exit 0")
        let r = runner()
        r.isRunningAsRoot = { true }
        let result = await r.run(.mole, settings: settings) { _ in }
        XCTAssertEqual(result.outcome, .failed("refusing to run as root"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: ranMarker))
    }

    /// Calls the real `ScriptRunner.estimate(.mole, …)` once: `mo clean --dry-run` only.
    /// `CLEANMYMINI_REAL_MOLE_ESTIMATE=1 swift test --filter testRealEstimateDryRunOnly`
    func testRealEstimateDryRunOnly() async throws {
        guard ProcessInfo.processInfo.environment["CLEANMYMINI_REAL_MOLE_ESTIMATE"] == "1" else {
            throw XCTSkip("set CLEANMYMINI_REAL_MOLE_ESTIMATE=1 to run the real Mole dry run")
        }
        let r = ScriptRunner(scriptsDirectory: dir, rootClient: FakeRootClient(status: .notRegistered))
        let exe = try XCTUnwrap(r.moleExecutable(), "Mole not installed")
        let wl = "\(r.home)/.config/mole/whitelist"
        let before = FileManager.default.contents(atPath: wl)
        let start = Date()
        let bytes = await r.estimate(.mole, settings: Settings())
        print("REAL MOLE ESTIMATE: \(exe) -> \(bytes.map(String.init) ?? "nil") bytes in \(String(format: "%.1f", Date().timeIntervalSince(start))) s")
        XCTAssertNotNil(bytes)
        XCTAssertGreaterThanOrEqual(bytes ?? -1, 0)
        XCTAssertEqual(FileManager.default.contents(atPath: wl), before, "the whitelist is back as it was")
    }
}
