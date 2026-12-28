import Foundation
import Darwin

/// Where the control socket lives.
public enum ControlSocketPath {
    public static let fileName = "control.sock"

    /// The real app's: `~/Library/Application Support/CleanMyMini/control/control.sock`; the
    /// per-user temporary folder when that path is too long for a socket.
    public static func standard(home: String = NSHomeDirectory()) -> String {
        let path = (home as NSString).appendingPathComponent("Library/Application Support/CleanMyMini/control/\(fileName)")
        return fits(path) ? path : (userTemporaryDirectory() as NSString).appendingPathComponent("CleanMyMini-control/\(fileName)")
    }

    /// A dry run's (the `com.hetge.CleanMyMini.dryrun` suite): never the real app's.
    public static func dryRun() -> String {
        (userTemporaryDirectory() as NSString).appendingPathComponent("CleanMyMini-dryrun-control/\(fileName)")
    }

    /// The per-user temporary folder (`$TMPDIR` of a login shell, the same for the app and the command).
    public static func userTemporaryDirectory() -> String {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let n = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
        if n > 0, n <= buffer.count { return String(cString: buffer) }
        return NSTemporaryDirectory()
    }

    /// A socket path must fit `sockaddr_un.sun_path` (104 bytes with the terminating zero).
    public static func fits(_ path: String) -> Bool {
        path.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path)
    }
}

public enum ControlSocketError: Error, Equatable, CustomStringConvertible {
    case pathTooLong(String)
    /// A file that is not a socket is where the socket should go; it is left alone.
    case pathOccupied(String)
    /// Another copy of the app answers on this socket.
    case inUse(String)
    /// The folder is not ours or cannot be made private.
    case unsafeDirectory(String)
    case system(String, Int32)
    /// Nothing listens there (the app is not running).
    case notRunning(String)
    case permissionDenied(String)
    case timedOut
    case closed
    case lineTooLong
    case badMessage

    public var description: String {
        switch self {
        case .pathTooLong(let p): "socket path too long: \(p)"
        case .pathOccupied(let p): "\(p) exists and is not a socket"
        case .inUse(let p): "another copy of CleanMyMini answers on \(p)"
        case .unsafeDirectory(let p): "\(p) is not a private folder of this user"
        case .system(let call, let code): "\(call): \(String(cString: strerror(code)))"
        case .notRunning: "CleanMyMini is not running"
        case .permissionDenied(let p): "not allowed to connect to \(p)"
        case .timedOut: "CleanMyMini did not answer in time"
        case .closed: "the connection to CleanMyMini closed"
        case .lineTooLong: "message too long"
        case .badMessage: "CleanMyMini sent something this command does not understand"
        }
    }
}

// MARK: - Low-level helpers

enum SocketIO {
    static func address(_ path: String) throws -> sockaddr_un {
        guard ControlSocketPath.fits(path) else { throw ControlSocketError.pathTooLong(path) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            let bytes = Array(path.utf8)
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        return addr
    }

    static func setTimeout(_ fd: Int32, _ option: Int32, seconds: Double) {
        var tv = timeval(tv_sec: Int(seconds), tv_usec: Int32((seconds - floor(seconds)) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, option, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    /// A write to a peer that went away returns EPIPE instead of killing the process with SIGPIPE.
    /// Fails on a socket whose peer is already gone (then it must not be written to).
    @discardableResult
    static func noSigPipe(_ fd: Int32) -> Bool {
        var one: Int32 = 1
        guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size)) == 0 else { return false }
        var value: Int32 = 0
        var size = socklen_t(MemoryLayout<Int32>.size)
        return getsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &value, &size) == 0 && value != 0
    }

    /// Writes all of `data`; false when the other side is gone or too slow.
    static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw -> Bool in
            guard var p = raw.baseAddress else { return true }
            var left = raw.count
            while left > 0 {
                let n = Darwin.write(fd, p, left)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                left -= n
                p = p.advanced(by: n)
            }
            return true
        }
    }

    /// Connects to `path`; the socket is blocking.
    static func connect(_ path: String) throws -> Int32 {
        var addr = try address(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ControlSocketError.system("socket", errno) }
        noSigPipe(fd)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        if rc != 0 {
            let e = errno
            close(fd)
            switch e {
            case ENOENT, ECONNREFUSED: throw ControlSocketError.notRunning(path)
            case EACCES, EPERM: throw ControlSocketError.permissionDenied(path)
            default: throw ControlSocketError.system("connect", e)
            }
        }
        return fd
    }
}

/// Reads newline-terminated lines from a blocking socket.
final class LineReader {
    private let fd: Int32
    private let limit: Int
    private var buffer = Data()
    private var eof = false
    /// When set, the whole line must arrive by then (a client trickling bytes cannot hold on).
    var deadline: Date?

    init(fd: Int32, limit: Int) { self.fd = fd; self.limit = limit }

    /// The next line without its "\n"; nil at the end. Throws on a timeout or an over-long line.
    func next() throws -> Data? {
        while true {
            if let i = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<i]
                buffer = Data(buffer[buffer.index(after: i)...])
                return Data(line)
            }
            if buffer.count > limit { throw ControlSocketError.lineTooLong }
            if eof { return buffer.isEmpty ? nil : { defer { buffer = Data() }; return buffer }() }
            if let deadline {
                let left = deadline.timeIntervalSinceNow
                guard left > 0 else { throw ControlSocketError.timedOut }
                var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let ready = poll(&pfd, 1, Int32(min(left * 1000, Double(Int32.max))) + 1)
                if ready == 0 { throw ControlSocketError.timedOut }
                if ready < 0 { if errno == EINTR { continue }; throw ControlSocketError.system("poll", errno) }
            }
            var chunk = [UInt8](repeating: 0, count: 16 * 1024)
            let n = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if n < 0 {
                if errno == EINTR { continue }
                if errno == EAGAIN || errno == EWOULDBLOCK { throw ControlSocketError.timedOut }
                throw ControlSocketError.system("read", errno)
            }
            if n == 0 { eof = true; continue }
            buffer.append(contentsOf: chunk[0..<n])
        }
    }
}

// MARK: - Server

/// The app's side: listens on the socket, checks each peer, reads one request per connection and
/// streams the handler's events back. A client that goes away (or stops reading) never stops or
/// slows the handler: writes to it are dropped from then on.
public final class ControlServer: @unchecked Sendable {
    public typealias Handler = @Sendable (ControlRequest, @escaping @Sendable (ControlEvent) -> Void) async -> ControlReply

    public let path: String
    private let hello: ControlEvent
    private let handler: Handler
    private let log: @Sendable (String) -> Void
    private var source: DispatchSourceRead?
    private var socketInode: ino_t = 0
    private let lock = NSLock()
    private var active = 0
    private let acceptQueue = DispatchQueue(label: "com.hetge.CleanMyMini.control.accept")

    /// At most this many clients at once; more are told the app is busy.
    public static let maxClients = 8
    /// A client must send its request within this time.
    public static let defaultRequestTimeout: Double = 10
    public var requestTimeout: Double = ControlServer.defaultRequestTimeout
    /// A client that cannot take an event for this long is dropped (the run goes on).
    public static let writeTimeout: Double = 5

    public init(path: String, hello: ControlEvent, log: @escaping @Sendable (String) -> Void = { _ in },
                handler: @escaping Handler) {
        self.path = path; self.hello = hello; self.handler = handler; self.log = log
    }

    deinit { stop() }

    /// Creates the private folder and the socket, and starts accepting.
    public func start() throws {
        let dir = (path as NSString).deletingLastPathComponent
        try Self.preparePrivateDirectory(dir)
        try Self.clearStaleSocket(path)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ControlSocketError.system("socket", errno) }
        // Accepted sockets inherit this from the listening one, before their peer can go away.
        SocketIO.noSigPipe(fd)
        var addr = try SocketIO.address(path)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard rc == 0 else { let e = errno; close(fd); throw ControlSocketError.system("bind", e) }
        // The folder is 0700 already; the socket itself is the user's only too.
        guard chmod(path, 0o600) == 0 else { let e = errno; close(fd); unlink(path); throw ControlSocketError.system("chmod", e) }
        guard listen(fd, 16) == 0 else { let e = errno; close(fd); unlink(path); throw ControlSocketError.system("listen", e) }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        var st = stat()
        if lstat(path, &st) == 0 { socketInode = st.st_ino }

        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        src.setEventHandler { [weak self] in self?.acceptPending(fd) }
        src.setCancelHandler { close(fd) }
        source = src
        src.resume()
        log("control: listening on \(path)")
    }

    /// Stops accepting and removes the socket (if it is still the one this server made).
    public func stop() {
        guard let src = source else { return }
        source = nil
        src.cancel()
        var st = stat()
        if lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFSOCK, st.st_ino == socketInode { unlink(path) }
    }

    /// The folder holding the socket: created 0700 if missing; an existing one must belong to this
    /// user and is made 0700.
    static func preparePrivateDirectory(_ dir: String) throws {
        var st = stat()
        if lstat(dir, &st) != 0 {
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            guard lstat(dir, &st) == 0 else { throw ControlSocketError.unsafeDirectory(dir) }
        }
        guard (st.st_mode & S_IFMT) == S_IFDIR, st.st_uid == geteuid() else { throw ControlSocketError.unsafeDirectory(dir) }
        if (st.st_mode & 0o077) != 0, chmod(dir, 0o700) != 0 { throw ControlSocketError.unsafeDirectory(dir) }
    }

    /// A socket left by a copy that quit is removed; a live one (another copy answers) or a file
    /// that is not a socket is left alone and makes `start` fail.
    static func clearStaleSocket(_ path: String) throws {
        var st = stat()
        guard lstat(path, &st) == 0 else { return }
        guard (st.st_mode & S_IFMT) == S_IFSOCK else { throw ControlSocketError.pathOccupied(path) }
        if let fd = try? SocketIO.connect(path) {
            close(fd)
            throw ControlSocketError.inUse(path)
        }
        unlink(path)
    }

    private func acceptPending(_ listenFD: Int32) {
        while true {
            let fd = accept(listenFD, nil, nil)
            if fd < 0 { return }                         // EAGAIN: nothing more
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) & ~O_NONBLOCK)
            // Without it a write could raise SIGPIPE; it fails only when the peer is gone already.
            guard SocketIO.noSigPipe(fd) else { close(fd); continue }
            var uid: uid_t = 0, gid: gid_t = 0
            guard getpeereid(fd, &uid, &gid) == 0, uid == geteuid() else {
                log("control: refused a connection from user \(uid)")
                close(fd)
                continue
            }
            lock.lock()
            let full = active >= Self.maxClients
            if !full { active += 1 }
            lock.unlock()
            let connection = ControlConnectionOut(fd: fd)
            if full {
                connection.send(hello)
                for e in ControlReply.failure(.busy, "busy", "too many connections").closingEvents { connection.send(e) }
                connection.close()
                continue
            }
            DispatchQueue.global(qos: .userInitiated).async { [self] in serve(connection) }
        }
    }

    private func serve(_ connection: ControlConnectionOut) {
        let finish: @Sendable () -> Void = { [weak self] in
            connection.close()
            guard let self else { return }
            self.lock.lock(); self.active -= 1; self.lock.unlock()
        }
        connection.send(hello)
        SocketIO.setTimeout(connection.fd, SO_RCVTIMEO, seconds: requestTimeout)
        let reader = LineReader(fd: connection.fd, limit: ControlProtocol.maxRequestBytes)
        reader.deadline = Date().addingTimeInterval(requestTimeout)
        let request: ControlRequest
        do {
            guard let line = try reader.next() else { finish(); return }
            request = try ControlRequest.parse(line)
        } catch {
            let message = (error as? ControlRequest.Invalid)?.description
                ?? (error as? ControlSocketError)?.description ?? "bad request"
            for e in ControlReply.failure(.usage, "usage", message).closingEvents { connection.send(e) }
            finish()
            return
        }
        let handler = self.handler
        let watch = ControlClientWatch()
        let done = DispatchSemaphore(value: 0)
        Task {
            let reply = await ControlClientWatch.$current.withValue(watch) {
                await handler(request) { event in connection.send(event) }
            }
            for e in reply.closingEvents { connection.send(e) }
            done.signal()
        }
        // While the request runs, notice the client leaving (Ctrl-C, a killed script): the handler
        // can then give up a wait nobody is waiting for. A run that started goes on.
        var gone = false
        while done.wait(timeout: .now() + 0.25) == .timedOut {
            guard !gone else { continue }
            var pfd = pollfd(fd: connection.fd, events: Int16(POLLIN), revents: 0)
            guard poll(&pfd, 1, 0) > 0 else { continue }
            var byte: UInt8 = 0
            let n = recv(connection.fd, &byte, 1, MSG_PEEK | MSG_DONTWAIT)
            if n == 0 || (n < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) {
                gone = true
                watch.markGone()
            } else if n > 0 {
                _ = recv(connection.fd, &byte, 1, MSG_DONTWAIT)    // stray bytes after the request
            }
        }
        finish()
    }
}

/// Whether the client of the request being handled is still connected (a task-local, set by
/// `ControlServer` around its handler).
public final class ControlClientWatch: @unchecked Sendable {
    @TaskLocal public static var current: ControlClientWatch?
    private let lock = NSLock()
    private var gone = false
    public init() {}
    public var isGone: Bool { lock.lock(); defer { lock.unlock() }; return gone }
    func markGone() { lock.lock(); gone = true; lock.unlock() }
}

/// The app's writing end of one connection. Writes are queued in order; after the first failed
/// write (the client went away) everything else is dropped.
final class ControlConnectionOut: @unchecked Sendable {
    let fd: Int32
    private let queue = DispatchQueue(label: "com.hetge.CleanMyMini.control.client")
    private var dead = false
    /// Bytes waiting to be written; a client that reads too slowly is dropped above the limit.
    private let lock = NSLock()
    private var queued = 0
    static let maxQueuedBytes = 1024 * 1024

    init(fd: Int32) {
        self.fd = fd
        SocketIO.setTimeout(fd, SO_SNDTIMEO, seconds: ControlServer.writeTimeout)
    }

    func send(_ event: ControlEvent) {
        let data = ControlProtocol.line(event)
        lock.lock()
        let over = queued + data.count > Self.maxQueuedBytes
        if !over { queued += data.count }
        lock.unlock()
        queue.async { [self] in
            if over { dead = true }
            guard !dead else { return }
            if !SocketIO.writeAll(fd, data) { dead = true }
            lock.lock(); queued -= data.count; lock.unlock()
        }
    }

    func close() {
        queue.async { [self] in
            dead = true
            Darwin.close(fd)
        }
    }
}

// MARK: - Client

/// The command's side of one conversation.
public final class ControlClient {
    private let fd: Int32
    private let reader: LineReader
    /// The app's hello: who answers (version, dry run, pid).
    public let hello: ControlEvent

    /// Connects and reads the hello. Throws `.notRunning` when nothing listens.
    public init(path: String, helloTimeout: Double = 5) throws {
        fd = try SocketIO.connect(path)
        SocketIO.setTimeout(fd, SO_RCVTIMEO, seconds: helloTimeout)
        reader = LineReader(fd: fd, limit: ControlProtocol.maxEventBytes)
        do {
            guard let line = try reader.next() else { throw ControlSocketError.closed }
            guard let h = try? ControlProtocol.decoder().decode(ControlEvent.self, from: line), h.type == .hello else {
                throw ControlSocketError.badMessage
            }
            hello = h
        } catch {
            Darwin.close(fd)
            throw error
        }
    }

    deinit { Darwin.close(fd) }

    public func send(_ request: ControlRequest) throws {
        guard SocketIO.writeAll(fd, ControlProtocol.line(request)) else { throw ControlSocketError.closed }
    }

    /// Sends raw bytes (tests of malformed input).
    public func sendRaw(_ data: Data) -> Bool { SocketIO.writeAll(fd, data) }

    /// Waits this long at most for each event (0: no limit).
    public func setEventTimeout(_ seconds: Double) {
        SocketIO.setTimeout(fd, SO_RCVTIMEO, seconds: seconds)
    }

    /// The next event; nil when the app closed the connection.
    public func next() throws -> ControlEvent? {
        guard let line = try reader.next() else { return nil }
        guard let e = try? ControlProtocol.decoder().decode(ControlEvent.self, from: line) else { throw ControlSocketError.badMessage }
        return e
    }

    /// Sends `request` and hands every event to `onEvent` until "end"; returns the exit code.
    /// The connection closing before "end" throws `.closed`; no event within `eventTimeout` seconds
    /// (0: no limit) throws `.timedOut`.
    public func run(_ request: ControlRequest, eventTimeout: Double = 0, onEvent: (ControlEvent) -> Void) throws -> ControlExit {
        // The app may have answered and closed already (too many connections: "busy"); what it
        // sent is still there to read, so a failed send is not the end.
        let sent = SocketIO.writeAll(fd, ControlProtocol.line(request))
        setEventTimeout(sent ? eventTimeout : 2)
        while let e = try next() {
            onEvent(e)
            if e.type == .end { return ControlExit(rawValue: e.exit ?? 1) ?? .error }
        }
        throw ControlSocketError.closed
    }
}
