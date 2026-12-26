import Darwin
import Foundation

/// Pure path selection / validation. No deletion happens here.
/// All production paths are compile-time constants; the only way to point
/// these functions elsewhere is the `--self-test` command line path.
enum PathRules {
    // MARK: Constants

    static let assetsRoot = "/System/Library/AssetsV2"
    static let powerlogDir = "/private/var/db/powerlog/Library/PerfPowerTelemetry/BackgroundProcessing"
    static let powerlogDB = powerlogDir + "/CurrentBackgroundProcessingDB.BGSQL"
    static let powerlogRoot = "/private/var/db/powerlog"
    static let powerlogService = "system/com.apple.PerfPowerServices"
    static let powerlogThresholdBytes: Int64 = 1 << 30   // script: size_bytes/1024^3 < MIN_GB(1)

    /// clean-appleai.sh: "$root"/com_apple_MobileAsset_UAF_(Siri_*|FM_*|IF_Planner*|Photos_MagicCleanup|SafariBrowsingAssistant|SummarizationKitConfiguration|TKModelMessages)(N/)
    static func isAssetGroupName(_ name: String) -> Bool {
        let prefix = "com_apple_MobileAsset_UAF_"
        guard name.hasPrefix(prefix) else { return false }
        let rest = String(name.dropFirst(prefix.count))
        if rest.hasPrefix("Siri_") || rest.hasPrefix("FM_") || rest.hasPrefix("IF_Planner") { return true }
        return ["Photos_MagicCleanup", "SafariBrowsingAssistant", "SummarizationKitConfiguration", "TKModelMessages"].contains(rest)
    }

    // MARK: File system helpers

    static func lstatMode(_ path: String) -> mode_t? {
        var st = stat()
        return lstat(path, &st) == 0 ? (st.st_mode & S_IFMT) : nil
    }

    /// stat (follows symlinks), like zsh's `/` glob qualifier.
    static func isDirectoryFollowing(_ path: String) -> Bool {
        var st = stat()
        return stat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
    }

    static func realPath(_ path: String) -> String? {
        guard let r = realpath(path, nil) else { return nil }
        defer { free(r) }
        return String(cString: r)
    }

    static func sortedEntries(_ dir: String) -> [String] {
        // zsh globs skip dot files and sort by name.
        ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
    }

    // MARK: Apple AI asset selection

    struct AssetSelection: Equatable {
        var selected: [String] = []
        var skipped: [String] = []
    }

    /// Safety rule from clean-appleai.sh plus a containment check: an item is
    /// kept only when it is a real directory (not a symlink), its resolved
    /// real path equals the literal path (so no component is a symlink), and
    /// that path is still inside `root`.
    static func isSafeAssetPath(_ item: String, root: String) -> Bool {
        guard lstatMode(item) == S_IFDIR else { return false }
        guard let real = realPath(item), real == item else { return false }
        return real.hasPrefix(root + "/")
    }

    static func selectAssetBundles(root: String) -> AssetSelection {
        var result = AssetSelection()
        for group in sortedEntries(root) where isAssetGroupName(group) {
            let dir = root + "/" + group
            guard isDirectoryFollowing(dir) else { continue }
            var items: [String] = []
            // "$dir"/*.asset(N/)
            items += sortedEntries(dir).filter { $0.hasSuffix(".asset") }.map { dir + "/" + $0 }.filter(isDirectoryFollowing)
            // "$dir"/purpose_*/*.asset(N/)
            for purpose in sortedEntries(dir) where purpose.hasPrefix("purpose_") {
                let pdir = dir + "/" + purpose
                guard isDirectoryFollowing(pdir) else { continue }
                items += sortedEntries(pdir).filter { $0.hasSuffix(".asset") }.map { pdir + "/" + $0 }.filter(isDirectoryFollowing)
            }
            for item in items {
                if isSafeAssetPath(item, root: root) { result.selected.append(item) } else { result.skipped.append(item) }
            }
        }
        return result
    }

    // MARK: Powerlog validation

    enum DBState: Equatable {
        case missing
        case regular(size: Int64)
        case symlink
        case notRegular
    }

    static func powerlogDBState(_ path: String) -> DBState {
        var st = stat()
        guard lstat(path, &st) == 0 else { return .missing }
        switch st.st_mode & S_IFMT {
        case S_IFLNK: return .symlink
        case S_IFREG: return .regular(size: Int64(st.st_size))
        default: return .notRegular
        }
    }

    /// Bytes a run would remove: the DB plus its -wal/-shm, when the DB is
    /// at least 1 GB or `force` is set; otherwise 0.
    static func powerlogWouldRemove(dbSize: Int64, walSize: Int64, shmSize: Int64, force: Bool) -> Int64 {
        (force || dbSize >= powerlogThresholdBytes) ? dbSize + walSize + shmSize : 0
    }

    /// Size of a regular file (not following symlinks), 0 otherwise.
    static func regularFileSize(_ path: String) -> Int64 {
        if case .regular(let s) = powerlogDBState(path) { return s }
        return 0
    }

    // MARK: Sizes

    /// Allocated bytes under `path` without following symlinks or crossing
    /// devices; hard links counted once (like `du`).
    static func allocatedSize(_ path: String) -> Int64 {
        var total: Int64 = 0
        var seen = Set<String>()
        guard let fts = path.withCString({ p -> UnsafeMutablePointer<FTS>? in
            var paths: [UnsafeMutablePointer<CChar>?] = [UnsafeMutablePointer(mutating: p), nil]
            return fts_open(&paths, FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR, nil)
        }) else { return 0 }
        defer { fts_close(fts) }
        while let ent = fts_read(fts) {
            let info = Int32(ent.pointee.fts_info)
            if info == FTS_DP || info == FTS_DNR || info == FTS_ERR || info == FTS_NS { continue }
            guard let st = ent.pointee.fts_statp?.pointee else { continue }
            if st.st_nlink > 1 && (st.st_mode & S_IFMT) != S_IFDIR {
                let key = "\(st.st_dev):\(st.st_ino)"
                if seen.contains(key) { continue }
                seen.insert(key)
            }
            total += Int64(st.st_blocks) * 512
        }
        return total
    }

    static func human(_ bytes: Int64) -> String {
        let kb = Double(bytes) / 1024
        if kb >= 1_048_576 { return String(format: "%.1f GB", kb / 1_048_576) }
        return String(format: "%.1f MB", kb / 1024)
    }
}
