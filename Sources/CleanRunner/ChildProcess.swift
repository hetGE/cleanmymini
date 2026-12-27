import Darwin
import Foundation

/// How a child process ended.
enum ChildExit: Equatable, Sendable {
    case exited(Int32)
    case signaled(Int32)
    case timedOut
    case launchFailed(String)
}

struct ChildResult: Sendable {
    var exit: ChildExit
    var lastLine: String?
    /// Process ID of the child (0 when it did not start).
    var pid: Int32 = 0
}

/// Splits a byte stream into lines. Handles partial lines across reads,
/// strips a trailing CR, replaces invalid UTF-8, and caps runaway lines.
struct LineSplitter {
    static let maxLineBytes = 64 * 1024
    private var buffer: [UInt8] = []

    mutating func feed(_ bytes: UnsafeBufferPointer<UInt8>, emit: (String) -> Void) {
        for b in bytes {
            if b == 0x0A {
                emitBuffer(emit)
            } else {
                buffer.append(b)
                if buffer.count >= Self.maxLineBytes { emitBuffer(emit) }
            }
        }
    }

    mutating func finish(emit: (String) -> Void) {
        if !buffer.isEmpty { emitBuffer(emit) }
    }

    private mutating func emitBuffer(_ emit: (String) -> Void) {
        if buffer.last == 0x0D { buffer.removeLast() }
        emit(String(decoding: buffer, as: UTF8.self))
        buffer.removeAll(keepingCapacity: true)
    }
}

/// Runs one child process in its own process group, with stdin = /dev/null,
/// stdout and stderr merged into one pipe (so their relative order is kept),
/// streaming lines as they arrive, and a timeout that terminates the whole group.
enum ChildProcess {
    struct Spec: Sendable {
        var executable: String
        var arguments: [String]          // argv[1...]
        var environment: [String: String]
        var currentDirectory: String?
        var timeout: TimeInterval
        var killGrace: TimeInterval = 5
    }

    static func run(_ spec: Spec, onLine: @escaping @Sendable (String) -> Void) async -> ChildResult {
        await withCheckedContinuation { (cont: CheckedContinuation<ChildResult, Never>) in
            let thread = Thread {
                cont.resume(returning: runBlocking(spec, onLine: onLine))
            }
            thread.name = "CleanRunner.child"
            thread.start()
        }
    }

    /// Captures all output (for short helper commands such as `du` or `pnpm store path`).
    static func capture(_ spec: Spec) async -> (exit: ChildExit, lines: [String]) {
        let box = LinesBox()
        let r = await run(spec) { box.append($0) }
        return (r.exit, box.lines)
    }

    // MARK: - Blocking implementation

    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var exited = false
        var timedOut = false
    }

    static func runBlocking(_ spec: Spec, onLine: @escaping @Sendable (String) -> Void) -> ChildResult {
        var fds: [Int32] = [-1, -1]
        guard pipe(&fds) == 0 else {
            return ChildResult(exit: .launchFailed("pipe failed: errno \(errno)"), lastLine: nil)
        }
        let readFD = fds[0], writeFD = fds[1]

        var fileActions: posix_spawn_file_actions_t? = nil
        posix_spawn_file_actions_init(&fileActions)
        defer { posix_spawn_file_actions_destroy(&fileActions) }
        posix_spawn_file_actions_addopen(&fileActions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&fileActions, writeFD, 1)
        posix_spawn_file_actions_adddup2(&fileActions, writeFD, 2)
        if let cwd = spec.currentDirectory {
            posix_spawn_file_actions_addchdir_np(&fileActions, cwd)
        }

        var attr: posix_spawnattr_t? = nil
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        // Own process group (so a timeout can kill the whole tree), close every
        // other inherited descriptor, default signal dispositions, empty mask.
        let flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
        posix_spawnattr_setflags(&attr, Int16(flags))
        posix_spawnattr_setpgroup(&attr, 0)
        var allSignals = sigset_t()
        sigfillset(&allSignals)
        posix_spawnattr_setsigdefault(&attr, &allSignals)
        var noSignals = sigset_t()
        sigemptyset(&noSignals)
        posix_spawnattr_setsigmask(&attr, &noSignals)

        let argv: [UnsafeMutablePointer<CChar>?] = ([spec.executable] + spec.arguments).map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = spec.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }

        var pid: pid_t = 0
        let rc = posix_spawn(&pid, spec.executable, &fileActions, &attr, argv, envp)
        close(writeFD)
        if rc != 0 {
            close(readFD)
            return ChildResult(exit: .launchFailed("cannot start \(spec.executable): \(String(cString: strerror(rc)))"), lastLine: nil)
        }

        let state = State()

        // Timeout: SIGTERM the group, then SIGKILL after the grace period.
        let timer = DispatchSource.makeTimerSource(queue: .global())
        timer.schedule(deadline: .now() + spec.timeout)
        timer.setEventHandler {
            state.lock.lock()
            defer { state.lock.unlock() }
            guard !state.exited else { return }
            state.timedOut = true
            killpg(pid, SIGTERM)
            DispatchQueue.global().asyncAfter(deadline: .now() + spec.killGrace) {
                state.lock.lock()
                defer { state.lock.unlock() }
                if !state.exited { killpg(pid, SIGKILL) }
            }
        }
        timer.resume()

        // Reader thread: poll so it can give up if a grandchild keeps the pipe
        // open after the main process has exited.
        let lastLine = LastLineBox()
        let readerDone = DispatchSemaphore(value: 0)
        let exitTime = ExitTimeBox()
        let reader = Thread {
            var splitter = LineSplitter()
            let emit: (String) -> Void = { line in
                lastLine.set(line)
                onLine(line)
            }
            var buf = [UInt8](repeating: 0, count: 65536)
            var pfd = pollfd(fd: readFD, events: Int16(POLLIN), revents: 0)
            while true {
                pfd.revents = 0
                let pr = poll(&pfd, 1, 200)
                if pr < 0 {
                    if errno == EINTR { continue }
                    break
                }
                if pr == 0 {
                    if let t = exitTime.get(), Date().timeIntervalSince(t) > 2 { break }
                    continue
                }
                let n = buf.withUnsafeMutableBytes { read(readFD, $0.baseAddress, $0.count) }
                if n > 0 {
                    buf.withUnsafeBufferPointer { p in
                        splitter.feed(UnsafeBufferPointer(rebasing: p[0..<n]), emit: emit)
                    }
                } else if n == 0 {
                    break
                } else if errno != EINTR && errno != EAGAIN {
                    break
                }
            }
            splitter.finish(emit: emit)
            close(readFD)
            readerDone.signal()
        }
        reader.name = "CleanRunner.reader"
        reader.start()

        // Learn about the exit without reaping, mark it, then reap, so the
        // timer can never signal a recycled process group.
        var info = siginfo_t()
        while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) != 0 && errno == EINTR {}
        state.lock.lock()
        state.exited = true
        let timedOut = state.timedOut
        state.lock.unlock()
        timer.cancel()

        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
        exitTime.set(Date())
        readerDone.wait()

        let exit: ChildExit
        if timedOut {
            exit = .timedOut
        } else if (status & 0x7f) == 0 {
            exit = .exited((status >> 8) & 0xff)
        } else {
            exit = .signaled(status & 0x7f)
        }
        return ChildResult(exit: exit, lastLine: lastLine.get(), pid: pid)
    }
}

final class LinesBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []
    func append(_ s: String) { lock.lock(); storage.append(s); lock.unlock() }
    var lines: [String] { lock.lock(); defer { lock.unlock() }; return storage }
}

private final class LastLineBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?
    func set(_ s: String) {
        guard !s.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        lock.lock(); value = s; lock.unlock()
    }
    func get() -> String? { lock.lock(); defer { lock.unlock() }; return value }
}

private final class ExitTimeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date?
    func set(_ d: Date) { lock.lock(); value = d; lock.unlock() }
    func get() -> Date? { lock.lock(); defer { lock.unlock() }; return value }
}
