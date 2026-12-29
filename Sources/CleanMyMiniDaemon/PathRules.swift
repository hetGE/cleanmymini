import CleanSweep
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
        /// Bundles a run would remove.
        var selected: [String] = []
        /// Redirected paths (symlinks / realpath mismatch): refused, and the run reports failure.
        var skipped: [String] = []
        /// Safe paths that macOS will not let anyone remove (see `protectionReason`).
        /// Left alone, not counted, and not a failure.
        var protected: [String] = []
    }

    /// Entries that mark a "secure" MobileAsset bundle. Such a bundle keeps its model as a
    /// signed cryptex disk image (`AssetData/Restore/*_Cryptex.dmg`) and macOS grafts that
    /// image read-only at `<bundle>/.AssetData`. The grafted tree cannot be deleted by anyone
    /// (rm, and mobileassetd itself, get EROFS "Read-only file system"), so `rm -rf` on the
    /// bundle only strips the image and metadata around the graft: the bundle stays, macOS
    /// then calls it corrupted and downloads it again, and the image's blocks stay in use
    /// while the graft holds it. These bundles are therefore never touched.
    static let secureAssetMarkers = [".AssetData", "SecureAssetData"]

    /// Whether System Integrity Protection guards the file system on this Mac (asked once).
    static let sipProtects: Bool = SystemIntegrity.filesystemProtected() ?? true

    /// Why `item` cannot be removed, or nil when nothing read-only says it is protected.
    /// Never changes anything. The `access` test only means something when run as root
    /// (the daemon); for any other user it fails with EACCES, which is ignored here.
    /// With SIP on, `/System/Library/AssetsV2` carries the `restricted` flag and root gets EPERM:
    /// that is reported as System Integrity Protection, not as a generic refusal (1.1).
    static func protection(_ item: String, sipProtects: Bool = PathRules.sipProtects) -> ProtectionReason? {
        let marker = secureAssetMarkers.contains { lstatMode(item + "/" + $0) != nil }
        let parent = (item as NSString).deletingLastPathComponent
        var accessError: Int32 = 0
        var flags: UInt32 = 0
        for path in [parent, item] {
            flags |= SystemIntegrity.flags(path)
            if accessError == 0, access(path, W_OK) != 0 {
                let e = errno
                if e == EROFS || e == EPERM { accessError = e }
            }
        }
        return ProtectionReason.decide(accessError: accessError, flags: flags, secureMarker: marker, sipProtects: sipProtects)
    }

    static func protectionReason(_ item: String) -> String? { protection(item)?.text }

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
                if !isSafeAssetPath(item, root: root) {
                    result.skipped.append(item)
                } else if protectionReason(item) != nil {
                    result.protected.append(item)
                } else {
                    result.selected.append(item)
                }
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
    /// devices; hard links counted once (like `du`). Directories named in
    /// `skipDirectoryNames` (below the top) are not entered: a secure asset's
    /// `.AssetData` graft shows the contents of a disk image that is already
    /// counted, on the same device, so walking it would count the model twice.
    static func allocatedSize(_ path: String, skipDirectoryNames: Set<String> = []) -> Int64 {
        var total: Int64 = 0
        var seen = Set<String>()
        guard let fts = path.withCString({ p -> UnsafeMutablePointer<FTS>? in
            var paths: [UnsafeMutablePointer<CChar>?] = [UnsafeMutablePointer(mutating: p), nil]
            return fts_open(&paths, FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR, nil)
        }) else { return 0 }
        defer { fts_close(fts) }
        while let ent = fts_read(fts) {
            let info = Int32(ent.pointee.fts_info)
            if info == FTS_D, ent.pointee.fts_level > 0, !skipDirectoryNames.isEmpty,
               let fp = ent.pointee.fts_path, skipDirectoryNames.contains((String(cString: fp) as NSString).lastPathComponent) {
                fts_set(fts, ent, FTS_SKIP)
                continue
            }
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

    /// Size of an asset bundle as a run would free it (grafted views not counted).
    static func assetBundleSize(_ item: String) -> Int64 {
        allocatedSize(item, skipDirectoryNames: Set(secureAssetMarkers.filter { $0.hasPrefix(".") }))
    }

    // MARK: rm error classification

    /// rm reasons that mean macOS protects the file from every user, root included.
    static let protectionErrors: Set<String> = ["Operation not permitted", "Read-only file system"]
    /// rm reasons that only follow from another failure inside the same tree.
    static let consequentialErrors: Set<String> = ["Directory not empty"]

    struct RemovalErrors: Equatable {
        /// Distinct reasons, in first-seen order (consequential ones left out).
        var reasons: [String] = []
        /// True when every reason is a protection error (or there is no reason at all
        /// beyond consequential ones): nothing unexpected went wrong.
        var onlyProtection: Bool { reasons.allSatisfy { protectionErrors.contains($0) } }
    }

    /// Parses `rm` output lines such as `rm: /a/b: Operation not permitted`.
    /// A line that does not have that shape counts as an unexpected reason (the line itself).
    static func classifyRemovalErrors(_ output: String) -> RemovalErrors {
        var result = RemovalErrors()
        for raw in output.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            var reason = line
            if line.hasPrefix("rm: "), let r = line.range(of: ": ", options: .backwards), r.lowerBound > line.index(line.startIndex, offsetBy: 2) {
                reason = String(line[r.upperBound...])
            }
            if consequentialErrors.contains(reason) || result.reasons.contains(reason) { continue }
            result.reasons.append(reason)
        }
        return result
    }

    /// Processes holding the deleted power log database open, from `lsof -n -P +L1 -F pn`. Only an
    /// exact path of that database (or its -wal / -shm) counts: a file of the same name elsewhere
    /// never gets a process stopped (0.9).
    static func powerlogHolders(lsofFields out: String, ownPID: pid_t) -> Set<pid_t> {
        let wanted: Set<String> = [powerlogDB, powerlogDB + "-wal", powerlogDB + "-shm"]
        var pids = Set<pid_t>()
        var current: pid_t = 0
        for line in out.split(separator: "\n") {
            if line.hasPrefix("p") {
                current = pid_t(line.dropFirst()) ?? 0
            } else if line.hasPrefix("n"), current > 1, current != ownPID {
                var name = String(line.dropFirst())
                if name.hasPrefix("/var/") { name = "/private" + name }
                if wanted.contains(name) { pids.insert(current) }
            }
        }
        return pids
    }

    /// Decimal units, as the app shows sizes (CleanCore `ByteSize`).
    static func human(_ bytes: Int64) -> String {
        let b = Double(bytes)
        if b >= 1e9 { return String(format: "%.1f GB", b / 1e9) }
        return String(format: "%.1f MB", b / 1e6)
    }
}
