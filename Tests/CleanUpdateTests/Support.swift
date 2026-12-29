import Foundation
import XCTest
@testable import CleanUpdate

/// Answers every request of a session made with `StubURLProtocol.configuration()` from
/// `StubURLProtocol.routes` (by absolute URL), and records the requests.
final class StubURLProtocol: URLProtocol {
    struct Reply {
        var status: Int = 200
        var headers: [String: String] = [:]
        var body: Data = Data()
        /// Redirect to this URL instead of answering.
        var redirect: URL? = nil
        /// Send this many extra bytes beyond `body` (an oversized download whose length was not announced).
        var declaredLength: Int? = nil
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var _routes: [String: Reply] = [:]
    nonisolated(unsafe) private static var _requests: [URLRequest] = []

    static func reset() {
        lock.lock(); _routes = [:]; _requests = []; lock.unlock()
    }
    static func set(_ url: String, _ reply: Reply) {
        lock.lock(); _routes[url] = reply; lock.unlock()
    }
    static var requests: [URLRequest] {
        lock.lock(); defer { lock.unlock() }; return _requests
    }

    static func configuration(version: String = "0.8.0") -> URLSessionConfiguration {
        let base = URLSessionConfiguration.ephemeral
        base.protocolClasses = [StubURLProtocol.self]
        return UpdateHTTP.configuration(appVersion: version, base: base)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self._requests.append(request)
        let reply = Self._routes[request.url!.absoluteString]
        Self.lock.unlock()
        guard let reply else {
            let response = HTTPURLResponse(url: request.url!, statusCode: 599, httpVersion: "HTTP/1.1", headerFields: [:])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        if let target = reply.redirect {
            let response = HTTPURLResponse(url: request.url!, statusCode: 302, httpVersion: "HTTP/1.1",
                                           headerFields: ["Location": target.absoluteString])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        var headers = reply.headers
        headers["Content-Length"] = String(reply.declaredLength ?? reply.body.count)
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !reply.body.isEmpty { client?.urlProtocol(self, didLoad: reply.body) }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Minimal zip writer (stored entries) for archives a real tool would never make.
enum ZipWriter {
    struct Entry {
        var name: String
        var data: Data = Data()
        /// Unix mode including the file type (0o100644 file, 0o040755 folder, 0o120755 link).
        var mode: UInt32 = 0o100644
        var encrypted = false
    }

    static func make(_ entries: [Entry]) -> Data {
        var out = Data()
        var central = Data()
        func le16(_ v: Int, _ d: inout Data) { d.append(UInt8(v & 0xff)); d.append(UInt8((v >> 8) & 0xff)) }
        func le32(_ v: UInt32, _ d: inout Data) { for i in 0..<4 { d.append(UInt8((v >> (8 * UInt32(i))) & 0xff)) } }
        for e in entries {
            let name = Data(e.name.utf8)
            let crc = crc32(e.data)
            let offset = UInt32(out.count)
            le32(0x0403_4b50, &out); le16(20, &out); le16(e.encrypted ? 1 : 0, &out); le16(0, &out)
            le16(0, &out); le16(0x21, &out)
            le32(crc, &out); le32(UInt32(e.data.count), &out); le32(UInt32(e.data.count), &out)
            le16(name.count, &out); le16(0, &out); out.append(name); out.append(e.data)
            le32(0x0201_4b50, &central); le16(0x0314, &central); le16(20, &central); le16(e.encrypted ? 1 : 0, &central)
            le16(0, &central); le16(0, &central); le16(0x21, &central)
            le32(crc, &central); le32(UInt32(e.data.count), &central); le32(UInt32(e.data.count), &central)
            le16(name.count, &central); le16(0, &central); le16(0, &central); le16(0, &central); le16(0, &central)
            le32(e.mode << 16, &central); le32(offset, &central); central.append(name)
        }
        let cdOffset = UInt32(out.count)
        out.append(central)
        le32(0x0605_4b50, &out); le16(0, &out); le16(0, &out); le16(entries.count, &out); le16(entries.count, &out)
        le32(UInt32(central.count), &out); le32(cdOffset, &out); le16(0, &out)
        return out
    }

    static func crc32(_ data: Data) -> UInt32 {
        var table = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
            table[i] = c
        }
        var crc: UInt32 = 0xFFFF_FFFF
        for b in data { crc = table[Int((crc ^ UInt32(b)) & 0xff)] ^ (crc >> 8) }
        return crc ^ 0xFFFF_FFFF
    }

    /// A minimal well-formed app layout.
    static func appEntries(top: String = "CleanMyMini.app") -> [Entry] {
        [Entry(name: "\(top)/", mode: 0o040755),
         Entry(name: "\(top)/Contents/", mode: 0o040755),
         Entry(name: "\(top)/Contents/Info.plist", data: Data("<plist/>".utf8))]
    }
}

/// Removes every temporary folder a test made when that test ends (1.1: they were left behind,
/// several GB across runs). Registered once, as a test observer, the first time a folder is made.
final class TempFolders: NSObject, XCTestObservation, @unchecked Sendable {
    static let shared = TempFolders()
    private let lock = NSLock()
    private var folders: [URL] = []
    private var registered = false

    func track(_ url: URL) {
        lock.lock()
        folders.append(url)
        let register = !registered
        registered = true
        lock.unlock()
        if register {
            if Thread.isMainThread {
                XCTestObservationCenter.shared.addTestObserver(self)
            } else {
                DispatchQueue.main.sync { XCTestObservationCenter.shared.addTestObserver(self) }
            }
        }
    }

    func testCaseDidFinish(_ testCase: XCTestCase) { removeAll() }
    func testBundleDidFinish(_ testBundle: Bundle) { removeAll() }

    func removeAll() {
        lock.lock()
        let list = folders
        folders = []
        lock.unlock()
        for url in list { Self.remove(url) }
    }

    /// Removes a folder even when a test left parts of it read-only.
    static func remove(_ url: URL) {
        let fm = FileManager.default
        guard (try? fm.removeItem(at: url)) == nil, fm.fileExists(atPath: url.path) else { return }
        chmod(url.path, 0o755)
        if let e = fm.enumerator(atPath: url.path) {
            for case let rel as String in e { chmod(url.appendingPathComponent(rel).path, 0o755) }
        }
        try? fm.removeItem(at: url)
    }
}

/// Temporary folders and the real release files of the repository.
enum Fixtures {
    /// A new folder in the temporary folder, removed when the current test ends (`TempFolders`).
    static func tempDir(_ name: String = "t") throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("CleanUpdateTests-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        TempFolders.shared.track(url)
        return url.resolvingSymlinksInPath()
    }

    /// The repository's `build/release` folder (release zips built by tools/release.sh).
    static var releaseFolder: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("build/release", isDirectory: true)
    }

    /// The notarised 0.7.0 zip, or skip.
    static func realZip(_ version: String = "0.7.0") throws -> URL {
        let url = releaseFolder.appendingPathComponent("CleanMyMini-\(version).zip")
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw XCTSkip("no \(url.lastPathComponent) in build/release (run tools/release.sh)")
        }
        return url
    }

    /// The notarised 0.7.0 app unpacked into a new temporary folder (cached per test run).
    static func realApp() throws -> URL {
        let zip = try realZip()
        let dir = try tempDir("app")
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", zip.path, dir.path]
        try ditto.run(); ditto.waitUntilExit()
        return dir.appendingPathComponent("CleanMyMini.app")
    }

    @discardableResult
    static func run(_ tool: String, _ args: [String]) -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        try? p.run()
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        p.waitUntilExit()
        return (p.terminationStatus, out)
    }

    /// Zips `app` the way tools/release.sh does (`ditto -c -k --keepParent`).
    static func zip(_ app: URL, to zip: URL) {
        run("/usr/bin/ditto", ["-c", "-k", "--keepParent", app.path, zip.path])
    }

    /// An "Apple Development" identity on this Mac (the same team's development certificate), if any.
    static func appleDevelopmentIdentity() -> String? {
        let (_, out) = run("/usr/bin/security", ["find-identity", "-v", "-p", "codesigning"])
        for line in out.split(separator: "\n") where line.contains("\"Apple Development:") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            if parts.count > 1 { return String(parts[1]) }        // SHA-1
        }
        return nil
    }
}
