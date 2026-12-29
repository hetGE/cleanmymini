import Darwin
import Foundation

/// One system folder the root helper looks in. The paths are compiled in; the app can never
/// pass one. Only regular files go, never folders.
public struct SystemPlace: Sendable {
    public enum ID: String, Codable, Sendable, CaseIterable {
        case diagnosticReports, libraryLogs, varLog, libraryCaches, memoryViolations, cores
        case logStoreSpecial, logStoreSignpost, logStoreHighVolume
    }

    public let id: ID
    /// Absolute path (below the sweep's root, which is `/` in the helper).
    public let path: String
    /// A file directly in the folder is depth 1.
    public let maxDepth: Int
    /// Files must be older than max(staleDays, this).
    public let minDays: Int
    /// Top-level folders of this place that belong to another place (never entered).
    public let skipTopFolders: Set<String>
    public let matches: @Sendable (String) -> Bool
    /// Part of the unified log store (only with "Also trim the system log archives").
    public let logStore: Bool

    public var title: String {
        switch id {
        case .diagnosticReports: "Diagnostic reports"
        case .libraryLogs: "System app logs"
        case .varLog: "System logs"
        case .libraryCaches: "Temporary system cache files"
        case .memoryViolations: "Memory limit reports"
        case .cores: "Core dumps"
        case .logStoreSpecial: "Log archive (special)"
        case .logStoreSignpost: "Log archive (signposts)"
        case .logStoreHighVolume: "Log archive (high volume)"
        }
    }
}

/// What the helper did (or would do) in one place.
public struct PlaceReport: Codable, Equatable, Sendable {
    public var id: SystemPlace.ID
    public var path: String
    /// Files removed (or, in a dry run, that would be).
    public var files = 0
    public var bytes: Int64 = 0
    /// Matching files kept because they are not stale yet.
    public var kept = 0
    /// Links, sockets, special files and folders on another volume: never followed or touched.
    public var skipped = 0
    /// No permission (EACCES).
    public var denied = 0
    /// Files and folders macOS protects (EPERM, SIP, read-only, locked): counted, never an error,
    /// and not part of the figure.
    public var protected = 0
    public var protectedReasons: [String: Int] = [:]
    /// Other errors.
    public var failed = 0
    public var budgetRanOut = false
    public var missing = false
    /// The folder is a link or not owned by a system account: not looked at.
    public var refused = false
    /// Something here changed in the future: this Mac's clock looks wrong, nothing was done.
    public var clockLooksWrong = false

    public init(id: SystemPlace.ID, path: String) { self.id = id; self.path = path }

    enum CodingKeys: String, CodingKey {
        case id, path, files, bytes, kept, skipped, denied, protected, protectedReasons, failed, budgetRanOut, missing, refused, clockLooksWrong
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(SystemPlace.ID.self, forKey: .id)
        path = try c.decode(String.self, forKey: .path)
        files = try c.decodeIfPresent(Int.self, forKey: .files) ?? 0
        bytes = try c.decodeIfPresent(Int64.self, forKey: .bytes) ?? 0
        kept = try c.decodeIfPresent(Int.self, forKey: .kept) ?? 0
        skipped = try c.decodeIfPresent(Int.self, forKey: .skipped) ?? 0
        denied = try c.decodeIfPresent(Int.self, forKey: .denied) ?? 0
        protected = try c.decodeIfPresent(Int.self, forKey: .protected) ?? 0
        protectedReasons = try c.decodeIfPresent([String: Int].self, forKey: .protectedReasons) ?? [:]
        failed = try c.decodeIfPresent(Int.self, forKey: .failed) ?? 0
        budgetRanOut = try c.decodeIfPresent(Bool.self, forKey: .budgetRanOut) ?? false
        missing = try c.decodeIfPresent(Bool.self, forKey: .missing) ?? false
        refused = try c.decodeIfPresent(Bool.self, forKey: .refused) ?? false
        clockLooksWrong = try c.decodeIfPresent(Bool.self, forKey: .clockLooksWrong) ?? false
    }
}

public struct SystemSweepReport: Codable, Equatable, Sendable {
    public var staleDays: Int
    public var dryRun: Bool
    public var includeLogStore: Bool
    public var places: [PlaceReport]
    public var clockLooksWrong: Bool { places.contains(where: \.clockLooksWrong) }
    public init(staleDays: Int, dryRun: Bool, includeLogStore: Bool, places: [PlaceReport]) {
        self.staleDays = staleDays; self.dryRun = dryRun; self.includeLogStore = includeLogStore; self.places = places
    }
    public var files: Int { places.reduce(0) { $0 + $1.files } }
    public var bytes: Int64 { places.reduce(0) { $0 + $1.bytes } }

    public func json() -> String {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return (try? e.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    public static func decode(_ json: String) -> SystemSweepReport? {
        try? JSONDecoder().decode(SystemSweepReport.self, from: Data(json.utf8))
    }
}

/// The root part of System leftovers: a library, so the tests run it as the user against fixture
/// folders; the helper calls `run` with the fixed real root `/`.
public enum SystemSweep {
    // MARK: Names

    static func isNumber(_ s: Substring) -> Bool { !s.isEmpty && s.allSatisfy { $0.isASCII && $0.isNumber } }

    /// The part after the last dot, and what is before it.
    static func splitExtension(_ n: Substring) -> (Substring, Substring)? {
        guard let dot = n.lastIndex(of: "."), dot != n.startIndex else { return nil }
        return (n[..<dot], n[n.index(after: dot)...])
    }

    /// A log or a rotated log: `*.log`, `*.log.<n>`, and compressed rotations only: `*.log.gz`,
    /// `*.<n>.gz` (so `*.log.<n>.gz`), `*.<n>.bz2`, `*.asl.gz`. Never an arbitrary `x.db.gz` or
    /// `payload.pkg.gz`. Case-insensitive.
    public static func isLogName(_ name: String) -> Bool {
        let n = Substring(name.lowercased())
        if n.hasSuffix(".log") { return true }
        guard let (base, ext) = splitExtension(n) else { return false }
        if ext == "gz" || ext == "bz2" {
            guard let (_, inner) = splitExtension(base) else { return false }
            if isNumber(inner) { return true }                 // x.log.3.gz, wifi.log.0.bz2, x.3.gz
            return ext == "gz" && (inner == "log" || inner == "asl")
        }
        // x.log.3
        if isNumber(ext), let (_, inner) = splitExtension(base), inner == "log" { return true }
        return false
    }

    /// Never removed from any place, whatever its pattern says: databases and their side files,
    /// property lists, and the log daemon's own files.
    public static func neverRemoved(_ n: String) -> Bool {
        let lower = n.lowercased()
        for suffix in [".plist", ".sqlite", ".sqlite3", ".db", "-wal", "-shm", "-journal"] where lower.hasSuffix(suffix) { return true }
        if lower.contains(".sqlite") || lower.contains(".db-") || lower.contains(".db.") { return true }
        return lower.hasPrefix("logd")
    }

    /// `/private/var/log` and `/Library/Logs`: never the install log, the login records or the
    /// last-login database (any case).
    public static func logNever(_ n: String) -> Bool {
        let lower = n.lowercased()
        return ["install.log", "wtmp", "utmpx", "lastlog"].contains { lower.hasPrefix($0) }
    }

    public static let diagnosticsRoot = "/private/var/db/diagnostics"

    /// The places, in the order they are reported.
    public static func places(includeLogStore: Bool) -> [SystemPlace] {
        var out: [SystemPlace] = [
            SystemPlace(id: .diagnosticReports, path: "/Library/Logs/DiagnosticReports", maxDepth: 2, minDays: 0,
                        skipTopFolders: [], matches: { !neverRemoved($0) }, logStore: false),
            SystemPlace(id: .libraryLogs, path: "/Library/Logs", maxDepth: 3, minDays: 0,
                        skipTopFolders: ["DiagnosticReports"], matches: { isLogName($0) && !logNever($0) && !neverRemoved($0) },
                        logStore: false),
            SystemPlace(id: .varLog, path: "/private/var/log", maxDepth: 3, minDays: 0, skipTopFolders: [],
                        matches: { ($0.lowercased().hasSuffix(".asl") || isLogName($0)) && !logNever($0) && !neverRemoved($0) },
                        logStore: false),
            SystemPlace(id: .libraryCaches, path: "/Library/Caches", maxDepth: 5, minDays: 0, skipTopFolders: [],
                        matches: { n in let l = n.lowercased()
                            return (l.hasSuffix(".cache") || l.hasSuffix(".tmp") || l.hasSuffix(".log")) && !neverRemoved(n) },
                        logStore: false),
            SystemPlace(id: .memoryViolations, path: "/private/var/db/reportmemoryexception/MemoryLimitViolations",
                        maxDepth: 2, minDays: 30, skipTopFolders: [], matches: { !neverRemoved($0) }, logStore: false),
            SystemPlace(id: .cores, path: "/cores", maxDepth: 1, minDays: 0, skipTopFolders: [],
                        matches: { $0.hasPrefix("core.") && !neverRemoved($0) }, logStore: false),
        ]
        if includeLogStore {
            let trace: @Sendable (String) -> Bool = { $0.lowercased().hasSuffix(".tracev3") && !neverRemoved($0) }
            out += [
                SystemPlace(id: .logStoreSpecial, path: diagnosticsRoot + "/Special", maxDepth: 1, minDays: 0,
                            skipTopFolders: [], matches: trace, logStore: true),
                SystemPlace(id: .logStoreSignpost, path: diagnosticsRoot + "/Signpost", maxDepth: 1, minDays: 0,
                            skipTopFolders: [], matches: trace, logStore: true),
                SystemPlace(id: .logStoreHighVolume, path: diagnosticsRoot + "/HighVolume", maxDepth: 1, minDays: 0,
                            skipTopFolders: [], matches: trace, logStore: true),
            ]
        }
        return out
    }

    // MARK: Running

    /// Settings of one sweep. Production: root `/`, owners must be system accounts (uid < 500).
    public struct Options: Sendable {
        public var root: String = "/"
        public var budgetPerPlace: TimeInterval = 20
        public var ownerAllowed: @Sendable (uid_t) -> Bool = { $0 < 500 }
        public var sipProtects: Bool = true
        /// Whether to ask `access(W_OK)` of each folder in a dry run (only meaningful as root).
        public var probeWritable: Bool = geteuid() == 0
        public var now: Date = Date()
        public init() {}
    }

    /// Runs every place. nil when `staleDays` is not 1, 7 or 30 (the request is refused).
    public static func run(staleDays: Int, includeLogStore: Bool, dryRun: Bool, options: Options = Options()) -> SystemSweepReport? {
        guard let days = StaleDays.validated(staleDays) else { return nil }
        var report = SystemSweepReport(staleDays: days, dryRun: dryRun, includeLogStore: includeLogStore, places: [])
        let all = places(includeLogStore: includeLogStore)
        // Before anything goes: a clock that went back makes every age wrong. Then nothing is done.
        if let wrong = all.first(where: { clockLooksWrong($0, options: options) }) {
            report.places = all.map { p in
                var r = PlaceReport(id: p.id, path: p.path)
                r.clockLooksWrong = p.id == wrong.id
                return r
            }
            return report
        }
        for place in all {
            report.places.append(sweep(place, staleDays: days, dryRun: dryRun, options: options))
        }
        return report
    }

    static func join(_ root: String, _ path: String) -> String {
        root == "/" ? path : (root.hasSuffix("/") ? String(root.dropLast()) : root) + path
    }

    /// The newest status change time among a place's top-level entries is more than a day ahead.
    static func clockLooksWrong(_ place: SystemPlace, options: Options) -> Bool {
        let (fd, _) = SafeFS.openDirectory(join(options.root, place.path))
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var newest = 0.0
        for name in SafeFS.names(fd).names {
            if let st = SafeFS.lstatAt(fd, name) { newest = max(newest, StaleRule.seconds(st.st_ctimespec)) }
        }
        return ClockCheck.looksWrong(newestStatusChange: newest, now: options.now)
    }

    public static func sweep(_ place: SystemPlace, staleDays: Int, dryRun: Bool, options: Options) -> PlaceReport {
        let path = join(options.root, place.path)
        var r = PlaceReport(id: place.id, path: place.path)
        let (fd, error) = SafeFS.openDirectory(path)
        guard fd >= 0 else {
            switch error {
            case ENOENT: r.missing = true
            case ELOOP, ENOTDIR: r.refused = true
            case EACCES: r.denied += 1
            case EPERM: r.protected += 1; r.protectedReasons[ProtectionReason.other.rawValue, default: 0] += 1
            default: r.failed += 1
            }
            return r
        }
        defer { close(fd) }
        guard let base = SafeFS.fstatFD(fd), SafeFS.isDirectory(base), options.ownerAllowed(base.st_uid) else {
            r.refused = true
            return r
        }
        let rule = StaleRule(days: max(staleDays, place.minDays), now: options.now)
        let deadline = Date().addingTimeInterval(options.budgetPerPlace)
        var ctx = Walk(place: place, rule: rule, dryRun: dryRun, device: base.st_dev, deadline: deadline,
                       options: options, report: r)
        ctx.visit(fd, depth: 1, dirFlags: base.st_flags, isTop: true)
        return ctx.report
    }

    private struct Walk {
        let place: SystemPlace
        let rule: StaleRule
        let dryRun: Bool
        let device: dev_t
        let deadline: Date
        let options: Options
        var report: PlaceReport

        mutating func protect(_ reason: ProtectionReason) {
            report.protected += 1
            report.protectedReasons[reason.rawValue, default: 0] += 1
        }

        mutating func visit(_ fd: Int32, depth: Int, dirFlags: UInt32, isTop: Bool) {
            let (names, error) = SafeFS.names(fd)
            if error == EACCES { report.denied += 1 } else if error == EPERM { protect(.other) } else if error != 0 { report.failed += 1 }
            // In a dry run, whether this folder lets root remove what is in it (asked once).
            var folderProtection: ProtectionReason?? = nil
            for name in names.sorted() {
                if Date() > deadline { report.budgetRanOut = true; return }
                guard let st = SafeFS.lstatAt(fd, name) else {
                    let e = errno
                    if e == EACCES { report.denied += 1 } else if e == EPERM { protect(.other) } else if e != ENOENT { report.failed += 1 }
                    continue
                }
                if SafeFS.isLink(st) || SafeFS.isSpecial(st) { report.skipped += 1; continue }
                if st.st_dev != device { report.skipped += 1; continue }
                if SafeFS.isDirectory(st) {
                    if isTop && place.skipTopFolders.contains(name) { continue }
                    guard depth < place.maxDepth else { continue }
                    let child = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                    guard child >= 0 else {
                        let e = errno
                        if e == EACCES { report.denied += 1 } else if e == EPERM { protect(.other) } else if e != ENOENT { report.failed += 1 }
                        continue
                    }
                    if let cst = SafeFS.fstatFD(child), cst.st_dev == device, cst.st_ino == st.st_ino {
                        visit(child, depth: depth + 1, dirFlags: cst.st_flags, isTop: false)
                    } else {
                        report.skipped += 1
                    }
                    close(child)
                    if report.budgetRanOut { return }
                    continue
                }
                guard SafeFS.isRegular(st), place.matches(name) else { continue }
                // A file with other hard links is never unlinked here: removing one name frees
                // nothing and the other name may be anywhere on the volume.
                guard st.st_nlink == 1, rule.isStale(st) else { report.kept += 1; continue }
                let bytes = SafeFS.allocated(st)
                if dryRun {
                    if folderProtection == nil {
                        let accessError: Int32 = options.probeWritable ? (faccessat(fd, ".", W_OK, 0) == 0 ? 0 : errno) : 0
                        folderProtection = .some(ProtectionReason.decide(accessError: accessError, flags: dirFlags,
                                                                          secureMarker: false, sipProtects: options.sipProtects))
                    }
                    let own = ProtectionReason.decide(accessError: 0, flags: st.st_flags, secureMarker: false,
                                                      sipProtects: options.sipProtects)
                    if let why = own ?? folderProtection! { protect(why); continue }
                    report.files += 1
                    report.bytes += bytes
                    continue
                }
                let e = SafeFS.removeFile(fd, name, device: device, inode: st.st_ino, rule: rule)
                switch e {
                case 0: report.files += 1; report.bytes += bytes
                case ESTALE, ENOENT: report.kept += 1
                case EACCES: report.denied += 1
                default:
                    if let why = ProtectionReason.fromRemovalError(e, flags: st.st_flags | dirFlags, sipProtects: options.sipProtects) {
                        protect(why)
                    } else {
                        report.failed += 1
                    }
                }
            }
        }
    }
}
