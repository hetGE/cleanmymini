import XCTest
import Darwin
@testable import CleanControl

final class ClientWatchTests: XCTestCase {
    var dir: String!
    var path: String { (dir as NSString).appendingPathComponent("c.sock") }
    var server: ControlServer?
    override func setUp() { dir = (NSTemporaryDirectory() as NSString).appendingPathComponent("cmmA-\(UUID().uuidString.prefix(8))/ctl") }
    override func tearDown() { server?.stop(); try? FileManager.default.removeItem(atPath: (dir as NSString).deletingLastPathComponent) }

    /// `cleanmymini clean --wait 3600` then Ctrl-C: the app should learn that nobody waits any more
    /// (so a wait for busy tools can end instead of cleaning, unattended, up to an hour later).
    func testHandlerLearnsThatTheClientLeft() throws {
        let sawCancel = Flag(), finished = Flag()
        let s = ControlServer(path: path, hello: .hello(version: "0", build: "0", dryRun: true, pid: 1)) { _, emit in
            for _ in 0..<60 {               // "waiting for busy tools": up to 3 s
                if ControlClientWatch.current?.isGone == true { sawCancel.add(); break }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            finished.add()
            return ControlReply(exit: .ok)
        }
        try s.start(); server = s
        do {
            let c = try ControlClient(path: path)
            try c.send(ControlRequest(cmd: .clean, busy: .wait, waitSeconds: 3600))
        }                                       // client gone
        let deadline = Date().addingTimeInterval(5)
        while finished.value == 0, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        XCTAssertEqual(sawCancel.value, 1, "the handler is never told that its client went away")
    }
}

final class FullServerTests: XCTestCase {
    /// What the command does (`client.run`, which sends first): the busy answer must come out as
    /// exit 3, not "the connection closed" (exit 1).
    func testTheCommandReportsBusyWhenFull() throws {
        let dir = (NSTemporaryDirectory() as NSString).appendingPathComponent("cmmB-\(UUID().uuidString.prefix(8))/ctl")
        let path = (dir as NSString).appendingPathComponent("c.sock")
        defer { try? FileManager.default.removeItem(atPath: (dir as NSString).deletingLastPathComponent) }
        let release = Flag()
        let s = ControlServer(path: path, hello: .hello(version: "0", build: "0", dryRun: true, pid: 1)) { _, _ in
            while release.value == 0 { try? await Task.sleep(nanoseconds: 10_000_000) }
            return ControlReply(exit: .ok)
        }
        try s.start()
        defer { release.add(); s.stop() }
        var held: [ControlClient] = []
        for _ in 0..<ControlServer.maxClients {
            let c = try ControlClient(path: path)
            try c.send(ControlRequest(cmd: .status))
            held.append(c)
        }
        Thread.sleep(forTimeInterval: 0.3)
        let extra = try ControlClient(path: path)
        Thread.sleep(forTimeInterval: 0.3)          // the server has answered and closed by now
        var exit: ControlExit?
        XCTAssertNoThrow(exit = try extra.run(ControlRequest(cmd: .status)) { _ in })
        XCTAssertEqual(exit, .busy)
    }
}
