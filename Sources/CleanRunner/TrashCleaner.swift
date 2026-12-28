import CleanCore
import Darwin
import Foundation

/// The Trash cleaner: removes only the items directly inside the Trash folder that went there more
/// than `minAgeDays` days ago. Runs as the user, in the app (no script, no root helper).
///
/// When an item went to the Trash: the later of
/// - the date it was added to the Trash folder (`NSURLAddedToDirectoryDateKey`: APFS records it
///   whenever an item is moved into a folder), and
/// - its status change time (`ctime`, which the move also sets, as does any later change).
/// An item with neither is kept. Taking the later date errs towards keeping.
/// Limits: only `~/.Trash` (not `/Volumes/*/.Trashes`); on a file system without added dates only
/// `ctime` counts; an item renamed or retagged inside the Trash starts its count again.
public struct TrashSweeper: Sendable {
    public struct Item: Equatable, Sendable {
        public var name: String
        public var path: String
        public var trashedAt: Date
        public var bytes: Int64
    }

    public struct Scan: Equatable, Sendable {
        /// Items old enough to go, oldest first.
        public var old: [Item]
        /// Items that stay (too recent, or with no date).
        public var keptCount: Int
        public var keptBytes: Int64
        public var oldBytes: Int64 { old.reduce(0) { $0 + $1.bytes } }
    }

    public enum ScanError: Error, Equatable {
        /// The folder cannot be listed (macOS asks for Full Disk Access for the Trash).
        case unreadable(String)
    }

    public let trash: String
    public let minAgeDays: Int
    public var now: @Sendable () -> Date = { Date() }
    /// When an item went to the Trash (tests inject dates; see `trashedDate`).
    public var dateOf: @Sendable (String) -> Date? = TrashSweeper.trashedDate

    public init(trash: String, minAgeDays: Int, now: @escaping @Sendable () -> Date = { Date() },
                dateOf: @escaping @Sendable (String) -> Date? = TrashSweeper.trashedDate) {
        self.trash = trash
        self.minAgeDays = max(1, minAgeDays)
        self.now = now
        self.dateOf = dateOf
    }

    /// Finder's own files in the Trash folder; never removed.
    static let ignored: Set<String> = [".DS_Store", ".localized"]

    var cutoff: Date { now().addingTimeInterval(-Double(minAgeDays) * 86_400) }

    /// When `path` went to the Trash, or nil when that cannot be read.
    public static let trashedDate: @Sendable (String) -> Date? = { path in
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        let ctime = Date(timeIntervalSince1970: Double(st.st_ctimespec.tv_sec) + Double(st.st_ctimespec.tv_nsec) / 1e9)
        let url = URL(fileURLWithPath: path)
        let added = (try? url.resourceValues(forKeys: [.addedToDirectoryDateKey]))?.addedToDirectoryDate
        guard let added else { return ctime }
        return max(added, ctime)
    }

    /// Space an item takes on disk (allocated size, links not followed).
    public static func allocatedBytes(_ path: String) -> Int64 {
        var st = stat()
        guard lstat(path, &st) == 0 else { return 0 }
        if (st.st_mode & S_IFMT) != S_IFDIR { return Int64(st.st_blocks) * 512 }
        var total = Int64(st.st_blocks) * 512
        let url = URL(fileURLWithPath: path)
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isSymbolicLinkKey],
                                                     options: [], errorHandler: { _, _ in true }) else { return total }
        for case let child as URL in e {
            let v = try? child.resourceValues(forKeys: [.totalFileAllocatedSizeKey])
            total += Int64(v?.totalFileAllocatedSize ?? 0)
        }
        return total
    }

    public func scan() throws -> Scan {
        // The Trash folder itself must be a real folder: a link in its place is never followed.
        var lst = stat()
        if lstat(trash, &lst) == 0, (lst.st_mode & S_IFMT) != S_IFDIR { throw ScanError.unreadable(trash) }
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: trash)
        } catch {
            if !FileManager.default.fileExists(atPath: trash) { return Scan(old: [], keptCount: 0, keptBytes: 0) }
            throw ScanError.unreadable(trash)
        }
        let limit = cutoff
        var old: [Item] = []
        var kept = 0
        var keptBytes: Int64 = 0
        for name in names.sorted() where !Self.ignored.contains(name) {
            let path = (trash as NSString).appendingPathComponent(name)
            let bytes = Self.allocatedBytes(path)
            if let date = dateOf(path), date < limit {
                old.append(Item(name: name, path: path, trashedAt: date, bytes: bytes))
            } else {
                kept += 1
                keptBytes += bytes
            }
        }
        old.sort { ($0.trashedAt, $0.name) < ($1.trashedAt, $1.name) }
        return Scan(old: old, keptCount: kept, keptBytes: keptBytes)
    }

    /// Removes the items of `scan.old` that are still old enough and still directly in the Trash.
    /// Returns the names that could not be removed.
    public func remove(_ items: [Item], onOutput: @Sendable (String) -> Void) -> [String] {
        let limit = cutoff
        var failed: [String] = []
        // Everything below works relative to the Trash folder opened without following a link.
        let fd = open(trash, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {
            onOutput("    kept everything: \(trash) is not a real folder")
            return items.map(\.name)
        }
        defer { close(fd) }
        var fst = stat()
        guard fstat(fd, &fst) == 0 else { return items.map(\.name) }
        for item in items {
            // Checked again right before: still in this folder, still old enough.
            guard (item.path as NSString).deletingLastPathComponent == trash,
                  !item.name.contains("/"), !Self.ignored.contains(item.name),
                  let date = dateOf(item.path), date < limit else {
                onOutput("    kept (changed since the listing): \(item.name)")
                continue
            }
            // A link is removed as a link; a folder is emptied fd-relative, never leaving the volume.
            if CustomFolderSweeper.removeEntry(fd, item.name, device: fst.st_dev) {
                onOutput("    removed \(TrashSweeper.size(item.bytes))  \(item.name)")
            } else {
                onOutput("    could not remove \(item.name): \(String(cString: strerror(errno)))")
                failed.append(item.name)
            }
        }
        return failed
    }

    static func size(_ bytes: Int64) -> String {
        let b = Double(max(0, bytes))
        if b >= ByteSize.gb { return String(format: "%7.1f GB", b / ByteSize.gb) }
        return String(format: "%7.1f MB", b / ByteSize.mb)
    }

    static func day(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }
}

extension ScriptRunner {
    func trashSweeper(_ settings: Settings) -> TrashSweeper {
        TrashSweeper(trash: trashDirectory, minAgeDays: settings.trashMinAgeDays)
    }

    static func trashUnreadableLine(_ path: String) -> String {
        "Cannot read \(path): macOS keeps the Trash private. Give CleanMyMini Full Disk Access (Settings › Permissions)."
    }

    /// Lists what the Trash step would remove. Reads only.
    func previewTrash(settings: Settings, onOutput: @escaping @Sendable (String) -> Void) -> PreviewResult {
        let sweeper = trashSweeper(settings)
        onOutput("==> Trash: items trashed more than \(sweeper.minAgeDays) days ago (\(Self.tilde(sweeper.trash, home: home)))")
        let scan: TrashSweeper.Scan
        do {
            scan = try sweeper.scan()
        } catch {
            onOutput(Self.trashUnreadableLine(Self.tilde(sweeper.trash, home: home)))
            return PreviewResult(cleaner: .trash, outcome: .failed("cannot read the Trash"), bytes: nil)
        }
        if scan.old.isEmpty {
            onOutput("Nothing in the Trash is older than \(sweeper.minAgeDays) days.")
        } else {
            onOutput("Would remove \(scan.old.count) item\(scan.old.count == 1 ? "" : "s"), oldest first:")
            for item in scan.old.prefix(40) {
                onOutput("  \(TrashSweeper.size(item.bytes))  trashed \(TrashSweeper.day(item.trashedAt))  \(item.name)")
            }
            if scan.old.count > 40 { onOutput("  … and \(scan.old.count - 40) more") }
        }
        if scan.keptCount > 0 {
            onOutput("Kept: \(scan.keptCount) newer item\(scan.keptCount == 1 ? "" : "s") (\(LogBytes.human(scan.keptBytes))).")
        }
        let kb = scan.oldBytes / 1024
        onOutput("Would free: about \(LogBytes.human(scan.oldBytes)) (\(kb) KB)")
        return PreviewResult(cleaner: .trash, outcome: .success, bytes: scan.oldBytes)
    }

    func runTrash(settings: Settings, onOutput: @escaping @Sendable (String) -> Void) async -> CleanerOutcome {
        let sweeper = trashSweeper(settings)
        onOutput("==> Trash: removing items trashed more than \(sweeper.minAgeDays) days ago")
        let scan: TrashSweeper.Scan
        do {
            scan = try sweeper.scan()
        } catch {
            onOutput(Self.trashUnreadableLine(Self.tilde(sweeper.trash, home: home)))
            return .failed("cannot read the Trash (Full Disk Access)")
        }
        if scan.old.isEmpty {
            onOutput("Nothing in the Trash is older than \(sweeper.minAgeDays) days.")
            return .success
        }
        let failed = sweeper.remove(scan.old, onOutput: onOutput)
        onOutput("Removed \(scan.old.count - failed.count) of \(scan.old.count) items; \(scan.keptCount) newer items kept.")
        return failed.isEmpty ? .success : .failed("\(failed.count) item\(failed.count == 1 ? "" : "s") could not be removed")
    }

    static func tilde(_ path: String, home: String) -> String {
        path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}
