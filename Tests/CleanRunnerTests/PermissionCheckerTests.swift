import CleanCore
@testable import CleanRunner
import XCTest

/// Every mapping of SystemPermissionChecker, with all system lookups faked.
final class PermissionCheckerTests: XCTestCase {
    let home = "/Users/test"

    func checker(root: FakeRootClient = FakeRootClient(status: .enabled),
                 listing: @escaping @Sendable (String) -> SystemPermissionChecker.Listing = { _ in .readable },
                 notifications: SystemPermissionChecker.NotificationStatus = .authorized,
                 login: SystemPermissionChecker.LoginItemStatus = .enabled) -> SystemPermissionChecker {
        SystemPermissionChecker(root: root, listDirectory: listing,
                                notificationStatus: { notifications },
                                loginItemStatus: { login },
                                home: home,
                                now: { Date(timeIntervalSince1970: 1000) })
    }

    func item(_ c: SystemPermissionChecker, _ id: PermissionID, settings: Settings = Settings()) async -> PermissionItem {
        await c.check(settings: settings)[id]!
    }

    func testReportHasOneItemPerIDInOrder() async {
        let r = await checker().check(settings: Settings())
        XCTAssertEqual(r.items.map(\.id), PermissionID.allCases)
        XCTAssertEqual(r.checkedAt, Date(timeIntervalSince1970: 1000))
        XCTAssertTrue(r.isComplete, "\(r.items)")
    }

    // MARK: Root helper

    func testRootHelperMapping() async {
        let enabled = await item(checker(root: FakeRootClient(status: .enabled)), .rootHelper)
        XCTAssertEqual(enabled, PermissionItem(id: .rootHelper, state: .granted))
        let waiting = await item(checker(root: FakeRootClient(status: .requiresApproval)), .rootHelper)
        XCTAssertEqual(waiting.state, .waitingApproval)
        let none = await item(checker(root: FakeRootClient(status: .notRegistered)), .rootHelper)
        XCTAssertEqual(none, PermissionItem(id: .rootHelper, state: .needsAction))
    }

    func testRootHelperUnreachable() async {
        let root = FakeRootClient(status: .unreachable)
        root.versionReply = .failure(.timedOut)
        let item1 = await item(checker(root: root), .rootHelper)
        XCTAssertEqual(item1, PermissionItem(id: .rootHelper, state: .needsAction, detail: SystemPermissionChecker.unreachableDetail))
        XCTAssertEqual(SystemPermissionChecker.unreachableDetail, "Helper is registered but not answering")
    }

    func testRootHelperOlderVersion() async {
        let root = FakeRootClient(status: .unreachable)
        root.versionReply = .success("1")
        let i = await item(checker(root: root), .rootHelper)
        XCTAssertEqual(i, PermissionItem(id: .rootHelper, state: .needsAction,
                                         detail: "Helper is an older version; turn it off and on again"))
    }

    // MARK: Helper disk access

    func testHelperDiskUnknownUnlessHelperEnabled() async {
        for status in [RootDaemonStatus.notRegistered, .requiresApproval, .unreachable] {
            let root = FakeRootClient(status: status)
            let i = await item(checker(root: root), .helperFullDisk)
            XCTAssertEqual(i.state, .unknown, "\(status)")
            XCTAssertFalse(root.recorded.contains("checkAccess"), "no access check while \(status)")
        }
    }

    func testHelperDiskGrantedWhenBothReadable() async {
        let i = await item(checker(), .helperFullDisk)
        XCTAssertEqual(i, PermissionItem(id: .helperFullDisk, state: .granted))
    }

    func testHelperDiskNeedsActionWithDaemonDetail() async {
        let root = FakeRootClient(status: .enabled)
        root.accessReply = .success(RootAccess(powerlogReadable: false, assetsReadable: true,
                                               detail: "Cannot list /private/var/db/powerlog/x: Operation not permitted"))
        let i = await item(checker(root: root), .helperFullDisk)
        XCTAssertEqual(i, PermissionItem(id: .helperFullDisk, state: .needsAction,
                                         detail: "Cannot list /private/var/db/powerlog/x: Operation not permitted"))

        root.accessReply = .success(RootAccess(powerlogReadable: true, assetsReadable: false, detail: "a\nb"))
        let first = await item(checker(root: root), .helperFullDisk)
        XCTAssertEqual(first.detail, "a", "one line only")
    }

    func testHelperDiskUnknownWhenCheckFails() async {
        let root = FakeRootClient(status: .enabled)
        root.accessReply = .failure(.connection("invalidated"))
        let i = await item(checker(root: root), .helperFullDisk)
        XCTAssertEqual(i.state, .unknown)
    }

    // MARK: App disk access

    func testAppDiskGrantedWhenListableOrMissing() async {
        let ok = await item(checker(listing: { _ in .readable }), .appFullDisk)
        XCTAssertEqual(ok, PermissionItem(id: .appFullDisk, state: .granted))
        let missing = await item(checker(listing: { _ in .missing }), .appFullDisk)
        XCTAssertEqual(missing.state, .granted)
        let other = await item(checker(listing: { _ in .failed(EIO) }), .appFullDisk)
        XCTAssertEqual(other.state, .granted, "only EPERM/EACCES is a permission problem")
    }

    func testAppDiskDeniedNamesTheDirectory() async {
        let c = checker(listing: { $0.hasSuffix("/Biome/streams") ? .denied : .readable })
        let i = await item(c, .appFullDisk)
        XCTAssertEqual(i, PermissionItem(id: .appFullDisk, state: .needsAction, detail: "Cannot list ~/Library/Biome/streams"))
    }

    func testAppDiskChecksBiomeAndItsSubdirectories() async {
        let seen = Collector()
        _ = await item(checker(listing: { seen.add($0); return .readable }), .appFullDisk)
        XCTAssertEqual(seen.lines.first, "/Users/test/Library/Biome")
        XCTAssertTrue(seen.lines.contains("/Users/test/Library/Biome/streams/restricted"))
        XCTAssertEqual(seen.lines.count, 1 + AppleAIUserPaths.biomeSubdirs.count)
    }

    func testAppDiskNotNeededWhenAppleAIOff() async {
        var s = Settings()
        s.enabledCleaners.remove(.appleAI)
        let i = await item(checker(listing: { _ in .denied }), .appFullDisk, settings: s)
        XCTAssertEqual(i, PermissionItem(id: .appFullDisk, state: .notNeeded))
    }

    // MARK: Notifications

    func testNotificationsMapping() async {
        let cases: [(SystemPermissionChecker.NotificationStatus, PermissionItem)] = [
            (.authorized, PermissionItem(id: .notifications, state: .granted)),
            (.provisional, PermissionItem(id: .notifications, state: .granted)),
            (.notDetermined, PermissionItem(id: .notifications, state: .needsAction)),
            (.denied, PermissionItem(id: .notifications, state: .needsAction, detail: "Turned off in System Settings")),
        ]
        for (status, expected) in cases {
            let i = await item(checker(notifications: status), .notifications)
            XCTAssertEqual(i, expected, "\(status)")
        }
        let unavailable = await item(checker(notifications: .unavailable), .notifications)
        XCTAssertEqual(unavailable.state, .unknown)
    }

    // MARK: Launch at login

    func testLaunchAtLoginMapping() async {
        let cases: [(SystemPermissionChecker.LoginItemStatus, PermissionState)] = [
            (.enabled, .granted), (.requiresApproval, .waitingApproval), (.notRegistered, .needsAction), (.notFound, .needsAction),
        ]
        for (status, expected) in cases {
            let i = await item(checker(login: status), .launchAtLogin)
            XCTAssertEqual(i.state, expected, "\(status)")
        }
        var off = Settings()
        off.launchAtLogin = false
        let notNeeded = await item(checker(login: .notRegistered), .launchAtLogin, settings: off)
        XCTAssertEqual(notNeeded.state, .notNeeded)
    }

    // MARK: Real directory listing (read-only, temp dirs only)

    func testListDirectoryOnRealFileSystem() throws {
        let dir = try makeTempDir()
        defer { chmod(dir.path, 0o755); try? FileManager.default.removeItem(at: dir) }
        XCTAssertEqual(SystemPermissionChecker.listDirectory(dir.path), .readable)
        XCTAssertEqual(SystemPermissionChecker.listDirectory(dir.path + "/nope"), .missing)
        XCTAssertEqual(chmod(dir.path, 0), 0)
        XCTAssertEqual(SystemPermissionChecker.listDirectory(dir.path), .denied)
    }
}
