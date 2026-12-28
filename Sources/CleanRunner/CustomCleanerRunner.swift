import CleanCore
import Darwin
import Foundation

/// "Empty a folder", the default kind of custom cleaner. Runs in the app as the user (no shell, no
/// script, never the root helper). Removes only the items directly inside the folder; the folder
/// stays. Before every scan and removal the folder rules (`CustomFolderRules`) are checked again on
/// the real path, and each item is checked again just before it goes:
/// - still directly in the same folder (same device and inode as when listed), not a mount point,
/// - still matching the name pattern and still old enough (newest modification date inside it),
/// - links are removed as links: nothing is followed, not the folder's items and not inside them.
public struct CustomFolderSweeper: Sendable {
    public struct Item: Equatable, Sendable {
        public var name: String
        public var path: String
        /// Newest modification date of the item and everything in it (nil: too large to tell, kept).
        public var newest: Date?
        public var bytes: Int64
        var device: dev_t
        var inode: ino_t
    }

    public struct Scan: Equatable, Sendable {
        /// The real path that was listed.
        public var folder: String
        /// Items a run removes, largest first.
        public var items: [Item]
        public var keptCount: Int
        public var keptBytes: Int64
        /// The folder does not exist (nothing to do).
        public var missing: Bool
        var device: dev_t
        var inode: ino_t
        public var bytes: Int64 { items.reduce(0) { $0 + $1.bytes } }
    }

    public enum ScanError: Error, Equatable {
        case refused(CustomFolderRefusal)
        case unreadable(String)
    }

    public let cleaner: CustomCleaner
    public let home: String
    /// The other custom folders (name, folder), for "already handled by".
    public let others: [(name: String, folder: String)]
    public var now: @Sendable () -> Date = { Date() }
    /// More entries than this inside one item: its age cannot be told cheaply, so it is kept.
    public var walkLimit = 200_000

    public init(cleaner: CustomCleaner, home: String, others: [(name: String, folder: String)] = [],
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.cleaner = cleaner; self.home = home; self.others = others; self.now = now
    }

    var rules: CustomFolderRules { CustomFolderRules(home: home) }

    /// The folder's real path, or the rule it breaks.
    public func resolve() -> Result<String, CustomFolderRefusal> {
        if let r = rules.check(cleaner.folder, buildFolderConfirmed: cleaner.isBuildFolder, otherFolders: others) {
            return .failure(r)
        }
        guard let lexical = rules.expanded(cleaner.folder) else {
            return .failure(CustomFolderRefusal(.notAbsolute, "Enter a path that starts with ~/ (your home folder) or /."))
        }
        guard let real = CustomFolderRules.realPath(lexical) else {
            return .failure(CustomFolderRefusal(.unresolvable, "This path goes through links that cannot be followed safely, so it is never emptied."))
        }
        return .success(real)
    }

    var cutoff: Date? { cleaner.olderThanDays.map { now().addingTimeInterval(-Double($0) * 86_400) } }

    func matchesPattern(_ name: String) -> Bool {
        guard let p = cleaner.namePattern?.trimmingCharacters(in: .whitespaces), !p.isEmpty else { return true }
        return fnmatch(p, name, FNM_CASEFOLD) == 0
    }

    /// Size on disk and newest modification date of `path` and everything in it (links not followed).
    func measure(_ path: String, st: stat) -> (bytes: Int64, newest: Date?) {
        var bytes = Int64(st.st_blocks) * 512
        var newest: Date = Self.mtime(st)
        guard (st.st_mode & S_IFMT) == S_IFDIR else { return (bytes, newest) }
        guard let e = FileManager.default.enumerator(at: URL(fileURLWithPath: path),
                                                     includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .contentModificationDateKey],
                                                     options: [], errorHandler: { _, _ in true }) else { return (bytes, newest) }
        var count = 0
        var tooMany = false
        for case let child as URL in e {
            count += 1
            if count > walkLimit { tooMany = true; break }
            var cst = stat()
            guard lstat(child.path, &cst) == 0 else { continue }
            bytes += Int64(cst.st_blocks) * 512
            let m = Self.mtime(cst)
            if m > newest { newest = m }
            // The enumerator lists a link and does not descend into it; a link is measured as itself.
        }
        return (bytes, tooMany ? nil : newest)
    }

    static func mtime(_ st: stat) -> Date {
        Date(timeIntervalSince1970: Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9)
    }

    func oldEnough(_ newest: Date?) -> Bool {
        guard let limit = cutoff else { return true }
        guard let newest else { return false }
        return newest < limit
    }

    /// Opens the checked folder itself: no link followed in its last component, a folder, and the
    /// kernel's own path for it is the real path that passed the rules (so no link earlier in the path
    /// changed since). The caller closes it. Everything below works relative to this handle.
    static func openChecked(_ real: String) -> Int32? {
        let fd = open(real, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN) + 1)
        guard fcntl(fd, F_GETPATH, &buf) != -1,
              CustomFolderRules.fold(String(cString: buf)) == CustomFolderRules.fold(real) else {
            close(fd)
            return nil
        }
        return fd
    }

    /// The names in an open folder (not "." or ".."); the handle stays open.
    static func names(in fd: Int32) -> [String]? {
        let copy = dup(fd)
        guard copy >= 0, let dir = fdopendir(copy) else { return nil }
        defer { closedir(dir) }
        var out: [String] = []
        while let e = readdir(dir) {
            let name = withUnsafePointer(to: &e.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
            }
            if name != "." && name != ".." { out.append(name) }
        }
        return out
    }

    /// Removes one entry of an open folder: a file or link with `unlinkat` (a link itself, never what
    /// it points to); a folder by opening it without following links, emptying it the same way and
    /// removing it. Never enters another volume. Returns false when anything could not go.
    static func removeEntry(_ parent: Int32, _ name: String, device: dev_t) -> Bool {
        var st = stat()
        guard fstatat(parent, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { return errno == ENOENT }
        guard (st.st_mode & S_IFMT) == S_IFDIR else { return unlinkat(parent, name, 0) == 0 }
        guard st.st_dev == device else { return false }
        let fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return false }
        var opened = stat()
        guard fstat(fd, &opened) == 0, opened.st_dev == st.st_dev, opened.st_ino == st.st_ino,
              let children = names(in: fd) else { close(fd); return false }
        var ok = true
        for child in children where !removeEntry(fd, child, device: device) { ok = false }
        close(fd)
        return ok && unlinkat(parent, name, AT_REMOVEDIR) == 0
    }

    /// Lists what a run would remove. Reads only.
    public func scan() throws -> Scan {
        let real: String
        switch resolve() {
        case .failure(let r): throw ScanError.refused(r)
        case .success(let p): real = p
        }
        var lst = stat()
        guard lstat(real, &lst) == 0 else {
            return Scan(folder: real, items: [], keptCount: 0, keptBytes: 0, missing: true, device: 0, inode: 0)
        }
        guard let fd = Self.openChecked(real) else { throw ScanError.unreadable(real) }
        defer { close(fd) }
        var fst = stat()
        guard fstat(fd, &fst) == 0, let names = Self.names(in: fd) else { throw ScanError.unreadable(real) }
        var items: [Item] = []
        var kept = 0
        var keptBytes: Int64 = 0
        for name in names.sorted() {
            var st = stat()
            guard fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
            // A version-control folder is never an item (a build folder confirmed inside a
            // repository keeps its history), and another volume mounted inside is never entered.
            if CustomFolderRules.vcsFolders.contains(where: { CustomFolderRules.fold($0) == CustomFolderRules.fold(name) })
                || st.st_dev != fst.st_dev { kept += 1; continue }
            let path = real + "/" + name
            let (bytes, newest) = measure(path, st: st)
            if matchesPattern(name), oldEnough(newest) {
                items.append(Item(name: name, path: path, newest: newest, bytes: bytes, device: st.st_dev, inode: st.st_ino))
            } else {
                kept += 1
                keptBytes += bytes
            }
        }
        items.sort { ($0.bytes, $1.name) > ($1.bytes, $0.name) }
        return Scan(folder: real, items: items, keptCount: kept, keptBytes: keptBytes, missing: false,
                    device: fst.st_dev, inode: fst.st_ino)
    }

    /// Removes the items of `scan`, each checked again just before, working relative to the folder
    /// opened by its checked real path (so a link put in place of the folder or of a folder above it
    /// after the listing is never followed). Returns the names that could not be removed (items that
    /// changed since the listing are kept and not counted).
    public func remove(_ scan: Scan, onOutput: @Sendable (String) -> Void) -> (removed: Int, failed: [String]) {
        // The rules again, on the real path, right before anything goes.
        switch resolve() {
        case .failure(let r):
            onOutput("Not emptied: \(r.message)")
            return (0, scan.items.map(\.name))
        case .success(let p):
            guard p == scan.folder else {
                onOutput("Not emptied: the folder now leads somewhere else (\(p)).")
                return (0, scan.items.map(\.name))
            }
        }
        guard let fd = Self.openChecked(scan.folder) else {
            onOutput("Not emptied: the folder changed since it was listed.")
            return (0, [])
        }
        defer { close(fd) }
        var fst = stat()
        guard fstat(fd, &fst) == 0, fst.st_dev == scan.device, fst.st_ino == scan.inode else {
            onOutput("Not emptied: the folder changed since it was listed.")
            return (0, [])
        }
        var removed = 0
        var failed: [String] = []
        for item in scan.items {
            var st = stat()
            guard !item.name.contains("/"), item.name != ".", item.name != "..",
                  !CustomFolderRules.vcsFolders.contains(where: { CustomFolderRules.fold($0) == CustomFolderRules.fold(item.name) }),
                  fstatat(fd, item.name, &st, AT_SYMLINK_NOFOLLOW) == 0, st.st_dev == item.device, st.st_ino == item.inode,
                  matchesPattern(item.name), cutoff == nil || oldEnough(measure(item.path, st: st).newest) else {
                onOutput("    kept (changed since the listing): \(item.name)")
                continue
            }
            if Self.removeEntry(fd, item.name, device: scan.device) {
                removed += 1
                onOutput("    removed \(TrashSweeper.size(item.bytes))  \(item.name)")
            } else {
                onOutput("    could not remove all of \(item.name)")
                failed.append(item.name)
            }
        }
        return (removed, failed)
    }
}

extension ScriptRunner {
    func customSweeper(_ c: CustomCleaner, settings: Settings) -> CustomFolderSweeper {
        let others = settings.customCleaners.filter { $0.id != c.id && $0.kind == .emptyFolder }.map { ($0.name, $0.folder) }
        return CustomFolderSweeper(cleaner: c, home: home, others: others)
    }

    /// What the folder rule says, for the log.
    static func refusedLine(_ r: CustomFolderRefusal, folder: String) -> String {
        "Not emptied: \(folder). \(r.message)"
    }

    func customFolderHeader(_ c: CustomCleaner) -> String {
        var what = "everything in it"
        if let d = c.olderThanDays { what = "items not changed for \(d) day\(d == 1 ? "" : "s")" }
        if let p = c.namePattern, !p.isEmpty { what += ", named like \(p)" }
        return "==> \(c.name): empty \(c.folder) (\(what)); runs in CleanMyMini, as you"
    }

    // MARK: Empty a folder

    func previewCustomFolder(_ c: CustomCleaner, settings: Settings, onOutput: @escaping @Sendable (String) -> Void) -> PreviewResult {
        onOutput(customFolderHeader(c))
        let scan: CustomFolderSweeper.Scan
        do {
            scan = try customSweeper(c, settings: settings).scan()
        } catch CustomFolderSweeper.ScanError.refused(let r) {
            onOutput(Self.refusedLine(r, folder: c.folder))
            return PreviewResult(cleaner: c.id, outcome: .failed("folder refused: \(r.message)"), bytes: nil)
        } catch {
            onOutput("Cannot read \(c.folder). If it is in a protected place, give CleanMyMini Full Disk Access.")
            return PreviewResult(cleaner: c.id, outcome: .failed("cannot read the folder"), bytes: nil)
        }
        if scan.missing {
            onOutput("The folder does not exist yet, so there is nothing to remove.")
            onOutput("Would free: about 0 MB (0 KB)")
            return PreviewResult(cleaner: c.id, outcome: .success, bytes: 0)
        }
        if scan.items.isEmpty {
            onOutput("Nothing in it matches, so nothing would be removed.")
        } else {
            onOutput("Would remove \(scan.items.count) item\(scan.items.count == 1 ? "" : "s"), largest first:")
            for item in scan.items.prefix(40) {
                let when = item.newest.map { "changed \(TrashSweeper.day($0))" } ?? ""
                onOutput("  \(TrashSweeper.size(item.bytes))  \(when)  \(item.name)")
            }
            if scan.items.count > 40 { onOutput("  … and \(scan.items.count - 40) more") }
        }
        if scan.keptCount > 0 {
            onOutput("Kept: \(scan.keptCount) item\(scan.keptCount == 1 ? "" : "s") (\(LogBytes.binary(scan.keptBytes))).")
        }
        onOutput("The folder itself stays. Links are removed as links, never followed.")
        onOutput("Would free: about \(LogBytes.binary(scan.bytes)) (\(scan.bytes / 1024) KB)")
        return PreviewResult(cleaner: c.id, outcome: .success, bytes: scan.bytes)
    }

    func runCustomFolder(_ c: CustomCleaner, settings: Settings, onOutput: @escaping @Sendable (String) -> Void) -> CleanerOutcome {
        onOutput(customFolderHeader(c))
        let sweeper = customSweeper(c, settings: settings)
        let scan: CustomFolderSweeper.Scan
        do {
            scan = try sweeper.scan()
        } catch CustomFolderSweeper.ScanError.refused(let r) {
            onOutput(Self.refusedLine(r, folder: c.folder))
            return .failed("folder refused: \(r.message)")
        } catch {
            onOutput("Cannot read \(c.folder). If it is in a protected place, give CleanMyMini Full Disk Access.")
            return .failed("cannot read the folder")
        }
        if scan.missing { onOutput("The folder does not exist, so there is nothing to remove."); return .success }
        if scan.items.isEmpty { onOutput("Nothing in it matches; nothing removed."); return .success }
        let (removed, failed) = sweeper.remove(scan, onOutput: onOutput)
        onOutput("Removed \(removed) of \(scan.items.count) items; \(scan.keptCount) kept.")
        if removed == 0 && !failed.isEmpty && failed.count == scan.items.count && scan.items.count > 0 {
            return .failed("nothing could be removed")
        }
        return failed.isEmpty ? .success : .failed("\(failed.count) item\(failed.count == 1 ? "" : "s") could not be removed")
    }

    // MARK: Run a command

    /// `/bin/zsh -f -c <command>`: no startup files, the cleaners' minimal environment, from the home folder.
    func commandSpec(_ command: String, timeout: TimeInterval) -> ChildProcess.Spec {
        ChildProcess.Spec(executable: "/bin/zsh", arguments: ["-f", "-c", command], environment: childEnvironment,
                          currentDirectory: home, timeout: timeout, killGrace: configuration.killGrace)
    }

    func runCustomCommand(_ c: CustomCleaner, onOutput: @escaping @Sendable (String) -> Void) async -> CleanerOutcome {
        onOutput("==> \(c.name): your command, run as you with /bin/zsh -f -c from your home folder")
        onOutput("$ \(c.command)")
        let timeout = TimeInterval(min(max(c.timeoutMinutes, CustomCleaner.timeoutRange.lowerBound), CustomCleaner.timeoutRange.upperBound) * 60)
        let result = await ChildProcess.run(commandSpec(c.command, timeout: timeout), onLine: onOutput)
        switch result.exit {
        case .exited(0): return .success
        case .exited(let code): return .failed("exit code \(code)" + (result.lastLine.map { ": \($0)" } ?? ""))
        case .signaled(let sig): return .failed("killed by signal \(sig)")
        case .timedOut: return .failed("timed out after \(Self.minutes(timeout))")
        case .launchFailed(let why): return .failed(why)
        }
    }

    func previewCustomCommand(_ c: CustomCleaner, onOutput: @escaping @Sendable (String) -> Void) async -> PreviewResult {
        onOutput("==> \(c.name): a command you added")
        onOutput("$ \(c.command)")
        onOutput("A command cannot be previewed: CleanMyMini cannot know what it would remove, so this is not a safe preview.")
        if !c.ranByHand {
            onOutput("It is left out of automatic cleaning until you have run it once by hand.")
        }
        guard let preview = c.previewCommand?.trimmingCharacters(in: .whitespacesAndNewlines), !preview.isEmpty else {
            onOutput("Would free: unknown")
            return PreviewResult(cleaner: c.id, outcome: .success, bytes: nil)
        }
        onOutput("")
        onOutput("==> Your preview command (it runs as you; CleanMyMini cannot check that it only reads):")
        onOutput("$ \(preview)")
        let box = LinesBox()
        let child = await ChildProcess.run(commandSpec(preview, timeout: configuration.previewTimeout)) { line in
            box.append(line)
            onOutput(line)
        }
        let parsed = Self.parseWouldFree(box.lines)
        switch child.exit {
        case .exited(0):
            return PreviewResult(cleaner: c.id, outcome: .success, bytes: parsed?.bytes, bound: parsed?.bound ?? .about)
        case .exited(let code):
            return PreviewResult(cleaner: c.id, outcome: .failed("preview command: exit code \(code)"), bytes: nil)
        case .signaled(let sig):
            return PreviewResult(cleaner: c.id, outcome: .failed("preview command: killed by signal \(sig)"), bytes: nil)
        case .timedOut:
            return PreviewResult(cleaner: c.id, outcome: .failed("preview command timed out"), bytes: nil)
        case .launchFailed(let why):
            return PreviewResult(cleaner: c.id, outcome: .failed(why), bytes: nil)
        }
    }

    // MARK: Show script

    static func customScript(_ c: CustomCleaner) -> CleanerScript {
        switch c.kind {
        case .emptyFolder:
            var lines = [
                "\(c.name) is a cleaner you added. It is built into CleanMyMini (no shell, no script)",
                "and runs as you, never through the root helper.",
                "",
                "It removes the items directly inside \(c.folder); the folder itself stays.",
            ]
            if let d = c.olderThanDays {
                lines.append("Only items not changed for \(d) day\(d == 1 ? "" : "s") go: the newest modification date of the item and everything in it counts.")
            }
            if let p = c.namePattern, !p.isEmpty { lines.append("Only items whose name matches \(p) go.") }
            lines += [
                "",
                "Before every preview and every run the folder is checked again on its real path (links",
                "resolved): it must be inside your home folder, two levels down or more, and never a",
                "personal folder, ~/Library itself, iCloud Drive, the Trash, a key folder, a git working",
                "tree (unless you confirmed it is a build folder) or a folder another cleaner or Mole",
                "already handles. Each item is checked again just before it is removed. Links are",
                "removed as links, never followed, and other volumes are never entered.",
            ]
            if !c.busyProcessNames.isEmpty {
                lines += ["", "Busy while \(c.busyProcessNames.joined(separator: ", ")) runs: CleanMyMini asks first."]
            }
            return CleanerScript(cleaner: c.id,
                                 summary: "Your cleaner. Built in, runs as you. Empties \(c.folder), keeping the folder.",
                                 command: "built in: " + c.summary, fileName: nil, text: lines.joined(separator: "\n") + "\n")
        case .command:
            var lines = [
                "\(c.name) is a command you added. CleanMyMini runs it exactly as written:",
                "",
                "    /bin/zsh -f -c '<the command below>'",
                "",
                c.command,
                "",
                "It runs as you (never through the root helper), from your home folder, without your",
                "shell's startup files, with only PATH, HOME, USER, LOGNAME, LANG and TMPDIR set.",
                "It is stopped after \(c.timeoutMinutes) minute\(c.timeoutMinutes == 1 ? "" : "s").",
                "",
                "CleanMyMini cannot know what a command removes, so it cannot be previewed safely.",
                c.ranByHand ? "It has run once by hand, so it is part of automatic cleaning."
                            : "It is left out of automatic cleaning until you have run it once by hand.",
            ]
            if let p = c.previewCommand, !p.isEmpty {
                lines += ["", "Preview runs your preview command instead:", "", p]
            }
            if !c.busyProcessNames.isEmpty {
                lines += ["", "Busy while \(c.busyProcessNames.joined(separator: ", ")) runs: CleanMyMini asks first."]
            }
            return CleanerScript(cleaner: c.id, summary: "Your command. Runs as you with /bin/zsh -f -c, from your home folder.",
                                 command: c.command, fileName: nil, text: lines.joined(separator: "\n") + "\n")
        }
    }
}
