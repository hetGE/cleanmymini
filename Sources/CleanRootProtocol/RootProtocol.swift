import Foundation

/// XPC interface of the root daemon. Two fixed verbs, no path arguments, by design:
/// the daemon must never be usable to delete or run anything the caller chooses.
@objc public protocol CleanRootXPC {
    /// Power log database. dryRun reports size only. `force` false = only when larger than 1 GB.
    func cleanPowerlog(dryRun: Bool, force: Bool, reply: @escaping (_ exitCode: Int32, _ output: String, _ bytes: Int64) -> Void)
    /// Apple AI system model bundles under /System/Library/AssetsV2. dryRun reports size only.
    func cleanAppleAIAssets(dryRun: Bool, reply: @escaping (_ exitCode: Int32, _ output: String, _ bytes: Int64) -> Void)
    /// Read-only. Whether the daemon can list the directories its two cleaners work in.
    /// `detail` is one human-readable line per directory that could not be read (empty when all can).
    func checkAccess(reply: @escaping (_ powerlogReadable: Bool, _ assetsReadable: Bool, _ detail: String) -> Void)
    func version(reply: @escaping (String) -> Void)
}

public enum CleanRootConstants {
    public static let machServiceName = "com.hetge.CleanMyMini.daemon"
    public static let appBundleID = "com.hetge.CleanMyMini"
    public static let protocolVersion = "2"
}
