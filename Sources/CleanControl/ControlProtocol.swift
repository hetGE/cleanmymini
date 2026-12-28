import Foundation

// The control channel between the running app and its thin clients (the `cleanmymini` command).
//
// Transport: a Unix domain socket that only the same user can reach (a 0700 folder, a 0600
// socket, and the peer's user id checked on every connection). One connection carries one request:
//
//   app → client   {"type":"hello", "v":1, "version":"0.7.0", "build":"7", "dryRun":false, "pid":123}
//   client → app   {"v":1, "cmd":"clean", "cleaners":["xcode"], "busy":"skip"}      (one line)
//   app → client   progress events ("waiting", "step", "line", "stepDone"), then "result" and/or
//                  "error", and last {"type":"end", "exit":0}
//
// Every message is one line of JSON (UTF-8, ending in "\n"). A request is at most 16 KiB. It names
// cleaners by registry id only: no path, command or setting can be passed. Everything a request
// does goes through the app's own rules (see `Coordinator.remoteClean`).

public enum ControlProtocol {
    public static let version = 1
    /// The longest request line the app reads.
    public static let maxRequestBytes = 16 * 1024
    /// The longest event line a client reads (a log line is cut well before this).
    public static let maxEventBytes = 1024 * 1024
    /// At most this many cleaners in one request.
    public static let maxCleaners = 64
    /// `--wait` is at most an hour.
    public static let maxWaitSeconds: Double = 3600

    /// A cleaner id as the registry spells them: letters, digits, `-` and `_`, at most 64.
    public static func isValidCleanerID(_ s: String) -> Bool {
        guard !s.isEmpty, s.utf8.count <= 64 else { return false }
        return s.unicodeScalars.allSatisfy { c in
            (c.value >= 0x30 && c.value <= 0x39) || (c.value >= 0x41 && c.value <= 0x5A)
                || (c.value >= 0x61 && c.value <= 0x7A) || c == "-" || c == "_"
        }
    }

    public static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    /// One message as a line (JSON without newlines, then "\n").
    public static func line<T: Encodable>(_ value: T) -> Data {
        var data = (try? encoder().encode(value)) ?? Data("{}".utf8)
        data.append(0x0A)
        return data
    }
}

/// Exit codes of the `cleanmymini` command (also carried by the "end" event).
public enum ControlExit: Int32, Sendable {
    case ok = 0
    /// Something went wrong (app not running, connection lost, a step failed, a cleaner cannot run here).
    case error = 1
    /// The command line was wrong (unknown command, option or cleaner).
    case usage = 2
    /// Nothing ran because something was busy (the tools asked for, or the app itself).
    case busy = 3
    /// A rule of the app held it back (no preview seen yet, a cleaner switched off, a command not
    /// yet run by hand, OrbStack's full reset without its flag).
    case gate = 4
}

// MARK: - Request

public struct ControlRequest: Codable, Equatable, Sendable {
    public enum Command: String, Codable, Sendable, CaseIterable {
        case status, free, list, last, preview, clean, stop
    }

    public enum Busy: String, Codable, Sendable {
        case skip, wait, force
    }

    public var v: Int
    public var cmd: Command
    /// Registry ids (`preview`, `clean`); nil or empty: every enabled cleaner.
    public var cleaners: [String]?
    public var busy: Busy?
    public var waitSeconds: Double?
    public var forceOrbStackReset: Bool?

    public init(cmd: Command, cleaners: [String]? = nil, busy: Busy? = nil, waitSeconds: Double? = nil,
                forceOrbStackReset: Bool? = nil) {
        self.v = ControlProtocol.version
        self.cmd = cmd; self.cleaners = cleaners; self.busy = busy
        self.waitSeconds = waitSeconds; self.forceOrbStackReset = forceOrbStackReset
    }

    public enum Invalid: Error, Equatable, CustomStringConvertible {
        case version(Int), cleaners(String), options(String)
        public var description: String {
            switch self {
            case .version(let v): "protocol version \(v) is not supported (this app speaks \(ControlProtocol.version))"
            case .cleaners(let why): why
            case .options(let why): why
            }
        }
    }

    /// Checks everything the app relies on; the app answers an invalid request with an error.
    public func validate() throws {
        guard v == ControlProtocol.version else { throw Invalid.version(v) }
        if let list = cleaners {
            guard cmd == .preview || cmd == .clean else { throw Invalid.options("\(cmd.rawValue) takes no cleaners") }
            guard list.count <= ControlProtocol.maxCleaners else { throw Invalid.cleaners("too many cleaners") }
            for id in list where !ControlProtocol.isValidCleanerID(id) {
                throw Invalid.cleaners("not a cleaner id: \(id.prefix(64))")
            }
        }
        if busy != nil || forceOrbStackReset != nil {
            guard cmd == .clean else { throw Invalid.options("only clean takes busy options") }
        }
        if let w = waitSeconds {
            guard busy == .wait else { throw Invalid.options("waitSeconds needs busy \"wait\"") }
            guard w.isFinite, w >= 0, w <= ControlProtocol.maxWaitSeconds else {
                throw Invalid.options("waitSeconds must be 0 to \(Int(ControlProtocol.maxWaitSeconds))")
            }
        }
    }

    /// Decodes and validates one request line.
    public static func parse(_ data: Data) throws -> ControlRequest {
        guard data.count <= ControlProtocol.maxRequestBytes else { throw Invalid.options("request too large") }
        let request: ControlRequest
        do {
            request = try ControlProtocol.decoder().decode(ControlRequest.self, from: data)
        } catch {
            throw Invalid.options("not a request")
        }
        try request.validate()
        return request
    }
}

// MARK: - Events

/// One cleaner in a result: its state (list, status) or what a preview or clean did with it.
public struct ControlCleaner: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    /// "builtin", "folder" or "command".
    public var kind: String?
    public var enabled: Bool?
    /// Can run on this Mac; nil when unknown (the app is not running).
    public var available: Bool?
    public var unavailableReason: String?
    /// The panel's estimate, in bytes.
    public var estimateBytes: Int64?
    /// Preview and clean: "success", "failed" or "skipped".
    public var outcome: String?
    public var reason: String?
    /// Preview: what a clean would free; clean: what was freed.
    public var bytes: Int64?
    /// Preview: "about", "atLeast", "atMost" or "unknown".
    public var bound: String?
    public var seconds: Double?

    public init(id: String, title: String, kind: String? = nil, enabled: Bool? = nil, available: Bool? = nil,
                unavailableReason: String? = nil, estimateBytes: Int64? = nil, outcome: String? = nil,
                reason: String? = nil, bytes: Int64? = nil, bound: String? = nil, seconds: Double? = nil) {
        self.id = id; self.title = title; self.kind = kind; self.enabled = enabled; self.available = available
        self.unavailableReason = unavailableReason; self.estimateBytes = estimateBytes; self.outcome = outcome
        self.reason = reason; self.bytes = bytes; self.bound = bound; self.seconds = seconds
    }
}

public struct ControlClean: Codable, Equatable, Sendable {
    public var date: Date
    /// "manual", "automatic", "scheduled", "commandLine", "shortcut".
    public var trigger: String
    public var freedBytes: Int64
    public var freeBytesBefore: Int64
    public var freeBytesAfter: Int64
    public var cleaners: [ControlCleaner]

    public init(date: Date, trigger: String, freedBytes: Int64, freeBytesBefore: Int64, freeBytesAfter: Int64,
                cleaners: [ControlCleaner]) {
        self.date = date; self.trigger = trigger; self.freedBytes = freedBytes
        self.freeBytesBefore = freeBytesBefore; self.freeBytesAfter = freeBytesAfter; self.cleaners = cleaners
    }
}

/// The answer to a request (the "result" event; `--json` prints it).
public struct ControlResult: Codable, Equatable, Sendable {
    public var command: String
    /// Whether the app answered (false: `status`/`free`/`list` read by the command itself).
    public var running: Bool
    public var version: String?
    public var build: String?
    public var dryRun: Bool?
    public var freeBytes: Int64?
    public var totalBytes: Int64?
    /// "monitoring", "asking", "cleaning", "cooldown", "snoozed".
    public var phase: String?
    public var currentCleaner: String?
    /// The first preview was seen (cleaning from outside is allowed).
    public var reviewed: Bool?
    public var automaticCleaning: Bool?
    public var nextScheduledClean: Date?
    public var cleaners: [ControlCleaner]?
    /// Preview: the total a clean would free; clean: freed.
    public var bytes: Int64?
    /// Preview: "about" or "atLeast".
    public var bound: String?
    public var lastClean: ControlClean?
    /// Clean: the cleaners left out before running, with why (busy, a rule of the app).
    public var skipped: [ControlCleaner]?
    public var message: String?

    public init(command: String, running: Bool) {
        self.command = command; self.running = running
    }
}

public struct ControlEvent: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case hello, waiting, step, line, stepDone, result, error, end
    }

    public var type: Kind
    // hello
    public var v: Int?
    public var version: String?
    public var build: String?
    public var dryRun: Bool?
    public var pid: Int32?
    // step, line, stepDone (a cleaner), waiting (busy ones)
    public var id: String?
    public var title: String?
    public var text: String?
    public var preview: Bool?
    public var cleaner: ControlCleaner?
    public var busy: [ControlCleaner]?
    public var secondsLeft: Int?
    // result
    public var result: ControlResult?
    // error: "usage", "unknownCleaner", "busy", "notReviewed", "turnedOff", "unavailable", "nothingToRun", "failed", …
    public var code: String?
    public var message: String?
    // end
    public var exit: Int32?

    public init(type: Kind) { self.type = type }

    public static func hello(version: String, build: String, dryRun: Bool, pid: Int32) -> ControlEvent {
        var e = ControlEvent(type: .hello)
        e.v = ControlProtocol.version; e.version = version; e.build = build; e.dryRun = dryRun; e.pid = pid
        return e
    }

    public static func error(_ code: String, _ message: String) -> ControlEvent {
        var e = ControlEvent(type: .error); e.code = code; e.message = message; return e
    }

    public static func end(_ exit: ControlExit) -> ControlEvent {
        var e = ControlEvent(type: .end); e.exit = exit.rawValue; return e
    }

    public static func result(_ r: ControlResult) -> ControlEvent {
        var e = ControlEvent(type: .result); e.result = r; return e
    }
}

/// What a request ended with: the exit code, the result, and an error when it did not succeed.
public struct ControlReply: Equatable, Sendable {
    public var exit: ControlExit
    public var result: ControlResult?
    public var errorCode: String?
    public var errorMessage: String?

    public init(exit: ControlExit, result: ControlResult? = nil, errorCode: String? = nil, errorMessage: String? = nil) {
        self.exit = exit; self.result = result; self.errorCode = errorCode; self.errorMessage = errorMessage
    }

    public static func failure(_ exit: ControlExit, _ code: String, _ message: String, result: ControlResult? = nil) -> ControlReply {
        ControlReply(exit: exit, result: result, errorCode: code, errorMessage: message)
    }

    /// The events that end a conversation: result, error, end.
    public var closingEvents: [ControlEvent] {
        var out: [ControlEvent] = []
        if let result { out.append(.result(result)) }
        if let errorCode { out.append(.error(errorCode, errorMessage ?? errorCode)) }
        out.append(.end(exit))
        return out
    }
}
