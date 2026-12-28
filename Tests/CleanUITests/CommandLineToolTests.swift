import XCTest
@testable import CleanUI

/// 0.7: Settings › General › Command line tool (a symlink in a folder the user can write to).
@MainActor
final class CommandLineToolTests: XCTestCase {
    var root: String!
    var home: String { (root as NSString).appendingPathComponent("home") }
    var app: String { (root as NSString).appendingPathComponent("A.app/Contents/Helpers/cleanmymini") }
    var usrLocalBin: String { (root as NSString).appendingPathComponent("usr-local-bin") }
    var localBin: String { (home as NSString).appendingPathComponent(".local/bin") }
    var etcPaths: String { (root as NSString).appendingPathComponent("etc-paths") }

    override func setUpWithError() throws {
        root = (NSTemporaryDirectory() as NSString).appendingPathComponent("cmm-cli-\(UUID().uuidString)")
        let fm = FileManager.default
        try fm.createDirectory(atPath: home, withIntermediateDirectories: true)
        try fm.createDirectory(atPath: (app as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        fm.createFile(atPath: app, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
        fm.createFile(atPath: etcPaths, contents: Data("/usr/bin\n/bin\n\(usrLocalBin)\n".utf8))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: root)
    }

    func tool() -> CommandLineTool {
        CommandLineTool(toolPath: app, directories: [usrLocalBin, localBin], home: home,
                        shellFiles: [(home as NSString).appendingPathComponent(".zshrc")], systemPathFiles: [etcPaths])
    }

    func testInstallsInTheFirstWritableFolderAndRemoves() throws {
        try FileManager.default.createDirectory(atPath: usrLocalBin, withIntermediateDirectories: true)
        let t = tool()
        XCTAssertEqual(t.status, .notInstalled)
        XCTAssertEqual(t.installDirectory, usrLocalBin)
        XCTAssertTrue(t.install())
        XCTAssertEqual(t.status, .installed(directory: usrLocalBin, onPath: true))
        let link = (usrLocalBin as NSString).appendingPathComponent("cleanmymini")
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link), app)
        XCTAssertEqual(CommandLineToolTexts.status(t), "In \(usrLocalBin)")
        t.remove()
        XCTAssertEqual(t.status, .notInstalled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: link))
    }

    func testFallsBackToLocalBinAndSaysWhenItIsNotOnPath() throws {
        let t = tool()                                   // no usr-local-bin folder
        XCTAssertEqual(t.installDirectory, localBin)
        XCTAssertTrue(t.install())
        XCTAssertEqual(t.status, .installed(directory: localBin, onPath: false))
        XCTAssertEqual(CommandLineToolTexts.status(t), "In ~/.local/bin, not on PATH")
        XCTAssertEqual(t.pathLine(for: localBin), #"export PATH="$HOME/.local/bin:$PATH""#)
        // Once ~/.zshrc puts it on PATH (in any common spelling), it is.
        for line in [#"export PATH="$HOME/.local/bin:$PATH""#, "path+=(~/.local/bin)\nexport PATH",
                     "export PATH=\(localBin):$PATH"] {
            FileManager.default.createFile(atPath: (home as NSString).appendingPathComponent(".zshrc"), contents: Data(line.utf8))
            t.refresh()
            XCTAssertEqual(t.status, .installed(directory: localBin, onPath: true), line)
        }
        FileManager.default.createFile(atPath: (home as NSString).appendingPathComponent(".zshrc"),
                                       contents: Data("# export PATH=$HOME/.local/bin:$PATH\n".utf8))
        t.refresh()
        XCTAssertEqual(t.status, .installed(directory: localBin, onPath: false), "a comment does not count")
    }

    func testSomethingElseNamedCleanmyminiIsLeftAlone() throws {
        let fm = FileManager.default
        try fm.createDirectory(atPath: usrLocalBin, withIntermediateDirectories: true)
        let theirs = (usrLocalBin as NSString).appendingPathComponent("cleanmymini")
        fm.createFile(atPath: theirs, contents: Data("someone else's".utf8))
        let t = tool()
        XCTAssertEqual(t.status, .blocked(directory: usrLocalBin))
        XCTAssertEqual(t.installDirectory, localBin, "goes to the next folder instead")
        XCTAssertTrue(t.install())
        t.remove()
        XCTAssertEqual(fm.contents(atPath: theirs), Data("someone else's".utf8))
        // A link to something that is not a CleanMyMini command is left alone too.
        try fm.removeItem(atPath: theirs)
        try fm.createSymbolicLink(atPath: theirs, withDestinationPath: "/usr/bin/true")
        t.remove()
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: theirs), "/usr/bin/true")
    }

    func testALinkToAnotherCopyIsReplaced() throws {
        let fm = FileManager.default
        try fm.createDirectory(atPath: usrLocalBin, withIntermediateDirectories: true)
        let link = (usrLocalBin as NSString).appendingPathComponent("cleanmymini")
        try fm.createSymbolicLink(atPath: link, withDestinationPath: "/Applications/Old.app/Contents/Helpers/cleanmymini")
        let t = tool()
        XCTAssertEqual(t.status, .notInstalled)
        XCTAssertTrue(t.install())
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: link), app)
    }

    func testAMissingCommandIsNotLinked() throws {
        try FileManager.default.removeItem(atPath: app)
        let t = tool()
        XCTAssertFalse(t.install())
        XCTAssertNotNil(t.lastError)
        XCTAssertEqual(t.status, .notInstalled)
    }

    func testTheRowIsSearchable() {
        XCTAssertEqual(SettingsCatalog[.commandLineTool].pane, .general)
        for q in ["command line", "cli", "terminal", "agent", "install"] {
            XCTAssertTrue(SettingsCatalog.search(q).contains { $0.id == .commandLineTool }, q)
        }
    }
}
