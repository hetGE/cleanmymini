import Darwin
import Foundation

/// File system access that never follows a symbolic link and never leaves the volume it started
/// on. Everything works relative to folders opened with `O_NOFOLLOW`; entries are examined with
/// `fstatat(AT_SYMLINK_NOFOLLOW)` and removed with `unlinkat`, so a link swapped into a path after
/// it was checked is never followed.
public enum SafeFS {
    public static func type(_ st: stat) -> mode_t { st.st_mode & S_IFMT }
    public static func isDirectory(_ st: stat) -> Bool { type(st) == S_IFDIR }
    public static func isRegular(_ st: stat) -> Bool { type(st) == S_IFREG }
    public static func isLink(_ st: stat) -> Bool { type(st) == S_IFLNK }
    /// A socket, FIFO or device node.
    public static func isSpecial(_ st: stat) -> Bool {
        let t = type(st)
        return t == S_IFSOCK || t == S_IFIFO || t == S_IFCHR || t == S_IFBLK
    }

    /// Space an entry takes on disk.
    public static func allocated(_ st: stat) -> Int64 { Int64(st.st_blocks) * 512 }

    /// Space removing this entry frees: nothing for a file with other hard links (the data stays).
    public static func freed(_ st: stat) -> Int64 {
        (!isDirectory(st) && st.st_nlink > 1) ? 0 : allocated(st)
    }

    /// Opens an absolute folder path one component at a time from `/`, each with `O_NOFOLLOW`:
    /// a link anywhere in the path (or in its place) is refused. Returns the descriptor, or the
    /// errno (`ELOOP`/`ENOTDIR` for a link, `ENOENT` when missing).
    public static func openDirectory(_ path: String) -> (fd: Int32, error: Int32) {
        guard path.hasPrefix("/") else { return (-1, EINVAL) }
        var fd = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { return (-1, errno) }
        for part in path.split(separator: "/") where !part.isEmpty {
            if part == "." || part == ".." { close(fd); return (-1, EINVAL) }
            let next = openat(fd, String(part), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            let e = errno
            close(fd)
            guard next >= 0 else { return (-1, e == ENOTDIR ? ELOOP : e) }
            fd = next
        }
        return (fd, 0)
    }

    /// `fstatat` without following a link; nil (with `errno` set) when it fails.
    public static func lstatAt(_ dirfd: Int32, _ name: String) -> stat? {
        var st = stat()
        return fstatat(dirfd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 ? st : nil
    }

    public static func fstatFD(_ fd: Int32) -> stat? {
        var st = stat()
        return fstat(fd, &st) == 0 ? st : nil
    }

    /// The names in an open folder (without `.` and `..`), or the errno.
    public static func names(_ dirfd: Int32) -> (names: [String], error: Int32) {
        let dup = Darwin.dup(dirfd)
        guard dup >= 0 else { return ([], errno) }
        guard let dir = fdopendir(dup) else { let e = errno; close(dup); return ([], e) }
        defer { closedir(dir) }
        rewinddir(dir)
        var out: [String] = []
        while true {
            errno = 0
            guard let ent = readdir(dir) else {
                if errno != 0 { return (out, errno) }
                break
            }
            let name = withUnsafePointer(to: ent.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
            }
            if name == "." || name == ".." { continue }
            out.append(name)
        }
        return (out, 0)
    }

    /// Opens a child folder of `dirfd` without following a link, on `device` only.
    static func openChild(_ dirfd: Int32, _ name: String, device: dev_t) -> Int32? {
        let fd = openat(dirfd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        guard let st = fstatFD(fd), st.st_dev == device else { close(fd); return nil }
        return fd
    }

    // MARK: A whole folder

    /// What is inside a folder, for deciding whether it may go as a whole.
    public struct TreeSummary: Equatable, Sendable {
        public var bytes: Int64 = 0
        /// The latest modification or birth time of the folder and everything in it.
        public var newest: Double = 0
        public var entries = 0
        /// A socket, FIFO or device node somewhere inside.
        public var hasSpecial = false
        public var hasLink = false
        /// Not everything could be looked at (unreadable folder, another volume, time or size
        /// limit): the folder must not be removed as a whole.
        public var incomplete = false
        public var budgetRanOut = false
        /// Absolute paths of the folder and everything in it (filled only when asked for).
        public var paths: [String] = []
    }

    /// Walks the folder `name` in `dirfd` (links not followed, other volumes not entered).
    public static func summarize(_ dirfd: Int32, _ name: String, device: dev_t, deadline: Date,
                                 maxEntries: Int = 200_000) -> TreeSummary {
        var s = TreeSummary()
        guard let st = lstatAt(dirfd, name), isDirectory(st), st.st_dev == device,
              let fd = openChild(dirfd, name, device: device) else {
            s.incomplete = true
            return s
        }
        s.bytes = allocated(st)
        s.newest = StaleRule.newestTime(st)
        s.entries = 1
        walk(fd, device: device, deadline: deadline, maxEntries: maxEntries, depth: 0, into: &s)
        close(fd)
        return s
    }

    private static func walk(_ fd: Int32, device: dev_t, deadline: Date, maxEntries: Int, depth: Int, into s: inout TreeSummary) {
        if depth > 64 { s.incomplete = true; return }
        let (names, error) = names(fd)
        if error != 0 { s.incomplete = true }
        for name in names {
            if s.incomplete && s.budgetRanOut { return }
            if Date() > deadline { s.incomplete = true; s.budgetRanOut = true; return }
            s.entries += 1
            if s.entries > maxEntries { s.incomplete = true; return }
            guard let st = lstatAt(fd, name) else {
                if errno != ENOENT { s.incomplete = true }      // vanished meanwhile: nothing to keep
                continue
            }
            s.newest = max(s.newest, StaleRule.newestTime(st))
            s.bytes += freed(st)
            if isSpecial(st) { s.hasSpecial = true; continue }
            if isLink(st) { s.hasLink = true; continue }
            guard isDirectory(st) else { continue }
            guard st.st_dev == device, let child = openChild(fd, name, device: device) else { s.incomplete = true; continue }
            walk(child, device: device, deadline: deadline, maxEntries: maxEntries, depth: depth + 1, into: &s)
            close(child)
        }
    }

    // MARK: Removing

    public struct Removal: Equatable, Sendable {
        public var bytes: Int64 = 0
        /// Everything went (the folder itself included).
        public var complete = false
        /// Some of it went, then something stopped it (a fresh entry, an error, the time limit).
        public var partly: Bool { !complete && removedEntries > 0 }
        public var removedEntries = 0
        /// The errno of the first failure (EPERM: protected by macOS; EACCES: no permission;
        /// ESTALE: changed since the listing, so nothing was touched; ETIMEDOUT: not enough time).
        public var error: Int32 = 0
    }

    /// Time a removal is given per entry when deciding whether to start (generous: about 20 times
    /// what an unlink takes on an SSD), and at least this much in all.
    static let secondsPerEntry = 0.002
    static let minimumSeconds = 1.0

    /// Removes the folder `name` in `dirfd` with everything in it, only if it is still the folder
    /// that was examined (`device`, `inode`). Right before the first unlink the whole tree is walked
    /// again: it must be fully readable, on this volume, without sockets, FIFOs or device nodes
    /// (unless `allowSpecial`), and stale in every entry; otherwise nothing is deleted. Removal does
    /// not start unless the time left looks enough for the tree's size. While removing, each entry
    /// is checked again; one that turned fresh stays (and so does the folder: `partly`). Links are
    /// removed as links, never followed.
    /// `allowSpecial`: stale sockets and FIFOs inside may go too (a deleted simulator's folder
    /// always holds its dead `syslogsock`).
    public static func removeTree(_ dirfd: Int32, _ name: String, device: dev_t, inode: ino_t,
                                  rule: StaleRule, deadline: Date, allowSpecial: Bool = false) -> Removal {
        var r = Removal()
        guard let st = lstatAt(dirfd, name), isDirectory(st), st.st_dev == device, st.st_ino == inode,
              rule.isStale(st) else { r.error = ESTALE; return r }
        // The last look before anything goes.
        let check = summarize(dirfd, name, device: device, deadline: deadline)
        guard !check.incomplete, allowSpecial || !check.hasSpecial, rule.isStale(newest: check.newest) else {
            r.error = check.budgetRanOut ? ETIMEDOUT : ESTALE
            return r
        }
        guard deadline.timeIntervalSinceNow >= max(minimumSeconds, Double(check.entries) * secondsPerEntry) else {
            r.error = ETIMEDOUT
            return r
        }
        guard let fd = openChild(dirfd, name, device: device) else { r.error = ESTALE; return r }
        guard let fst = fstatFD(fd), fst.st_ino == inode else { close(fd); r.error = ESTALE; return r }
        let emptied = empty(fd, device: device, rule: rule, deadline: deadline, depth: 0, allowSpecial: allowSpecial, into: &r)
        close(fd)
        guard emptied else { return r }
        if unlinkat(dirfd, name, AT_REMOVEDIR) == 0 {
            r.bytes += allocated(st)
            r.removedEntries += 1
            r.complete = true
        } else if r.error == 0 {
            r.error = errno
        }
        return r
    }

    private static func empty(_ fd: Int32, device: dev_t, rule: StaleRule, deadline: Date, depth: Int,
                              allowSpecial: Bool, into r: inout Removal) -> Bool {
        if depth > 64 { return false }
        let (names, error) = names(fd)
        if error != 0 { if r.error == 0 { r.error = error }; return false }
        var all = true
        for name in names {
            if Date() > deadline { if r.error == 0 { r.error = ETIMEDOUT }; return false }
            guard let st = lstatAt(fd, name) else { if errno != ENOENT { all = false }; continue }
            let t = type(st)
            let deviceNode = t == S_IFCHR || t == S_IFBLK
            if deviceNode || (isSpecial(st) && !allowSpecial) || !rule.isStale(st) { all = false; continue }
            if isDirectory(st) {
                guard st.st_dev == device, let child = openChild(fd, name, device: device) else { all = false; continue }
                let done = empty(child, device: device, rule: rule, deadline: deadline, depth: depth + 1,
                                 allowSpecial: allowSpecial, into: &r)
                close(child)
                if done, unlinkat(fd, name, AT_REMOVEDIR) == 0 {
                    r.bytes += allocated(st)
                    r.removedEntries += 1
                } else {
                    if done, r.error == 0 { r.error = errno }
                    all = false
                }
                continue
            }
            // A regular file or a link (removed as the link itself).
            if unlinkat(fd, name, 0) == 0 {
                r.bytes += freed(st)
                r.removedEntries += 1
            } else {
                if r.error == 0 { r.error = errno }
                all = false
            }
        }
        return all
    }

    /// Removes one regular file of `dirfd` if it is still the one examined and still stale.
    /// Returns 0 or the errno (`ESTALE` when it changed).
    public static func removeFile(_ dirfd: Int32, _ name: String, device: dev_t, inode: ino_t, rule: StaleRule) -> Int32 {
        guard let st = lstatAt(dirfd, name), isRegular(st), st.st_dev == device, st.st_ino == inode,
              rule.isStale(st) else { return ESTALE }
        return unlinkat(dirfd, name, 0) == 0 ? 0 : errno
    }

    /// The path a symlink-free absolute path resolves to, with `/var` and `/tmp` spelled as their
    /// `/private` real paths (how the kernel reports open files).
    public static func canonical(_ path: String) -> String {
        var p = path
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        for (short, long) in [("/var/", "/private/var/"), ("/tmp/", "/private/tmp/"), ("/etc/", "/private/etc/")]
        where p.hasPrefix(short) {
            return long + p.dropFirst(short.count)
        }
        if p == "/var" || p == "/tmp" { return "/private" + p }
        return p
    }
}
