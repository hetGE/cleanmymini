import Darwin
import Foundation

/// The user part of System leftovers: stale leftovers in the user's own temporary folder that
/// nothing else cleans. Runs as the user, in the app. `scan` only reads; only `remove` deletes.
///
/// - U1 `<temp>/TemporaryItems/NSIRD_*` folders (Finder and others leave copies there), as a whole.
/// - U2 other top-level entries of `<temp>`, with many exceptions (see `skipReason`).
/// - U3 `/private/var/tmp/com.apple.CoreSimulator.SimDevice.<UUID>` folders of simulators that no
///   longer exist.
/// Never the cache (`C`) or `X` folders, `/private/tmp`, or anything in `~/Library`.
public struct UserTempSweep: Sendable {
    public enum Rule: String, Codable, Sendable, CaseIterable {
        case finderItems, tempFolder, simulatorTemp

        public var title: String {
            switch self {
            case .finderItems: "Finder’s temporary copies"
            case .tempFolder: "Your temporary folder"
            case .simulatorTemp: "Deleted simulators’ temporary folders"
            }
        }
    }

    public enum Skip: String, Codable, Sendable, CaseIterable {
        case fresh, inUse, lockOrSocket, database, runningApp, system, link, ownFolder, incomplete, notOwned, knownSimulator
        /// lsof printed an open path below this folder that cannot be matched back exactly, so
        /// names it might have mangled (non-ASCII, control characters, `\`, `^`, " (") are kept.
        case couldNotCheck

        public var text: String {
            switch self {
            case .fresh: "not stale yet"
            case .inUse: "in use"
            case .lockOrSocket: "lock file or socket"
            case .database: "database files"
            case .runningApp: "belongs to a running app"
            case .system: "macOS’s own"
            case .link: "link or special file"
            case .ownFolder: "CleanMyMini’s own"
            case .incomplete: "could not look at everything inside"
            case .notOwned: "not yours"
            case .knownSimulator: "simulator still exists"
            case .couldNotCheck: "could not check whether it is in use"
            }
        }
    }

    public struct Item: Equatable, Sendable {
        public var rule: Rule
        public var name: String
        public var path: String
        public var bytes: Int64
        public var isFolder: Bool
        public var device: dev_t
        public var inode: ino_t
    }

    public struct Scan: Equatable, Sendable {
        public var items: [Item] = []
        public var skipped: [Rule: [Skip: Int]] = [:]
        public var skippedBytes: [Rule: Int64] = [:]
        /// The open-files check failed or timed out: U1, U2 and U3 remove nothing.
        public var inUseUnknown = false
        /// `simctl` is missing or failed: U3 was not looked at.
        public var simulatorsUnknown = false
        public var budgetRanOut: Set<Rule> = []
        /// A base folder that is a link or not owned as expected.
        public var refused: Set<Rule> = []
        public var openFilesSeconds: Double = 0
        /// Something changed in the future: this Mac's clock looks wrong, so nothing is listed.
        public var clockLooksWrong = false
        public var bytes: Int64 { items.reduce(0) { $0 + $1.bytes } }
        public func items(_ rule: Rule) -> [Item] { items.filter { $0.rule == rule } }

        mutating func skip(_ rule: Rule, _ why: Skip, bytes: Int64 = 0) {
            skipped[rule, default: [:]][why, default: 0] += 1
            skippedBytes[rule, default: 0] += bytes
        }
    }

    /// Everything the sweep asks the system, injectable for the tests.
    public struct Environment: Sendable {
        /// `DARWIN_USER_TEMP_DIR`, as a real path.
        public var tempRoot: String
        public var varTmp: String = "/private/var/tmp"
        public var uid: uid_t = getuid()
        /// The owner `/private/var/tmp` must have (root).
        public var varTmpOwner: uid_t = 0
        /// Canonical paths that some process has open below these folders; nil when the check
        /// failed or timed out.
        public var openFiles: @Sendable ([String]) -> OpenFiles.OpenSet? = { OpenFiles.lsof(under: $0) }
        /// Bundle identifiers and executable names of running processes.
        public var runningNames: @Sendable () -> [String] = { RunningProcesses.names() }
        /// UDIDs (upper case) of the simulators `simctl` knows; nil to skip U3.
        public var knownSimulators: @Sendable () -> Set<String>? = { Simulators.knownUDIDs() }
        /// Names of the app's own folders (skipped by prefix).
        public var ownPrefixes: [String] = ["CleanMyMini", "com.hetge.CleanMyMini"]
        public var budgetPerRule: TimeInterval = 20
        public var now: Date = Date()

        public init(tempRoot: String) { self.tempRoot = tempRoot }

        /// The real user temporary folder, or nil.
        public static func userTempFolder() -> String? {
            var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
            guard confstr(_CS_DARWIN_USER_TEMP_DIR, &buf, buf.count) > 0 else { return nil }
            let raw = String(cString: buf)
            guard let real = realpath(raw, nil) else { return nil }
            defer { free(real) }
            return SafeFS.canonical(String(cString: real))
        }
    }

    public let staleDays: Int
    public let environment: Environment
    public init(staleDays: Int, environment: Environment) {
        self.staleDays = StaleDays.sanitized(staleDays)
        self.environment = environment
    }

    var rule: StaleRule { StaleRule(days: staleDays, now: environment.now) }

    // MARK: Names

    public static func isLockName(_ n: String) -> Bool {
        n == ".lock" || n.hasSuffix(".lock") || n.hasSuffix(".lck") || n.hasSuffix(".pid")
    }

    static let sqliteSides = ["-wal", "-shm", "-journal"]

    /// SQLite side files and databases: `X-wal`, `X-shm`, `X-journal`, and `X` when one of those
    /// is next to it; also `*.sqlite`, `*.sqlite3`, `*.db`.
    public static func databaseNames(_ names: [String]) -> Set<String> {
        var out = Set<String>()
        for n in names {
            let lower = n.lowercased()
            if lower.hasSuffix(".sqlite") || lower.hasSuffix(".sqlite3") || lower.hasSuffix(".db") { out.insert(n) }
            for side in sqliteSides where n.hasSuffix(side) {
                out.insert(n)
                out.insert(String(n.dropLast(side.count)))
            }
        }
        return out
    }

    /// The entry belongs to a running process: its name equals or contains a bundle identifier or
    /// an executable name. Names shorter than four letters count only as a whole word.
    public static func belongsToRunning(_ entry: String, names: [String]) -> Bool {
        let e = entry.lowercased()
        let words = Set(e.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        for raw in names {
            let n = raw.lowercased()
            if n.isEmpty { continue }
            if n.count >= 4 { if e.contains(n) { return true } } else if e == n || words.contains(n) { return true }
        }
        return false
    }

    static func isSimulatorFolder(_ n: String) -> String? {
        let prefix = "com.apple.CoreSimulator.SimDevice."
        guard n.hasPrefix(prefix) else { return nil }
        let uuid = String(n.dropFirst(prefix.count))
        return UUID(uuidString: uuid) != nil ? uuid.uppercased() : nil
    }

    // MARK: Scan (read-only)

    /// Lists what a run would remove. Only reads (open, fstatat, readdir; `lsof` and `simctl list`).
    public func scan() -> Scan {
        var s = Scan()
        let env = environment
        let temp = SafeFS.canonical(env.tempRoot)
        let tempItems = temp + "/TemporaryItems"
        let varTmp = SafeFS.canonical(env.varTmp)
        let started = Date()
        let open = env.openFiles([temp, varTmp])
        s.openFilesSeconds = Date().timeIntervalSince(started)
        guard let open else {
            s.inUseUnknown = true
            return s
        }
        let running = env.runningNames()
        let ambiguous = open.ambiguous

        func openTops(under root: String) -> Set<String> {
            var out = Set<String>()
            let prefix = root + "/"
            for p in open.paths where p.hasPrefix(prefix) {
                if let first = p.dropFirst(prefix.count).split(separator: "/").first { out.insert(String(first)) }
            }
            return out
        }

        let openInItems = openTops(under: tempItems), openInTemp = openTops(under: temp), openInVarTmp = openTops(under: varTmp)
        // U1
        scanFolder(tempItems, rule: .finderItems, owner: env.uid, openTops: openInItems, ambiguous: ambiguous, into: &s) { name, st, _ in
            guard name.hasPrefix("NSIRD_") else { return .ignore }
            guard SafeFS.isDirectory(st) else { return .ignore }
            return openInItems.contains(name) ? .skip(.inUse) : .folder
        }
        // U2
        scanFolder(temp, rule: .tempFolder, owner: env.uid, openTops: openInTemp, ambiguous: ambiguous, into: &s) { name, st, names in
            if name == "TemporaryItems" { return .ignore }
            if SafeFS.isSpecial(st) { return .skip(.lockOrSocket) }
            if SafeFS.isLink(st) { return .skip(.link) }
            if env.ownPrefixes.contains(where: { name.hasPrefix($0) || name.contains($0) }) { return .skip(.ownFolder) }
            if name.hasPrefix("com.apple.") || name.hasPrefix(".com.apple.") { return .skip(.system) }
            if Self.isLockName(name) { return .skip(.lockOrSocket) }
            if names.contains(name) { return .skip(.database) }
            if st.st_uid != env.uid { return .skip(.notOwned) }
            if openInTemp.contains(name) { return .skip(.inUse) }
            if Self.belongsToRunning(name, names: running) { return .skip(.runningApp) }
            if SafeFS.isDirectory(st) { return .folder }
            return SafeFS.isRegular(st) ? .file : .skip(.link)
        }
        // U3
        if let known = env.knownSimulators() {
            scanFolder(varTmp, rule: .simulatorTemp, owner: env.varTmpOwner, openTops: openInVarTmp, ambiguous: ambiguous,
                       into: &s) { name, st, _ in
                guard let uuid = Self.isSimulatorFolder(name), SafeFS.isDirectory(st) else { return .ignore }
                if st.st_uid != env.uid { return .skip(.notOwned) }
                if known.contains(uuid) { return .skip(.knownSimulator) }
                return openInVarTmp.contains(name) ? .skip(.inUse) : .folder
            }
        } else {
            s.simulatorsUnknown = true
        }
        if s.clockLooksWrong { s.items = [] }
        s.items.sort { ($0.rule.rawValue, -$0.bytes, $0.name) < ($1.rule.rawValue, -$1.bytes, $1.name) }
        return s
    }

    enum Decision { case ignore, skip(Skip), folder, file }

    /// A name lsof may print in a form that cannot be matched back for sure.
    public static func isRiskyName(_ n: String) -> Bool {
        n.contains(" (") || n.contains("\\") || n.contains("^")
            || n.unicodeScalars.contains { !$0.isASCII || $0.value < 0x20 || $0.value == 0x7F }
    }

    private func scanFolder(_ path: String, rule ruleID: Rule, owner: uid_t, openTops: Set<String>, ambiguous: Bool,
                            into s: inout Scan, decide: (String, stat, Set<String>) -> Decision) {
        let (fd, error) = SafeFS.openDirectory(path)
        guard fd >= 0 else {
            if error != ENOENT { s.refused.insert(ruleID) }
            return
        }
        defer { close(fd) }
        guard let base = SafeFS.fstatFD(fd), SafeFS.isDirectory(base), base.st_uid == owner else {
            s.refused.insert(ruleID)
            return
        }
        let deadline = Date().addingTimeInterval(environment.budgetPerRule)
        let names = SafeFS.names(fd).names.sorted()
        let databases = Self.databaseNames(names)
        let rule = self.rule
        // An open path lsof printed that does not map exactly onto an entry here (or could not be
        // decoded at all): fail safe for every name it might have mangled.
        let uncertain = ambiguous || !openTops.isSubset(of: Set(names))
        var newestChange = 0.0
        defer {
            if ClockCheck.looksWrong(newestStatusChange: newestChange, now: environment.now) { s.clockLooksWrong = true }
        }
        for name in names {
            if Date() > deadline { s.budgetRanOut.insert(ruleID); return }
            guard let st = SafeFS.lstatAt(fd, name) else { continue }
            newestChange = max(newestChange, StaleRule.seconds(st.st_ctimespec))
            if st.st_dev != base.st_dev { s.skip(ruleID, .incomplete); continue }
            var decision = decide(name, st, databases)
            if uncertain, Self.isRiskyName(name) {
                switch decision {
                case .file, .folder: decision = .skip(.couldNotCheck)
                default: break
                }
            }
            switch decision {
            case .ignore: continue
            case .skip(let why): s.skip(ruleID, why, bytes: SafeFS.isDirectory(st) ? 0 : SafeFS.freed(st))
            case .file:
                if !rule.isStale(st) { s.skip(ruleID, .fresh, bytes: SafeFS.freed(st)); continue }
                s.items.append(Item(rule: ruleID, name: name, path: path + "/" + name, bytes: SafeFS.freed(st),
                                    isFolder: false, device: st.st_dev, inode: st.st_ino))
            case .folder:
                let t = SafeFS.summarize(fd, name, device: base.st_dev, deadline: deadline)
                if t.budgetRanOut { s.budgetRanOut.insert(ruleID); s.skip(ruleID, .incomplete, bytes: t.bytes); return }
                // A deleted simulator's folder always holds its dead syslog socket; elsewhere a
                // socket or FIFO means something may still talk through it.
                if t.hasSpecial && ruleID != .simulatorTemp { s.skip(ruleID, .lockOrSocket, bytes: t.bytes); continue }
                if t.incomplete { s.skip(ruleID, .incomplete, bytes: t.bytes); continue }
                if !rule.isStale(newest: t.newest) { s.skip(ruleID, .fresh, bytes: t.bytes); continue }
                s.items.append(Item(rule: ruleID, name: name, path: path + "/" + name, bytes: t.bytes,
                                    isFolder: true, device: st.st_dev, inode: st.st_ino))
            }
        }
    }

    // MARK: Remove

    public struct Removal: Equatable, Sendable {
        public var removed: [Rule: Int] = [:]
        public var bytes: [Rule: Int64] = [:]
        /// Items that changed since the scan, or have something fresh inside now, or for which the
        /// time left was too short: kept whole, nothing in them touched.
        public var kept: [Rule: Int] = [:]
        /// Folders of which some went before something stopped the removal (a fresh entry, an
        /// error, the time limit): their freed bytes are counted.
        public var partly: [Rule: Int] = [:]
        public var failed: [Rule: Int] = [:]
        public var firstError: Int32 = 0
        public var totalBytes: Int64 { bytes.values.reduce(0, +) }
    }

    /// Removes the items of `scan` (fd-relative, links never followed, each checked again just
    /// before it goes). Nothing is removed when the scan could not check what is in use.
    public func remove(_ scan: Scan) -> Removal {
        var r = Removal()
        guard !scan.inUseUnknown, !scan.clockLooksWrong else { return r }
        let rule = self.rule
        let deadline = Date().addingTimeInterval(environment.budgetPerRule * 3)
        let byFolder = Dictionary(grouping: scan.items) { ($0.path as NSString).deletingLastPathComponent }
        for (folder, items) in byFolder.sorted(by: { $0.key < $1.key }) {
            let (fd, _) = SafeFS.openDirectory(folder)
            guard fd >= 0 else { for i in items { r.failed[i.rule, default: 0] += 1 }; continue }
            defer { close(fd) }
            for item in items {
                if Date() > deadline { r.kept[item.rule, default: 0] += 1; continue }
                if item.isFolder {
                    let out = SafeFS.removeTree(fd, item.name, device: item.device, inode: item.inode, rule: rule,
                                                deadline: deadline, allowSpecial: item.rule == .simulatorTemp)
                    r.bytes[item.rule, default: 0] += out.bytes
                    if out.complete {
                        r.removed[item.rule, default: 0] += 1
                    } else if out.partly {
                        r.partly[item.rule, default: 0] += 1
                        if r.firstError == 0, out.error != ETIMEDOUT { r.firstError = out.error }
                    } else if out.error == 0 || out.error == ESTALE || out.error == ETIMEDOUT {
                        r.kept[item.rule, default: 0] += 1
                    } else {
                        r.failed[item.rule, default: 0] += 1
                        if r.firstError == 0 { r.firstError = out.error }
                    }
                } else {
                    switch SafeFS.removeFile(fd, item.name, device: item.device, inode: item.inode, rule: rule) {
                    case 0:
                        r.removed[item.rule, default: 0] += 1
                        r.bytes[item.rule, default: 0] += item.bytes
                    case ESTALE, ENOENT: r.kept[item.rule, default: 0] += 1
                    case let e:
                        r.failed[item.rule, default: 0] += 1
                        if r.firstError == 0 { r.firstError = e }
                    }
                }
            }
        }
        return r
    }
}

// MARK: - What the system says

/// Which files processes have open: one `lsof` pass over every process this user can see,
/// filtered to the folders asked about. `lsof` also reports memory-mapped files and working
/// directories, which a walk of file descriptors would miss.
public enum OpenFiles {
    /// Open paths below the folders asked about.
    public struct OpenSet: Equatable, Sendable {
        /// Canonical paths, lsof's escapes undone.
        public var paths: Set<String>
        /// Some open path below those folders could not be read back exactly (an escape that may
        /// be a literal character, or bytes that are not UTF-8): names it may stand for are kept.
        public var ambiguous: Bool
        public init(_ paths: Set<String> = [], ambiguous: Bool = false) { self.paths = paths; self.ambiguous = ambiguous }
    }

    public static func lsof(under roots: [String], timeout: TimeInterval = 15,
                            executable: String = "/usr/sbin/lsof") -> OpenSet? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = ["-n", "-P", "-w", "-F", "pn"]
        // LANG=C: lsof escapes every byte that is not printable ASCII the same way (`\xNN`).
        p.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "C", "LC_ALL": "C"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        let box = DataBox()
        let reader = DispatchQueue(label: "lsof.read")
        let readDone = DispatchSemaphore(value: 0)
        do { try p.run() } catch { return nil }
        reader.async {
            box.data = out.fileHandleForReading.readDataToEndOfFile()
            readDone.signal()
        }
        if readDone.wait(timeout: .now() + timeout) == .timedOut {
            p.terminate()
            return nil
        }
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        return parse(box.data, under: roots)
    }

    final class DataBox: @unchecked Sendable { var data = Data() }

    /// Undoes lsof's escapes in a name: `\\`, `\n`, `\t`, `\r`, `\b`, `\f`, `\xNN`, and `^X` for
    /// a control character. `exact` is false when the result may differ from the real name (an
    /// unknown escape, `^` that could be literal, bytes that are not UTF-8).
    public static func decode(_ raw: [UInt8]) -> (path: String, exact: Bool) {
        var out: [UInt8] = []
        var exact = true
        var i = 0
        func hex(_ b: UInt8) -> UInt8? {
            switch b {
            case 0x30...0x39: b - 0x30
            case 0x41...0x46: b - 0x41 + 10
            case 0x61...0x66: b - 0x61 + 10
            default: nil
            }
        }
        while i < raw.count {
            let b = raw[i]
            if b == 0x5C, i + 1 < raw.count {
                let c = raw[i + 1]
                switch c {
                case 0x5C: out.append(0x5C); i += 2
                case 0x6E: out.append(0x0A); i += 2
                case 0x74: out.append(0x09); i += 2
                case 0x72: out.append(0x0D); i += 2
                case 0x62: out.append(0x08); i += 2
                case 0x66: out.append(0x0C); i += 2
                case 0x78 where i + 3 < raw.count:
                    if let h = hex(raw[i + 2]), let l = hex(raw[i + 3]) { out.append(h << 4 | l); i += 4 }
                    else { exact = false; out.append(b); i += 1 }
                default: exact = false; out.append(b); i += 1
                }
            } else if b == 0x5C {
                exact = false; out.append(b); i += 1
            } else if b == 0x5E, i + 1 < raw.count, (0x40...0x5F).contains(raw[i + 1]) || raw[i + 1] == 0x3F {
                // `^A`: a control character, or a literal caret before a capital letter.
                exact = false
                out.append(raw[i + 1] == 0x3F ? 0x7F : raw[i + 1] ^ 0x40)
                i += 2
            } else {
                out.append(b); i += 1
            }
        }
        if let s = String(bytes: out, encoding: .utf8) { return (s, exact) }
        return (String(decoding: out, as: UTF8.self), false)
    }

    /// `lsof -F pn` output → the canonical paths below `roots` (and the roots themselves), with
    /// lsof's escapes undone and only an exact trailing " (deleted)" dropped. nil when the output
    /// lists no process at all (nothing was really checked).
    public static func parse(_ output: Data, under roots: [String]) -> OpenSet? {
        let canonicalRoots = roots.map(SafeFS.canonical)
        var sawProcess = false
        var set = OpenSet()
        for line in output.split(separator: 0x0A) {
            guard let first = line.first else { continue }
            if first == UInt8(ascii: "p") { sawProcess = true; continue }
            guard first == UInt8(ascii: "n"), line.count > 1, line[line.startIndex + 1] == UInt8(ascii: "/") else { continue }
            var raw = Array(line.dropFirst())
            let deleted = Array(" (deleted)".utf8)
            if raw.count > deleted.count, Array(raw.suffix(deleted.count)) == deleted { raw.removeLast(deleted.count) }
            let (decoded, exact) = decode(raw)
            let path = SafeFS.canonical(decoded)
            // Roots are plain ASCII paths, so the escaped and the real prefix are the same.
            guard canonicalRoots.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) else { continue }
            set.paths.insert(path)
            if !exact { set.ambiguous = true }
        }
        return sawProcess ? set : nil
    }

    public static func parse(_ output: String, under roots: [String]) -> OpenSet? {
        parse(Data(output.utf8), under: roots)
    }
}

/// Names of running processes: executable names and, for apps, their bundle identifiers.
public enum RunningProcesses {
    public static func names() -> [String] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let n = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard n > 0 else { return [] }
        var out = Set<String>()
        var bundles: [String: String?] = [:]
        for pid in pids.prefix(Int(n)) where pid > 0 {
            var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
            if proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 {
                let path = String(cString: buf)
                out.insert((path as NSString).lastPathComponent)
                if let r = path.range(of: ".app/Contents/", options: .backwards) {
                    let app = String(path[..<r.lowerBound]) + ".app"
                    if bundles[app] == nil {
                        let plist = NSDictionary(contentsOfFile: app + "/Contents/Info.plist")
                        bundles[app] = .some(plist?["CFBundleIdentifier"] as? String)
                    }
                    if let id = bundles[app] ?? nil { out.insert(id) }
                }
            } else {
                var name = [CChar](repeating: 0, count: 256)
                if proc_name(pid, &name, UInt32(name.count)) > 0 { out.insert(String(cString: name)) }
            }
        }
        return out.sorted()
    }
}

/// The simulators Xcode knows, from `simctl list devices -j`. Only Xcode's own `simctl` is used
/// (never `xcrun`, which may offer to install the command line tools).
public enum Simulators {
    public static func simctlPath() -> String? {
        var candidates: [String] = []
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
        p.arguments = ["-p"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        if (try? p.run()) != nil {
            let dir = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            p.waitUntilExit()
            if p.terminationStatus == 0, !dir.isEmpty { candidates.append(dir + "/usr/bin/simctl") }
        }
        candidates.append("/Applications/Xcode.app/Contents/Developer/usr/bin/simctl")
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Every simulator this user has: what `simctl` lists in the default set, plus the device
    /// folders of the default, XCTest and Previews sets. nil when `simctl` is missing or fails.
    public static func knownUDIDs(timeout: TimeInterval = 20, home: String = NSHomeDirectory()) -> Set<String>? {
        guard var known = listedUDIDs(timeout: timeout) else { return nil }
        for set in ["Library/Developer/CoreSimulator/Devices", "Library/Developer/XCTestDevices",
                    "Library/Developer/Xcode/UserData/Previews/Simulator Devices"] {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: home + "/" + set)) ?? []
            where UUID(uuidString: name) != nil {
                known.insert(name.uppercased())
            }
        }
        return known
    }

    static func listedUDIDs(timeout: TimeInterval) -> Set<String>? {
        guard let simctl = simctlPath() else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: simctl)
        p.arguments = ["list", "devices", "-j"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        let box = OpenFiles.DataBox()
        let done = DispatchSemaphore(value: 0)
        do { try p.run() } catch { return nil }
        DispatchQueue.global().async {
            box.data = pipe.fileHandleForReading.readDataToEndOfFile()
            done.signal()
        }
        if done.wait(timeout: .now() + timeout) == .timedOut { p.terminate(); return nil }
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        return parse(box.data)
    }

    /// `{"devices":{"<runtime>":[{"udid":"…"}, …]}}` → the UDIDs, upper case. nil when malformed.
    public static func parse(_ data: Data) -> Set<String>? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let devices = obj["devices"] as? [String: Any] else { return nil }
        var out = Set<String>()
        for case let list as [[String: Any]] in devices.values {
            for d in list { if let u = d["udid"] as? String { out.insert(u.uppercased()) } }
        }
        return out
    }
}
