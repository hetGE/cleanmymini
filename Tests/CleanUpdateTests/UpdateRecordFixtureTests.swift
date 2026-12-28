import XCTest
@testable import CleanUpdate

/// The updater's record (`CleanMyMini.updates.v1`) as 0.8 wrote it. `UpdaterRecord` itself lives in
/// the app target; its two stored parts that come from this module must keep decoding.
final class UpdateRecordFixtureTests: XCTestCase {
    /// Written by 0.8's `Updater.save()` (JSONEncoder defaults; keys sorted here).
    static let record08 = #"{"cache":{"body":"W3sidGFnX25hbWUiOiJ2MC45LjAifV0=","etag":"W\/\"abc123\"","feedURL":"https:\/\/api.github.com\/repos\/example\/cleanmymini\/releases"},"failures":2,"lastAttempt":788000000,"lastChecked":787999940,"laterUntil":788086400,"notifiedVersion":"0.9.0","offer":{"checksumSize":87,"checksumURL":"https:\/\/github.com\/example\/cleanmymini\/releases\/download\/v0.9.0\/CleanMyMini-0.9.0.zip.sha256","notes":"- Faster\n- Calmer","pageURL":"https:\/\/github.com\/example\/cleanmymini\/releases\/tag\/v0.9.0","publishedAt":787913600,"title":"CleanMyMini 0.9","version":"0.9.0","zipName":"CleanMyMini-0.9.0.zip","zipSize":4500000,"zipURL":"https:\/\/github.com\/example\/cleanmymini\/releases\/download\/v0.9.0\/CleanMyMini-0.9.0.zip"},"rateLimitedUntil":788003600,"skippedVersion":"0.8.5"}"#

    struct Parts: Decodable {
        var cache: FeedCache?
        var offer: ReleaseOffer?
        var failures: Int?
        var lastChecked: Date?
        var skippedVersion: String?
    }

    func testThe08RecordDecodes() throws {
        let p = try JSONDecoder().decode(Parts.self, from: Data(Self.record08.utf8))
        XCTAssertEqual(p.cache?.etag, #"W/"abc123""#)
        XCTAssertEqual(p.cache?.body, Data(#"[{"tag_name":"v0.9.0"}]"#.utf8))
        XCTAssertEqual(p.cache?.feedURL, "https://api.github.com/repos/example/cleanmymini/releases")
        let offer = try XCTUnwrap(p.offer)
        XCTAssertEqual(offer.version, "0.9.0")
        XCTAssertEqual(offer.zipName, "CleanMyMini-0.9.0.zip")
        XCTAssertEqual(offer.zipSize, 4_500_000)
        XCTAssertEqual(offer.checksumSize, 87)
        XCTAssertEqual(offer.publishedAt, Date(timeIntervalSinceReferenceDate: 787_913_600))
        XCTAssertEqual(offer.notes, "- Faster\n- Calmer")
        XCTAssertEqual(p.failures, 2)
        XCTAssertEqual(p.lastChecked, Date(timeIntervalSinceReferenceDate: 787_999_940))
        XCTAssertEqual(p.skippedVersion, "0.8.5")
        // Written back the same way.
        let again = try JSONDecoder().decode(ReleaseOffer.self, from: JSONEncoder().encode(offer))
        XCTAssertEqual(again, offer)
    }
}
