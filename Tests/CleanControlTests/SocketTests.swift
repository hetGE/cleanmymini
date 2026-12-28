import XCTest
import Darwin
@testable import CleanControl

final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = 0
    var value: Int { lock.lock(); defer { lock.unlock() }; return _value }
    func add() { lock.lock(); _value += 1; lock.unlock() }
}

final class SocketTests: XCTestCase {
    var dir: String!
    var path: String { (dir as NSString).appendingPathComponent("c.sock") }
    var servers: [ControlServer] = []

    override func setUp() {
        // Short: a socket path must fit in 104 bytes.
        dir = (NSTemporaryDirectory() as NSString).appendingPathComponent("cmm-\(UUID().uuidString.prefix(8))/ctl")
    }

    override func tearDown() {
        servers.forEach { $0.stop() }
        try? FileManager.default.removeItem(atPath: (dir as NSString).deletingLastPathComponent)
    }

    let hello = ControlEvent.hello(version: "0.7.0", build: "7", dryRun: true, pid: 1)

    @discardableResult
    func start(_ handler: @escaping ControlServer.Handler) throws -> ControlServer {
        let s = ControlServer(path: path, hello: hello, handler: handler)
        try s.start()
        servers.append(s)
        return s
    }

    /// Runs a client off the test's thread and returns its events.
    func converse(_ request: ControlRequest) throws -> [ControlEvent] {
        let client = try ControlClient(path: path)
        XCTAssertEqual(client.hello, hello)
        var events: [ControlEvent] = []
        _ = try client.run(request) { events.append($0) }
        return events
    }

    func testRequestEventsAndEnd() throws {
        try start { request, emit in
            var e = ControlEvent(type: .step); e.id = request.cleaners?.first; emit(e)
            var line = ControlEvent(type: .line); line.text = "working"; emit(line)
            return ControlReply(exit: .ok, result: ControlResult(command: request.cmd.rawValue, running: true))
        }
        let events = try converse(ControlRequest(cmd: .clean, cleaners: ["xcode"], busy: .skip))
        XCTAssertEqual(events.map(\.type), [.step, .line, .result, .end])
        XCTAssertEqual(events.first?.id, "xcode")
        XCTAssertEqual(events.last?.exit, 0)
        XCTAssertEqual(events[2].result?.command, "clean")
    }

    func testPrivateFolderAndSocket() throws {
        try start { _, _ in ControlReply(exit: .ok) }
        var st = stat()
        XCTAssertEqual(lstat(path, &st), 0)
        XCTAssertEqual(st.st_mode & S_IFMT, S_IFSOCK)
        XCTAssertEqual(st.st_mode & 0o777, 0o600, "only this user can connect")
        XCTAssertEqual(lstat(dir, &st), 0)
        XCTAssertEqual(st.st_mode & 0o777, 0o700)
        XCTAssertEqual(st.st_uid, geteuid())
    }

    func testOpenFolderIsMadePrivate() throws {
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o777])
        chmod(dir, 0o777)
        try start { _, _ in ControlReply(exit: .ok) }
        var st = stat()
        XCTAssertEqual(lstat(dir, &st), 0)
        XCTAssertEqual(st.st_mode & 0o777, 0o700)
    }

    func testAFileInTheWayIsLeftAlone() throws {
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: path, contents: Data("keep me".utf8))
        let s = ControlServer(path: path, hello: hello) { _, _ in ControlReply(exit: .ok) }
        XCTAssertThrowsError(try s.start()) { XCTAssertEqual($0 as? ControlSocketError, .pathOccupied(path)) }
        XCTAssertEqual(FileManager.default.contents(atPath: path), Data("keep me".utf8))
    }

    func testALiveSocketIsNotTakenOverAndAStaleOneIs() throws {
        let first = try start { _, _ in ControlReply(exit: .ok) }
        let second = ControlServer(path: path, hello: hello) { _, _ in ControlReply(exit: .ok) }
        XCTAssertThrowsError(try second.start()) { XCTAssertEqual($0 as? ControlSocketError, .inUse(path)) }
        // The first still answers.
        XCTAssertEqual(try converse(ControlRequest(cmd: .status)).last?.exit, 0)

        // A socket file nobody listens on (a copy that crashed) is replaced.
        first.stop()
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var addr = try SocketIO.address(path)
        _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        close(fd)                                    // bound, never listening: stale
        try start { _, _ in ControlReply(exit: .gate) }
        XCTAssertEqual(try converse(ControlRequest(cmd: .status)).last?.exit, 4)
    }

    func testStopRemovesOnlyItsOwnSocket() throws {
        let s = try start { _, _ in ControlReply(exit: .ok) }
        s.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        XCTAssertThrowsError(try ControlClient(path: path)) { XCTAssertEqual($0 as? ControlSocketError, .notRunning(path)) }
    }

    func testMalformedAndOversizedRequests() throws {
        let calls = Flag()
        try start { _, _ in calls.add(); return ControlReply(exit: .ok) }
        for bad in [Data("garbage\n".utf8), Data(#"{"v":1,"cmd":"clean","cleaners":["../x"]}"#.utf8) + Data([0x0A]),
                    Data(#"{"v":9,"cmd":"status"}"#.utf8) + Data([0x0A]),
                    Data(repeating: 0x41, count: ControlProtocol.maxRequestBytes + 10)] {
            let client = try ControlClient(path: path)
            _ = client.sendRaw(bad)
            client.setEventTimeout(5)
            var events: [ControlEvent] = []
            while let e = try client.next() { events.append(e) }
            XCTAssertEqual(events.map(\.type), [.error, .end], String(decoding: bad.prefix(40), as: UTF8.self))
            XCTAssertEqual(events.last?.exit, ControlExit.usage.rawValue)
        }
        XCTAssertEqual(calls.value, 0, "nothing invalid reaches the app")
    }

    func testSilentClientTimesOut() throws {
        let s = ControlServer(path: path, hello: hello) { _, _ in ControlReply(exit: .ok) }
        s.requestTimeout = 0.3
        try s.start()
        servers.append(s)
        let client = try ControlClient(path: path)
        client.setEventTimeout(5)
        var events: [ControlEvent] = []
        while let e = try client.next() { events.append(e) }
        XCTAssertEqual(events.last?.exit, ControlExit.usage.rawValue)
    }

    func testATricklingClientIsCutOffByTheRequestDeadline() throws {
        let s = ControlServer(path: path, hello: hello) { _, _ in ControlReply(exit: .ok) }
        s.requestTimeout = 0.6
        try s.start()
        servers.append(s)
        let client = try ControlClient(path: path)
        let start = Date()
        for byte in Data(#"{"v":1,"#.utf8) {           // one byte every 0.2 s, never a whole line
            _ = client.sendRaw(Data([byte]))
            Thread.sleep(forTimeInterval: 0.2)
            if Date().timeIntervalSince(start) > 1.2 { break }
        }
        client.setEventTimeout(5)
        var events: [ControlEvent] = []
        while let e = try client.next() { events.append(e) }
        XCTAssertEqual(events.last?.exit, ControlExit.usage.rawValue)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    }

    func testAClientGivesUpOnAnAppThatDoesNotAnswer() throws {
        let release = DispatchSemaphore(value: 0)
        try start { _, _ in
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                DispatchQueue.global().async { _ = release.wait(timeout: .now() + 10); c.resume() }
            }
            return ControlReply(exit: .ok)
        }
        defer { release.signal() }
        let client = try ControlClient(path: path)
        let started = Date()
        XCTAssertThrowsError(try client.run(ControlRequest(cmd: .status), eventTimeout: 0.5) { _ in }) {
            XCTAssertEqual($0 as? ControlSocketError, .timedOut)
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    func testConcurrentClients() throws {
        try start { request, emit in
            try? await Task.sleep(nanoseconds: 50_000_000)
            var e = ControlEvent(type: .line); e.text = request.cleaners?.first; emit(e)
            return ControlReply(exit: .ok)
        }
        let n = 6
        let done = Flag()
        let group = DispatchGroup()
        for i in 0..<n {
            group.enter()
            DispatchQueue.global().async {
                defer { group.leave() }
                if let events = try? self.converse(ControlRequest(cmd: .preview, cleaners: ["c\(i)"])),
                   events.first?.text == "c\(i)", events.last?.exit == 0 { done.add() }
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 10), .success)
        XCTAssertEqual(done.value, n, "each client gets its own answers")
    }

    func testTooManyClientsAreToldBusy() throws {
        let release = Flag()
        try start { _, _ in
            while release.value == 0 { try? await Task.sleep(nanoseconds: 10_000_000) }
            return ControlReply(exit: .ok)
        }
        var held: [ControlClient] = []
        for _ in 0..<ControlServer.maxClients {
            let c = try ControlClient(path: path)
            try c.send(ControlRequest(cmd: .status))
            held.append(c)
        }
        Thread.sleep(forTimeInterval: 0.2)
        let extra = try ControlClient(path: path)
        extra.setEventTimeout(5)
        var events: [ControlEvent] = []
        while let e = try extra.next() { events.append(e) }
        XCTAssertEqual(events.last?.exit, ControlExit.busy.rawValue)
        release.add()
        for c in held {
            c.setEventTimeout(5)
            var last: ControlEvent?
            while let e = try c.next() { last = e }
            XCTAssertEqual(last?.exit, 0)
        }
    }

    func testClientGoingAwayDoesNotStopTheHandler() throws {
        let finished = Flag()
        let emitted = Flag()
        try start { _, emit in
            for i in 0..<200 {
                var e = ControlEvent(type: .line); e.text = String(repeating: "x", count: 2000) + "\(i)"
                emit(e)
                emitted.add()
                try? await Task.sleep(nanoseconds: 2_000_000)
            }
            finished.add()
            return ControlReply(exit: .ok)
        }
        do {
            let client = try ControlClient(path: path)
            try client.send(ControlRequest(cmd: .clean))
            _ = try client.next()
        }                                             // the client is gone (closed) here
        let deadline = Date().addingTimeInterval(10)
        while finished.value == 0, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        XCTAssertEqual(finished.value, 1, "the run goes on to its end")
        XCTAssertEqual(emitted.value, 200)
        // And the server still answers others.
        let other = ControlServer(path: path, hello: hello) { _, _ in ControlReply(exit: .ok) }
        XCTAssertThrowsError(try other.start(), "the first server is still listening")
    }

    func testPeerCredentialsAreTheSameUser() throws {
        // The server checks getpeereid on every connection; a connection from this test is accepted.
        try start { _, _ in ControlReply(exit: .ok) }
        let fd = try SocketIO.connect(path)
        defer { close(fd) }
        var uid: uid_t = 0, gid: gid_t = 0
        XCTAssertEqual(getpeereid(fd, &uid, &gid), 0)
        XCTAssertEqual(uid, geteuid())
    }
}
