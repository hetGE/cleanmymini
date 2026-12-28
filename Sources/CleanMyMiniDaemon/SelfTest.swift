import Darwin
import Foundation

/// `CleanMyMiniDaemon --self-test <fixture-root>`
///
/// Runs the same selection/validation code the XPC verbs use, against
///   <fixture-root>/AssetsV2                       (stands in for /System/Library/AssetsV2)
///   <fixture-root>/powerlog/CurrentBackgroundProcessingDB.BGSQL
/// and prints one line per decision. Dry run only: nothing is deleted.
/// This is the ONLY way to point the logic away from its compile-time paths.
enum SelfTest {
    static func run(_ fixtureArg: String?) -> Int32 {
        if geteuid() == 0 {
            print("ERROR self-test refuses to run as root")
            return 3
        }
        guard let fixtureArg, let fixture = PathRules.realPath(fixtureArg),
              PathRules.lstatMode(fixture) == S_IFDIR else {
            print("ERROR usage: --self-test <existing fixture directory>")
            return 2
        }
        if fixture == "/" || fixture.hasPrefix("/System") || fixture.hasPrefix("/private/var/db") {
            print("ERROR refusing system location as fixture")
            return 2
        }

        let root = fixture + "/AssetsV2"
        let selection = PathRules.selectAssetBundles(root: root)
        for s in selection.selected { print("SELECT \(s)") }
        for s in selection.skipped { print("SKIP \(s)") }
        for s in selection.protected { print("PROTECTED \(s)") }
        // Pure string logic used after a failed rm, exercised on fixed samples.
        let samples = [
            "rm: /x/a/.AssetData/f: Read-only file system\nrm: /x/a/.AssetData: Directory not empty\nrm: /x/a: Directory not empty",
            "rm: /x/b: Operation not permitted",
            "rm: /x/c/f: Device not configured\nrm: /x/c: Operation not permitted",
        ]
        for (i, sample) in samples.enumerated() {
            let c = PathRules.classifyRemovalErrors(sample)
            print("CLASSIFY \(i) protection=\(c.onlyProtection) reasons=\(c.reasons.joined(separator: "|"))")
        }
        let lsof = "p120\nn/tmp/CurrentBackgroundProcessingDB.BGSQL\np121\nn\(PathRules.powerlogDB)\np122\nn/var/db/powerlog/Library/PerfPowerTelemetry/BackgroundProcessing/CurrentBackgroundProcessingDB.BGSQL-wal\np1\nn\(PathRules.powerlogDB)\n"
        print("HOLDERS " + PathRules.powerlogHolders(lsofFields: lsof, ownPID: 999).sorted().map(String.init).joined(separator: ","))
        print("SUMMARY " + AppleAIAssetsTask.summary(removedCount: 14, removedBytes: 585_441_280, protectedCount: 4,
                                                    protectedReasons: ["Read-only file system"], failedCount: 0, failedReasons: []))
        let reply = AppleAIAssetsTask.run(dryRun: true, root: root)
        print("ASSETS_EXIT \(reply.exitCode)")
        print("ASSETS_BYTES \(reply.bytes)")

        let db = fixture + "/powerlog/CurrentBackgroundProcessingDB.BGSQL"
        switch PathRules.powerlogDBState(db) {
        case .missing: print("POWERLOG missing")
        case .symlink: print("POWERLOG symlink")
        case .notRegular: print("POWERLOG notRegular")
        case .regular(let size):
            let wal = PathRules.regularFileSize(db + "-wal")
            let shm = PathRules.regularFileSize(db + "-shm")
            print("POWERLOG regular \(size)")
            print("POWERLOG_WOULD_REMOVE \(PathRules.powerlogWouldRemove(dbSize: size, walSize: wal, shmSize: shm, force: false))")
            print("POWERLOG_WOULD_REMOVE_FORCE \(PathRules.powerlogWouldRemove(dbSize: size, walSize: wal, shmSize: shm, force: true))")
        }
        let access = AccessCheck.run(powerlogDir: fixture + "/powerlog", assetsRoot: root)
        print("ACCESS powerlog=\(access.powerlogReadable) assets=\(access.assetsReadable)")
        for line in access.detail.split(separator: "\n") { print("ACCESS_DETAIL \(line)") }
        print("TEAM \(ownTeamIdentifier() ?? "none")")
        return 0
    }
}
