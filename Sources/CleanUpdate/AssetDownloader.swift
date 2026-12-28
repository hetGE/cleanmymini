import Foundation

/// The HTTP side of updates: one session with no cookies, no cache on disk, no credentials, and
/// only a generic User-Agent (`CleanMyMini/<version>`), so a check or a download says nothing but
/// which app and version is asking.
public enum UpdateHTTP {
    public static func configuration(appVersion: String, base: URLSessionConfiguration = .ephemeral) -> URLSessionConfiguration {
        let c = base
        c.httpCookieAcceptPolicy = .never
        c.httpShouldSetCookies = false
        c.httpCookieStorage = nil
        c.urlCredentialStorage = nil
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.timeoutIntervalForRequest = 30
        c.timeoutIntervalForResource = 15 * 60
        c.waitsForConnectivity = false
        c.httpAdditionalHeaders = ["User-Agent": userAgent(appVersion), "Accept-Language": "en"]
        return c
    }

    public static func userAgent(_ version: String) -> String { "CleanMyMini/\(version)" }
}

public enum DownloadFailure: Error, Equatable, Sendable, CustomStringConvertible {
    case notAllowed(String)
    case redirectRefused(String)
    case http(Int)
    case wrongSize(expected: Int64, got: Int64)
    case tooLarge
    case network(String)
    case cancelled

    public var description: String {
        switch self {
        case .notAllowed(let url): "The download address is not allowed (\(url))."
        case .redirectRefused(let host): "The download was sent to another site (\(host))."
        case .http(let code): "The server answered \(code)."
        case .wrongSize(let expected, let got): "The download has \(got) bytes, not \(expected)."
        case .tooLarge: "The download is larger than announced."
        case .network(let message): message
        case .cancelled: "The download was cancelled."
        }
    }
}

/// Downloads one release file to disk, refusing anything off the expected path: the first URL
/// must pass `UpdateSource.allowsDownload`, every redirect `allowsRedirect`, and the body must be
/// exactly `expectedSize` bytes (stopped as soon as it is larger).
public final class AssetDownloader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let source: UpdateSource
    private let configuration: URLSessionConfiguration
    private let lock = NSLock()
    private var state: [Int: Transfer] = [:]
    private var session: URLSession!

    final class Transfer {
        let handle: FileHandle
        let expected: Int64
        var received: Int64 = 0
        var failure: DownloadFailure?
        let progress: @Sendable (Int64, Int64) -> Void
        let done: (Result<Void, DownloadFailure>) -> Void
        init(handle: FileHandle, expected: Int64, progress: @escaping @Sendable (Int64, Int64) -> Void,
             done: @escaping (Result<Void, DownloadFailure>) -> Void) {
            self.handle = handle
            self.expected = expected
            self.progress = progress
            self.done = done
        }
    }

    public init(source: UpdateSource, configuration: URLSessionConfiguration) {
        self.source = source
        self.configuration = configuration
        super.init()
        self.session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    deinit { session?.invalidateAndCancel() }

    /// Writes `url` to `destination` (created; must not exist).
    public func download(_ url: URL, to destination: URL, expectedSize: Int64,
                         progress: @escaping @Sendable (Int64, Int64) -> Void = { _, _ in }) async throws {
        guard source.allowsDownload(url) else { throw DownloadFailure.notAllowed(url.absoluteString) }
        if url.isFileURL {
            // Local test feed (dry run): copy, with the same size rule.
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? -1
            guard size == expectedSize else { throw DownloadFailure.wrongSize(expected: expectedSize, got: size) }
            try FileManager.default.copyItem(at: url, to: destination)
            progress(size, expectedSize)
            return
        }
        guard FileManager.default.createFile(atPath: destination.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: destination) else {
            throw DownloadFailure.network("Cannot write the download.")
        }
        let task = session.dataTask(with: URLRequest(url: url))
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let transfer = Transfer(handle: handle, expected: expectedSize, progress: progress) { result in
                    try? handle.close()
                    switch result {
                    case .success: continuation.resume()
                    case .failure(let f): continuation.resume(throwing: f)
                    }
                }
                lock.lock(); state[task.taskIdentifier] = transfer; lock.unlock()
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    private func transfer(_ task: URLSessionTask) -> Transfer? {
        lock.lock(); defer { lock.unlock() }
        return state[task.taskIdentifier]
    }

    // MARK: URLSessionDataDelegate

    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, source.allowsRedirect(to: url) else {
            transfer(task)?.failure = .redirectRefused(request.url?.host ?? "?")
            completionHandler(nil)
            task.cancel()
            return
        }
        completionHandler(request)
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                           completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let t = transfer(dataTask) else { completionHandler(.cancel); return }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if !(200...299).contains(status) {
            t.failure = .http(status)
            completionHandler(.cancel)
            return
        }
        if response.expectedContentLength > 0, response.expectedContentLength != t.expected {
            t.failure = .wrongSize(expected: t.expected, got: response.expectedContentLength)
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let t = transfer(dataTask), t.failure == nil else { return }
        t.received += Int64(data.count)
        if t.received > t.expected {
            t.failure = .tooLarge
            dataTask.cancel()
            return
        }
        do { try t.handle.write(contentsOf: data) } catch {
            t.failure = .network("Cannot write the download.")
            dataTask.cancel()
            return
        }
        t.progress(t.received, t.expected)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let t = state.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        guard let t else { return }
        if let failure = t.failure {
            t.done(.failure(failure))
        } else if let error = error as? URLError {
            t.done(.failure(error.code == .cancelled ? .cancelled : .network(error.localizedDescription)))
        } else if let error {
            t.done(.failure(.network(error.localizedDescription)))
        } else if t.received != t.expected {
            t.done(.failure(.wrongSize(expected: t.expected, got: t.received)))
        } else {
            t.done(.success(()))
        }
    }
}
