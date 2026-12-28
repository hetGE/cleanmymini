import CleanCore
import Darwin
import Foundation

/// Lets one task at a time through (Mole estimate and run never overlap).
actor AsyncGate {
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }
}

/// `mo --version`, read once per executable path.
final class VersionCache: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]
    func get(_ path: String) -> String? { lock.lock(); defer { lock.unlock() }; return values[path] }
    func set(_ path: String, _ v: String) { lock.lock(); values[path] = v; lock.unlock() }
}

/// Collects every line of a Mole run for parsing at the end (bounded).
private final class MoleLines: @unchecked Sendable {
    static let cap = 20_000
    private let lock = NSLock()
    private var storage: [String] = []
    func append(_ s: String) {
        lock.lock()
        storage.append(s)
        if storage.count > Self.cap { storage.removeFirst(storage.count - Self.cap) }
        lock.unlock()
    }
    var lines: [String] { lock.lock(); defer { lock.unlock() }; return storage }
}

extension ScriptRunner {
    public static let moleNotInstalled = "Mole is not installed"
    public static let trashNotProtected = "Could not protect the Trash; Mole was not run"

    /// The fixed command line. No user-supplied arguments, ever.
    static func moleArguments(dryRun: Bool) -> [String] {
        dryRun ? ["clean", "--dry-run"] : ["clean"]
    }

    var moleCandidates: [String] { configuration.moleCandidates ?? MoleLocator.defaultCandidates(home: home) }

    /// The first Mole executable found, or nil.
    public func moleExecutable() -> String? { MoleLocator.locate(moleCandidates) }

    /// The usual child environment, plus no colours, a dumb terminal, and ~/.local/bin on PATH.
    var moleEnvironment: [String: String] {
        var e = childEnvironment
        e["PATH"] = (e["PATH"] ?? searchPath) + ":\(home)/.local/bin"
        e["NO_COLOR"] = "1"
        e["TERM"] = "dumb"
        return e
    }

    func trashGuard(for exe: String, settings: Settings = Settings()) -> MoleTrashGuard {
        MoleTrashGuard(home: home, moleBaseScript: MoleLocator.baseScript(forExecutable: exe),
                       leaveTrash: settings.moleLeaveTrash, keepPaths: Self.moleKeepPaths(settings))
    }

    /// What Mole keeps in a run with these settings: the user's keep list, and the paths of piles
    /// the app's own step took over in this clean (one owner per pile).
    static func moleKeepPaths(_ settings: Settings) -> [String] {
        MoleKeepPaths.cleaned(settings.moleKeepPaths) + CleanerRegistry.pathsHandedFromMole(settings)
    }

    var moleOperationsLog: String { "\(home)/Library/Logs/mole/operations.log" }

    public func availability(_ cleaner: CleanerID) async -> String? {
        guard cleaner == .mole else { return nil }
        return moleExecutable() == nil ? Self.moleNotInstalled : nil
    }

    /// "1.78.0" from `mo --version` (cached per path); nil if it cannot be read.
    public func moleVersion(_ exe: String) async -> String? {
        if let v = moleVersions.get(exe) { return v }
        let spec = ChildProcess.Spec(executable: exe, arguments: ["--version"], environment: moleEnvironment,
                                     currentDirectory: home, timeout: 15, killGrace: 2)
        let (exit, lines) = await ChildProcess.capture(spec)
        guard exit == .exited(0), let v = MoleOutput.version(from: lines) else { return nil }
        moleVersions.set(exe, v)
        return v
    }

    /// "Mole 1.78.0 · /opt/homebrew/bin/mo" for Settings; nil when not installed.
    public func moleDescription() async -> String? {
        guard let exe = moleExecutable() else { return nil }
        let v = await moleVersion(exe)
        return "Mole \(v ?? "(version unknown)") · \(exe)"
    }

    // MARK: Estimate

    /// `mo clean --dry-run`, with the same Trash protection as a run so the figure matches.
    /// Mole's preview leaves out npm, pnpm, pip and Docker, so this is a lower bound.
    func estimateMole(settings: Settings) async -> Int64? {
        guard let exe = moleExecutable() else { return nil }
        await moleGate.acquire()
        let lines = await withTrashSetting(settings, exe: exe, strict: false) { () async -> [String] in
            let spec = ChildProcess.Spec(executable: exe, arguments: Self.moleArguments(dryRun: true),
                                         environment: moleEnvironment, currentDirectory: home,
                                         timeout: configuration.moleEstimateTimeout, killGrace: configuration.killGrace)
            let (exit, lines) = await ChildProcess.capture(spec)
            return exit == .exited(0) ? lines : []
        }
        await moleGate.release()
        guard let lines, !lines.isEmpty else { return nil }
        if let s = MoleOutput.summary(in: lines, kind: .potential) { return s.bytes }
        if MoleOutput.saysAlreadyClean(lines) { return 0 }
        return nil
    }

    /// The Preview: `mo clean --dry-run` with its output streamed, the same Trash protection as the
    /// estimate. Mole's preview leaves out npm, pnpm, pip and Docker, so the figure is a lower bound.
    func previewMole(settings: Settings, onOutput: @escaping @Sendable (String) -> Void) async -> PreviewResult {
        guard let exe = moleExecutable() else {
            return PreviewResult(cleaner: .mole, outcome: .failed(Self.moleNotInstalled), bytes: nil)
        }
        await moleGate.acquire()
        let version = await moleVersion(exe)
        let args = Self.moleArguments(dryRun: true)
        onOutput("==> \(exe) \(args.joined(separator: " ")) (Mole \(version ?? "version unknown"))")
        onOutput(settings.moleLeaveTrash
                 ? "The Trash is left alone, as in a clean (Settings › Mole)."
                 : "Leave the Trash alone is off in Settings: a clean empties the Trash.")
        let collected = MoleLines()
        let child: ChildResult? = await withTrashSetting(settings, exe: exe, strict: false) { () async -> ChildResult in
            let spec = ChildProcess.Spec(executable: exe, arguments: args, environment: moleEnvironment,
                                         currentDirectory: home, timeout: configuration.previewTimeout,
                                         killGrace: configuration.killGrace)
            let state = BlankState()
            return await ChildProcess.run(spec) { raw in
                let line = MoleOutput.clean(raw)
                collected.append(line)
                if MoleOutput.isRuler(line) { return }
                if line.trimmingCharacters(in: .whitespaces).isEmpty {
                    if state.swapBlank(true) { return }
                    onOutput("")
                    return
                }
                _ = state.swapBlank(false)
                onOutput(line)
            }
        }
        await moleGate.release()
        let lines = collected.lines
        guard let child else { return PreviewResult(cleaner: .mole, outcome: .failed("Mole did not start"), bytes: nil) }
        switch child.exit {
        case .exited(0):
            if let s = MoleOutput.summary(in: lines, kind: .potential) {
                onOutput("Mole's preview leaves out the npm, pnpm, pip and Docker caches a clean also clears, so a clean usually frees more.")
                return PreviewResult(cleaner: .mole, outcome: .success, bytes: s.bytes, bound: .atLeast)
            }
            if MoleOutput.saysAlreadyClean(lines) { return PreviewResult(cleaner: .mole, outcome: .success, bytes: 0, bound: .atLeast) }
            return PreviewResult(cleaner: .mole, outcome: .success, bytes: nil, bound: .atLeast)
        case .timedOut:
            return PreviewResult(cleaner: .mole, outcome: .failed("timed out"), bytes: nil)
        case .exited(let code):
            let last = MoleOutput.lastMeaningfulLine(lines)
            return PreviewResult(cleaner: .mole, outcome: .failed("exit code \(code)" + (last.map { ": \($0)" } ?? "")), bytes: nil)
        case .signaled(let sig):
            return PreviewResult(cleaner: .mole, outcome: .failed("killed by signal \(sig)"), bytes: nil)
        case .launchFailed(let why):
            return PreviewResult(cleaner: .mole, outcome: .failed(why), bytes: nil)
        }
    }

    /// Runs `body` with the Trash protected (setting on) or with any entry the app left behind
    /// removed (setting off), and undoes the protection afterwards.
    /// - Parameter strict: a run refuses to start unless the protection is verified; returns nil then.
    private func withTrashSetting<T>(_ settings: Settings, exe: String, strict: Bool,
                                     onOutput: (@Sendable (String) -> Void)? = nil,
                                     failure: ((String) -> Void)? = nil,
                                     _ body: () async -> T) async -> T? {
        let guardian = trashGuard(for: exe, settings: settings)
        guard settings.moleLeaveTrash || !guardian.keepPaths.isEmpty else {
            guardian.removeLeftovers()
            return await body()
        }
        // The Trash goes in this run: no entry for it may be left over from an earlier run.
        if !settings.moleLeaveTrash { guardian.removeLeftovers() }
        var change: MoleTrashGuard.Change = .none
        let trashAlreadyProtected = guardian.isProtected()
        do {
            change = try guardian.protect()
        } catch {
            let why = (error as? MoleTrashGuard.Failure)?.message ?? error.localizedDescription
            if strict { failure?(why); return nil }
            return await body()
        }
        if strict && settings.moleLeaveTrash && !verifyTrashProtection(guardian) {
            guardian.restore(change)
            failure?("\(guardian.whitelistPath) does not list \(guardian.trashPath)")
            return nil
        }
        if strict && !guardian.keepsAll() {
            guardian.restore(change)
            failure?("\(guardian.whitelistPath) does not list every path Mole must keep")
            return nil
        }
        if strict && !guardian.keepPaths.isEmpty {
            let handed = CleanerRegistry.pathsHandedFromMole(settings)
            if !handed.isEmpty {
                onOutput?("Mole keeps \(handed.joined(separator: ", ")) in this clean: Xcode is open, so Mole would skip it and the Xcode step took it.")
            }
            let own = MoleKeepPaths.cleaned(settings.moleKeepPaths).count
            if own > 0 { onOutput?("Mole keeps \(own) path\(own == 1 ? "" : "s") from your keep list (Settings › Mole) for this run.") }
        }
        if strict && settings.moleLeaveTrash {
            switch change {
            case _ where trashAlreadyProtected, .none: onOutput?("Trash left alone: your Mole whitelist already protects \(guardian.trashPath).")
            case .appended: onOutput?("Trash left alone: \(guardian.trashPath) is added to \(guardian.whitelistPath) for this run.")
            case .created: onOutput?("Trash left alone: \(guardian.whitelistPath) is created for this run with Mole's defaults and \(guardian.trashPath).")
            }
        }
        let result = await body()
        guardian.restore(change)
        guardian.removeLeftovers()
        return result
    }

    // MARK: Leftovers at launch

    /// What `removeMoleLeftoversAtLaunch` found and did.
    public enum MoleLeftovers: Equatable, Sendable {
        case none                       // no line of the app's in the whitelist (or no whitelist)
        case removed                    // the app's lines are gone; the user's lines are as they were
        case moleRunning                // a Mole process runs (perhaps one the app started before it quit): left alone
        case processesUnknown           // the process list could not be read: left alone
        case notRemoved                 // the file could not be rewritten: left alone
    }

    /// Takes out the whitelist lines an earlier run of the app left behind (it quit or crashed during
    /// a Mole run), so Mole run by hand behaves as the user set it up. Only lines under the app's own
    /// marker comments go, and only while no Mole process of this user runs: an orphaned run of the
    /// app's may still count on them. Waits for any estimate, preview or run of this app to finish.
    /// - Parameter processCommands: this user's process command lines; nil = cannot tell (tests inject it).
    /// - Parameter moleProcess: told the command line of the Mole process that held the clean-up back.
    public func removeMoleLeftoversAtLaunch(processCommands: (() async -> [String]?)? = nil,
                                            moleProcess: ((String) -> Void)? = nil) async -> MoleLeftovers {
        let exe = moleExecutable()
        let guardian = MoleTrashGuard(home: home, moleBaseScript: exe.flatMap { MoleLocator.baseScript(forExecutable: $0) })
        guard guardian.hasLeftovers() else { return .none }
        await moleGate.acquire()
        let result: MoleLeftovers
        if !guardian.hasLeftovers() {
            result = .none
        } else if let commands = await (processCommands ?? { await Self.userProcessCommands() })() {
            if let running = commands.first(where: MoleTrashGuard.isMoleProcess) {
                moleProcess?(running)
                result = .moleRunning
            } else {
                guardian.removeLeftovers()
                result = guardian.hasLeftovers() ? .notRemoved : .removed
            }
        } else {
            result = .processesUnknown
        }
        await moleGate.release()
        return result
    }

    /// `ps -U <uid> -o command=`: the command lines of this user's processes; nil when ps fails.
    static func userProcessCommands() async -> [String]? {
        let spec = ChildProcess.Spec(executable: "/bin/ps", arguments: ["-U", String(getuid()), "-o", "command="],
                                     environment: ["PATH": "/usr/bin:/bin"], currentDirectory: "/", timeout: 10, killGrace: 2)
        let (exit, lines) = await ChildProcess.capture(spec)
        guard exit == .exited(0), !lines.isEmpty else { return nil }
        return lines
    }

    // MARK: Run

    /// `mo clean`. Returns the outcome and the bytes Mole says it removed.
    func runMole(settings: Settings, onOutput: @escaping @Sendable (String) -> Void) async -> (CleanerOutcome, Int64?) {
        guard let exe = moleExecutable() else { return (.failed(Self.moleNotInstalled), nil) }
        await moleGate.acquire()
        let version = await moleVersion(exe)
        let args = Self.moleArguments(dryRun: false)
        onOutput("==> \(exe) \(args.joined(separator: " ")) (Mole \(version ?? "version unknown"))")
        if !settings.moleLeaveTrash {
            onOutput("Leave the Trash alone is off in Settings: Mole empties the Trash.")
        }

        let timeout = configuration.timeouts[.mole] ?? 15 * 60
        let collected = MoleLines()
        let problem = VersionCache()          // holds the protection failure, if any
        let child: ChildResult? = await withTrashSetting(
            settings, exe: exe, strict: true, onOutput: onOutput,
            failure: { problem.set("why", $0) }
        ) { () async -> ChildResult in
            let spec = ChildProcess.Spec(executable: exe, arguments: args, environment: moleEnvironment,
                                         currentDirectory: home, timeout: timeout, killGrace: configuration.killGrace)
            let state = BlankState()
            return await ChildProcess.run(spec) { raw in
                let line = MoleOutput.clean(raw)
                collected.append(line)
                // Readable log: no rulers, no runs of blank lines.
                if MoleOutput.isRuler(line) { return }
                if line.trimmingCharacters(in: .whitespaces).isEmpty {
                    if state.swapBlank(true) { return }
                    onOutput("")
                    return
                }
                _ = state.swapBlank(false)
                onOutput(line)
            }
        }
        await moleGate.release()

        guard let child else {
            if let p = problem.get("why") { onOutput("Could not protect the Trash: \(p)") }
            return (.failed(Self.trashNotProtected), nil)
        }
        let lines = collected.lines
        var reported: Int64? = nil
        if let s = MoleOutput.summary(in: lines, kind: .removed) {
            reported = s.bytes
            onOutput(MoleOutput.reportLine(s))
        } else if let fromLog = sessionEndFromOperationsLog(pid: child.pid) {
            reported = fromLog.bytes
            onOutput("Mole's operations log reports \(LogBytes.decimal(fromLog.bytes)) removed (\(fromLog.items) item\(fromLog.items == 1 ? "" : "s")).")
        } else if MoleOutput.saysAlreadyClean(lines) {
            reported = 0
            onOutput("Mole reports nothing to remove: already clean.")
        } else if child.exit == .exited(0) {
            onOutput("Mole did not report how much it removed.")
        }

        switch child.exit {
        case .exited(0):
            return (.success, reported)
        case .timedOut:
            return (.failed("Timed out after \(Self.minutes(timeout))"), reported)
        case .exited(143), .signaled(SIGTERM):
            return (.failed("Mole was stopped (terminated)"), reported)
        case .exited(let code):
            let last = MoleOutput.lastMeaningfulLine(lines)
            return (.failed("exit code \(code)" + (last.map { ": \($0)" } ?? "")), reported)
        case .signaled(let sig):
            return (.failed("killed by signal \(sig)"), reported)
        case .launchFailed(let why):
            return (.failed(why), nil)
        }
    }

    /// The "session ended" line of the run with this PID, from the tail of Mole's operations log.
    func sessionEndFromOperationsLog(pid: Int32) -> (bytes: Int64, items: Int)? {
        guard pid > 0, let handle = FileHandle(forReadingAtPath: moleOperationsLog) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let start = size > 262_144 ? size - 262_144 : 0
        try? handle.seek(toOffset: start)
        guard let data = try? handle.readToEnd() else { return nil }
        return MoleOutput.sessionEnd(inOperationsLog: String(decoding: data, as: UTF8.self), pid: pid, dryRun: false)
    }

    /// "15 min", "45 s".
    static func minutes(_ seconds: TimeInterval) -> String {
        seconds >= 60 ? "\(Int((seconds / 60).rounded())) min" : "\(Int(seconds.rounded())) s"
    }
}

/// Tracks whether the last line passed on was blank.
private final class BlankState: @unchecked Sendable {
    private let lock = NSLock()
    private var last = true          // drop leading blank lines too
    /// Sets the new value and returns the previous one.
    func swapBlank(_ v: Bool) -> Bool { lock.lock(); defer { lock.unlock() }; let old = last; last = v; return old }
}

/// Decimal sizes the way Mole prints them ("20.76GB"), for lines quoting its figures.
enum LogBytes {
    static func decimal(_ bytes: Int64) -> String {
        let b = Double(max(0, bytes))
        if b >= 1e9 { return String(format: "%.2fGB", b / 1e9) }
        if b >= 1e6 { return String(format: "%.1fMB", b / 1e6) }
        if b >= 1e3 { return String(format: "%.0fKB", b / 1e3) }
        return "\(Int(b))B"
    }
}
