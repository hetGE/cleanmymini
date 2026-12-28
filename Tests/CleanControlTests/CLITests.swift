import XCTest
@testable import CleanControl

final class CLITests: XCTestCase {
    func parse(_ s: String, env: [String: String] = [:]) -> Result<CLIInvocation, CLIUsageError> {
        CLI.parse(s.split(separator: " ").map(String.init), environment: env)
    }

    func ok(_ s: String, env: [String: String] = [:], file: StaticString = #filePath, line: UInt = #line) -> CLIInvocation {
        switch parse(s, env: env) {
        case .success(let i): return i
        case .failure(let e): XCTFail("\(s): \(e)", file: file, line: line); return CLIInvocation(action: .help)
        }
    }

    func usage(_ s: String, file: StaticString = #filePath, line: UInt = #line) {
        if case .success(let i) = parse(s) { XCTFail("\(s) parsed as \(i)", file: file, line: line) }
    }

    func testCommands() {
        for c in ControlRequest.Command.allCases {
            XCTAssertEqual(ok(c.rawValue).action, .run(c))
        }
        XCTAssertEqual(ok("").action, .help)
        XCTAssertEqual(ok("help").action, .help)
        XCTAssertEqual(ok("clean --help").action, .help)
        XCTAssertEqual(ok("--version").action, .version)
        XCTAssertEqual(ok("status -V").action, .version)
    }

    func testCleanOptions() {
        let i = ok("clean xcode,pnpm homebrew xcode --wait 600 --json --socket /tmp/s")
        XCTAssertEqual(i.cleaners, ["xcode", "pnpm", "homebrew"])
        XCTAssertEqual(i.busy, .wait)
        XCTAssertEqual(i.waitSeconds, 600)
        XCTAssertTrue(i.json)
        XCTAssertEqual(i.socket, "/tmp/s")
        let r = i.request!
        XCTAssertEqual(r.cmd, .clean)
        XCTAssertEqual(r.cleaners, ["xcode", "pnpm", "homebrew"])
        XCTAssertEqual(r.busy, .wait)
        XCTAssertEqual(r.waitSeconds, 600)
        XCTAssertNil(r.forceOrbStackReset)
        XCTAssertNoThrow(try r.validate())

        let d = ok("clean").request!
        XCTAssertEqual(d.busy, .skip, "skipping busy cleaners is the default")
        XCTAssertNil(d.cleaners)

        let f = ok("--force clean orbstack --force-orbstack-reset").request!
        XCTAssertEqual(f.busy, .force)
        XCTAssertEqual(f.forceOrbStackReset, true)
        XCTAssertEqual(ok("clean --skip-busy").busy, .skip)
    }

    func testUsageErrors() {
        usage("frobnicate")
        usage("clean --bogus")
        usage("clean --wait")
        usage("clean --wait 0")
        usage("clean --wait 3601")
        usage("clean --wait 1.5")
        usage("clean --wait abc")
        usage("clean --force --skip-busy")
        usage("clean --wait 5 --force")
        usage("preview --force")
        usage("status --wait 5")
        usage("free --force-orbstack-reset")
        usage("status xcode")
        usage("clean ../etc")
        usage("clean xcode;rm")
        usage("preview $(id)")
        usage("--socket")
    }

    func testEnvironmentSocketAndFlags() {
        XCTAssertEqual(ok("status", env: ["CLEANMYMINI_SOCKET": "/tmp/x.sock"]).socket, "/tmp/x.sock")
        XCTAssertEqual(ok("status --socket /tmp/y.sock", env: ["CLEANMYMINI_SOCKET": "/tmp/x.sock"]).socket, "/tmp/y.sock")
        let i = ok("preview --dry-run --no-launch -v")
        XCTAssertTrue(i.dryRun)
        XCTAssertTrue(i.noLaunch)
        XCTAssertTrue(i.verbose)
    }

    func testWhatNeedsTheAppAndWhatChangesSomething() {
        XCTAssertTrue(ok("clean").isDestructive)
        XCTAssertTrue(ok("stop").isDestructive)
        XCTAssertFalse(ok("preview").isDestructive)
        XCTAssertFalse(ok("status").isDestructive)
        XCTAssertTrue(ok("clean").needsApp)
        XCTAssertTrue(ok("preview").needsApp)
        XCTAssertFalse(ok("status").needsApp)
        XCTAssertFalse(ok("stop").needsApp, "stop never starts the app")
    }

    func testUsageTextNamesEveryCommandAndExitCode() {
        for c in ControlRequest.Command.allCases { XCTAssertTrue(CLI.usage.contains("  \(c.rawValue)"), c.rawValue) }
        for flag in ["--skip-busy", "--wait N", "--force", "--force-orbstack-reset", "--json", "--socket", "--dry-run", "--no-launch"] {
            XCTAssertTrue(CLI.usage.contains(flag), flag)
        }
        XCTAssertTrue(CLI.usage.contains("3 nothing ran because"))
    }

    // MARK: Output

    func testFormatting() {
        XCTAssertEqual(CLIFormat.bytes(0), "0 MB")
        XCTAssertEqual(CLIFormat.bytes(3_500_000_000), "3.5 GB")
        XCTAssertEqual(CLIFormat.bytes(500_000_000), "500 MB")
        XCTAssertEqual(CLIFormat.amount(1_000_000_000, bound: "atLeast"), "at least 1.0 GB")
        XCTAssertEqual(CLIFormat.amount(nil, bound: "about"), "unknown")
        XCTAssertEqual(CLIFormat.who(.hello(version: "0.7.0", build: "7", dryRun: true, pid: 9)),
                       "CleanMyMini 0.7.0 (build 7, dry run, pid 9)")
        XCTAssertEqual(CLIFormat.who(.hello(version: "0.7.0", build: "7", dryRun: false, pid: 9)),
                       "CleanMyMini 0.7.0 (build 7, pid 9)")
    }

    func testPreviewAndCleanText() {
        var p = ControlResult(command: "preview", running: true)
        p.cleaners = [ControlCleaner(id: "pnpm", title: "pnpm store", outcome: "success", bytes: 3_500_000_000, bound: "about"),
                      ControlCleaner(id: "mole", title: "Mole", outcome: "success", bytes: 821_000_000, bound: "atLeast")]
        p.bytes = 4_321_000_000
        p.bound = "atLeast"
        let text = CLIFormat.result(p)
        XCTAssertTrue(text.contains("pnpm store"))
        XCTAssertTrue(text.contains("about 3.5 GB"))
        XCTAssertTrue(text.contains("Total"))
        XCTAssertTrue(text.contains("at least 4.3 GB"))
        XCTAssertTrue(text.hasSuffix("Nothing was deleted."))

        var c = ControlResult(command: "clean", running: true)
        c.bytes = 12_455_000_000
        c.freeBytes = 53_470_000_000
        c.skipped = [ControlCleaner(id: "pnpm", title: "pnpm store", outcome: "skipped", reason: "in use (pnpm install is running)")]
        let ct = CLIFormat.result(c)
        XCTAssertTrue(ct.contains("pnpm store      skipped: in use (pnpm install is running)"))
        XCTAssertTrue(ct.contains("freed 12.5 GB · 53.5 GB free"))
    }

    func testProgressLines() {
        var step = ControlEvent(type: .step); step.id = "xcode"; step.title = "Xcode"
        XCTAssertEqual(CLIFormat.progress(step, verbose: false), "… Xcode")
        var line = ControlEvent(type: .line); line.text = "Removed 3 simulators"
        XCTAssertNil(CLIFormat.progress(line, verbose: false))
        XCTAssertEqual(CLIFormat.progress(line, verbose: true), "    Removed 3 simulators")
        var wait = ControlEvent(type: .waiting)
        wait.busy = [ControlCleaner(id: "pnpm", title: "pnpm store")]
        wait.secondsLeft = 55
        XCTAssertEqual(CLIFormat.progress(wait, verbose: false), "Waiting for pnpm store (up to 55 s more)")
    }

    func testJSONOutput() throws {
        var r = ControlResult(command: "free", running: false)
        r.freeBytes = 1
        let text = CLIFormat.json(r, error: ("busy", "Nothing ran."), exit: .busy)
        let obj = try JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: Any]
        XCTAssertEqual(obj["ok"] as? Bool, false)
        XCTAssertEqual(obj["exitCode"] as? Int, 3)
        XCTAssertEqual((obj["error"] as? [String: Any])?["code"] as? String, "busy")
        XCTAssertEqual((obj["result"] as? [String: Any])?["freeBytes"] as? Int, 1)
    }

    func testJSONErrorOfTheCommandItself() throws {
        let text = CLIFormat.jsonError(code: "notRunning", message: "CleanMyMini is not running. Open it first.", exit: .error)
        let obj = try JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: Any]
        XCTAssertEqual(obj["ok"] as? Bool, false)
        XCTAssertEqual(obj["exitCode"] as? Int, 1)
        XCTAssertEqual((obj["error"] as? [String: Any])?["code"] as? String, "notRunning")
        XCTAssertEqual((obj["error"] as? [String: Any])?["message"] as? String, "CleanMyMini is not running. Open it first.")
        XCTAssertNil(obj["result"], "no result: the app did not answer")
        let usage = try JSONSerialization.jsonObject(with: Data(CLIFormat.jsonError(code: "usage", message: "unknown option --x", exit: .usage).utf8)) as! [String: Any]
        XCTAssertEqual(usage["exitCode"] as? Int, 2)
    }

    func testReadOnlyCommandsDoNotWaitForever() {
        for c in ["status", "free", "list", "last"] {
            XCTAssertEqual(ok(c).answerTimeout, CLI.answerTimeout, c)
        }
        for c in ["preview", "clean", "stop"] {
            XCTAssertEqual(ok(c).answerTimeout, 0, "\(c) follows a run and may take long")
        }
        XCTAssertEqual(ok("--help").answerTimeout, 0)
    }
}
