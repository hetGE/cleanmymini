import XCTest
@testable import CleanRunner

/// 1.0: whitelist lines a crashed run left behind go at launch, not only at the next Mole run.
final class MoleLaunchLeftoverTests: XCTestCase {
    var home: URL!
    override func setUpWithError() throws { home = try makeTempDir() }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: home) }

    var whitelist: String { home.path + "/.config/mole/whitelist" }
    func read() -> String { (try? String(contentsOfFile: whitelist, encoding: .utf8)) ?? "<none>" }

    func runner() -> ScriptRunner {
        var c = ScriptRunner.Configuration()
        c.homeDirectory = home.path
        c.moleCandidates = [home.path + "/no-mole/mo"]          // not installed: built-in defaults
        return ScriptRunner(scriptsDirectory: home, configuration: c)
    }

    func crash(keep: [String] = ["/opt/data"]) throws {
        let g = MoleTrashGuard(home: home.path, moleBaseScript: nil, leaveTrash: true, keepPaths: keep)
        _ = try g.protect()                                     // the app "quits" here: no restore
    }

    func testLeftoversInTheUsersFileGoAtLaunch() async throws {
        try FileManager.default.createDirectory(atPath: home.path + "/.config/mole", withIntermediateDirectories: true)
        let original = "# mine\n~/Projects/keep\n"
        try original.write(toFile: whitelist, atomically: true, encoding: .utf8)
        try crash()
        XCTAssertNotEqual(read(), original)
        let r = await runner().removeMoleLeftoversAtLaunch(processCommands: { ["/usr/bin/login", "-zsh"] })
        XCTAssertEqual(r, .removed)
        XCTAssertEqual(read(), original)
    }

    func testAFileTheAppCreatedIsDeletedAtLaunch() async throws {
        try crash()
        XCTAssertNotEqual(read(), "<none>")
        let r = await runner().removeMoleLeftoversAtLaunch(processCommands: { [] })
        XCTAssertEqual(r, .removed)
        XCTAssertEqual(read(), "<none>")
    }

    func testNothingIsTouchedWhileMoleRuns() async throws {
        try crash()
        let during = read()
        let r = await runner().removeMoleLeftoversAtLaunch(processCommands: {
            ["/bin/bash /opt/homebrew/Cellar/mole/1.78.0/libexec/bin/clean.sh"]
        })
        XCTAssertEqual(r, .moleRunning)
        XCTAssertEqual(read(), during)
    }

    func testNothingIsTouchedWhenProcessesCannotBeRead() async throws {
        try crash()
        let during = read()
        let r = await runner().removeMoleLeftoversAtLaunch(processCommands: { nil })
        XCTAssertEqual(r, .processesUnknown)
        XCTAssertEqual(read(), during)
    }

    func testAUserFileWithoutTheAppsLinesIsNotRewritten() async throws {
        try FileManager.default.createDirectory(atPath: home.path + "/.config/mole", withIntermediateDirectories: true)
        // The user's own Trash line, without the app's marker comment, is theirs.
        let text = "# mine\n\(home.path)/.Trash\n"
        try text.write(toFile: whitelist, atomically: true, encoding: .utf8)
        let before = try FileManager.default.attributesOfItem(atPath: whitelist)[.modificationDate] as? Date
        var asked = false
        let r = await runner().removeMoleLeftoversAtLaunch(processCommands: { asked = true; return [] })
        XCTAssertEqual(r, .none)
        XCTAssertFalse(asked, "no process list is read when there is nothing to remove")
        XCTAssertEqual(read(), text)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: whitelist)[.modificationDate] as? Date, before)
        let none = await runner().removeMoleLeftoversAtLaunch(processCommands: { [] })
        XCTAssertEqual(none, .none)
    }

    func testMoleProcessRecognition() {
        XCTAssertTrue(MoleTrashGuard.isMoleProcess("/bin/bash /opt/homebrew/bin/mo clean"))
        XCTAssertTrue(MoleTrashGuard.isMoleProcess("mo clean --dry-run"))
        XCTAssertTrue(MoleTrashGuard.isMoleProcess("/usr/local/bin/mole clean"))
        XCTAssertTrue(MoleTrashGuard.isMoleProcess("bash /opt/homebrew/Cellar/mole/1.78.0/libexec/bin/clean.sh"))
        XCTAssertTrue(MoleTrashGuard.isMoleProcess("/bin/bash /opt/homebrew/bin/mo"), "the interactive menu")
        XCTAssertFalse(MoleTrashGuard.isMoleProcess("/bin/bash /opt/homebrew/bin/mo --version"), "the app names Mole with it")
        XCTAssertFalse(MoleTrashGuard.isMoleProcess("/opt/homebrew/bin/mole --help"))
        XCTAssertFalse(MoleTrashGuard.isMoleProcess("/usr/bin/login -pf someone"))
        XCTAssertFalse(MoleTrashGuard.isMoleProcess("/Applications/Xcode.app/Contents/MacOS/Xcode"))
        XCTAssertFalse(MoleTrashGuard.isMoleProcess("vim notes/mole/todo.txt"), "a relative path naming mole is not Mole")
    }

    func testTheRealProcessListCanBeRead() async {
        let lines = await ScriptRunner.userProcessCommands()
        XCTAssertNotNil(lines)
        XCTAssertFalse(lines?.isEmpty ?? true)
    }
}
