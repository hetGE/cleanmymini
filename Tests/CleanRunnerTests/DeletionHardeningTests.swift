import CleanCore
@testable import CleanRunner
import Darwin
import XCTest

/// 0.9 bug hunt: delete paths that could reach past what the user asked for.
final class DeletionHardeningTests: XCTestCase {
    func testKeepPathsMoleWouldIgnoreAreRefused() {
        for p in ["~/code//build", "~/Library/Caches/a/../b", "~/Library/Caches/my..cache", "~/x\tTab/y"] {
            XCTAssertNotNil(MoleKeepPaths.problem(p), p)
        }
        XCTAssertNil(MoleKeepPaths.problem("~/code/build/"))
        XCTAssertFalse(MoleTrashGuard.moleAccepts("/Users/me//x"))
        XCTAssertTrue(MoleTrashGuard.moleAccepts("/Users/me/x y"))
    }
    func testTrailingSlashHomeGivesASingleSlashTrashEntry() {
        XCTAssertEqual(MoleTrashGuard(home: "/Users/me/", moleBaseScript: nil).trashPath, "/Users/me/.Trash")
    }
    func testSymlinkedTrashIsNeverFollowed() throws {
        let base = (ProcessInfo.processInfo.environment["AUDIT_TMP"] ?? NSTemporaryDirectory()) + "/trashfix-\(UUID().uuidString)"
        let fm = FileManager.default
        try fm.createDirectory(atPath: base + "/Important", withIntermediateDirectories: true)
        fm.createFile(atPath: base + "/Important/thesis.pdf", contents: Data("x".utf8))
        try fm.createSymbolicLink(atPath: base + "/.Trash", withDestinationPath: base + "/Important")
        defer { try? fm.removeItem(atPath: base) }
        let s = TrashSweeper(trash: base + "/.Trash", minAgeDays: 1, dateOf: { _ in Date(timeIntervalSince1970: 0) })
        XCTAssertThrowsError(try s.scan())
        let item = TrashSweeper.Item(name: "thesis.pdf", path: base + "/.Trash/thesis.pdf", trashedAt: .distantPast, bytes: 1)
        XCTAssertEqual(s.remove([item], onOutput: { _ in }), ["thesis.pdf"])
        XCTAssertTrue(fm.fileExists(atPath: base + "/Important/thesis.pdf"))
    }
}
