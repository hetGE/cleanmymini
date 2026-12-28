import Foundation

/// The `cleanmymini` command line, parsed.
public struct CLIInvocation: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case help
        case version
        case run(ControlRequest.Command)
    }

    public var action: Action
    public var cleaners: [String] = []
    public var busy: ControlRequest.Busy? = nil
    public var waitSeconds: Double? = nil
    public var forceOrbStackReset = false
    public var json = false
    public var verbose = false
    /// `--socket PATH` (or `CLEANMYMINI_SOCKET`): talk to the app listening there (tests, dry runs).
    public var socket: String? = nil
    /// `--dry-run`: talk to a dry-run copy of the app (its own socket); read the dry-run settings.
    public var dryRun = false
    /// `--no-launch`: fail instead of opening CleanMyMini when it is not running.
    public var noLaunch = false

    public init(action: Action) { self.action = action }

    /// The request this invocation sends.
    public var request: ControlRequest? {
        guard case .run(let cmd) = action else { return nil }
        var r = ControlRequest(cmd: cmd)
        if cmd == .preview || cmd == .clean, !cleaners.isEmpty { r.cleaners = cleaners }
        if cmd == .clean {
            r.busy = busy ?? .skip
            if busy == .wait { r.waitSeconds = waitSeconds ?? 60 }
            if forceOrbStackReset { r.forceOrbStackReset = true }
        }
        return r
    }

    /// Verbs that change something: the command first says which app it talks to.
    public var isDestructive: Bool {
        if case .run(let c) = action { return c == .clean || c == .stop }
        return false
    }

    /// How long the command waits for each answer of the app, in seconds; 0 = no limit. The read-only
    /// commands answer at once, so they give up after `CLI.answerTimeout` instead of hanging on an
    /// app that stopped responding (1.0); `preview`, `clean` and `stop` follow a run and wait.
    public var answerTimeout: Double {
        if case .run(let c) = action, [.status, .free, .list, .last].contains(c) { return CLI.answerTimeout }
        return 0
    }

    /// The app is started for these when it is not running (default socket only).
    public var needsApp: Bool {
        if case .run(let c) = action { return c == .clean || c == .preview }
        return false
    }
}

public struct CLIUsageError: Error, Equatable, CustomStringConvertible {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

public enum CLI {
    public static let name = "cleanmymini"
    /// Seconds `status`, `free`, `list` and `last` wait for each answer of a running app.
    public static let answerTimeout: Double = 30

    public static func parse(_ arguments: [String], environment: [String: String] = [:]) -> Result<CLIInvocation, CLIUsageError> {
        var command: ControlRequest.Command?
        var wantsHelp = false, wantsVersion = false
        var inv = CLIInvocation(action: .help)
        var positional: [String] = []
        var busyFlags: [String] = []
        var i = 0
        func value(_ flag: String) -> Result<String, CLIUsageError> {
            guard i + 1 < arguments.count else { return .failure(CLIUsageError("\(flag) needs a value")) }
            i += 1
            return .success(arguments[i])
        }
        while i < arguments.count {
            let a = arguments[i]
            switch a {
            case "-h", "--help": wantsHelp = true
            case "--version", "-V": wantsVersion = true
            case "--json": inv.json = true
            case "-v", "--verbose": inv.verbose = true
            case "--dry-run": inv.dryRun = true
            case "--no-launch": inv.noLaunch = true
            case "--socket":
                switch value(a) {
                case .success(let v): inv.socket = v
                case .failure(let e): return .failure(e)
                }
            case "--skip-busy": inv.busy = .skip; busyFlags.append(a)
            case "--force": inv.busy = .force; busyFlags.append(a)
            case "--force-orbstack-reset": inv.forceOrbStackReset = true
            case "--wait":
                switch value(a) {
                case .success(let v):
                    guard let n = Double(v), n.isFinite, n >= 1, n <= ControlProtocol.maxWaitSeconds, n == n.rounded() else {
                        return .failure(CLIUsageError("--wait takes whole seconds from 1 to \(Int(ControlProtocol.maxWaitSeconds))"))
                    }
                    inv.busy = .wait; inv.waitSeconds = n; busyFlags.append(a)
                case .failure(let e): return .failure(e)
                }
            default:
                if a.hasPrefix("-") { return .failure(CLIUsageError("unknown option \(a)")) }
                if command == nil, positional.isEmpty {
                    if a == "help" { wantsHelp = true; positional.append(a); break }
                    guard let c = ControlRequest.Command(rawValue: a) else {
                        return .failure(CLIUsageError("unknown command \(a)"))
                    }
                    command = c
                } else {
                    positional.append(a)
                }
            }
            i += 1
        }
        if inv.socket == nil, let env = environment["CLEANMYMINI_SOCKET"], !env.isEmpty { inv.socket = env }
        if wantsVersion { inv.action = .version; return .success(inv) }
        guard !wantsHelp, let command else { inv.action = .help; return .success(inv) }
        inv.action = .run(command)

        if busyFlags.count > 1 { return .failure(CLIUsageError("use one of --skip-busy, --wait N and --force")) }
        if command != .clean, !busyFlags.isEmpty || inv.forceOrbStackReset {
            return .failure(CLIUsageError("\(busyFlags.first ?? "--force-orbstack-reset") is an option of clean"))
        }
        if command == .preview || command == .clean {
            var ids: [String] = []
            for p in positional {
                // "pnpm,xcode" and "pnpm xcode" both work.
                for part in p.split(separator: ",").map(String.init) where !part.isEmpty {
                    guard ControlProtocol.isValidCleanerID(part) else { return .failure(CLIUsageError("not a cleaner id: \(part)")) }
                    if !ids.contains(part) { ids.append(part) }
                }
            }
            if ids.count > ControlProtocol.maxCleaners { return .failure(CLIUsageError("too many cleaners")) }
            inv.cleaners = ids
        } else if !positional.isEmpty {
            return .failure(CLIUsageError("\(command.rawValue) takes no arguments"))
        }
        return .success(inv)
    }

    public static let usage = """
    Usage: cleanmymini <command> [options]

    Asks the running CleanMyMini to act, so the app's rules apply: the first clean
    waits for a preview seen in the app, cleaners switched off stay off, and a busy
    tool is skipped and reported (never a question).

    Commands:
      status                 What the app is doing, free space, the last clean
      free                   Free space on the startup disk
      list                   Cleaners: id, on or off, can run here, estimate
      last                   The last clean
      preview [ids…]         What a clean would remove (nothing is deleted)
      clean [ids…]           Clean now: every cleaner that is on, or these
      stop                   Stop the running clean after its current step

    Options for clean:
      --skip-busy            Leave out busy cleaners and report them (default)
      --wait N               Wait up to N seconds for busy cleaners, then skip them
      --force                Clean busy cleaners too
      --force-orbstack-reset Allow OrbStack's full reset (Full reset or Confirm
                             first mode) from here; never on a busy OrbStack
                             without it

    Options:
      --json                 Print the result, or the error, as JSON (no progress)
      -v, --verbose          Also print each cleaner's output
      --no-launch            Fail instead of opening CleanMyMini when it is not running
      --socket PATH          Talk to the app listening on PATH (also CLEANMYMINI_SOCKET)
      --dry-run              Talk to a dry-run copy of the app
      -h, --help             This help
      --version              The command's version

    Exit codes: 0 done, 1 error (or a step failed), 2 usage, 3 nothing ran because
    something was busy, 4 held back by a rule of the app. status, free, list and
    last give up after 30 s when the app does not answer.

    Examples:
      cleanmymini preview
      cleanmymini clean --skip-busy
      cleanmymini clean xcode homebrew --wait 600
      cleanmymini free --json
    """
}

// MARK: - Text output

public enum CLIFormat {
    static let kb = 1e3, mb = 1e6, gb = 1e9

    /// "3.5 GB", "812 MB", "4 KB": decimal units, exactly as the app (CleanCore `ByteSize.text`) and
    /// Finder show them. Kept equal to `ByteSize.text` by a test (this module cannot import CleanCore).
    public static func bytes(_ bytes: Int64) -> String {
        let b = Double(max(0, bytes))
        if b == 0 { return "0 MB" }
        if b < mb { return String(format: "%.0f KB", max(1, (b / kb).rounded())) }
        let m = (b / mb).rounded()
        if m >= 1000 { return String(format: "%.1f GB", b / gb) }
        return String(format: "%.0f MB", m)
    }

    /// "about 3.5 GB", "at least 783 MB", "up to 2.0 GB", "unknown".
    public static func amount(_ bytes: Int64?, bound: String?) -> String {
        guard let bytes, bound != "unknown" else { return "unknown" }
        switch bound {
        case "atLeast": return "at least \(Self.bytes(bytes))"
        case "atMost": return "up to \(Self.bytes(bytes))"
        default: return "about \(Self.bytes(bytes))"
        }
    }

    /// Who answers: "CleanMyMini 0.7.0 (build 7, dry run, pid 123)".
    public static func who(_ hello: ControlEvent) -> String {
        var parts = ["build \(hello.build ?? "?")"]
        if hello.dryRun == true { parts.append("dry run") }
        if let pid = hello.pid { parts.append("pid \(pid)") }
        return "CleanMyMini \(hello.version ?? "?") (\(parts.joined(separator: ", ")))"
    }

    static func pad(_ s: String, _ width: Int) -> String {
        s.count >= width ? s + "  " : s + String(repeating: " ", count: width - s.count)
    }

    /// One progress line for an event, or nil (lines need `verbose`).
    public static func progress(_ e: ControlEvent, verbose: Bool) -> String? {
        switch e.type {
        case .step:
            return e.preview == true ? nil : "… \(e.title ?? e.id ?? "?")"
        case .line:
            return verbose ? "    \(e.text ?? "")" : nil
        case .stepDone:
            guard let c = e.cleaner, e.preview != true else { return nil }
            return "  " + cleanRow(c, width: 16)
        case .waiting:
            let names = (e.busy ?? []).map { $0.title }.joined(separator: ", ")
            return "Waiting for \(names) (up to \(e.secondsLeft ?? 0) s more)"
        default:
            return nil
        }
    }

    /// "Xcode: freed 8.1 GB", "pnpm store: skipped (in use)" (Shortcuts' text).
    public static func sentence(_ c: ControlCleaner) -> String {
        switch c.outcome {
        case "success": return "\(c.title): freed \(bytes(c.bytes ?? 0))"
        case "failed": return "\(c.title): failed (\(c.reason ?? "?"))"
        case "skipped": return "\(c.title): skipped (\(c.reason ?? "?"))"
        default: return c.reason.map { "\(c.title): \($0)" } ?? c.title
        }
    }

    public static func cleanRow(_ c: ControlCleaner, width: Int) -> String {
        let what: String
        switch c.outcome {
        case "success": what = "freed \(bytes(c.bytes ?? 0))" + (c.seconds.map { String(format: "  (%.1f s)", $0) } ?? "")
        case "failed": what = "failed: \(c.reason ?? "?")"
        case "skipped": what = "skipped: \(c.reason ?? "?")"
        default: what = c.reason ?? ""
        }
        return pad(c.title, width) + what
    }

    /// The text a result ends with.
    public static func result(_ r: ControlResult) -> String {
        var out: [String] = []
        let rows = (r.cleaners ?? []) + (r.lastClean?.cleaners ?? [])
        let width = max(14, (rows.map { $0.title.count }.max() ?? 0) + 2)
        switch r.command {
        case "free":
            if let f = r.freeBytes {
                out.append("\(bytes(f)) free" + (r.totalBytes.map { " of \(bytes($0))" } ?? ""))
            }
        case "list":
            for c in r.cleaners ?? [] {
                var bits: [String] = [c.enabled == true ? "on" : "off"]
                if c.available == false { bits.append("not here: \(c.unavailableReason ?? "unavailable")") }
                if let e = c.estimateBytes { bits.append("about \(bytes(e))") }
                if c.kind == "command" || c.kind == "folder" { bits.append("yours, \(c.kind!)") }
                out.append(pad(c.id, 18) + pad(c.title, width) + bits.joined(separator: " · "))
            }
            if r.running == false { out.append("CleanMyMini is not running: whether each cleaner can run here is not known.") }
        case "preview":
            for c in r.cleaners ?? [] {
                var line = pad(c.title, width)
                if c.outcome == "success" { line += amount(c.bytes, bound: c.bound) } else { line += "\(c.outcome ?? "?"): \(c.reason ?? "")" }
                if c.outcome == "success", let why = c.reason { line += "  (\(why))" }
                out.append(line)
            }
            if !(r.cleaners ?? []).isEmpty {
                out.append(pad("Total", width) + amount(r.bytes ?? 0, bound: r.bound))
            }
            out.append("Nothing was deleted.")
        case "clean":
            for c in r.skipped ?? [] { out.append("  " + cleanRow(c, width: 16)) }
            if let b = r.bytes {
                out.append("freed \(bytes(b))" + (r.freeBytes.map { " · \(bytes($0)) free" } ?? ""))
            } else {
                for c in r.cleaners ?? [] { out.append(cleanRow(c, width: width)) }
            }
        case "last":
            if let l = r.lastClean {
                out.append(lastClean(l))
                for c in l.cleaners { out.append("  " + cleanRow(c, width: width)) }
            }
        case "status":
            out.append(r.running ? "CleanMyMini \(r.version ?? "?") is running\(r.dryRun == true ? " (dry run)" : "")." : "CleanMyMini is not running.")
            if let f = r.freeBytes { out.append("Free space: \(bytes(f))" + (r.totalBytes.map { " of \(bytes($0))" } ?? "")) }
            if let p = r.phase { out.append("Now: \(p)" + (r.currentCleaner.map { " (\($0))" } ?? "")) }
            if let rev = r.reviewed { out.append("First preview seen: \(rev ? "yes" : "no")") }
            if let a = r.automaticCleaning { out.append("Automatic cleaning: \(a ? "on" : "off")") }
            if let n = r.nextScheduledClean { out.append("Next scheduled clean: \(stamp(n))") }
            if let l = r.lastClean { out.append("Last clean: " + lastClean(l)) }
            if let list = r.cleaners {
                let on = list.filter { $0.enabled == true && $0.available != false }.map(\.id)
                out.append("Cleaners on: \(on.isEmpty ? "none" : on.joined(separator: ", "))")
            }
        default:
            break
        }
        if let m = r.message { out.append(m) }
        return out.joined(separator: "\n")
    }

    static func lastClean(_ l: ControlClean) -> String {
        "\(stamp(l.date)), \(triggerName(l.trigger)): freed \(bytes(l.freedBytes)), \(bytes(l.freeBytesAfter)) free after"
    }

    static func triggerName(_ raw: String) -> String {
        switch raw {
        case "automatic": "low space"
        case "commandLine": "command line"
        default: raw
        }
    }

    static func stamp(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "d MMM yyyy HH:mm"
        return f.string(from: d)
    }

    /// JSON of the result for `--json`, pretty and stable.
    public static func json(_ r: ControlResult, error: (code: String, message: String)?, exit: ControlExit) -> String {
        encode(JSONOut(ok: exit == .ok, exitCode: exit.rawValue,
                       error: error.map { JSONError(code: $0.code, message: $0.message) }, result: r))
    }

    /// `--json` when the command itself fails (no result from the app): the same object without
    /// `result`, e.g. `{"error":{"code":"notRunning","message":"…"},"exitCode":1,"ok":false}`.
    /// Codes of the command: `usage`, `notRunning`, `launchFailed`, `timedOut`, `connection`.
    public static func jsonError(code: String, message: String, exit: ControlExit) -> String {
        encode(JSONOut(ok: false, exitCode: exit.rawValue, error: JSONError(code: code, message: message), result: nil))
    }

    struct JSONOut: Encodable {
        var ok: Bool
        var exitCode: Int32
        var error: JSONError?
        var result: ControlResult?
    }
    struct JSONError: Encodable { var code: String; var message: String }

    static func encode(_ out: JSONOut) -> String {
        let e = ControlProtocol.encoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: (try? e.encode(out)) ?? Data("{}".utf8), as: UTF8.self)
    }
}
