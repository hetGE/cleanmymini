import XCTest
@testable import CleanUpdate

final class ChecksumTests: XCTestCase {
    let hex = String(repeating: "ab12", count: 16)

    /// The `.sha256` files tools/release.sh wrote next to every published zip.
    func testRealReleaseChecksumFiles() throws {
        let folder = Fixtures.releaseFolder
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.hasSuffix(".zip.sha256") }.sorted()
        guard !files.isEmpty else { throw XCTSkip("no release files in build/release") }
        for file in files {
            let zipName = String(file.dropLast(".sha256".count))
            let data = try Data(contentsOf: folder.appendingPathComponent(file))
            let digest = try ChecksumFile.digest(in: data, for: zipName)
            XCTAssertEqual(digest.count, 64, file)
            if FileManager.default.fileExists(atPath: folder.appendingPathComponent(zipName).path) {
                XCTAssertEqual(try ChecksumFile.sha256(of: folder.appendingPathComponent(zipName)), digest, file)
            }
            XCTAssertThrowsError(try ChecksumFile.digest(in: data, for: "CleanMyMini-9.9.9.zip"), file)
        }
    }

    func testFormat() throws {
        XCTAssertEqual(try ChecksumFile.digest(in: Data("\(hex)  CleanMyMini-0.9.0.zip\n".utf8), for: "CleanMyMini-0.9.0.zip"), hex)
        XCTAssertEqual(try ChecksumFile.digest(in: Data("\(hex) *CleanMyMini-0.9.0.zip".utf8), for: "CleanMyMini-0.9.0.zip"), hex)
        for bad in ["\(hex) CleanMyMini-0.9.0.zip", "\(hex.uppercased())  CleanMyMini-0.9.0.zip", "\(hex.dropLast())  CleanMyMini-0.9.0.zip",
                    "\(hex)  CleanMyMini-0.9.0.zip\n\(hex)  other.zip", "", "\(hex)  ./CleanMyMini-0.9.0.zip",
                    "\(hex)  CleanMyMini-0.9.0.zip ", "zz" + hex.dropFirst(2) + "  CleanMyMini-0.9.0.zip"] {
            XCTAssertThrowsError(try ChecksumFile.digest(in: Data(bad.utf8), for: "CleanMyMini-0.9.0.zip"), bad)
        }
    }
}

final class ZipArchiveTests: XCTestCase {
    func check(_ entries: [ZipWriter.Entry]) throws {
        try ZipArchive.check(ZipArchive.entries(in: ZipWriter.make(entries)))
    }

    func testAWellFormedArchivePasses() throws {
        XCTAssertNoThrow(try check(ZipWriter.appEntries()))
        let parsed = try ZipArchive.entries(in: ZipWriter.make(ZipWriter.appEntries()))
        XCTAssertEqual(parsed.map(\.name), ["CleanMyMini.app/", "CleanMyMini.app/Contents/", "CleanMyMini.app/Contents/Info.plist"])
        XCTAssertEqual(parsed.map(\.isDirectory), [true, true, false])
    }

    func testTheRealReleaseZipPasses() throws {
        let zip = try Fixtures.realZip()
        let entries = try ZipArchive.entries(of: zip)
        XCTAssertGreaterThan(entries.count, 10)
        XCTAssertNoThrow(try ZipArchive.check(entries))
    }

    func testUnsafeEntriesAreRefused() {
        let base = ZipWriter.appEntries()
        let cases: [(String, [ZipWriter.Entry])] = [
            ("zip slip", base + [.init(name: "CleanMyMini.app/../../evil.sh", data: Data("x".utf8))]),
            ("zip slip at the top", base + [.init(name: "../evil.sh")]),
            ("absolute", base + [.init(name: "/tmp/evil.sh")]),
            ("dot part", base + [.init(name: "CleanMyMini.app/./Contents/x")]),
            ("empty part", base + [.init(name: "CleanMyMini.app//x")]),
            ("backslash", base + [.init(name: "CleanMyMini.app\\..\\evil")]),
            ("control character", base + [.init(name: "CleanMyMini.app/a\u{01}b")]),
            ("symlink", base + [.init(name: "CleanMyMini.app/Contents/link", data: Data("/etc".utf8), mode: 0o120755)]),
            ("symlink then a file through it", base + [.init(name: "CleanMyMini.app/l", data: Data("/tmp".utf8), mode: 0o120755),
                                                      .init(name: "CleanMyMini.app/l/evil")]),
            ("outside the app", base + [.init(name: "Other.app/Contents/Info.plist")]),
            ("second top item", base + [.init(name: "README")]),
            ("twice, case", base + [.init(name: "CleanMyMini.app/Contents/info.plist")]),
            ("encrypted", base + [.init(name: "CleanMyMini.app/x", encrypted: true)]),
            ("no Info.plist", [.init(name: "CleanMyMini.app/", mode: 0o040755), .init(name: "CleanMyMini.app/x")]),
            ("app is a file", [.init(name: "CleanMyMini.app")]),
            ("wrong app", [.init(name: "Evil.app/", mode: 0o040755), .init(name: "Evil.app/Contents/Info.plist")]),
        ]
        for (label, entries) in cases {
            XCTAssertThrowsError(try check(entries), label)
        }
        XCTAssertThrowsError(try ZipArchive.entries(in: Data("PK not a zip".utf8)))
        XCTAssertThrowsError(try ZipArchive.entries(in: Data()))
    }

    func testUnpackChecksTheTreeAgain() throws {
        let dir = try Fixtures.tempDir("tree")
        let app = dir.appendingPathComponent("CleanMyMini.app/Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: app.appendingPathComponent("Info.plist"))
        XCTAssertNoThrow(try ZipArchive.checkTree(dir))
        try FileManager.default.createSymbolicLink(atPath: app.appendingPathComponent("link").path, withDestinationPath: "/etc")
        XCTAssertThrowsError(try ZipArchive.checkTree(dir))
        try FileManager.default.removeItem(at: app.appendingPathComponent("link"))
        try FileManager.default.linkItem(at: app.appendingPathComponent("Info.plist"), to: dir.appendingPathComponent("hard"))
        XCTAssertThrowsError(try ZipArchive.checkTree(dir), "second top item")
        try FileManager.default.removeItem(at: dir.appendingPathComponent("hard"))
        try FileManager.default.linkItem(at: app.appendingPathComponent("Info.plist"), to: app.appendingPathComponent("hard"))
        XCTAssertThrowsError(try ZipArchive.checkTree(dir), "hard link")
    }

    func testARealToolsSymlinkIsRefusedBeforeUnpacking() throws {
        let dir = try Fixtures.tempDir("ln")
        let app = dir.appendingPathComponent("CleanMyMini.app/Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: app.appendingPathComponent("Info.plist"))
        try FileManager.default.createSymbolicLink(atPath: app.appendingPathComponent("escape").path, withDestinationPath: "../../../..")
        let zip = dir.appendingPathComponent("a.zip")
        Fixtures.zip(dir.appendingPathComponent("CleanMyMini.app"), to: zip)
        let out = try Fixtures.tempDir("out")
        XCTAssertThrowsError(try ZipArchive.unpack(zip, into: out)) { error in
            XCTAssertEqual(error as? ZipArchive.Failure, .unsafeEntry("CleanMyMini.app/Contents/escape", reason: "a symbolic link"))
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: out.path), [])
    }

    func testUnpackTheRealZip() throws {
        let zip = try Fixtures.realZip()
        let out = try Fixtures.tempDir("real")
        let app = try ZipArchive.unpack(zip, into: out)
        XCTAssertEqual(app.lastPathComponent, "CleanMyMini.app")
        XCTAssertTrue(FileManager.default.fileExists(atPath: app.appendingPathComponent("Contents/MacOS/CleanMyMini").path))
    }
}

final class VerifierTests: XCTestCase {
    let verifier = CodeVerifier.release
    let v070 = SemanticVersion("0.7.0")!
    let v069 = SemanticVersion("0.6.9")!

    func testTheRequirementString() {
        XCTAssertEqual(verifier.requirement(identifier: "com.hetge.CleanMyMini"),
                       "anchor apple generic and identifier \"com.hetge.CleanMyMini\" and certificate leaf[subject.OU] = \"7T4C477WWF\" and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists")
    }

    func testTheNotarisedReleasePasses() throws {
        let app = try Fixtures.realApp()
        XCTAssertNoThrow(try verifier.verifyUpdate(at: app, expectedVersion: v070, running: v069))
        XCTAssertTrue(verifier.isReleaseBuild(app))
    }

    func testDowngradeAndSameVersionAreRefused() throws {
        let app = try Fixtures.realApp()
        XCTAssertThrowsError(try verifier.verifyUpdate(at: app, expectedVersion: v070, running: v070)) {
            XCTAssertEqual($0 as? CodeVerifier.Failure, .notNewer(found: "0.7.0", running: "0.7.0"))
        }
        XCTAssertThrowsError(try verifier.verifyUpdate(at: app, expectedVersion: v070, running: SemanticVersion("0.8.0")!)) {
            XCTAssertEqual($0 as? CodeVerifier.Failure, .notNewer(found: "0.7.0", running: "0.8.0"))
        }
        // Offered as 0.9.0 but the download is 0.7.0.
        XCTAssertThrowsError(try verifier.verifyUpdate(at: app, expectedVersion: SemanticVersion("0.9.0")!, running: v069)) {
            XCTAssertEqual($0 as? CodeVerifier.Failure, .wrongVersion(found: "0.7.0", expected: "0.9.0"))
        }
    }

    func testBundleIdentifierMismatchIsRefused() throws {
        let app = try Fixtures.realApp()
        let plist = app.appendingPathComponent("Contents/Info.plist")
        Fixtures.run("/usr/libexec/PlistBuddy", ["-c", "Set :CFBundleIdentifier com.example.Other", plist.path])
        XCTAssertThrowsError(try verifier.verifyUpdate(at: app, expectedVersion: v070, running: v069)) {
            XCTAssertEqual($0 as? CodeVerifier.Failure, .wrongIdentifier("com.example.Other"))
        }
    }

    func testAnotherTeamIsRefused() throws {
        let app = try Fixtures.realApp()
        let other = CodeVerifier(bundleIdentifier: "com.hetge.CleanMyMini", teamIdentifier: "AAAAAAAAAA", nestedCode: [])
        XCTAssertThrowsError(try other.verifyUpdate(at: app, expectedVersion: v070, running: v069)) {
            guard case .badSignature = $0 as? CodeVerifier.Failure else { return XCTFail("\($0)") }
        }
        XCTAssertFalse(other.isReleaseBuild(app))
    }

    func testAdHocSignedIsRefused() throws {
        let app = try Fixtures.realApp()
        let (status, out) = Fixtures.run("/usr/bin/codesign", ["--force", "--sign", "-", app.path])
        XCTAssertEqual(status, 0, out)
        XCTAssertThrowsError(try verifier.verifyUpdate(at: app, expectedVersion: v070, running: v069)) {
            XCTAssertEqual($0 as? CodeVerifier.Failure, .badSignature("The app", status: errSecCSReqFailed))
        }
        XCTAssertFalse(verifier.isReleaseBuild(app))
    }

    func testUnsignedIsRefused() throws {
        let app = try Fixtures.realApp()
        let (status, out) = Fixtures.run("/usr/bin/codesign", ["--remove-signature", app.path])
        XCTAssertEqual(status, 0, out)
        XCTAssertThrowsError(try verifier.verifyUpdate(at: app, expectedVersion: v070, running: v069)) {
            guard case .badSignature("The app", _) = $0 as? CodeVerifier.Failure else { return XCTFail("\($0)") }
        }
    }

    func testModifiedContentIsRefused() throws {
        let app = try Fixtures.realApp()
        let script = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: app.appendingPathComponent("Contents/Resources/scripts").path).first)
        let url = app.appendingPathComponent("Contents/Resources/scripts/\(script)")
        let handle = try FileHandle(forWritingTo: url)
        handle.seekToEndOfFile(); handle.write(Data("\necho changed\n".utf8)); try handle.close()
        XCTAssertThrowsError(try verifier.verifyUpdate(at: app, expectedVersion: v070, running: v069)) {
            guard case .badSignature("The app", _) = $0 as? CodeVerifier.Failure else { return XCTFail("\($0)") }
        }
    }

    func testAReplacedHelperIsRefused() throws {
        let app = try Fixtures.realApp()
        let cli = app.appendingPathComponent("Contents/Helpers/cleanmymini")
        let (status, out) = Fixtures.run("/usr/bin/codesign", ["--force", "--sign", "-", "--identifier", "com.hetge.CleanMyMini.cli", cli.path])
        XCTAssertEqual(status, 0, out)
        // The outer signature seals the helper, so the app's own check fails first.
        XCTAssertThrowsError(try verifier.verifyUpdate(at: app, expectedVersion: v070, running: v069))
        XCTAssertThrowsError(try verifier.checkSignature(cli, identifier: "com.hetge.CleanMyMini.cli", what: "cleanmymini"))
    }

    func testAppleDevelopmentSignedIsRefused() throws {
        guard let identity = Fixtures.appleDevelopmentIdentity() else { throw XCTSkip("no Apple Development identity") }
        let app = try Fixtures.realApp()
        for code in ["Contents/MacOS/CleanMyMiniDaemon", "Contents/Helpers/cleanmymini"] {
            Fixtures.run("/usr/bin/codesign", ["--force", "--options", "runtime", "--sign", identity, app.appendingPathComponent(code).path])
        }
        let (status, out) = Fixtures.run("/usr/bin/codesign", ["--force", "--options", "runtime", "--sign", identity, app.path])
        XCTAssertEqual(status, 0, out)
        XCTAssertEqual(Fixtures.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path]).0, 0, "validly signed, just not Developer ID")
        XCTAssertThrowsError(try verifier.verifyUpdate(at: app, expectedVersion: v070, running: v069)) {
            XCTAssertEqual($0 as? CodeVerifier.Failure, .badSignature("The app", status: errSecCSReqFailed))
        }
        XCTAssertFalse(verifier.isReleaseBuild(app))
    }
}

final class PipelineTests: XCTestCase {
    let zipURL = "https://github.com/hetGE/cleanmymini/releases/download/v0.7.0/CleanMyMini-0.7.0.zip"
    let redirected = "https://objects.githubusercontent.com/release/CleanMyMini-0.7.0.zip"
    var sumURL: String { zipURL + ".sha256" }

    override func setUp() { StubURLProtocol.reset() }

    func offer(zipSize: Int64, sumSize: Int64 = 88) -> ReleaseOffer {
        ReleaseOffer(version: "0.7.0", title: "CleanMyMini 0.7", notes: "", pageURL: URL(string: "https://github.com/hetGE/cleanmymini/releases/tag/v0.7.0")!,
                     publishedAt: nil, zipName: "CleanMyMini-0.7.0.zip", zipURL: URL(string: zipURL)!, zipSize: zipSize,
                     checksumURL: URL(string: sumURL)!, checksumSize: sumSize)
    }

    /// An "installed" copy (an empty bundle in a temporary folder) for the staging folder's volume.
    func installed() throws -> URL {
        let dir = try Fixtures.tempDir("installed")
        let app = dir.appendingPathComponent("CleanMyMini.app")
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try Data("old".utf8).write(to: app.appendingPathComponent("Contents/old-marker"))
        return app
    }

    func pipeline() -> UpdatePipeline { UpdatePipeline(source: .github(), configuration: StubURLProtocol.configuration()) }

    func serve(zip: Data, sum: Data, redirect: Bool = true) {
        if redirect {
            StubURLProtocol.set(zipURL, .init(redirect: URL(string: redirected)!))
            StubURLProtocol.set(redirected, .init(body: zip))
        } else {
            StubURLProtocol.set(zipURL, .init(body: zip))
        }
        StubURLProtocol.set(sumURL, .init(body: sum))
    }

    func testTheRealReleaseIsDownloadedVerifiedAndSwappedIn() async throws {
        let zipFile = try Fixtures.realZip()
        let zip = try Data(contentsOf: zipFile)
        let sum = try Data(contentsOf: Fixtures.releaseFolder.appendingPathComponent("CleanMyMini-0.7.0.zip.sha256"))
        serve(zip: zip, sum: sum)
        let app = try installed()
        let steps = StepLog()
        let staged = try await pipeline().prepare(offer(zipSize: Int64(zip.count), sumSize: Int64(sum.count)),
                                                  running: SemanticVersion("0.6.9")!, installedApp: app) { s, _ in steps.add(s) }
        XCTAssertEqual(steps.steps, [.downloading, .checking, .verifying])
        XCTAssertTrue(StubURLProtocol.requests.contains { $0.url?.absoluteString == redirected })
        try pipeline().install(staged, over: app)
        let plist = try XCTUnwrap(NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")))
        XCTAssertEqual(plist["CFBundleShortVersionString"] as? String, "0.7.0")
        XCTAssertFalse(FileManager.default.fileExists(atPath: app.appendingPathComponent("Contents/old-marker").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.staging.path), "staging removed")
    }

    func expectRefusal(_ offer: ReleaseOffer, running: String = "0.6.9", _ label: String,
                       file: StaticString = #filePath, line: UInt = #line) async throws -> UpdateFailure {
        let app = try installed()
        do {
            _ = try await pipeline().prepare(offer, running: SemanticVersion(running)!, installedApp: app) { _, _ in }
            XCTFail("\(label): not refused", file: file, line: line)
            return UpdateFailure("", notVerified: false)
        } catch let f as UpdateFailure {
            XCTAssertTrue(FileManager.default.fileExists(atPath: app.appendingPathComponent("Contents/old-marker").path), file: file, line: line)
            return f
        }
    }

    func testChecksumMismatchIsRefused() async throws {
        let zip = try Data(contentsOf: Fixtures.realZip())
        let sum = Data("\(String(repeating: "0", count: 64))  CleanMyMini-0.7.0.zip\n".utf8)
        serve(zip: zip, sum: sum)
        let f = try await expectRefusal(offer(zipSize: Int64(zip.count), sumSize: Int64(sum.count)), "sha mismatch")
        XCTAssertEqual(f, UpdateFailure("The download does not match its checksum.", notVerified: true))
    }

    func testChecksumForAnotherFileIsRefused() async throws {
        let zip = try Data(contentsOf: Fixtures.realZip())
        let sum = try Data(contentsOf: Fixtures.releaseFolder.appendingPathComponent("CleanMyMini-0.6.0.zip.sha256"))
        serve(zip: zip, sum: sum)
        let f = try await expectRefusal(offer(zipSize: Int64(zip.count), sumSize: Int64(sum.count)), "other file")
        XCTAssertEqual(f.message, "The checksum file is not as expected.")
    }

    func testOversizedDownloadIsRefused() async throws {
        let small = Data(repeating: 1, count: 1000)
        serve(zip: small + Data(repeating: 2, count: 5000), sum: Data(repeating: 0x30, count: 88), redirect: false)
        var f = try await expectRefusal(offer(zipSize: 1000), "announced larger")
        XCTAssertTrue(f.notVerified, f.message)
        // Length not announced (or announced as expected) but more bytes arrive.
        StubURLProtocol.set(zipURL, .init(body: small + Data(repeating: 2, count: 5000), declaredLength: 1000))
        f = try await expectRefusal(offer(zipSize: 1000), "more than announced")
        XCTAssertTrue(f.notVerified, f.message)
        // Offered as larger than the limit.
        f = try await expectRefusal(offer(zipSize: ReleaseFeed.maxZipBytes + 1), "over the limit")
        XCTAssertEqual(f.message, "The download is not where CleanMyMini expects it.")
    }

    func testRedirectToAnotherHostIsRefused() async throws {
        StubURLProtocol.set(sumURL, .init(body: Data(repeating: 0x30, count: 88)))
        StubURLProtocol.set(zipURL, .init(redirect: URL(string: "https://evil.example/CleanMyMini-0.7.0.zip")!))
        StubURLProtocol.set("https://evil.example/CleanMyMini-0.7.0.zip", .init(body: Data(repeating: 1, count: 10)))
        let f = try await expectRefusal(offer(zipSize: 10), "redirect")
        XCTAssertEqual(f.message, DownloadFailure.redirectRefused("evil.example").description)
        XCTAssertFalse(StubURLProtocol.requests.contains { $0.url?.host == "evil.example" })
    }

    func testWrongHostAndNameAreRefusedBeforeAnyRequest() async throws {
        var o = offer(zipSize: 10)
        o = ReleaseOffer(version: o.version, title: o.title, notes: "", pageURL: o.pageURL, publishedAt: nil, zipName: o.zipName,
                         zipURL: URL(string: "https://evil.example/CleanMyMini-0.7.0.zip")!, zipSize: 10,
                         checksumURL: o.checksumURL, checksumSize: 88)
        var f = try await expectRefusal(o, "wrong host")
        XCTAssertEqual(f.message, "The download is not where CleanMyMini expects it.")
        o = ReleaseOffer(version: "0.7.0", title: "", notes: "", pageURL: o.pageURL, publishedAt: nil, zipName: "Other.zip",
                         zipURL: URL(string: "https://github.com/hetGE/cleanmymini/releases/download/v0.7.0/Other.zip")!, zipSize: 10,
                         checksumURL: URL(string: "https://github.com/hetGE/cleanmymini/releases/download/v0.7.0/Other.zip.sha256")!, checksumSize: 88)
        f = try await expectRefusal(o, "wrong name")
        XCTAssertEqual(f.message, "The download is not where CleanMyMini expects it.")
        XCTAssertTrue(StubURLProtocol.requests.isEmpty)
    }

    func testDowngradeIsRefusedBeforeDownloading() async throws {
        let f = try await expectRefusal(offer(zipSize: 10), running: "0.7.0", "same version")
        XCTAssertEqual(f.message, "The offered version is not newer than this copy.")
        XCTAssertTrue(StubURLProtocol.requests.isEmpty)
    }

    /// Payloads with the right checksum that are not a notarised Developer ID build of this app.
    func testWronglySignedPayloadsAreRefused() async throws {
        let base = try Fixtures.realApp()
        var payloads: [(String, (URL) -> Void)] = [
            ("ad hoc", { Fixtures.run("/usr/bin/codesign", ["--force", "--sign", "-", $0.path]) }),
            ("unsigned", { Fixtures.run("/usr/bin/codesign", ["--remove-signature", $0.path]) }),
            ("bundle id", { Fixtures.run("/usr/libexec/PlistBuddy", ["-c", "Set :CFBundleIdentifier com.example.Evil", $0.appendingPathComponent("Contents/Info.plist").path]) }),
        ]
        if let identity = Fixtures.appleDevelopmentIdentity() {
            payloads.append(("Apple Development", { Fixtures.run("/usr/bin/codesign", ["--force", "--options", "runtime", "--sign", identity, $0.path]) }))
        }
        for (label, change) in payloads {
            StubURLProtocol.reset()
            let dir = try Fixtures.tempDir("payload")
            let app = dir.appendingPathComponent("CleanMyMini.app")
            try FileManager.default.copyItem(at: base, to: app)
            change(app)
            let zip = dir.appendingPathComponent("CleanMyMini-0.7.0.zip")
            Fixtures.zip(app, to: zip)
            let data = try Data(contentsOf: zip)
            let sum = Data("\(try ChecksumFile.sha256(of: zip))  CleanMyMini-0.7.0.zip\n".utf8)
            serve(zip: data, sum: sum)
            let f = try await expectRefusal(offer(zipSize: Int64(data.count), sumSize: Int64(sum.count)), label)
            XCTAssertTrue(f.notVerified, label)
            XCTAssertTrue(f.message.contains("signed") || f.message.contains("different app"), "\(label): \(f.message)")
        }
    }

    func testAZipSlipArchiveIsRefused() async throws {
        let zip = ZipWriter.make(ZipWriter.appEntries() + [.init(name: "CleanMyMini.app/../../../evil", data: Data("x".utf8))])
        let sum = Data("\(SHA.hex(zip))  CleanMyMini-0.7.0.zip\n".utf8)
        serve(zip: zip, sum: sum, redirect: false)
        let f = try await expectRefusal(offer(zipSize: Int64(zip.count), sumSize: Int64(sum.count)), "zip slip")
        XCTAssertTrue(f.message.hasPrefix("The archive has an unsafe entry"), f.message)
    }
}

enum SHA {
    static func hex(_ data: Data) -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try! ChecksumFile.sha256(of: url)
    }
}

final class StepLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _steps: [UpdateStep] = []
    func add(_ s: UpdateStep) { lock.lock(); if _steps.last != s { _steps.append(s) }; lock.unlock() }
    var steps: [UpdateStep] { lock.lock(); defer { lock.unlock() }; return _steps }
}

final class InstallPlaceTests: XCTestCase {
    func testLocations() throws {
        let home = FileManager.default.homeDirectoryForCurrentUser
        XCTAssertEqual(InstallPlace.normalFolders(home: home), ["/Applications", home.appendingPathComponent("Applications").path])
        let dir = try Fixtures.tempDir("place")
        let app = dir.appendingPathComponent("CleanMyMini.app")
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        XCTAssertEqual(InstallPlace.refusal(for: app, home: home, anyLocation: false, allowDevelopmentBuild: true),
                       .unusualLocation(dir.path))
        XCTAssertNil(InstallPlace.refusal(for: app, home: home, anyLocation: true, allowDevelopmentBuild: true))
        XCTAssertEqual(InstallPlace.refusal(for: app, home: home, anyLocation: true, allowDevelopmentBuild: false), .notReleaseBuild)
        XCTAssertEqual(InstallPlace.refusal(for: dir, home: home, anyLocation: true, allowDevelopmentBuild: true), .notABundle)
        XCTAssertEqual(InstallPlace.refusal(for: URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/ABC/d/CleanMyMini.app"),
                                            home: home, anyLocation: true, allowDevelopmentBuild: true), .translocated)
        chmod(dir.path, 0o555)
        defer { chmod(dir.path, 0o755) }
        XCTAssertEqual(InstallPlace.refusal(for: app, home: home, anyLocation: true, allowDevelopmentBuild: true), .notWritable(dir.path))
    }

    func testTheRealReleaseIsARelease() throws {
        let app = try Fixtures.realApp()
        let home = FileManager.default.homeDirectoryForCurrentUser
        XCTAssertNil(InstallPlace.refusal(for: app, home: home, anyLocation: true, allowDevelopmentBuild: false))
    }
}

final class SwapAndRelaunchTests: XCTestCase {
    func testSwapExchangesTheTwoBundles() throws {
        let dir = try Fixtures.tempDir("swap")
        let installed = dir.appendingPathComponent("CleanMyMini.app")
        let new = dir.appendingPathComponent("staging/CleanMyMini.app")
        try FileManager.default.createDirectory(at: installed, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: installed.appendingPathComponent("v"))
        try Data("new".utf8).write(to: new.appendingPathComponent("v"))
        try BundleSwap.swap(installed: installed, with: new)
        XCTAssertEqual(try String(contentsOf: installed.appendingPathComponent("v"), encoding: .utf8), "new")
        XCTAssertEqual(try String(contentsOf: new.appendingPathComponent("v"), encoding: .utf8), "old")
    }

    func testSwapFailureKeepsTheInstalledCopy() throws {
        let dir = try Fixtures.tempDir("swapfail")
        let installed = dir.appendingPathComponent("CleanMyMini.app")
        try FileManager.default.createDirectory(at: installed, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: installed.appendingPathComponent("v"))
        XCTAssertThrowsError(try BundleSwap.swap(installed: installed, with: dir.appendingPathComponent("missing.app")))
        XCTAssertEqual(try String(contentsOf: installed.appendingPathComponent("v"), encoding: .utf8), "old")
    }

    func testStagingIsOnTheSameVolume() throws {
        let dir = try Fixtures.tempDir("vol")
        let app = dir.appendingPathComponent("CleanMyMini.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let staging = try BundleSwap.stagingDirectory(for: app)
        defer { try? FileManager.default.removeItem(at: staging) }
        var a = stat(), b = stat()
        stat(app.path, &a); stat(staging.path, &b)
        XCTAssertEqual(a.st_dev, b.st_dev)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: staging.path), [])
    }

    func testRelauncherWaitsForTheProcessToExit() throws {
        let dir = try Fixtures.tempDir("relaunch")
        let marker = dir.appendingPathComponent("started")
        let sleeper = Process()
        sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleeper.arguments = ["1"]
        try sleeper.run()
        let started = Date()
        // `touch` is not left running, so the relauncher tries again: one try here.
        try Relauncher.spawn(waitingFor: sleeper.processIdentifier, expecting: "/usr/bin/touch", retryAfter: 0.1, tries: 1,
                             command: ["/usr/bin/touch", marker.path])
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path), "ran before the process exited")
        sleeper.waitUntilExit()
        let deadline = Date().addingTimeInterval(5)
        while !FileManager.default.fileExists(atPath: marker.path) && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
        XCTAssertGreaterThan(Date().timeIntervalSince(started), 0.9)
    }

    func testRelauncherArguments() {
        let app = URL(fileURLWithPath: "/Applications/CleanMyMini.app")
        XCTAssertEqual(Relauncher.executablePath(app: app), "/Applications/CleanMyMini.app/Contents/MacOS/CleanMyMini")
        XCTAssertEqual(Relauncher.arguments(waitingFor: 42, expecting: Relauncher.executablePath(app: app),
                                            command: Relauncher.openCommand(app: app)).suffix(6),
                       ["42", "/Applications/CleanMyMini.app/Contents/MacOS/CleanMyMini", "2.0", "3",
                        "/usr/bin/open", "/Applications/CleanMyMini.app"])
        XCTAssertEqual(Relauncher.retryAfter, 2)
        XCTAssertEqual(Relauncher.tries, 3)
        XCTAssertEqual(Relauncher.arguments(waitingFor: 1, expecting: "/x", tries: 0, command: ["/x"])[7], "1", "at least one try")
    }

    /// A command that does not leave the app running is run again, `tries` times in all.
    func testRelauncherTriesAgainWhileTheAppIsNotRunning() throws {
        let dir = try Fixtures.tempDir("relaunch-retry")
        let count = dir.appendingPathComponent("count")
        let launcher = dir.appendingPathComponent("launch.sh")
        try "#!/bin/sh\necho try >> '\(count.path)'\n".write(to: launcher, atomically: true, encoding: .utf8)
        chmod(launcher.path, 0o755)
        let pid = try Relauncher.spawn(waitingFor: 999_999, expecting: dir.appendingPathComponent("NotRunning").path,
                                       retryAfter: 0.2, tries: 3, command: [launcher.path])
        var status: Int32 = 0
        waitpid(pid, &status, 0)
        let lines = (try? String(contentsOf: count, encoding: .utf8))?.split(separator: "\n") ?? []
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual((status >> 8) & 0xff, 1, "gives up after the last try")
    }

    /// Once the app's executable runs, the relauncher stops.
    func testRelauncherStopsOnceTheAppRuns() throws {
        let dir = try Fixtures.tempDir("relaunch-once")
        let count = dir.appendingPathComponent("count")
        let fakeApp = dir.appendingPathComponent("FakeApp")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/sleep"), to: fakeApp)
        let launcher = dir.appendingPathComponent("launch.sh")
        try "#!/bin/sh\necho try >> '\(count.path)'\nexec '\(fakeApp.path)' 3\n".write(to: launcher, atomically: true, encoding: .utf8)
        chmod(launcher.path, 0o755)
        let pid = try Relauncher.spawn(waitingFor: 999_999, expecting: fakeApp.path, retryAfter: 0.5, tries: 3, command: [launcher.path])
        var status: Int32 = 0
        waitpid(pid, &status, 0)
        let lines = (try? String(contentsOf: count, encoding: .utf8))?.split(separator: "\n") ?? []
        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual((status >> 8) & 0xff, 0)
    }
}
