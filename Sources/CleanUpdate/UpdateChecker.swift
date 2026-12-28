import Foundation

/// What a check found.
public enum CheckResult: Equatable, Sendable {
    case verdict(FeedVerdict)
    /// The repository has no public releases (GitHub answers 404 while it is private): quietly
    /// nothing to say.
    case noInformation
    /// GitHub's rate limit; try again after this moment (nil: unknown, use the back-off).
    case rateLimited(until: Date?)
    case failed(String)
}

/// The last release document and its ETag, so a check that finds nothing new costs GitHub a
/// `304 Not Modified` (which does not count against the rate limit).
public struct FeedCache: Codable, Equatable, Sendable {
    public var feedURL: String
    public var etag: String?
    public var body: Data?
    public init(feedURL: String, etag: String? = nil, body: Data? = nil) {
        self.feedURL = feedURL
        self.etag = etag
        self.body = body
    }
}

/// One plain GET of the release document. Nothing is sent but the request itself, the generic
/// User-Agent and, when there is one, the ETag of the last answer.
public struct UpdateChecker: Sendable {
    public let source: UpdateSource
    public let configuration: URLSessionConfiguration
    public let current: SemanticVersion
    public let includePrereleases: Bool

    public init(source: UpdateSource, configuration: URLSessionConfiguration, current: SemanticVersion,
                includePrereleases: Bool = false) {
        self.source = source
        self.configuration = configuration
        self.current = current
        self.includePrereleases = includePrereleases
    }

    public func check(cache: FeedCache?, now: Date = Date()) async -> (CheckResult, FeedCache?) {
        let url = source.feedURL
        let cache = cache?.feedURL == url.absoluteString ? cache : nil
        if url.isFileURL {
            guard let data = FileManager.default.contents(atPath: url.path) else { return (.noInformation, nil) }
            return (interpret(data), nil)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        if let etag = cache?.etag, cache?.body != nil { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            return (.failed((error as? URLError).map(Self.describe) ?? "The check did not finish."), cache)
        }
        guard let http = response as? HTTPURLResponse else { return (.failed("No answer from GitHub."), cache) }
        switch http.statusCode {
        case 200:
            guard data.count <= 2 * 1024 * 1024 else { return (.failed("The release information is too large."), cache) }
            let result = interpret(data)
            if case .failed = result { return (result, cache) }
            let etag = http.value(forHTTPHeaderField: "ETag")
            return (result, FeedCache(feedURL: url.absoluteString, etag: etag, body: etag == nil ? nil : data))
        case 304:
            guard let body = cache?.body else { return (.failed("GitHub answered without the release information."), nil) }
            return (interpret(body), cache)
        case 404:
            return (.noInformation, nil)
        case 403, 429:
            if let until = Self.rateLimitEnd(http, now: now) { return (.rateLimited(until: until), cache) }
            if http.statusCode == 429 { return (.rateLimited(until: nil), cache) }
            return (.failed("GitHub refused the check (403)."), cache)
        default:
            return (.failed("GitHub answered \(http.statusCode)."), cache)
        }
    }

    func interpret(_ data: Data) -> CheckResult {
        do {
            let releases = try ReleaseFeed.decode(data)
            return .verdict(ReleaseFeed.verdict(releases, current: current, includePrereleases: includePrereleases, source: source))
        } catch {
            return .failed("The release information could not be read.")
        }
    }

    /// `Retry-After` (seconds) or, with no requests left, `X-RateLimit-Reset` (epoch seconds).
    static func rateLimitEnd(_ http: HTTPURLResponse, now: Date) -> Date? {
        if let raw = http.value(forHTTPHeaderField: "Retry-After"), let seconds = Double(raw), seconds >= 0 {
            return now.addingTimeInterval(min(seconds, 24 * 3600))
        }
        if http.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0",
           let raw = http.value(forHTTPHeaderField: "X-RateLimit-Reset"), let epoch = Double(raw) {
            let reset = Date(timeIntervalSince1970: epoch)
            return min(max(reset, now.addingTimeInterval(60)), now.addingTimeInterval(24 * 3600))
        }
        return nil
    }

    static func describe(_ error: URLError) -> String {
        switch error.code {
        case .notConnectedToInternet, .networkConnectionLost: "The Mac is offline."
        case .timedOut: "GitHub did not answer in time."
        case .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost: "GitHub could not be reached."
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot, .clientCertificateRejected:
            "The connection to GitHub was not secure."
        default: "The check did not finish."
        }
    }
}

/// When to check next: once a day after a check that got an answer (also "no information");
/// after a failure, again in 1, 2, 4… hours (at most a day); never before a rate limit ends.
public enum CheckSchedule {
    public static let interval: TimeInterval = 24 * 3600
    public static let firstRetry: TimeInterval = 3600

    public static func next(lastAttempt: Date?, failures: Int, rateLimitedUntil: Date?, now: Date) -> Date {
        guard let lastAttempt else { return max(now, rateLimitedUntil ?? now) }
        let wait = failures <= 0 ? interval : min(interval, firstRetry * pow(2, Double(min(failures - 1, 10))))
        // A last attempt "in the future" (the clock was set back) waits at most one interval from now.
        let due = min(lastAttempt.addingTimeInterval(wait), now.addingTimeInterval(wait))
        return max(due, rateLimitedUntil ?? due)
    }
}
