import XCTest
import CleanCore
@testable import CleanRunner

/// A file system made of a list of paths (fixtures): directories, executables and plain files.
private struct FixtureFS {
    var directories: Set<String> = []
    var executables: Set<String> = []
    var files: Set<String> = []
    var apps: [String: [String]] = [:]

    var lookup: FileLookup {
        let dirs = directories, exes = executables, files = files, apps = apps
        return FileLookup(
            kind: { p in
                if dirs.contains(p) { return .directory }
                if exes.contains(p) { return .file(executable: true) }
                if files.contains(p) { return .file(executable: false) }
                return nil
            },
            list: { dir in
                let all = dirs.union(exes).union(files)
                return Array(Set(all.compactMap { p -> String? in
                    guard p.hasPrefix(dir + "/") else { return nil }
                    return p.dropFirst(dir.count + 1).split(separator: "/").first.map(String.init)
                }))
            },
            apps: { apps[$0] ?? [] })
    }
}

final class ToolDetectorTests: XCTestCase {
    let home = "/Users/tester"

    fileprivate func detect(_ fs: FixtureFS) -> Detected {
        ToolDetector(home: home, lookup: fs.lookup).detectNow()
    }

    func testAMacWithNoDeveloperTools() {
        let d = detect(FixtureFS())
        XCTAssertEqual(d, Detected())
        XCTAssertEqual(d.installed, [])
        XCTAssertEqual(d.proposedCleaners, [.powerlog, .appleAI, .systemLeftovers, .trash])
        XCTAssertEqual(d.unavailableReason(.pnpm), "pnpm is not installed")
        XCTAssertNil(d.unavailableReason(.powerlog))
    }

    func testEveryToolAtItsUsualPlace() {
        var fs = FixtureFS()
        fs.directories = ["/Applications/Xcode.app", "/Applications/OrbStack.app", "/Applications/Docker.app",
                          "\(home)/Library/Developer/Xcode/DerivedData", "\(home)/.npm", "\(home)/.orbstack",
                          "\(home)/Library/pnpm/store", "\(home)/Library/Caches/Homebrew"]
        fs.executables = ["/opt/homebrew/bin/brew", "\(home)/Library/pnpm/pnpm", "/opt/homebrew/bin/npm",
                          "\(home)/.bun/bin/bun", "/opt/homebrew/bin/yarn", "/opt/homebrew/bin/mo"]
        let d = detect(fs)
        XCTAssertEqual(d.installed, DevTool.allCases)
        XCTAssertEqual(d.proposedCleaners, CleanerID.allCases)
        XCTAssertEqual(d.tools[.xcode]?.app, "/Applications/Xcode.app")
        XCTAssertEqual(d.tools[.xcode]?.dataFolders, ["\(home)/Library/Developer/Xcode/DerivedData"])
        XCTAssertEqual(d.tools[.pnpm]?.executable, "\(home)/Library/pnpm/pnpm")
        XCTAssertEqual(d.tools[.pnpm]?.dataFolders, ["\(home)/Library/pnpm/store"])
        XCTAssertEqual(d.tools[.orbstack]?.dataFolders, ["\(home)/.orbstack"])
        XCTAssertEqual(d.tools[.mole]?.executable, "/opt/homebrew/bin/mo")
    }

    func testDataLeftBehindIsNotAnInstall() {
        var fs = FixtureFS()
        fs.directories = ["\(home)/.npm", "\(home)/Library/Caches/pnpm"]
        let d = detect(fs)
        XCTAssertEqual(d.installed, [])
        XCTAssertEqual(d.leftovers, [.pnpm, .npm])
        XCTAssertEqual(d.unavailableReason(.pnpm), "pnpm is not installed")
    }

    func testAppsFoundThroughLaunchServicesAnywhere() {
        var fs = FixtureFS()
        fs.directories = ["/Volumes/Dev/Xcode-16.app", "/Volumes/Dev/Thing"]
        fs.apps = ["com.apple.dt.Xcode": ["/Volumes/Dev/Xcode-16.app"], "dev.kdrag0n.MacVirt": ["/Volumes/Dev/Thing"]]
        let d = detect(fs)
        XCTAssertEqual(d.tools[.xcode]?.app, "/Volumes/Dev/Xcode-16.app")
        XCTAssertFalse(d.isInstalled(.orbstack), "only an .app directory counts")
    }

    func testDockerCommandAloneIsNotDockerDesktop() {
        var fs = FixtureFS()
        fs.executables = ["/usr/local/bin/docker", "\(home)/.orbstack/bin/orbctl"]
        let d = detect(fs)
        XCTAssertFalse(d.isInstalled(.docker))
        XCTAssertTrue(d.isInstalled(.orbstack))
        XCTAssertEqual(d.tools[.orbstack]?.executable, "\(home)/.orbstack/bin/orbctl")
    }

    func testNonExecutableFileIsNotAnInstall() {
        var fs = FixtureFS()
        fs.files = ["/opt/homebrew/bin/brew"]
        fs.directories = ["/usr/local/bin/pnpm"]
        let d = detect(fs)
        XCTAssertFalse(d.isInstalled(.homebrew))
        XCTAssertFalse(d.isInstalled(.pnpm))
    }

    func testNodeVersionManagerFolders() {
        var fs = FixtureFS()
        fs.directories = ["\(home)/.nvm/versions/node/v18.0.0", "\(home)/.nvm/versions/node/v22.1.0"]
        fs.executables = ["\(home)/.nvm/versions/node/v18.0.0/bin/npm", "\(home)/.nvm/versions/node/v22.1.0/bin/npm"]
        let d = detect(fs)
        XCTAssertEqual(d.tools[.npm]?.executable, "\(home)/.nvm/versions/node/v22.1.0/bin/npm")
    }

    func testPnpmOutsideTheCleanersPathIsNotInstalled() {
        // The pnpm cleaner runs `pnpm` from the cleaners' PATH; a copy elsewhere would not be found.
        var fs = FixtureFS()
        fs.executables = ["\(home)/.nvm/versions/node/v22.1.0/bin/pnpm"]
        XCTAssertFalse(detect(fs).isInstalled(.pnpm))
    }

    func testPnpmFoldersAreTheCleanersPath() {
        let runner = ScriptRunner(scriptsDirectory: URL(fileURLWithPath: "/nonexistent"),
                                  configuration: { var c = ScriptRunner.Configuration(); c.homeDirectory = home; return c }())
        let path = ToolDetector.cleanerPath.map { $0.replacingOccurrences(of: "~", with: home) }.joined(separator: ":")
        XCTAssertEqual(path, runner.searchPath)
    }

    func testMoleFoldersMatchMoleLocator() {
        XCTAssertEqual(ToolDetector.recipe(.mole).executables.map { $0.replacingOccurrences(of: "~", with: home) },
                       MoleLocator.defaultCandidates(home: home))
    }

    /// The real file system lookup, in a temporary home with a few tools.
    func testRealFileSystemInATemporaryHome() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("detect-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let fm = FileManager.default
        try fm.createDirectory(at: tmp.appendingPathComponent(".bun/bin"), withIntermediateDirectories: true)
        try fm.createDirectory(at: tmp.appendingPathComponent(".bun/install/cache"), withIntermediateDirectories: true)
        try fm.createDirectory(at: tmp.appendingPathComponent(".npm"), withIntermediateDirectories: true)
        let bun = tmp.appendingPathComponent(".bun/bin/bun").path
        fm.createFile(atPath: bun, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
        let lookup = FileLookup(kind: FileLookup.system.kind, list: FileLookup.system.list, apps: { _ in [] })
        let d = ToolDetector(home: tmp.path, lookup: lookup).detectNow()
        XCTAssertEqual(d.tools[.bun]?.executable, bun)
        XCTAssertEqual(d.tools[.bun]?.dataFolders, [tmp.appendingPathComponent(".bun/install/cache").path])
        XCTAssertTrue(d.tools[.npm]?.dataFolders.contains(tmp.appendingPathComponent(".npm").path) ?? false)
    }

    func testDetectedRoundTripsThroughJSON() throws {
        let d = Detected(tools: [.xcode: DetectedTool(tool: .xcode, app: "/Applications/Xcode.app")])
        let back = try JSONDecoder().decode(Detected.self, from: JSONEncoder().encode(d))
        XCTAssertEqual(back, d)
    }
}
