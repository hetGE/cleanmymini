import XCTest
@testable import CleanUpdate

final class SemanticVersionTests: XCTestCase {
    func testParsing() {
        XCTAssertEqual(SemanticVersion("0.8.0"), SemanticVersion(0, 8, 0))
        XCTAssertEqual(SemanticVersion("v1.2.3"), SemanticVersion(1, 2, 3))
        XCTAssertEqual(SemanticVersion("1.0"), SemanticVersion(1, 0, 0))
        XCTAssertEqual(SemanticVersion("2"), SemanticVersion(2, 0, 0))
        XCTAssertEqual(SemanticVersion("1.1.0-beta.2+exp.sha"), SemanticVersion(1, 1, 0, prerelease: ["beta", "2"]))
        for bad in ["", "v", "1.", ".1", "1..2", "1.2.3.4", "01.2.3", "1.2.3-", "1.2.3-01", "1.2.3+", "1.2.x",
                    " 1.2.3", "1.2.3 ", "1.2.3-beta..1", "1.2.3-be ta", "-1.2.3", "1.2.3-ß", "0.7.0-unnotarized/x"] {
            XCTAssertNil(SemanticVersion(bad), bad)
        }
    }

    func testOrdering() {
        let ordered = ["0.1.0", "0.6.9", "0.7.0", "0.7.1", "0.8.0-alpha", "0.8.0-alpha.1", "0.8.0-alpha.beta",
                       "0.8.0-beta", "0.8.0-beta.2", "0.8.0-beta.11", "0.8.0-rc.1", "0.8.0", "0.10.0", "1.0.0", "10.0.0"]
        let versions = ordered.map { SemanticVersion($0)! }
        for i in 0..<versions.count {
            for j in 0..<versions.count {
                XCTAssertEqual(versions[i] < versions[j], i < j, "\(ordered[i]) < \(ordered[j])")
            }
        }
        XCTAssertEqual(SemanticVersion("1.0.0+a"), SemanticVersion("1.0.0+b"))
        XCTAssertEqual(SemanticVersion("0.8.0")!.short, "0.8")
        XCTAssertEqual(SemanticVersion("0.8.1")!.short, "0.8.1")
    }
}

/// Release JSON shaped like GitHub's.
enum FeedFixtures {
    static let download = "https://github.com/hetGE/cleanmymini/releases/download"

    static func release(_ tag: String, draft: Bool = false, prerelease: Bool = false, zipName: String? = nil,
                        zipURL: String? = nil, zipSize: Int64 = 4_318_181, sha: Bool = true, shaURL: String? = nil,
                        shaSize: Int64 = 88, body: String = "- Updates.\n\n## Install\n\n1. Unzip.",
                        htmlURL: String? = nil) -> [String: Any] {
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let zip = zipName ?? "CleanMyMini-\(version).zip"
        var assets: [[String: Any]] = [
            ["name": zip, "size": zipSize, "browser_download_url": zipURL ?? "\(download)/\(tag)/\(zip)",
             "content_type": "application/zip", "state": "uploaded"],
        ]
        if sha {
            assets.append(["name": zip + ".sha256", "size": shaSize,
                           "browser_download_url": shaURL ?? "\(download)/\(tag)/\(zip).sha256"])
        }
        return ["tag_name": tag, "name": "CleanMyMini \(version)", "body": body, "draft": draft, "prerelease": prerelease,
                "html_url": htmlURL ?? "https://github.com/hetGE/cleanmymini/releases/tag/\(tag)",
                "published_at": "2027-01-10T09:00:00Z", "assets": assets, "author": ["login": "someone"]]
    }

    static func data(_ object: Any) -> Data { try! JSONSerialization.data(withJSONObject: object) }
}

final class ReleaseFeedTests: XCTestCase {
    let github = UpdateSource.github()
    let current = SemanticVersion("0.8.0")!

    func verdict(_ releases: [[String: Any]], current: String = "0.8.0", pre: Bool = false) throws -> FeedVerdict {
        let decoded = try ReleaseFeed.decode(FeedFixtures.data(releases.count == 1 ? releases[0] as Any : releases as Any))
        return ReleaseFeed.verdict(decoded, current: SemanticVersion(current)!, includePrereleases: pre, source: github)
    }

    func testNewerReleaseIsOffered() throws {
        guard case .offer(let offer) = try verdict([FeedFixtures.release("v0.9.0")]) else { return XCTFail() }
        XCTAssertEqual(offer.version, "0.9.0")
        XCTAssertEqual(offer.zipName, "CleanMyMini-0.9.0.zip")
        XCTAssertEqual(offer.zipURL.absoluteString, "\(FeedFixtures.download)/v0.9.0/CleanMyMini-0.9.0.zip")
        XCTAssertEqual(offer.checksumURL.lastPathComponent, "CleanMyMini-0.9.0.zip.sha256")
        XCTAssertEqual(offer.title, "CleanMyMini 0.9.0")
        XCTAssertNotNil(offer.publishedAt)
    }

    func testSameAndOlderAreUpToDate() throws {
        XCTAssertEqual(try verdict([FeedFixtures.release("v0.8.0")]), .upToDate(latest: "0.8.0"))
        XCTAssertEqual(try verdict([FeedFixtures.release("v0.7.0")]), .upToDate(latest: "0.7.0"))
        XCTAssertEqual(try verdict([FeedFixtures.release("v0.8.0")], current: "0.8.1"), .upToDate(latest: "0.8.0"))
    }

    func testPrereleasesAndDraftsAreIgnoredUnlessAsked() throws {
        let list = [FeedFixtures.release("v0.9.0", prerelease: true), FeedFixtures.release("v0.9.1-beta.1"),
                    FeedFixtures.release("v1.0.0", draft: true), FeedFixtures.release("v0.8.0")]
        XCTAssertEqual(try verdict(list), .upToDate(latest: "0.8.0"))
        guard case .offer(let pre) = try verdict(list, pre: true) else { return XCTFail() }
        XCTAssertEqual(pre.version, "0.9.1-beta.1")            // drafts never
        XCTAssertEqual(try verdict([FeedFixtures.release("v1.0.0", draft: true)]), .upToDate(latest: nil))
    }

    func testNewestOfAListWins() throws {
        let list = [FeedFixtures.release("v0.9.0"), FeedFixtures.release("v0.10.0"), FeedFixtures.release("v0.9.5")]
        guard case .offer(let o) = try verdict(list) else { return XCTFail() }
        XCTAssertEqual(o.version, "0.10.0")
    }

    func testMissingOrWrongAssetsGiveTheReleasePageOnly() throws {
        func pageOnly(_ r: [String: Any]) throws -> Bool {
            if case .pageOnly = try verdict([r]) { return true }
            return false
        }
        XCTAssertTrue(try pageOnly(FeedFixtures.release("v0.9.0", zipName: "CleanMyMini-0.9.0-unnotarized.zip")), "unnotarized")
        XCTAssertTrue(try pageOnly(FeedFixtures.release("v0.9.0", zipName: "CleanMyMini-0.9.1.zip")), "other version")
        XCTAssertTrue(try pageOnly(FeedFixtures.release("v0.9.0", zipName: "Evil.zip")), "wrong asset name")
        XCTAssertTrue(try pageOnly(FeedFixtures.release("v0.9.0", sha: false)), "no checksum")
        XCTAssertTrue(try pageOnly(FeedFixtures.release("v0.9.0", zipURL: "https://evil.example/CleanMyMini-0.9.0.zip")), "wrong host")
        XCTAssertTrue(try pageOnly(FeedFixtures.release("v0.9.0", zipURL: "http://github.com/hetGE/cleanmymini/releases/download/v0.9.0/CleanMyMini-0.9.0.zip")), "http")
        XCTAssertTrue(try pageOnly(FeedFixtures.release("v0.9.0", zipURL: "https://github.com/other/cleanmymini/releases/download/v0.9.0/CleanMyMini-0.9.0.zip")), "other repository")
        XCTAssertTrue(try pageOnly(FeedFixtures.release("v0.9.0", zipURL: "https://github.com/hetGE/cleanmymini/releases/download/v0.9.0/../../../../x/CleanMyMini-0.9.0.zip")), "dot dot")
        XCTAssertTrue(try pageOnly(FeedFixtures.release("v0.9.0", zipURL: "https://github.com/hetGE/cleanmymini/releases/download/v0.9.0/other.zip")), "url name differs")
        XCTAssertTrue(try pageOnly(FeedFixtures.release("v0.9.0", shaURL: "https://evil.example/CleanMyMini-0.9.0.zip.sha256")), "checksum host")
        XCTAssertTrue(try pageOnly(FeedFixtures.release("v0.9.0", zipSize: ReleaseFeed.maxZipBytes + 1)), "oversized")
        XCTAssertTrue(try pageOnly(FeedFixtures.release("v0.9.0", zipSize: 0)), "empty")
        XCTAssertTrue(try pageOnly(FeedFixtures.release("v0.9.0", shaSize: 5000)), "checksum oversized")
        XCTAssertTrue(try pageOnly(FeedFixtures.release("v0.9.0", zipURL: "https://user:pw@github.com/hetGE/cleanmymini/releases/download/v0.9.0/CleanMyMini-0.9.0.zip")), "credentials")
    }

    func testReleasePageStaysInTheRepository() throws {
        guard case .pageOnly(_, let page, _) = try verdict([FeedFixtures.release("v0.9.0", sha: false, htmlURL: "https://evil.example/")]) else { return XCTFail() }
        XCTAssertEqual(page, github.releasesPage)
    }

    func testMalformedJSONIsAnError() {
        XCTAssertThrowsError(try ReleaseFeed.decode(Data("{".utf8)))
        XCTAssertThrowsError(try ReleaseFeed.decode(Data("{\"name\":\"no tag\"}".utf8)))
        XCTAssertThrowsError(try ReleaseFeed.decode(Data("<html>".utf8)))
    }

    func testRedirectRules() {
        XCTAssertTrue(github.allowsRedirect(to: URL(string: "https://objects.githubusercontent.com/x")!))
        XCTAssertTrue(github.allowsRedirect(to: URL(string: "https://release-assets.githubusercontent.com/x")!))
        XCTAssertTrue(github.allowsRedirect(to: URL(string: "https://github.com/x")!))
        XCTAssertFalse(github.allowsRedirect(to: URL(string: "http://objects.githubusercontent.com/x")!))
        XCTAssertFalse(github.allowsRedirect(to: URL(string: "https://githubusercontent.com.evil.example/x")!))
        XCTAssertFalse(github.allowsRedirect(to: URL(string: "https://evilgithubusercontent.com/x")!))
        XCTAssertFalse(github.allowsRedirect(to: URL(string: "https://.githubusercontent.com/x")!))
        XCTAssertFalse(UpdateSource.local("http://127.0.0.1:8000/feed.json")!.allowsRedirect(to: URL(string: "https://github.com/x")!))
    }

    func testLocalFeedOnlyServesItsOwnFolder() {
        let local = UpdateSource.local("http://127.0.0.1:8765/latest.json")!
        XCTAssertTrue(local.allowsDownload(URL(string: "http://127.0.0.1:8765/CleanMyMini-0.7.0.zip")!))
        XCTAssertFalse(local.allowsDownload(URL(string: "http://127.0.0.1:9999/CleanMyMini-0.7.0.zip")!))
        XCTAssertFalse(local.allowsDownload(URL(string: "https://github.com/hetGE/cleanmymini/releases/download/v1/x.zip")!))
        XCTAssertNil(UpdateSource.local("http://example.com:80/feed.json"))
        XCTAssertNil(UpdateSource.local("relative/feed.json"))
        let file = UpdateSource.local("/tmp/feed/latest.json")!
        XCTAssertTrue(file.allowsDownload(URL(fileURLWithPath: "/tmp/feed/CleanMyMini-0.7.0.zip")))
        XCTAssertFalse(file.allowsDownload(URL(fileURLWithPath: "/tmp/other/CleanMyMini-0.7.0.zip")))
    }
}

final class CheckerTests: XCTestCase {
    let api = "https://api.github.com/repos/hetGE/cleanmymini/releases/latest"

    override func setUp() { StubURLProtocol.reset() }

    func checker(_ current: String = "0.8.0") -> UpdateChecker {
        UpdateChecker(source: .github(), configuration: StubURLProtocol.configuration(), current: SemanticVersion(current)!)
    }

    func testNewerReleaseAndTheRequestSent() async throws {
        StubURLProtocol.set(api, .init(headers: ["ETag": "W/\"abc\""], body: FeedFixtures.data(FeedFixtures.release("v0.9.0"))))
        let (result, cache) = await checker().check(cache: nil)
        guard case .verdict(.offer(let o)) = result else { return XCTFail("\(result)") }
        XCTAssertEqual(o.version, "0.9.0")
        XCTAssertEqual(cache?.etag, "W/\"abc\"")
        let request = try XCTUnwrap(StubURLProtocol.requests.first)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertNil(request.httpBody)
        XCTAssertEqual(request.url?.absoluteString, api)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/vnd.github+json")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(request.value(forHTTPHeaderField: "If-None-Match"))
        let config = StubURLProtocol.configuration()
        XCTAssertEqual(config.httpAdditionalHeaders?["User-Agent"] as? String, "CleanMyMini/0.8.0")
        XCTAssertNil(config.httpCookieStorage)
        XCTAssertNil(config.urlCache)
    }

    func testNotModifiedUsesTheCachedAnswer() async throws {
        let body = FeedFixtures.data(FeedFixtures.release("v0.9.0"))
        let cache = FeedCache(feedURL: api, etag: "\"e1\"", body: body)
        StubURLProtocol.set(api, .init(status: 304))
        let (result, newCache) = await checker().check(cache: cache)
        guard case .verdict(.offer) = result else { return XCTFail("\(result)") }
        XCTAssertEqual(newCache, cache)
        XCTAssertEqual(StubURLProtocol.requests.first?.value(forHTTPHeaderField: "If-None-Match"), "\"e1\"")
    }

    func testSameVersionIsUpToDate() async {
        StubURLProtocol.set(api, .init(body: FeedFixtures.data(FeedFixtures.release("v0.8.0"))))
        let (result, _) = await checker().check(cache: nil)
        XCTAssertEqual(result, .verdict(.upToDate(latest: "0.8.0")))
    }

    func testNotFoundIsQuietlyNoInformation() async {
        // What GitHub answers while the repository is private.
        StubURLProtocol.set(api, .init(status: 404, body: Data(#"{"message":"Not Found","documentation_url":"https://docs.github.com/rest/releases/releases#get-the-latest-release","status":"404"}"#.utf8)))
        let (result, cache) = await checker().check(cache: FeedCache(feedURL: api, etag: "x", body: Data()))
        XCTAssertEqual(result, .noInformation)
        XCTAssertNil(cache)
    }

    func testRateLimit() async {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        StubURLProtocol.set(api, .init(status: 403, headers: ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "1800001800"]))
        var (result, _) = await checker().check(cache: nil, now: now)
        XCTAssertEqual(result, .rateLimited(until: Date(timeIntervalSince1970: 1_800_001_800)))
        StubURLProtocol.set(api, .init(status: 429, headers: ["Retry-After": "120"]))
        (result, _) = await checker().check(cache: nil, now: now)
        XCTAssertEqual(result, .rateLimited(until: now.addingTimeInterval(120)))
        StubURLProtocol.set(api, .init(status: 403))
        (result, _) = await checker().check(cache: nil, now: now)
        guard case .failed = result else { return XCTFail("\(result)") }
    }

    func testMalformedAnswerFails() async {
        StubURLProtocol.set(api, .init(body: Data("not json".utf8)))
        let (result, _) = await checker().check(cache: nil)
        XCTAssertEqual(result, .failed("The release information could not be read."))
        StubURLProtocol.set(api, .init(status: 500))
        let (r2, _) = await checker().check(cache: nil)
        XCTAssertEqual(r2, .failed("GitHub answered 500."))
    }

    func testBackOff() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(CheckSchedule.next(lastAttempt: nil, failures: 0, rateLimitedUntil: nil, now: t0), t0)
        XCTAssertEqual(CheckSchedule.next(lastAttempt: t0, failures: 0, rateLimitedUntil: nil, now: t0), t0.addingTimeInterval(86_400))
        XCTAssertEqual(CheckSchedule.next(lastAttempt: t0, failures: 1, rateLimitedUntil: nil, now: t0), t0.addingTimeInterval(3600))
        XCTAssertEqual(CheckSchedule.next(lastAttempt: t0, failures: 3, rateLimitedUntil: nil, now: t0), t0.addingTimeInterval(4 * 3600))
        XCTAssertEqual(CheckSchedule.next(lastAttempt: t0, failures: 30, rateLimitedUntil: nil, now: t0), t0.addingTimeInterval(86_400))
        let limit = t0.addingTimeInterval(7200)
        XCTAssertEqual(CheckSchedule.next(lastAttempt: t0, failures: 1, rateLimitedUntil: limit, now: t0), limit)
        // Clock set back: the last attempt is "in the future"; wait at most a day from now.
        let future = t0.addingTimeInterval(30 * 86_400)
        XCTAssertEqual(CheckSchedule.next(lastAttempt: future, failures: 0, rateLimitedUntil: nil, now: t0), t0.addingTimeInterval(86_400))
    }

    func testLocalFileFeed() async throws {
        let dir = try Fixtures.tempDir("feed")
        let feed = dir.appendingPathComponent("latest.json")
        var release = FeedFixtures.release("v0.7.0")
        release["assets"] = [["name": "CleanMyMini-0.7.0.zip", "size": 10, "browser_download_url": dir.appendingPathComponent("CleanMyMini-0.7.0.zip").absoluteString],
                             ["name": "CleanMyMini-0.7.0.zip.sha256", "size": 88, "browser_download_url": dir.appendingPathComponent("CleanMyMini-0.7.0.zip.sha256").absoluteString]]
        try FeedFixtures.data(release).write(to: feed)
        let c = UpdateChecker(source: .local(feed.path)!, configuration: .ephemeral, current: SemanticVersion("0.6.9")!)
        let (result, _) = await c.check(cache: nil)
        guard case .verdict(.offer(let o)) = result else { return XCTFail("\(result)") }
        XCTAssertEqual(o.version, "0.7.0")
    }
}

final class ReleaseNotesTests: XCTestCase {
    let changelog = """
    # Changelog

    ## 0.8.0 (build 8) — Stays fresh

    - Checks for updates.
    - One click
      installs them.

    ## 0.7.0 (build 7) — Remote control

    - A command.
    """

    func testChangelogEntry() throws {
        let e = try XCTUnwrap(ReleaseNotes.changelogEntry(changelog, version: SemanticVersion("0.8.0")!))
        XCTAssertEqual(e.title, "Stays fresh")
        XCTAssertEqual(ReleaseNotes.items(e.body), ["Checks for updates.", "One click installs them."])
        XCTAssertEqual(ReleaseNotes.changelogEntry(changelog, version: SemanticVersion("0.7.0")!)?.body, "- A command.")
        XCTAssertNil(ReleaseNotes.changelogEntry(changelog, version: SemanticVersion("0.9.0")!))
    }

    func testDisplayTextStopsAtTheInstallSteps() {
        let body = "## What's new in 0.9.0\n\n- Faster preview.\n<!-- hidden\nnote -->\n- Xcode finds old simulators.\n\n## Install\n\n1. Download"
        XCTAssertEqual(ReleaseNotes.displayText(body), "- Faster preview.\n- Xcode finds old simulators.")
        XCTAssertEqual(ReleaseNotes.items(ReleaseNotes.displayText(body)), ["Faster preview.", "Xcode finds old simulators."])
    }

    /// The repository's own CHANGELOG has an entry for the version in Resources/Info.plist.
    func testTheRepositoryChangelogHasThisVersion() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: root.appendingPathComponent("CHANGELOG.md"), encoding: .utf8)
        let plist = try XCTUnwrap(NSDictionary(contentsOf: root.appendingPathComponent("Resources/Info.plist")))
        let version = try XCTUnwrap(SemanticVersion(plist["CFBundleShortVersionString"] as! String))
        let entry = try XCTUnwrap(ReleaseNotes.changelogEntry(text, version: version))
        XCTAssertFalse(ReleaseNotes.items(entry.body).isEmpty)
    }

    /// The bundled CHANGELOG starts at the first public release: its last entry is 1.0.0, nothing
    /// before it, and every later entry (1.1 on) is newest first.
    func testTheRepositoryChangelogIsTheFirstPublicRelease() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: root.appendingPathComponent("CHANGELOG.md"), encoding: .utf8)
        let entry = try XCTUnwrap(ReleaseNotes.changelogEntry(text, version: SemanticVersion(1, 0, 0)))
        XCTAssertFalse(entry.title.isEmpty)
        let items = ReleaseNotes.items(entry.body)
        XCTAssertGreaterThanOrEqual(items.count, 3)
        XCTAssertFalse(items.contains { $0.hasPrefix("**") || $0.hasPrefix("#") }, "only bullets: \(items)")
        let headings = text.components(separatedBy: "\n").filter { $0.hasPrefix("## ") }
        XCTAssertTrue(headings.last?.hasPrefix("## 1.0.0 ") == true, "\(headings)")
        let versions = headings.compactMap { $0.dropFirst(3).split(separator: " ").first.flatMap { SemanticVersion(String($0)) } }
        XCTAssertEqual(versions.count, headings.count, "\(headings)")
        XCTAssertEqual(versions, versions.sorted(by: >), "newest first")
        for word in ["0.9", "0.8", "private", "until the releases are public", "rehearsal"] {
            XCTAssertFalse(text.lowercased().contains(word), word)
        }
    }

    func testWhatsNewOpensOnlyForUpdatesAfterTheFirstPublicRelease() {
        func opens(_ last: String?, _ running: String, welcome: Bool = false) -> Bool {
            WhatsNewRules.opensAtLaunch(lastLaunched: last.flatMap(SemanticVersion.init), running: SemanticVersion(running)!,
                                        welcomeOpens: welcome)
        }
        XCTAssertFalse(opens(nil, "1.0.0"), "no stored version: a new install, or one from before 0.8")
        XCTAssertFalse(opens("0.9.0", "1.0.0"), "from 0.x: the welcome instead")
        XCTAssertFalse(opens("0.1.0", "1.1.0"))
        XCTAssertFalse(opens("1.0.0", "1.0.0"), "the same version again (1.0.0 build 10 to build 11)")
        XCTAssertTrue(opens("1.0.0", "1.1.0"))
        XCTAssertTrue(opens("1.1.0", "1.1.1"))
        XCTAssertFalse(opens("1.1.0", "1.0.0"), "an older copy")
        XCTAssertFalse(opens("1.0.0-beta.1", "1.0.0"), "a pre-release of 1.0 is before the public release")
        XCTAssertFalse(opens("1.0.0", "1.1.0", welcome: true), "never with the welcome")
    }
}
