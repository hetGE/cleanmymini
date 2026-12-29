import Foundation

/// XPC interface of the root daemon. Three fixed verbs, no path arguments, by design:
/// the daemon must never be usable to delete or run anything the caller chooses.
@objc public protocol CleanRootXPC {
    /// Power log database. dryRun reports size only. `force` false = only when larger than 1 GB.
    func cleanPowerlog(dryRun: Bool, force: Bool, reply: @escaping (_ exitCode: Int32, _ output: String, _ bytes: Int64) -> Void)
    /// Apple AI system model bundles under /System/Library/AssetsV2. dryRun reports size only.
    func cleanAppleAIAssets(dryRun: Bool, reply: @escaping (_ exitCode: Int32, _ output: String, _ bytes: Int64) -> Void)
    /// System leftovers (1.1, protocol 4): stale files in the helper's fixed system folders. The
    /// app passes only the age (exactly 1, 7 or 30 days; anything else is refused with exit code
    /// 2), whether the unified log store's archives are included, and dryRun. `report` is a JSON
    /// `SystemSweepReport` (CleanSweep): per folder, files and bytes, kept, skipped, denied and
    /// protected counts, and whether its time budget ran out.
    func cleanSystemLeftovers(staleDays: Int, includeLogStore: Bool, dryRun: Bool,
                              reply: @escaping (_ exitCode: Int32, _ report: String) -> Void)
    /// Read-only. Whether the daemon can list the directories its two cleaners work in.
    /// `detail` is one human-readable line per directory that could not be read (empty when all can).
    func checkAccess(reply: @escaping (_ powerlogReadable: Bool, _ assetsReadable: Bool, _ detail: String) -> Void)
    func version(reply: @escaping (String) -> Void)
}

public enum CleanRootConstants {
    public static let machServiceName = "com.hetge.CleanMyMini.daemon"
    public static let appBundleID = "com.hetge.CleanMyMini"
    public static let protocolVersion = "4"
}
