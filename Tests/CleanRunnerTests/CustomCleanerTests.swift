import CleanCore
@testable import CleanRunner
import Darwin
import XCTest

// 0.5: the user's own cleaners. Every destructive path runs only inside temporary folders made for
// the test (under $TMPDIR), with a fake home folder; links that point outside are planted to prove
// they are never followed.

// MARK: - Folder rules

final class CustomFolderRulesTests: XCTestCase {
    var root: URL!
    var home: String { root.appendingPathComponent("home").path }
    var outside: String { root.appendingPathComponent("outside").path }
    var rules: CustomFolderRules { CustomFolderRules(home: home) }

    override func setUpWithError() throws {
        root = try makeTempDir()
        let fm = FileManager.default
        for d in ["home/Documents/proj/build", "home/Downloads", "home/Desktop", "home/Library/Caches/com.example.app/blobs",
                  "home/Library/Logs/Example", "home/Library/Developer/Xcode/Archives/a", "home/Library/Developer/Xcode/DerivedData",
                  "home/Library/Developer/Tools/cache", "home/Library/Application Support/Code/CachedData/x",
                  "home/Library/Application Support/Code/User", "home/Library/Mobile Documents/com~apple~CloudDocs/x",
                  "home/Library/CloudStorage/Drive/x", "home/Library/Containers/app/Data", "home/Library/Keychains",
                  "home/.gradle/caches/modules-2", "home/.ssh/keys", "home/.Trash/old", "home/code/repo/.git",
                  "home/code/repo/build", "home/code/repos/a/.git", "home/code/repos/b", "home/.cache/huggingface/hub",
                  "home/.npm/_cacache", "home/.cache/uv/x", "home/Library/Caches/pnpm/x",
                  "outside/data"] {
            try fm.createDirectory(atPath: root.appendingPathComponent(d).path, withIntermediateDirectories: true)
        }
        try fm.createSymbolicLink(atPath: home + "/.cache/docs-link", withDestinationPath: home + "/Documents")
        try fm.createSymbolicLink(atPath: home + "/.cache/out-link", withDestinationPath: outside)
        try fm.createSymbolicLink(atPath: home + "/linkdir", withDestinationPath: home + "/Documents/proj")
        try fm.createSymbolicLink(atPath: home + "/.cache/home-link", withDestinationPath: home)
        try fm.createSymbolicLink(atPath: home + "/.cache/root-link", withDestinationPath: "/")
        fm.createFile(atPath: home + "/.cache/a-file", contents: Data("x".utf8))
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    func rule(_ folder: String, build: Bool = false, others: [(name: String, folder: String)] = []) -> CustomFolderRule? {
        rules.check(folder, buildFolderConfirmed: build, otherFolders: others)?.rule
    }

    func testAllowedFolders() {
        for ok in ["~/.gradle/caches", "~/.gradle/caches/", "~/.gradle//caches", "~/.gradle/./caches", "~/.cache/huggingface",
                   "~/Library/Caches/com.example.app", "~/Library/Logs/Example", "~/Library/Developer/Tools/cache",
                   "~/Library/Application Support/Code/CachedData", "~/.gradle/caches/not-there-yet",
                   home + "/.gradle/caches"] {
            XCTAssertNil(rules.check(ok), "\(ok) should be allowed: \(rules.check(ok)?.message ?? "")")
        }
    }

    func testRefusals() {
        let cases: [(String, CustomFolderRule)] = [
            ("", .empty), ("   ", .empty), (".gradle/caches", .notAbsolute), ("~root/x", .notAbsolute),
            ("/", .outsideHome), ("/Volumes/Backup/x", .outsideHome), ("/Users", .outsideHome), (outside + "/data", .outsideHome),
            ("/tmp/x", .outsideHome), ("~", .homeItself), ("~/", .homeItself), (home, .homeItself), (home + "/", .homeItself),
            ("~/.gradle", .tooShallow), ("~/code", .tooShallow), ("~/linkdir", .tooShallow),
            ("~/Documents", .personal), ("~/Documents/proj/build", .personal), ("~/Downloads", .personal),
            ("~/Desktop", .personal), ("~/Pictures/x", .personal), ("~/Movies", .personal), ("~/Music/x/y", .personal),
            ("~/Library", .library), ("~/Library/Caches", .library), ("~/Library/Logs", .library),
            ("~/Library/Developer", .library), ("~/Library/Containers/app", .library), ("~/Library/Preferences/x", .library),
            ("~/Library/Application Support/Code", .library), ("~/Library/Application Support/Code/User", .library),
            ("~/Library/Mobile Documents/com~apple~CloudDocs", .cloud), ("~/Library/CloudStorage/Drive", .cloud),
            ("~/Library/Keychains/x", .secrets), ("~/.ssh/keys", .secrets), ("~/.gnupg/x", .secrets), ("~/.aws/cli", .secrets),
            ("~/.Trash/old", .trash), ("~/.Trash", .trash),
            ("~/Library/Developer/Xcode/Archives", .neverRemoved), ("~/Library/Developer/Xcode", .neverRemoved),
            ("~/Library/Developer/Xcode/DerivedData", .ownedByBuiltIn), ("~/Library/Developer/CoreSimulator/Caches", .ownedByBuiltIn),
            ("~/Library/Caches/pnpm", .ownedByBuiltIn), ("~/Library/Caches/pnpm/x", .ownedByBuiltIn),
            ("~/Library/Caches/com.apple.siri.inference", .ownedByBuiltIn),
            ("~/Library/Group Containers/HUAQ24HBR6.dev.orbstack/data", .library),
            ("~/.npm/_cacache", .ownedByMole), ("~/.cache/uv", .ownedByMole), ("~/Library/Caches/Homebrew/downloads", .ownedByBuiltIn),
            ("~/Library/Caches/Yarn", .ownedByMole), ("~/Library/Caches/pip/http", .ownedByMole),
            ("~/code/repo", .gitRoot), ("~/code/repo/.git", .gitInternals), ("~/code/repo/.git/objects", .gitInternals),
            ("~/code/repos", .holdsRepositories), ("~/.cache/a-file", .notAFolder),
        ]
        for (folder, expected) in cases {
            XCTAssertEqual(rule(folder), expected, "\(folder): \(rules.check(folder)?.message ?? "allowed")")
        }
        // Every refusal explains itself.
        for (folder, _) in cases { XCTAssertFalse(rules.check(folder)?.message.isEmpty ?? true, folder) }
    }

    func testTheGitRootRuleAloneIsLiftedByTheBuildFolderConfirmation() {
        XCTAssertNil(rule("~/code/repo", build: true))
        XCTAssertEqual(rule("~/code/repo/build"), .gitRoot, "inside a working tree: needs the confirmation too")
        XCTAssertNil(rule("~/code/repo/build", build: true))
        XCTAssertEqual(rule("~/code/repos", build: true), .holdsRepositories)
        XCTAssertEqual(rule("~/Documents/proj", build: true), .personal)
    }

    func testAwkwardSpellingsCannotEscape() {
        let escapes: [(String, CustomFolderRule)] = [
            ("~/../..", .outsideHome), ("~/..", .outsideHome), ("~/.gradle/..", .homeItself), ("~/.gradle/../..", .outsideHome), ("~/.gradle/../../x", .outsideHome),
            ("~/.gradle/caches/../../Documents", .personal), ("//", .outsideHome), (home + "//.gradle//..//", .homeItself),
            ("~/./Documents/./", .personal), ("~/Library/./Caches/../Caches", .library),
            ("~/DOCUMENTS/proj", .personal), ("~/documents", .personal), ("~/LIBRARY/caches", .library),
            ("~/library/mobile documents/x", .cloud), ("~/.SSH/keys", .secrets), ("~/.TRASH/old", .trash),
            ("~/Library/Developer/Xcode/archives", .neverRemoved), ("~/LIBRARY/Developer/xcode/DERIVEDDATA", .ownedByBuiltIn),
            ("~/.NPM/_cacache", .ownedByMole),
            // Links: where a path leads is what counts.
            ("~/.cache/docs-link", .personal), ("~/.cache/docs-link/proj", .personal), ("~/.cache/out-link", .outsideHome),
            ("~/.cache/out-link/data", .outsideHome), ("~/.cache/home-link", .homeItself), ("~/.cache/home-link/Documents", .personal),
            ("~/.cache/root-link", .outsideHome), ("~/.cache/root-link/Users", .outsideHome),
            ("~/linkdir/build", .personal),
        ]
        for (folder, expected) in escapes {
            XCTAssertEqual(rule(folder), expected, "\(folder): \(rules.check(folder)?.message ?? "allowed")")
        }
    }

    func testUnicodeNormalisationDoesNotSlipPast() throws {
        // "Documents" cannot be spelled differently, but a personal folder with an accent can be
        // written precomposed or decomposed; both match. Same for the owned and allowed lists.
        let nfc = "~/.cache/caf\u{E9}", nfd = "~/.cache/cafe\u{301}"
        XCTAssertEqual(CustomFolderRules.fold(nfc), CustomFolderRules.fold(nfd))
        XCTAssertNil(rule(nfc))
        // Another custom cleaner owns the composed spelling: the decomposed one is refused.
        XCTAssertEqual(rule(nfd, others: [("Cafe", nfc)]), .ownedByCustom)
        XCTAssertEqual(rule("~/Library/Caches/Ye\u{301}s", others: [("Yes", "~/Library/Caches/Y\u{C9}S")]), .ownedByCustom)
    }

    func testTwoCustomCleanersNeverShareAFolderEitherWay() {
        let others = [(name: "Gradle", folder: "~/.gradle/caches")]
        XCTAssertEqual(rule("~/.gradle/caches", others: others), .ownedByCustom)
        XCTAssertEqual(rule("~/.gradle/caches/modules-2", others: others), .ownedByCustom)
        XCTAssertEqual(rule("~/.gradle/caches/", others: others), .ownedByCustom)
        XCTAssertNil(rule("~/.cache/huggingface", others: others))
        XCTAssertEqual(rules.check("~/.gradle/caches/x", otherFolders: others)?.message, "Already handled by your cleaner “Gradle”.")
    }

    // MARK: Found in review

    /// libc's realpath gives up after 32 links in total; the kernel follows more. A path that only
    /// the kernel can resolve must be refused, not checked as if its links were plain folders.
    func testALinkChainRealpathCannotResolveIsRefusedAndNothingIsDeleted() throws {
        let fm = FileManager.default
        let x = home + "/x"
        try fm.createDirectory(atPath: x + "/mid", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: home + "/Documents/Taxes", withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: URL(fileURLWithPath: home + "/Documents/Taxes/return.pdf"))
        try fm.createSymbolicLink(atPath: x + "/a1", withDestinationPath: "mid")
        for i in 2...20 { try fm.createSymbolicLink(atPath: x + "/a\(i)", withDestinationPath: "a\(i - 1)") }
        try fm.createSymbolicLink(atPath: x + "/mid/b0", withDestinationPath: "../../Documents")
        for i in 1...19 { try fm.createSymbolicLink(atPath: x + "/mid/b\(i)", withDestinationPath: "b\(i - 1)") }
        let folder = "~/x/a20/b19/Taxes"
        XCTAssertNotNil(rules.check(folder), "allowed: \(folder)")
        let sweeper = CustomFolderSweeper(cleaner: CustomCleaner(name: "x", folder: folder), home: home)
        XCTAssertThrowsError(try sweeper.scan())
        XCTAssertTrue(fm.fileExists(atPath: home + "/Documents/Taxes/return.pdf"))
    }

    func testADanglingLinkInThePathIsRefused() throws {
        try FileManager.default.createDirectory(atPath: home + "/x", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: home + "/x/dl", withDestinationPath: "../Documents/later")
        XCTAssertEqual(rule("~/x/dl/victim"), .unresolvable)
        XCTAssertEqual(rule("~/x/dl"), .unresolvable)
    }

    func testSpacesAroundThePathAreNotTrimmedAway() throws {
        try FileManager.default.createDirectory(atPath: home + "/x/cache ", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: home + "/x/cache", withIntermediateDirectories: true)
        XCTAssertEqual(rule("~/x/cache "), .awkwardSpelling)
        XCTAssertEqual(rule(" ~/x/cache"), .awkwardSpelling)
        XCTAssertEqual(rule("~/x/cache\n"), .awkwardSpelling)
        XCTAssertNil(rule("~/x/cache"))
        XCTAssertNil(rules.expanded("~/x/cache ").map { $0.hasSuffix("cache") ? "trimmed" : nil } ?? nil, "never trimmed")
    }

    func testRepositoriesDeeperDownBareOnesAndOtherVersionControlAreFound() throws {
        let fm = FileManager.default
        for d in ["dev/work/org/repo/.git", "git/mirrors/proj.git/objects", "git/mirrors/proj.git/refs", "hgwork/proj/.hg",
                  "code/app/.git", "code/app/Sources"] {
            try fm.createDirectory(atPath: home + "/" + d, withIntermediateDirectories: true)
        }
        fm.createFile(atPath: home + "/git/mirrors/proj.git/HEAD", contents: Data("ref: refs/heads/main\n".utf8))
        XCTAssertEqual(rule("~/dev/work"), .holdsRepositories)
        XCTAssertEqual(rule("~/git/mirrors"), .holdsRepositories)
        XCTAssertEqual(rule("~/git/mirrors/proj.git"), .gitRoot)
        XCTAssertEqual(rule("~/git/mirrors/proj.git/objects"), .gitRoot)
        XCTAssertEqual(rule("~/hgwork/proj/.hg"), .gitInternals)
        XCTAssertEqual(rule("~/hgwork/proj"), .gitRoot)
        XCTAssertEqual(rule("~/code/app/Sources"), .gitRoot)
    }

    func testABuildFolderInsideARepositoryKeepsTheRepository() throws {
        let fm = FileManager.default
        try fm.createDirectory(atPath: home + "/code/tool/.git/objects", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: home + "/code/tool/out", withIntermediateDirectories: true)
        let c = CustomCleaner(name: "Tool", folder: "~/code/tool", isBuildFolder: true)
        let sweeper = CustomFolderSweeper(cleaner: c, home: home)
        let scan = try sweeper.scan()
        XCTAssertEqual(scan.items.map(\.name), ["out"])
        _ = sweeper.remove(scan) { _ in }
        XCTAssertTrue(fm.fileExists(atPath: home + "/code/tool/.git/objects"))
        XCTAssertFalse(fm.fileExists(atPath: home + "/code/tool/out"))
    }

    func testCacheNamesInApplicationSupportAreWholeWords() throws {
        XCTAssertEqual(rule("~/Library/Application Support/MyApp/precached-userdata"), .library)
        XCTAssertNil(rule("~/Library/Application Support/Code/Code Cache"))
        XCTAssertNil(rule("~/Library/Application Support/Code/GPUCache"))
        XCTAssertNil(rule("~/Library/Application Support/Code/CachedData"))
    }

    func testSyncAndCredentialFoldersAreRefused() {
        XCTAssertEqual(rule("~/Dropbox/Photos"), .cloud)
        XCTAssertEqual(rule("~/OneDrive - Company/x"), .cloud)
        XCTAssertEqual(rule("~/Google Drive/My Drive"), .cloud)
        XCTAssertEqual(rule("~/.config/gh/x"), .secrets)
        XCTAssertEqual(rule("~/.config/gcloud"), .secrets)
        XCTAssertEqual(rule("~/Library/Developer/Xcode/UserData"), .neverRemoved)
    }

    /// Random spellings built from awkward pieces never resolve outside the home folder or into a
    /// protected place without being refused.
    func testFuzzedPathsNeverReachProtectedPlaces() {
        let pieces = ["..", ".", "", "Documents", "documents", "Library", "LIBRARY", "Caches", ".Trash", ".ssh", ".gradle",
                      "caches", ".cache", "docs-link", "out-link", "home-link", "root-link", "linkdir", "build", "code", "repo",
                      ".git", "Mobile Documents", "Keychains", "Developer", "Xcode", "Archives", "DerivedData", "x", "caf\u{E9}",
                      "cafe\u{301}", "Downloads", "Application Support", "Code", "CachedData", "/"]
        var rng = SystemRandomNumberGenerator()
        let protected = ["Documents", "Downloads", "Desktop", "Library/Mobile Documents", "Library/Keychains", ".ssh", ".Trash",
                         "Library/Developer/Xcode/Archives"].map { CustomFolderRules.fold(home + "/" + $0) }
        let realHome = CustomFolderRules.fold(CustomFolderRules.realPath(home)!)
        for _ in 0..<3000 {
            let n = Int.random(in: 1...6, using: &rng)
            let parts = (0..<n).map { _ in pieces.randomElement(using: &rng)! }
            let prefix = ["~/", "~", home + "/", home + "//", "/", ""].randomElement(using: &rng)!
            let folder = prefix + parts.joined(separator: ["/", "//"].randomElement(using: &rng)!) + (Bool.random() ? "/" : "")
            guard rules.check(folder) == nil, let lexical = rules.expanded(folder) else { continue }
            let real = CustomFolderRules.fold(CustomFolderRules.realPath(lexical)!)
            XCTAssertTrue(real.hasPrefix(realHome + "/"), "\(folder) → \(real) allowed outside home")
            XCTAssertGreaterThanOrEqual(real.dropFirst(realHome.count).split(separator: "/").count, 2, "\(folder) too shallow")
            let realProtected = protected.map { CustomFolderRules.fold(CustomFolderRules.realPath($0) ?? $0) }
            for p in realProtected { XCTAssertFalse(real == p || real.hasPrefix(p + "/"), "\(folder) → \(real) reaches \(p)") }
            XCTAssertFalse(real.split(separator: "/").contains(".git"), "\(folder) inside .git")
        }
    }

    func testCaseInsensitiveVolumeResolvesTheSameFolder() throws {
        // On a case-insensitive volume (the default APFS) both spellings are one folder: the rule
        // must refuse both, whichever the real path's spelling is.
        let lower = home + "/documents"
        var st = stat()
        if lstat(lower, &st) == 0 {                       // case-insensitive volume
            XCTAssertEqual(rule("~/documents/proj"), .personal)
        }
        XCTAssertEqual(rule("~/DoCuMeNtS"), .personal)
    }
}

// MARK: - Sweeper

final class CustomFolderSweeperTests: XCTestCase {
    var root: URL!
    var home: String { root.appendingPathComponent("home").path }
    var folder: String { home + "/.gradle/caches" }
    var outside: String { root.appendingPathComponent("outside").path }

    override func setUpWithError() throws {
        root = try makeTempDir()
        let fm = FileManager.default
        try fm.createDirectory(atPath: folder + "/old-dir/sub", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: folder + "/new-dir", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: outside + "/precious", withIntermediateDirectories: true)
        try Data(count: 200_000).write(to: URL(fileURLWithPath: folder + "/old-dir/sub/blob"))
        try Data(count: 50_000).write(to: URL(fileURLWithPath: folder + "/old.log"))
        try Data(count: 50_000).write(to: URL(fileURLWithPath: folder + "/new-dir/fresh"))
        try Data(count: 70_000).write(to: URL(fileURLWithPath: outside + "/precious/keep"))
        // A link to a folder outside, and one inside an old folder: removed as links, never followed.
        try fm.createSymbolicLink(atPath: folder + "/link-out", withDestinationPath: outside + "/precious")
        try fm.createSymbolicLink(atPath: folder + "/old-dir/link-out", withDestinationPath: outside + "/precious")
        for p in [folder + "/old-dir/sub/blob", folder + "/old-dir/sub", folder + "/old-dir/link-out", folder + "/old-dir", folder + "/old.log"] {
            setOld(p)
        }
        setOld(folder + "/link-out")
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    func setOld(_ path: String) {
        var t = [timespec(tv_sec: 1_600_000_000, tv_nsec: 0), timespec(tv_sec: 1_600_000_000, tv_nsec: 0)]
        utimensat(AT_FDCWD, path, &t, AT_SYMLINK_NOFOLLOW)
    }

    func sweeper(_ c: CustomCleaner) -> CustomFolderSweeper { CustomFolderSweeper(cleaner: c, home: home) }
    func exists(_ p: String) -> Bool { var st = stat(); return lstat(p, &st) == 0 }

    func testEmptiesTheFolderButKeepsItAndNeverFollowsLinks() throws {
        let s = sweeper(CustomCleaner(name: "Gradle", folder: "~/.gradle/caches"))
        let scan = try s.scan()
        XCTAssertEqual(Set(scan.items.map(\.name)), ["old-dir", "old.log", "new-dir", "link-out"])
        let out = Collector()
        let r = s.remove(scan) { out.add($0) }
        XCTAssertEqual(r.removed, 4, "\(out.lines)")
        XCTAssertTrue(exists(folder), "the folder itself stays")
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? ["?"], [])
        XCTAssertTrue(exists(outside + "/precious/keep"), "what a link pointed at is untouched")
    }

    func testOnlyOldItemsAndOnlyMatchingNames() throws {
        var c = CustomCleaner(name: "Gradle", folder: "~/.gradle/caches", olderThanDays: 30)
        var scan = try sweeper(c).scan()
        // new-dir has a fresh file inside: it is not old, though nothing else changed.
        XCTAssertEqual(Set(scan.items.map(\.name)), ["old-dir", "old.log", "link-out"])
        XCTAssertEqual(scan.keptCount, 1)
        c.namePattern = "*.LOG"
        scan = try sweeper(c).scan()
        XCTAssertEqual(scan.items.map(\.name), ["old.log"])
        _ = sweeper(c).remove(scan) { _ in }
        XCTAssertFalse(exists(folder + "/old.log"))
        XCTAssertTrue(exists(folder + "/old-dir/sub/blob"))
        XCTAssertTrue(exists(outside + "/precious/keep"))
    }

    func testAnItemThatChangedSinceTheListingIsKept() throws {
        let c = CustomCleaner(name: "Gradle", folder: "~/.gradle/caches", olderThanDays: 30)
        let s = sweeper(c)
        let scan = try s.scan()
        // Touched after the listing: no longer old.
        try Data(count: 10).write(to: URL(fileURLWithPath: folder + "/old-dir/sub/new-file"))
        // Replaced by something else with the same name after the listing.
        try FileManager.default.removeItem(atPath: folder + "/old.log")
        try FileManager.default.createSymbolicLink(atPath: folder + "/old.log", withDestinationPath: outside + "/precious")
        let out = Collector()
        let r = s.remove(scan) { out.add($0) }
        XCTAssertTrue(exists(folder + "/old-dir/sub/blob"), "\(out.lines)")
        XCTAssertTrue(exists(folder + "/old.log"))
        XCTAssertEqual(r.removed, 1, "only the link that did not change")
        XCTAssertTrue(out.lines.contains { $0.contains("kept (changed since the listing): old-dir") })
        XCTAssertTrue(exists(outside + "/precious/keep"))
    }

    func testAFolderSwappedForALinkAfterTheListingIsNotEmptied() throws {
        let c = CustomCleaner(name: "Gradle", folder: "~/.gradle/caches")
        let s = sweeper(c)
        let scan = try s.scan()
        // The folder is moved away and a link to the precious folder put in its place.
        try FileManager.default.moveItem(atPath: folder, toPath: home + "/.gradle/moved")
        try FileManager.default.createSymbolicLink(atPath: folder, withDestinationPath: outside + "/precious")
        let out = Collector()
        let r = s.remove(scan) { out.add($0) }
        XCTAssertEqual(r.removed, 0)
        XCTAssertTrue(out.lines.first?.hasPrefix("Not emptied") ?? false, "\(out.lines)")
        XCTAssertTrue(exists(outside + "/precious/keep"))
        XCTAssertTrue(exists(home + "/.gradle/moved/old.log"))
    }

    func testAFolderSwappedForAnotherFolderAfterTheListingIsNotEmptied() throws {
        let s = sweeper(CustomCleaner(name: "Gradle", folder: "~/.gradle/caches"))
        let scan = try s.scan()
        try FileManager.default.moveItem(atPath: folder, toPath: home + "/.gradle/moved")
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try Data(count: 10).write(to: URL(fileURLWithPath: folder + "/old.log"))
        let r = s.remove(scan) { _ in }
        XCTAssertEqual(r.removed, 0, "a different folder (other inode) is never emptied from an old listing")
        XCTAssertTrue(exists(folder + "/old.log"))
    }

    func testARefusedFolderIsNeverListedOrEmptied() throws {
        try FileManager.default.createDirectory(atPath: home + "/Documents/stuff", withIntermediateDirectories: true)
        try Data(count: 10).write(to: URL(fileURLWithPath: home + "/Documents/stuff/file"))
        // A link that looks harmless but leads into Documents.
        try FileManager.default.createDirectory(atPath: home + "/.cache", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: home + "/.cache/sneaky", withDestinationPath: home + "/Documents/stuff")
        for f in ["~/Documents/stuff", "~/.cache/sneaky", outside + "/precious", "~/../outside/precious"] {
            XCTAssertThrowsError(try sweeper(CustomCleaner(name: "x", folder: f)).scan(), f)
        }
        XCTAssertTrue(exists(home + "/Documents/stuff/file"))
        XCTAssertTrue(exists(outside + "/precious/keep"))
    }

    func testAMissingFolderIsNothingToDo() throws {
        let scan = try sweeper(CustomCleaner(name: "x", folder: "~/.gradle/nothing-here")).scan()
        XCTAssertTrue(scan.missing)
        XCTAssertTrue(scan.items.isEmpty)
    }

    func testRunnerPreviewRunAndEstimateOfAFolderCleaner() async throws {
        var config = ScriptRunner.Configuration()
        config.homeDirectory = home
        let runner = ScriptRunner(scriptsDirectory: root, rootClient: FakeRootClient(status: .notRegistered), configuration: config)
        let c = CustomCleaner(id: "custom-test1", name: "Gradle", folder: "~/.gradle/caches", olderThanDays: 30)
        var s = Settings()
        s.customCleaners = [c]
        s.enabledCleaners.insert(c.id)
        CleanerRegistry.install(s.customCleaners)
        defer { CleanerRegistry.install([]) }
        let out = Collector()
        let preview = await runner.preview(c.id, settings: s) { out.add($0) }
        XCTAssertEqual(preview.outcome, .success)
        XCTAssertGreaterThan(preview.bytes ?? 0, 200_000)
        XCTAssertTrue(exists(folder + "/old.log"), "a preview removes nothing")
        XCTAssertTrue(out.lines.contains { $0.hasPrefix("Would free: about") }, "\(out.lines)")
        let estimate = await runner.estimate(c.id, settings: s)
        XCTAssertEqual(estimate, preview.bytes)
        let result = await runner.run(c.id, settings: s) { _ in }
        XCTAssertEqual(result.outcome, .success)
        XCTAssertFalse(exists(folder + "/old.log"))
        XCTAssertTrue(exists(folder + "/new-dir/fresh"))
        XCTAssertTrue(exists(outside + "/precious/keep"))
        // Show script says what it does, read-only.
        let script = runner.script(c.id, settings: s)
        XCTAssertTrue(script.text.contains("never through the root helper"))
        XCTAssertNil(ScriptRunner.userScriptArguments(c.id, settings: s))
    }

    func testRefusedAtRunTimeEvenIfStoredSettingsSayOtherwise() async throws {
        // A cleaner saved by hand-editing the settings (or an older rule set) for a protected folder.
        try FileManager.default.createDirectory(atPath: home + "/Documents/x", withIntermediateDirectories: true)
        try Data(count: 10).write(to: URL(fileURLWithPath: home + "/Documents/x/file"))
        var config = ScriptRunner.Configuration()
        config.homeDirectory = home
        let runner = ScriptRunner(scriptsDirectory: root, rootClient: FakeRootClient(status: .notRegistered), configuration: config)
        let c = CustomCleaner(id: "custom-bad", name: "Bad", folder: "~/Documents/x")
        var s = Settings()
        s.customCleaners = [c]
        CleanerRegistry.install(s.customCleaners)
        defer { CleanerRegistry.install([]) }
        let out = Collector()
        let result = await runner.run(c.id, settings: s) { out.add($0) }
        guard case .failed(let why) = result.outcome else { return XCTFail("\(result.outcome)") }
        XCTAssertTrue(why.contains("personal") || why.contains("your own files"), why)
        XCTAssertTrue(exists(home + "/Documents/x/file"))
    }
}

// MARK: - Commands

final class CustomCommandTests: XCTestCase {
    var root: URL!
    var home: String { root.appendingPathComponent("home").path }

    override func setUpWithError() throws {
        root = try makeTempDir()
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws {
        CleanerRegistry.install([])
        try? FileManager.default.removeItem(at: root)
    }

    func runner() -> ScriptRunner {
        var config = ScriptRunner.Configuration()
        config.homeDirectory = home
        config.previewTimeout = 10
        config.killGrace = 1
        return ScriptRunner(scriptsDirectory: root, rootClient: FakeRootClient(status: .notRegistered), configuration: config)
    }

    func settings(_ c: CustomCleaner) -> Settings {
        var s = Settings()
        s.customCleaners = [c]
        s.enabledCleaners.insert(c.id)
        CleanerRegistry.install(s.customCleaners)
        return s
    }

    func testRunsWithZshFromHomeWithTheMinimalEnvironment() async throws {
        let marker = home + "/ran"
        let c = CustomCleaner(id: "custom-cmd1", name: "Cmd", kind: .command,
                              command: "print -r -- \"$PWD|$HOME|${SECRET_TOKEN:-none}|$ZSH_NAME\"; touch '\(marker)'")
        setenv("SECRET_TOKEN", "leak", 1)
        defer { unsetenv("SECRET_TOKEN") }
        let out = Collector()
        let r = await runner().run(c.id, settings: settings(c)) { out.add($0) }
        XCTAssertEqual(r.outcome, .success, "\(out.lines)")
        XCTAssertTrue(out.lines.contains("\(home)|\(home)|none|zsh"), "\(out.lines)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker))
    }

    func testFailureAndTimeout() async throws {
        let failing = CustomCleaner(id: "custom-cmd2", name: "Fails", kind: .command, command: "echo oops; exit 3")
        let r = await runner().run(failing.id, settings: settings(failing)) { _ in }
        XCTAssertEqual(r.outcome, .failed("exit code 3: oops"))
        // The time limit is in minutes; a sleeping command is cut off by the child-process timeout.
        let spec = runner().commandSpec("sleep 30", timeout: 1)
        let res = await ChildProcess.run(spec) { _ in }
        XCTAssertEqual(res.exit, .timedOut)
    }

    func testACommandCannotBePreviewedAndIsNeverEstimated() async throws {
        let marker = home + "/must-not-exist"
        let c = CustomCleaner(id: "custom-cmd3", name: "Cmd", kind: .command, command: "touch '\(marker)'")
        let s = settings(c)
        let out = Collector()
        let p = await runner().preview(c.id, settings: s) { out.add($0) }
        XCTAssertEqual(p.outcome, .success)
        XCTAssertNil(p.bytes)
        XCTAssertFalse(p.countsInTotal)
        XCTAssertTrue(out.lines.contains { $0.contains("cannot be previewed") })
        XCTAssertTrue(out.lines.contains { $0.contains("touch") }, "the command is shown")
        let estimate = await runner().estimate(c.id, settings: s)
        XCTAssertNil(estimate)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker), "neither preview nor estimate runs the command")
    }

    func testTheUsersPreviewCommandRunsOnlyInAPreview() async throws {
        var c = CustomCleaner(id: "custom-cmd4", name: "Cmd", kind: .command, command: "exit 1")
        c.previewCommand = "echo 'listing'; echo 'Would free: about 2.0 MB (2048 KB)'"
        let out = Collector()
        let p = await runner().preview(c.id, settings: settings(c)) { out.add($0) }
        XCTAssertEqual(p.bytes, 2048 * 1024)
        XCTAssertTrue(out.lines.contains("listing"))
        XCTAssertTrue(out.lines.contains { $0.contains("cannot check that it only reads") })
    }

    func testShowScriptOfACommand() {
        let c = CustomCleaner(id: "custom-cmd5", name: "Cmd", kind: .command, command: "rm -rf ~/.cache/thing")
        let script = ScriptRunner.customScript(c)
        XCTAssertEqual(script.command, "rm -rf ~/.cache/thing")
        XCTAssertTrue(script.text.contains("left out of automatic cleaning"))
        XCTAssertTrue(script.text.contains("never through the root helper"))
    }
}

// MARK: - Options of the built-ins

final class BuiltInOptionsTests: XCTestCase {
    func testOptionsChangeTheScriptsArguments() {
        var s = Settings()
        XCTAssertEqual(ScriptRunner.userScriptArguments(.xcode, settings: s), ["--yes"])
        XCTAssertEqual(ScriptRunner.userScriptArguments(.homebrew, settings: s), ["--yes"])
        XCTAssertEqual(ScriptRunner.userScriptArguments(.pnpm, settings: s), ["--all", "--yes"])
        s.xcodeKeepDerivedDays = 7
        s.brewPruneDays = 30
        s.pnpmKeepStore = true
        XCTAssertEqual(ScriptRunner.userScriptArguments(.xcode, settings: s), ["--yes", "--keep-derived-days", "7"])
        XCTAssertEqual(ScriptRunner.previewArguments(.xcode, settings: s), ["--keep-derived-days", "7", "--dry-run"])
        XCTAssertEqual(ScriptRunner.userScriptArguments(.homebrew, settings: s), ["--yes", "--prune-days", "30"])
        XCTAssertEqual(ScriptRunner.previewArguments(.homebrew, settings: s), ["--prune-days", "30", "--dry-run"])
        XCTAssertEqual(ScriptRunner.userScriptArguments(.pnpm, settings: s), ["--yes"])
        XCTAssertEqual(ScriptRunner.previewArguments(.pnpm, settings: s), ["--dry-run"])
        // With Mole on, the piles it takes are still skipped.
        XCTAssertEqual(ScriptRunner.userScriptArguments(.homebrew, settings: s, moleActive: true),
                       ["--yes", "--prune-days", "30", "--skip", "cleanup"])
    }

    func testMoleSkipsDerivedDataWhileXcodeIsOpenSoTheXcodeStepTakesIt() {
        var s = Settings()
        XCTAssertTrue(ScriptRunner.userScriptArguments(.xcode, settings: s, moleActive: true)!.contains("derived-data"))
        s.moleSkippedPiles = CleanerRegistry.pilesMoleSkips(runningProcesses: ["Xcode", "Finder"])
        XCTAssertEqual(s.moleSkippedPiles, ["derived-data", "device-support"])
        let args = ScriptRunner.userScriptArguments(.xcode, settings: s, moleActive: true)!
        XCTAssertFalse(args.contains("derived-data"))
        XCTAssertFalse(args.contains("device-support"))
        XCTAssertTrue(args.contains("simulator-caches"), "Mole still takes the piles its check does not skip")
        XCTAssertEqual(ScriptRunner.moleKeepPaths(s),
                       ["~/Library/Developer/Xcode/DerivedData", "~/Library/Developer/Xcode/iOS DeviceSupport",
                        "~/Library/Developer/Xcode/watchOS DeviceSupport", "~/Library/Developer/Xcode/tvOS DeviceSupport",
                        "~/Library/Developer/Xcode/visionOS DeviceSupport", "~/Library/Developer/Xcode/xrOS DeviceSupport"])
        XCTAssertTrue(CleanerRegistry.pilesMoleSkips(runningProcesses: ["Finder", "xcodebuildx"]).isEmpty, "exact names only")
    }
}

// MARK: - Mole's keep list in the whitelist

final class MoleKeepListTests: XCTestCase {
    var home: URL!
    override func setUpWithError() throws { home = try makeTempDir() }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: home) }

    var whitelist: String { home.path + "/.config/mole/whitelist" }
    func read() -> String { (try? String(contentsOfFile: whitelist, encoding: .utf8)) ?? "<none>" }

    func testKeepPathsAreAddedNextToTheTrashAndRemovedAfter() throws {
        try FileManager.default.createDirectory(atPath: home.path + "/.config/mole", withIntermediateDirectories: true)
        let original = "# mine\n~/Projects/keep\n"
        try original.write(toFile: whitelist, atomically: true, encoding: .utf8)
        let g = MoleTrashGuard(home: home.path, moleBaseScript: nil, leaveTrash: true,
                               keepPaths: ["~/.cache/huggingface/", "~/Projects/keep", "/opt/data", "bad relative", "~/.cache/huggingface"])
        XCTAssertEqual(g.keepPaths, [home.path + "/.cache/huggingface", home.path + "/Projects/keep", "/opt/data"])
        let change = try g.protect()
        let during = read()
        XCTAssertTrue(during.hasPrefix(original))
        XCTAssertTrue(during.contains(MoleTrashGuard.entryComment + "\n" + home.path + "/.Trash\n"))
        XCTAssertTrue(during.contains(MoleTrashGuard.keepComment + "\n" + home.path + "/.cache/huggingface\n"))
        XCTAssertFalse(during.contains(MoleTrashGuard.keepComment + "\n" + home.path + "/Projects/keep"), "already listed by the user")
        XCTAssertTrue(g.isProtected())
        XCTAssertTrue(g.keepsAll())
        g.restore(change)
        XCTAssertEqual(read(), original)
    }

    func testLeftoversOfACrashedRunAreTakenOut() throws {
        try FileManager.default.createDirectory(atPath: home.path + "/.config/mole", withIntermediateDirectories: true)
        let original = "# mine\n/a\n"
        try original.write(toFile: whitelist, atomically: true, encoding: .utf8)
        let g = MoleTrashGuard(home: home.path, moleBaseScript: nil, leaveTrash: true, keepPaths: ["/opt/data"])
        _ = try g.protect()                    // the app "quits" here: no restore
        g.removeLeftovers()
        XCTAssertEqual(read(), original)
    }

    func testWithoutAWhitelistTheCreatedFileIsDeletedAfter() throws {
        let g = MoleTrashGuard(home: home.path, moleBaseScript: nil, leaveTrash: false, keepPaths: ["/opt/data"])
        let change = try g.protect()
        XCTAssertTrue(read().contains(MoleTrashGuard.keepComment + "\n/opt/data\n"))
        XCTAssertFalse(read().contains(home.path + "/.Trash"), "the Trash is not protected when the setting is off")
        XCTAssertFalse(g.isProtected())
        g.restore(change)
        XCTAssertEqual(read(), "<none>")
        // A crash with only keep entries also leaves nothing behind.
        _ = try g.protect()
        g.removeLeftovers()
        XCTAssertEqual(read(), "<none>")
    }

    func testNothingToAddChangesNothing() throws {
        let g = MoleTrashGuard(home: home.path, moleBaseScript: nil, leaveTrash: false, keepPaths: [])
        XCTAssertEqual(try g.protect(), .none)
        XCTAssertEqual(read(), "<none>")
    }

    func testKeepPathValidation() {
        XCTAssertNil(MoleKeepPaths.problem("~/x"))
        XCTAssertNil(MoleKeepPaths.problem("/x"))
        XCTAssertNil(MoleKeepPaths.problem(""))
        XCTAssertNotNil(MoleKeepPaths.problem("x/y"))
        XCTAssertNotNil(MoleKeepPaths.problem("~x"))
        XCTAssertEqual(MoleKeepPaths.cleaned(["  ~/a ", "~/a", "bad", "", "/b"]), ["~/a", "/b"])
    }
}

// MARK: - The scripts' new options, in a sandbox

final class ScriptOptionTests: XCTestCase {
    var root: URL!
    var home: URL { root.appendingPathComponent("home") }
    var bin: URL { root.appendingPathComponent("bin") }
    var calls: URL { root.appendingPathComponent("calls") }
    var derived: URL { home.appendingPathComponent("Library/Developer/Xcode/DerivedData") }

    override func setUpWithError() throws {
        root = try makeTempDir()
        let fm = FileManager.default
        for d in ["bin", "home/Library/Developer/Xcode/DerivedData/Old-abc/Build", "home/Library/Developer/Xcode/DerivedData/Recent-def/Build",
                  "home/Library/Developer/Xcode/Archives/a"] {
            try fm.createDirectory(at: root.appendingPathComponent(d), withIntermediateDirectories: true)
        }
        try Data(count: 300_000).write(to: derived.appendingPathComponent("Old-abc/Build/big"))
        try Data(count: 300_000).write(to: derived.appendingPathComponent("Recent-def/Build/big"))
        // Old-abc: nothing changed for long; Recent-def: its info.plist changed now.
        for p in ["Old-abc/Build/big", "Old-abc/Build", "Old-abc", "Recent-def/Build/big", "Recent-def/Build", "Recent-def"] {
            var t = [timespec(tv_sec: 1_600_000_000, tv_nsec: 0), timespec(tv_sec: 1_600_000_000, tv_nsec: 0)]
            utimensat(AT_FDCWD, derived.appendingPathComponent(p).path, &t, 0)
        }
        try Data("<plist/>".utf8).write(to: derived.appendingPathComponent("Recent-def/info.plist"))
        fm.createFile(atPath: calls.path, contents: nil)
        let log = #"echo "$(basename "$0") $*" >> '\#(calls.path)'"#
        try writeScript(bin, "xcrun", "exit 1", executable: true)
        try writeScript(bin, "pgrep", "exit 1", executable: true)
        try writeScript(bin, "brew", """
        case "$*" in
          "--cache") echo '\(home.path)/Library/Caches/Homebrew' ;;
          "cleanup --prune=30 --dry-run") echo "Would remove: /x (1.0MB)"; echo "==> This operation would free approximately 1.0MB of disk space." ;;
          *) \(log) ;;
        esac
        """, executable: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    func run(_ script: String, _ args: [String]) async -> (ChildExit, [String]) {
        let env = ["HOME": home.path, "PATH": "\(bin.path):/usr/bin:/bin:/usr/sbin:/sbin"]
        let path = EmbeddedScriptTests.embeddedDir.appendingPathComponent(script).path
        return await ChildProcess.capture(ChildProcess.Spec(executable: "/bin/bash", arguments: [path] + args, environment: env,
                                                            currentDirectory: home.path, timeout: 30))
    }

    func exists(_ p: String) -> Bool { FileManager.default.fileExists(atPath: derived.appendingPathComponent(p).path) }

    func testXcodeKeepsTheDerivedDataOfRecentProjects() async throws {
        let (pexit, preview) = await run("clean_xcode.sh", ["--keep-derived-days", "7", "--dry-run"])
        XCTAssertEqual(pexit, .exited(0), "\(preview)")
        XCTAssertTrue(preview.contains { $0.contains("keeps 1 project(s) changed in the last 7 days") }, "\(preview)")
        let bytes = ScriptRunner.parseWouldFree(preview)?.bytes ?? 0
        XCTAssertGreaterThan(bytes, 250_000)
        XCTAssertLessThan(bytes, 450_000, "only the old project counts")
        XCTAssertTrue(exists("Old-abc/Build/big"), "a preview removes nothing")
        let (exit, lines) = await run("clean_xcode.sh", ["--yes", "--keep-derived-days", "7"])
        XCTAssertEqual(exit, .exited(0), "\(lines)")
        XCTAssertFalse(exists("Old-abc"))
        XCTAssertTrue(exists("Recent-def/Build/big"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.path + "/Library/Developer/Xcode/Archives/a"))
        // Without the option every project goes, as before.
        _ = await run("clean_xcode.sh", ["--yes"])
        XCTAssertFalse(exists("Recent-def"))
        XCTAssertTrue(exists(""), "the DerivedData folder itself stays")
    }

    func testXcodeRejectsAnInvalidDayCount() async {
        for bad in ["-1", "abc", "", "1;rm"] {
            let (exit, _) = await run("clean_xcode.sh", ["--keep-derived-days", bad, "--dry-run"])
            XCTAssertEqual(exit, .exited(2), bad)
        }
        XCTAssertTrue(exists("Old-abc/Build/big"))
    }

    func testBrewPruneDays() async throws {
        let (pexit, preview) = await run("clean_brew.sh", ["--prune-days", "30", "--dry-run"])
        XCTAssertEqual(pexit, .exited(0), "\(preview)")
        XCTAssertTrue(preview.contains("A clean would run: brew cleanup --prune=30"), "\(preview)")
        XCTAssertEqual(ScriptRunner.parseWouldFree(preview)?.bytes, 1024 * 1024)
        let (exit, lines) = await run("clean_brew.sh", ["--yes", "--prune-days", "30"])
        XCTAssertEqual(exit, .exited(0), "\(lines)")
        let recorded = ((try? String(contentsOf: calls, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        XCTAssertEqual(recorded, ["brew cleanup --prune=30"])
        for bad in ["0", "-3", "x", "30;echo"] {
            let (e, _) = await run("clean_brew.sh", ["--prune-days", bad, "--dry-run"])
            XCTAssertEqual(e, .exited(2), bad)
        }
    }
}
