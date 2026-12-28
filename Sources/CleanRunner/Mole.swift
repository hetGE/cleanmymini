import CleanCore
import Darwin
import Foundation

// Mole (https://mole.fit) is a third-party cleaning CLI. The app runs it as its last step with a
// fixed command line (`mo clean`, or `mo clean --dry-run` for the estimate), never through the
// root daemon. Without a TTY and without a cached sudo ticket Mole skips its root-only section
// by itself and never prompts.

// MARK: - Output parsing

/// Pure parsing of Mole's plain-text output. Units are decimal (KB = 1000 bytes), as Mole prints them.
public enum MoleOutput {
    public struct Summary: Equatable, Sendable {
        public enum Kind: String, Equatable, Sendable { case potential, removed }
        public var kind: Kind
        /// nil for "Partially measured".
        public var bytes: Int64?
        /// The figure ended with "+": a lower bound.
        public var lowerBound: Bool
        public var items: Int?
        /// The size as Mole wrote it, e.g. "20.76GB" or "Partially measured".
        public var sizeText: String
    }

    /// The colour/cursor escape sequences Mole could print if it believed it had a terminal.
    static let ansi = try! NSRegularExpression(pattern: "\u{1B}(?:\\[[0-?]*[ -/]*[@-~]|\\][^\u{07}\u{1B}]*(?:\u{07}|\u{1B}\\\\)|[@-Z\\\\-_])")
    static let summaryPattern = try! NSRegularExpression(
        pattern: "^(Potential space|Removed): (?:(\\d+(?:\\.\\d+)?)(B|KB|MB|GB|TB)(\\+)?|Partially measured)(?: \u{00b7} (\\d+) items?)?$")
    static let sessionPattern = try! NSRegularExpression(
        pattern: "^# =+ (clean(?:-dry-run)?)(?: run=(\\d{14})-(\\d+)-\\S+)? session ended at ([\\d-]+ [\\d:]+), (\\d+) items, (\\d+(?:\\.\\d+)?)(B|KB|MB|GB|TB) =+$")

    /// Lines that mean "nothing to remove" (dry run and real run).
    static let alreadyCleanMarkers = [
        "No significant reclaimable space detected",
        "System was already clean",
        "No additional space freed",
        "No additional reclaimable space detected",
    ]

    /// Removes escape sequences and carriage returns (a progress line rewritten with CR keeps its last state).
    public static func clean(_ line: String) -> String {
        var s = line
        if s.contains("\u{1B}") {
            let ns = s as NSString
            s = ansi.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: ns.length), withTemplate: "")
        }
        if s.contains("\r") {
            s = s.split(separator: "\r", omittingEmptySubsequences: false).last(where: { !$0.isEmpty }).map(String.init) ?? ""
        }
        while let last = s.last, last == " " || last == "\t" { s.removeLast() }
        return s
    }

    /// The 70-character "=" rulers around Mole's summary block.
    public static func isRuler(_ line: String) -> Bool {
        line.count >= 20 && line.allSatisfy { $0 == "=" }
    }

    /// "783.1", "MB" → 783_100_000.
    public static func bytes(_ number: String, unit: String) -> Int64? {
        guard let v = Double(number), v.isFinite, v >= 0 else { return nil }
        let mult: Double
        switch unit {
        case "B": mult = 1
        case "KB": mult = 1e3
        case "MB": mult = 1e6
        case "GB": mult = 1e9
        case "TB": mult = 1e12
        default: return nil
        }
        return Int64((v * mult).rounded())
    }

    /// The last "Potential space:" or "Removed:" line (only of `kind` when given).
    public static func summary(in lines: [String], kind wanted: Summary.Kind? = nil) -> Summary? {
        for raw in lines.reversed() {
            let line = clean(raw).trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("Potential space:") || line.hasPrefix("Removed:") else { continue }
            let ns = line as NSString
            guard let m = summaryPattern.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { continue }
            func group(_ i: Int) -> String? {
                let r = m.range(at: i)
                return r.location == NSNotFound ? nil : ns.substring(with: r)
            }
            let kind: Summary.Kind = group(1) == "Removed" ? .removed : .potential
            if let wanted, wanted != kind { continue }
            var bytes: Int64? = nil
            var sizeText = "Partially measured"
            if let n = group(2), let u = group(3) {
                bytes = Self.bytes(n, unit: u)
                sizeText = n + u + (group(4) ?? "")
            }
            return Summary(kind: kind, bytes: bytes, lowerBound: group(4) != nil || bytes == nil,
                           items: group(5).flatMap { Int($0) }, sizeText: sizeText)
        }
        return nil
    }

    /// True when Mole said there was nothing to remove.
    public static func saysAlreadyClean(_ lines: [String]) -> Bool {
        lines.contains { line in alreadyCleanMarkers.contains { line.contains($0) } }
    }

    /// Bytes of the operations-log "session ended" line of the run whose id holds `pid`.
    public static func sessionEnd(inOperationsLog text: String, pid: Int32, dryRun: Bool) -> (bytes: Int64, items: Int)? {
        let wanted = dryRun ? "clean-dry-run" : "clean"
        for raw in text.split(separator: "\n").reversed() {
            let line = String(raw)
            guard line.hasPrefix("# =") else { continue }
            let ns = line as NSString
            guard let m = sessionPattern.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { continue }
            func group(_ i: Int) -> String? {
                let r = m.range(at: i)
                return r.location == NSNotFound ? nil : ns.substring(with: r)
            }
            guard group(1) == wanted, group(3) == String(pid),
                  let items = group(5).flatMap({ Int($0) }),
                  let n = group(6), let u = group(7), let bytes = Self.bytes(n, unit: u) else { continue }
            return (bytes, items)
        }
        return nil
    }

    /// "Mole version 1.78.0" → "1.78.0".
    public static func version(from lines: [String]) -> String? {
        for line in lines {
            let t = clean(line).trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("Mole version ") {
                let v = t.dropFirst("Mole version ".count).trimmingCharacters(in: .whitespaces)
                return v.isEmpty ? nil : v
            }
        }
        return nil
    }

    /// The last line worth quoting in a failure reason (not empty, not a ruler).
    public static func lastMeaningfulLine(_ lines: [String]) -> String? {
        lines.reversed().map { clean($0).trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty && !isRuler($0) }
    }

    /// "Mole reports 20.76GB removed (381 items)." — quotes Mole's own figure.
    public static func reportLine(_ summary: Summary) -> String {
        let items = summary.items.map { " (\($0) item\($0 == 1 ? "" : "s"))" } ?? ""
        if summary.bytes == nil { return "Mole reports the removed size as partially measured\(items)." }
        return "Mole reports \(summary.sizeText) removed\(items)."
    }
}

// MARK: - Locating Mole

public enum MoleLocator {
    /// Where Homebrew (Apple silicon, Intel) and Mole's own installer put it, `mo` before `mole`.
    public static func defaultCandidates(home: String) -> [String] {
        let dirs = ["/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin"]
        return dirs.map { "\($0)/mo" } + dirs.map { "\($0)/mole" }
    }

    public static func locate(_ candidates: [String]) -> String? {
        candidates.first { path in
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && !isDir.boolValue
                && FileManager.default.isExecutableFile(atPath: path)
        }
    }

    /// Mole's `lib/core/base.sh` next to the resolved executable (Homebrew: `<prefix>/libexec/lib/core/base.sh`).
    static func baseScript(forExecutable exe: String) -> String? {
        let real = (exe as NSString).resolvingSymlinksInPath
        let dir = (real as NSString).deletingLastPathComponent
        for candidate in ["\(dir)/lib/core/base.sh", "\(dir)/../libexec/lib/core/base.sh"] {
            let p = (candidate as NSString).standardizingPath
            if FileManager.default.isReadableFile(atPath: p) { return p }
        }
        return nil
    }
}

// MARK: - Keeping Mole away from the Trash

/// Mole empties `~/.Trash` unless `~/.Trash` is in its whitelist (`~/.config/mole/whitelist`).
/// Mole has no per-run option or environment variable for that, so for the duration of one
/// Mole process the app adds a marked entry to that file and takes it out again afterwards:
///
/// - The user's own lines are never changed or dropped.
/// - If the user already protects the Trash, nothing is written.
/// - If the file does not exist, Mole uses built-in optional defaults; a file replaces them,
///   so the created file repeats those defaults (read from the installed Mole) and is deleted
///   again after the run.
/// - `restore` puts back exactly the bytes that were there before, unless the file changed during
///   the run, in which case only the app's two lines are removed.
public struct MoleTrashGuard: Sendable {
    public let home: String
    /// Mole's base.sh, to read its default whitelist. nil = use the 1.78.0 list built in here.
    public let moleBaseScript: String?
    /// Protect the Trash ("Leave the Trash alone"). Off: only `keepPaths` are added.
    public let leaveTrash: Bool
    /// Absolute paths Mole keeps in this run (Settings › Mole's keep list, and piles the app's own
    /// step took over in this clean). Each is one entry, added and removed like the Trash entry.
    public let keepPaths: [String]

    public static let entryComment = "# Added by CleanMyMini for its Mole run: leave the Trash alone. Removed after the run."
    public static let keepComment = "# Added by CleanMyMini for its Mole run: keep this path. Removed after the run."
    public static let createdComment = "# Created by CleanMyMini for its Mole run (it repeats Mole's defaults); deleted after the run."
    static let formatHeader = "# mole_whitelist_format=2"

    public init(home: String, moleBaseScript: String?, leaveTrash: Bool = true, keepPaths: [String] = []) {
        // Mole refuses entries with "//", so "<home>/" must not become "<home>//.Trash".
        var h = home
        while h.count > 1 && h.hasSuffix("/") { h.removeLast() }
        let home = h
        self.home = home
        self.moleBaseScript = moleBaseScript
        self.leaveTrash = leaveTrash
        var seen = Set<String>()
        self.keepPaths = keepPaths.map { Self.normalizedEntry($0, home: home) }.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// "~/x/" → "<home>/x": one line, no trailing slash.
    static func normalizedEntry(_ path: String, home: String) -> String {
        var t = path.trimmingCharacters(in: .whitespaces)
        if t.contains("\n") || t.contains("\r") || t.contains("\0") { return "" }
        if t == "~" { t = home } else if t.hasPrefix("~/") { t = home + "/" + t.dropFirst(2) }
        while t.count > 1 && t.hasSuffix("/") { t.removeLast() }
        return t.hasPrefix("/") ? t : ""
    }

    public var whitelistPath: String { "\(home)/.config/mole/whitelist" }
    public var trashPath: String { "\(home)/.Trash" }

    /// What `protect` did, so `restore` can undo exactly that.
    public enum Change: Equatable, Sendable {
        case none                                   // the user's file already protects the Trash
        case appended(original: Data, written: Data, target: String)
        case created(written: Data, target: String, createdDirectory: String?)
    }

    public struct Failure: Error, Equatable, Sendable {
        public var message: String
    }

    // MARK: Reading

    /// Entries (trimmed, comments and blanks dropped) that protect the Trash the way Mole reads them.
    func protects(_ line: String) -> Bool {
        var t = line.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, !t.hasPrefix("#") else { return false }
        if t.hasPrefix("~") { t = home + t.dropFirst() }
        t = t.replacingOccurrences(of: "${HOME}", with: home).replacingOccurrences(of: "$HOME", with: home)
        while t.count > 1 && t.hasSuffix("/") { t.removeLast() }
        return t == trashPath
    }

    /// Lines (trimmed, no trailing slash) of the whitelist as it is now.
    func currentEntries() -> Set<String> {
        guard let data = FileManager.default.contents(atPath: whitelistPath) else { return [] }
        return Set(String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
            .map { Self.normalizedEntry(String($0), home: home) }.filter { !$0.isEmpty })
    }

    /// Re-reads the whitelist and says whether every keep path is in it.
    public func keepsAll() -> Bool {
        let entries = currentEntries()
        return keepPaths.allSatisfy { entries.contains($0) && Self.moleAccepts($0) }
    }

    /// Whether Mole 1.78's whitelist loader keeps this (absolute, expanded) entry; it silently
    /// drops lines with "..", "//" or control characters, and a few system paths.
    static func moleAccepts(_ entry: String) -> Bool {
        guard entry.hasPrefix("/"), !entry.contains(".."), !entry.contains("//"),
              !entry.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else { return false }
        for p in ["/System", "/bin", "/sbin", "/usr/bin", "/usr/sbin", "/etc", "/var/db"]
            where entry == p || entry.hasPrefix(p + "/") { return false }
        return entry != "/"
    }

    /// Re-reads the whitelist and says whether Mole would leave the Trash alone.
    public func isProtected() -> Bool {
        guard Self.moleAccepts(trashPath), let data = FileManager.default.contents(atPath: whitelistPath) else { return false }
        return String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
            .contains { protects(String($0)) }
    }

    /// The file the whitelist path finally points at (dotfile managers link it elsewhere).
    func target() -> String {
        (whitelistPath as NSString).resolvingSymlinksInPath
    }

    /// Mole's optional default entries, as the installed Mole defines them, with $HOME expanded.
    func defaultEntries() -> [String] {
        if let script = moleBaseScript, let text = try? String(contentsOfFile: script, encoding: .utf8),
           let parsed = Self.parseDefaults(text, home: home), !parsed.isEmpty {
            return parsed
        }
        return Self.builtInDefaults(home: home)
    }

    /// Reads `declare -a DEFAULT_WHITELIST_PATTERNS=( "…" … )` from base.sh. nil when the block is not found
    /// or holds something other than plain quoted strings.
    static func parseDefaults(_ script: String, home: String) -> [String]? {
        guard let start = script.range(of: "declare -a DEFAULT_WHITELIST_PATTERNS=(") else { return nil }
        var entries: [String] = []
        for raw in script[start.upperBound...].split(separator: "\n", omittingEmptySubsequences: false).dropFirst() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line == ")" { return entries }
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard line.hasPrefix("\""), line.hasSuffix("\""), line.count >= 2 else { return nil }
            var value = String(line.dropFirst().dropLast())
            value = value.replacingOccurrences(of: "$HOME", with: home)
                .replacingOccurrences(of: "$FINDER_METADATA_SENTINEL", with: "FINDER_METADATA")
                .replacingOccurrences(of: "$DS_STORE_SENTINEL", with: "DS_STORE")
            if value.contains("$") || value.contains("\"") { return nil }
            entries.append(value)
        }
        return nil
    }

    /// DEFAULT_WHITELIST_PATTERNS of Mole 1.78.0.
    static func builtInDefaults(home: String) -> [String] {
        ["\(home)/Library/Caches/ms-playwright",
         "\(home)/Library/Caches/camoufox*",
         "\(home)/Library/Caches/Cypress*",
         "\(home)/.gradle/caches/*",
         "\(home)/.gradle/daemon/*",
         "\(home)/.ollama/models/*",
         "\(home)/Library/Caches/com.nssurge.surge-mac/*",
         "\(home)/Library/Application Support/com.nssurge.surge-mac/*",
         "\(home)/Library/Caches/org.R-project.R/R/renv/*",
         "\(home)/Library/Caches/JetBrains*",
         "\(home)/Library/Caches/com.jetbrains.toolbox*",
         "\(home)/Library/Caches/tealdeer/tldr-pages",
         "\(home)/Library/Caches/tlrc",
         "\(home)/Library/Application Support/JetBrains*",
         "\(home)/Library/Caches/com.apple.finder",
         "\(home)/Library/Mobile Documents*",
         "FINDER_METADATA",
         "DS_STORE"]
    }

    var entryLines: String { "\(Self.entryComment)\n\(trashPath)\n" }

    /// The lines this run adds to a whitelist holding `existing`: the Trash entry when it is wanted
    /// and missing, then each keep path that is missing. Empty when nothing needs adding.
    func linesToAdd(existing text: String) -> String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var out = ""
        if leaveTrash && !lines.contains(where: protects) { out += entryLines }
        let present = Set(lines.map { Self.normalizedEntry($0, home: home) })
        for p in keepPaths where !present.contains(p) { out += "\(Self.keepComment)\n\(p)\n" }
        return out
    }

    /// A file the app creates for a run, before its own lines.
    var createdSkeleton: String {
        (["# Mole Whitelist - Protected paths won't be deleted", Self.formatHeader, Self.createdComment, ""]
         + defaultEntries()).joined(separator: "\n") + "\n"
    }

    // MARK: Changing

    /// Makes sure the next Mole process leaves the Trash alone. Throws when that cannot be done.
    public func protect() throws -> Change {
        let fm = FileManager.default
        let path = whitelistPath
        var isDir: ObjCBool = false
        let exists = fm.fileExists(atPath: path, isDirectory: &isDir) || (try? fm.destinationOfSymbolicLink(atPath: path)) != nil
        if exists {
            guard !isDir.boolValue else { throw Failure(message: "\(path) is a folder") }
            let target = target()
            guard let original = fm.contents(atPath: target) else {
                throw Failure(message: "cannot read \(path)")
            }
            let text = String(decoding: original, as: UTF8.self)
            let adding = linesToAdd(existing: text)
            if adding.isEmpty { return .none }
            var written = original
            if !original.isEmpty && original.last != 0x0A { written.append(0x0A) }
            written.append(Data(adding.utf8))
            try write(written, to: target)
            return .appended(original: original, written: written, target: target)
        }

        let dir = (path as NSString).deletingLastPathComponent
        var createdDirectory: String? = nil
        if !fm.fileExists(atPath: dir) {
            do {
                try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
            } catch {
                throw Failure(message: "cannot create \(dir): \(error.localizedDescription)")
            }
            createdDirectory = dir
        }
        let adding = linesToAdd(existing: "")
        if adding.isEmpty { return .none }
        let content = createdSkeleton + adding
        let data = Data(content.utf8)
        // O_EXCL: never replace a file that appeared meanwhile.
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644)
        guard fd >= 0 else { throw Failure(message: "cannot create \(path): \(String(cString: strerror(errno)))") }
        let ok = data.withUnsafeBytes { buf -> Bool in
            var offset = 0
            while offset < buf.count {
                let n = Darwin.write(fd, buf.baseAddress! + offset, buf.count - offset)
                if n < 0 { if errno == EINTR { continue }; return false }
                offset += n
            }
            return true
        }
        close(fd)
        guard ok else {
            try? fm.removeItem(atPath: path)
            throw Failure(message: "cannot write \(path)")
        }
        return .created(written: data, target: path, createdDirectory: createdDirectory)
    }

    /// Undoes `protect`. Never touches a line the app did not write.
    public func restore(_ change: Change) {
        let fm = FileManager.default
        switch change {
        case .none:
            return
        case .appended(let original, let written, let target):
            guard let current = fm.contents(atPath: target) else { return }
            if current == written {
                try? write(original, to: target)
            } else {
                removeOwnEntry(at: target, current: current)
            }
        case .created(let written, let target, let createdDirectory):
            guard let current = fm.contents(atPath: target) else { return }
            if current == written {
                try? fm.removeItem(atPath: target)
                if let dir = createdDirectory, (try? fm.contentsOfDirectory(atPath: dir))?.isEmpty == true {
                    try? fm.removeItem(atPath: dir)
                }
            } else {
                removeOwnEntry(at: target, current: current)
            }
        }
    }

    /// Takes out an entry the app left behind (the app quit during a Mole run). Used before a run
    /// that should empty the Trash, and after every run.
    public func removeLeftovers() {
        let target = target()
        guard let current = FileManager.default.contents(atPath: target) else { return }
        let text = String(decoding: current, as: UTF8.self)
        if text.hasPrefix("# Mole Whitelist - Protected paths won't be deleted\n\(Self.formatHeader)\n\(Self.createdComment)\n"),
           text.hasSuffix(entryLines) {
            // A file the app created and never got to delete: delete it if it is still exactly that.
            let expected = (["# Mole Whitelist - Protected paths won't be deleted", Self.formatHeader, Self.createdComment, ""]
                            + defaultEntries()).joined(separator: "\n") + "\n" + entryLines
            if text == expected { try? FileManager.default.removeItem(atPath: target); return }
        }
        removeOwnEntry(at: target, current: current)
        // A file the app created, with only its own lines left: delete it.
        if text.hasPrefix("# Mole Whitelist - Protected paths won't be deleted\n\(Self.formatHeader)\n\(Self.createdComment)\n"),
           let after = FileManager.default.contents(atPath: target), String(decoding: after, as: UTF8.self) == createdSkeleton {
            try? FileManager.default.removeItem(atPath: target)
        }
    }

    /// Whether the whitelist still holds a line under one of the app's own marker comments (a run
    /// that never got to take its entries out). Only reads.
    public func hasLeftovers() -> Bool {
        guard let data = FileManager.default.contents(atPath: target()) else { return false }
        return String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
            .contains { $0 == Self.entryComment || $0 == Self.keepComment }
    }

    /// Whether a `ps` command line is a Mole process: `mo` or `mole` itself (also run as
    /// `bash …/mo`), or one of Mole's scripts in its install folder (`…/mole/…`). Errs towards yes;
    /// only `mo --version` and `mo --help` (which the app itself runs to name Mole) do not count.
    public static func isMoleProcess(_ command: String) -> Bool {
        let all = command.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        for (i, arg) in all.prefix(3).enumerated() {
            let name = (arg as NSString).lastPathComponent
            if name == "mo" || name == "mole" {
                let next = i + 1 < all.count ? all[i + 1] : ""
                return !["--version", "-V", "version", "--help", "-h", "help"].contains(next)
            }
            if arg.hasPrefix("/") && arg.contains("/mole/") { return true }
        }
        return false
    }

    /// Removes the app's comment line and the Trash line right after it; nothing else.
    func removeOwnEntry(at target: String, current: Data) {
        let text = String(decoding: current, as: UTF8.self)
        var lines = text.components(separatedBy: "\n")
        var changed = false
        var i = 0
        while i < lines.count {
            if lines[i] == Self.entryComment {
                let removeNext = i + 1 < lines.count && lines[i + 1] == trashPath
                lines.removeSubrange(i...(removeNext ? i + 1 : i))
                changed = true
            } else if lines[i] == Self.keepComment {
                // The app writes the path on the line right after its comment.
                let next = i + 1 < lines.count ? lines[i + 1].trimmingCharacters(in: .whitespaces) : ""
                let removeNext = next.hasPrefix("/")
                lines.removeSubrange(i...(removeNext ? i + 1 : i))
                changed = true
            } else {
                i += 1
            }
        }
        if changed { try? write(Data(lines.joined(separator: "\n").utf8), to: target) }
    }

    /// Atomic replace that keeps the file's permissions.
    func write(_ data: Data, to target: String) throws {
        let fm = FileManager.default
        let mode = (try? fm.attributesOfItem(atPath: target))?[.posixPermissions] as? NSNumber
        do {
            try data.write(to: URL(fileURLWithPath: target), options: .atomic)
        } catch {
            throw Failure(message: "cannot write \(target): \(error.localizedDescription)")
        }
        if let mode { try? fm.setAttributes([.posixPermissions: mode], ofItemAtPath: target) }
    }
}
