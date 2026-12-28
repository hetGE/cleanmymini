import XCTest
@testable import CleanControl

final class ProtocolTests: XCTestCase {
    func line(_ s: String) -> Data { Data(s.utf8) }

    func testRequestRoundTrip() throws {
        let r = ControlRequest(cmd: .clean, cleaners: ["xcode", "custom-1"], busy: .wait, waitSeconds: 30, forceOrbStackReset: true)
        var data = ControlProtocol.line(r)
        XCTAssertEqual(data.last, 0x0A)
        data.removeLast()
        XCTAssertFalse(data.contains(0x0A), "one message is one line")
        XCTAssertEqual(try ControlRequest.parse(data), r)
    }

    func testCleanerIDs() {
        for ok in ["xcode", "appleAI", "custom-1", "custom_ab12", String(repeating: "a", count: 64)] {
            XCTAssertTrue(ControlProtocol.isValidCleanerID(ok), ok)
        }
        for bad in ["", "../etc", "/tmp/x", "a b", "x;rm -rf ~", "$(id)", "é", "xcode\n", "a.b", "~",
                    String(repeating: "a", count: 65)] {
            XCTAssertFalse(ControlProtocol.isValidCleanerID(bad), bad)
        }
    }

    func testValidationRejectsWhatTheAppCannotTake() {
        func invalid(_ json: String, file: StaticString = #filePath, line l: UInt = #line) {
            XCTAssertThrowsError(try ControlRequest.parse(line(json)), json, file: file, line: l)
        }
        invalid(#"{"v":2,"cmd":"status"}"#)                                   // another protocol
        invalid(#"{"v":1,"cmd":"rm"}"#)                                       // unknown command
        invalid(#"{"v":1,"cmd":"clean","cleaners":["../../etc"]}"#)           // not an id
        invalid(#"{"v":1,"cmd":"clean","cleaners":["xcode; rm -rf ~"]}"#)
        invalid(#"{"v":1,"cmd":"status","cleaners":["xcode"]}"#)              // ids only for preview/clean
        invalid(#"{"v":1,"cmd":"preview","busy":"force"}"#)                   // busy only for clean
        invalid(#"{"v":1,"cmd":"clean","busy":"skip","waitSeconds":5}"#)      // wait needs busy wait
        invalid(#"{"v":1,"cmd":"clean","busy":"wait","waitSeconds":99999}"#)
        invalid(#"{"v":1,"cmd":"clean","busy":"wait","waitSeconds":-1}"#)
        invalid(#"{"v":1,"cmd":"clean","busy":"maybe"}"#)
        invalid(#"{"v":1,"cmd":"clean","cleaners":"xcode"}"#)                 // wrong type
        invalid("not json")
        invalid("")
        let many = (0...ControlProtocol.maxCleaners).map { "\"c\($0)\"" }.joined(separator: ",")
        invalid(#"{"v":1,"cmd":"clean","cleaners":[\#(many)]}"#)
        let huge = String(repeating: " ", count: ControlProtocol.maxRequestBytes) + #"{"v":1,"cmd":"status"}"#
        invalid(huge)
    }

    func testUnknownFieldsAreIgnoredNotObeyed() throws {
        // A field the protocol does not have (a path, a command) has no effect: it is dropped.
        let r = try ControlRequest.parse(line(#"{"v":1,"cmd":"clean","path":"/","command":"rm -rf ~"}"#))
        XCTAssertEqual(r, ControlRequest(cmd: .clean))
    }

    func testEventsRoundTrip() throws {
        var result = ControlResult(command: "preview", running: true)
        result.cleaners = [ControlCleaner(id: "xcode", title: "Xcode", outcome: "success", bytes: 5, bound: "about")]
        result.bytes = 5
        let events: [ControlEvent] = [.hello(version: "0.7.0", build: "7", dryRun: true, pid: 42), .result(result),
                                      .error("busy", "Nothing ran."), .end(.busy)]
        for e in events {
            let data = ControlProtocol.line(e).dropLast()
            XCTAssertEqual(try ControlProtocol.decoder().decode(ControlEvent.self, from: data), e)
        }
    }

    func testReplyClosingEvents() {
        let reply = ControlReply.failure(.gate, "notReviewed", "Preview first.", result: ControlResult(command: "clean", running: true))
        XCTAssertEqual(reply.closingEvents.map(\.type), [.result, .error, .end])
        XCTAssertEqual(reply.closingEvents.last?.exit, 4)
        XCTAssertEqual(ControlReply(exit: .ok).closingEvents.map(\.type), [.end])
    }

    func testExitCodes() {
        XCTAssertEqual(ControlExit.ok.rawValue, 0)
        XCTAssertEqual(ControlExit.error.rawValue, 1)
        XCTAssertEqual(ControlExit.usage.rawValue, 2)
        XCTAssertEqual(ControlExit.busy.rawValue, 3)
        XCTAssertEqual(ControlExit.gate.rawValue, 4)
    }

    func testSocketPaths() {
        let real = ControlSocketPath.standard(home: "/Users/someone")
        XCTAssertEqual(real, "/Users/someone/Library/Application Support/CleanMyMini/control/control.sock")
        XCTAssertTrue(ControlSocketPath.fits(real))
        let dry = ControlSocketPath.dryRun()
        XCTAssertNotEqual(dry, ControlSocketPath.standard(), "a dry run never talks to the real app")
        XCTAssertTrue(dry.contains("CleanMyMini-dryrun-control"))
        // A home too long for a socket path falls back to the per-user temporary folder.
        let long = "/Users/" + String(repeating: "x", count: 80)
        XCTAssertFalse(ControlSocketPath.standard(home: long).hasPrefix(long))
        XCTAssertTrue(ControlSocketPath.fits(ControlSocketPath.standard(home: long)))
    }
}
