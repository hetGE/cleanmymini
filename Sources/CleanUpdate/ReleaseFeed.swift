import Foundation

/// Where updates come from and what their downloads may look like. The real source is fixed
/// (`UpdateSource.github`); a dry run can point the app at a local feed (`--update-feed`), which
/// only changes where the JSON and the files are read from, never how the app is verified.
public struct UpdateSource: Sendable, Equatable {
    /// The release document: GitHub's `releases/latest` (or `releases` with pre-releases).
    public let feedURL: URL
    /// A download URL must start with this (scheme, host and path).
    public let downloadPrefix: String
    /// Hosts a download may be redirected to (https only). Empty: no redirects at all.
    public let redirectHosts: [String]
    /// Host suffixes a download may be redirected to (`.githubusercontent.com`).
    public let redirectHostSuffixes: [String]
    /// The page offered when anything is not exactly right.
    public let releasesPage: URL
    /// True for a local test feed (dry run): http to 127.0.0.1 or file URLs.
    public let isLocal: Bool

    public static let owner = "hetGE"
    public static let repository = "cleanmymini"

    /// The app's own GitHub repository, unauthenticated.
    public static func github(includePrereleases: Bool = false) -> UpdateSource {
        let api = "https://api.github.com/repos/\(owner)/\(repository)/releases"
        return UpdateSource(
            feedURL: URL(string: includePrereleases ? api + "?per_page=20" : api + "/latest")!,
            downloadPrefix: "https://github.com/\(owner)/\(repository)/releases/download/",
            redirectHosts: ["github.com"],
            redirectHostSuffixes: [".githubusercontent.com"],
            releasesPage: URL(string: "https://github.com/\(owner)/\(repository)/releases")!,
            isLocal: false)
    }

    /// Dry run (`--update-feed`): a JSON file, or `http://127.0.0.1:<port>/<path>`. Downloads must
    /// come from the same folder or server.
    public static func local(_ raw: String) -> UpdateSource? {
        if raw.hasPrefix("http://127.0.0.1:") || raw.hasPrefix("http://localhost:") {
            guard let url = URL(string: raw), let host = url.host, let port = url.port else { return nil }
            let origin = "http://\(host):\(port)/"
            return UpdateSource(feedURL: url, downloadPrefix: origin, redirectHosts: [], redirectHostSuffixes: [],
                                releasesPage: URL(string: origin)!, isLocal: true)
        }
        let path = (raw as NSString).expandingTildeInPath
        guard path.hasPrefix("/") else { return nil }
        let file = URL(fileURLWithPath: path)
        let folder = file.deletingLastPathComponent()
        return UpdateSource(feedURL: file, downloadPrefix: folder.absoluteString, redirectHosts: [],
                            redirectHostSuffixes: [], releasesPage: folder, isLocal: true)
    }

    /// The first URL of a download: https from github.com in this repository's release downloads
    /// (or the local feed's own folder or server).
    public func allowsDownload(_ url: URL) -> Bool {
        let s = url.absoluteString
        guard s.hasPrefix(downloadPrefix) else { return false }
        guard !s.contains("/../"), !s.contains("/./"), !s.contains("%2e"), !s.contains("%2E"),
              !s.contains("%2f"), !s.contains("%2F"), url.user == nil, url.password == nil else { return false }
        if isLocal { return url.isFileURL || url.scheme == "http" }
        return url.scheme == "https" && url.host == "github.com"
    }

    /// A redirect during a download: https to github.com or GitHub's download hosts only.
    public func allowsRedirect(to url: URL) -> Bool {
        if isLocal { return false }
        guard url.scheme == "https", let host = url.host?.lowercased(), url.user == nil else { return false }
        return redirectHosts.contains(host) || redirectHostSuffixes.contains { host.hasSuffix($0) && host.count > $0.count }
    }
}

/// What the app reads from GitHub's release JSON (everything else is ignored).
public struct GitHubRelease: Decodable, Equatable, Sendable {
    public struct Asset: Decodable, Equatable, Sendable {
        public let name: String
        public let size: Int64
        public let browserDownloadURL: String

        enum CodingKeys: String, CodingKey {
            case name, size
            case browserDownloadURL = "browser_download_url"
        }

        public init(name: String, size: Int64, browserDownloadURL: String) {
            self.name = name
            self.size = size
            self.browserDownloadURL = browserDownloadURL
        }
    }

    public let tagName: String
    public let name: String?
    public let body: String?
    public let draft: Bool
    public let prerelease: Bool
    public let htmlURL: String?
    public let publishedAt: String?
    public let assets: [Asset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name", name, body, draft, prerelease
        case htmlURL = "html_url", publishedAt = "published_at", assets
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tagName = try c.decode(String.self, forKey: .tagName)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        body = try c.decodeIfPresent(String.self, forKey: .body)
        draft = try c.decodeIfPresent(Bool.self, forKey: .draft) ?? false
        prerelease = try c.decodeIfPresent(Bool.self, forKey: .prerelease) ?? false
        htmlURL = try c.decodeIfPresent(String.self, forKey: .htmlURL)
        publishedAt = try c.decodeIfPresent(String.self, forKey: .publishedAt)
        assets = try c.decodeIfPresent([Asset].self, forKey: .assets) ?? []
    }

    public init(tagName: String, name: String? = nil, body: String? = nil, draft: Bool = false, prerelease: Bool = false,
                htmlURL: String? = nil, publishedAt: String? = nil, assets: [Asset] = []) {
        self.tagName = tagName
        self.name = name
        self.body = body
        self.draft = draft
        self.prerelease = prerelease
        self.htmlURL = htmlURL
        self.publishedAt = publishedAt
        self.assets = assets
    }
}

/// A newer release the app can offer, with the two files it needs.
public struct ReleaseOffer: Equatable, Sendable, Codable {
    public let version: String
    public let title: String
    /// The release body (the CHANGELOG entry and the install steps), as written on GitHub.
    public let notes: String
    public let pageURL: URL
    public let publishedAt: Date?
    /// `CleanMyMini-<version>.zip`.
    public let zipName: String
    public let zipURL: URL
    public let zipSize: Int64
    /// `CleanMyMini-<version>.zip.sha256`.
    public let checksumURL: URL
    public let checksumSize: Int64

    public init(version: String, title: String, notes: String, pageURL: URL, publishedAt: Date?, zipName: String,
                zipURL: URL, zipSize: Int64, checksumURL: URL, checksumSize: Int64) {
        self.version = version
        self.title = title
        self.notes = notes
        self.pageURL = pageURL
        self.publishedAt = publishedAt
        self.zipName = zipName
        self.zipURL = zipURL
        self.zipSize = zipSize
        self.checksumURL = checksumURL
        self.checksumSize = checksumSize
    }
}

/// Why a release document gives no offer.
public enum FeedVerdict: Equatable, Sendable {
    case offer(ReleaseOffer)
    /// The newest usable release is not newer than the running copy.
    case upToDate(latest: String?)
    /// A newer release exists but cannot be installed in one click (no zip or checksum with the
    /// expected names, a download outside the repository, a zip too large): only its page.
    case pageOnly(version: String, pageURL: URL, reason: String)
}

public enum FeedError: Error, Equatable, Sendable {
    case malformed(String)
}

public enum ReleaseFeed {
    /// Largest zip the app downloads (the 0.7 zip is 4.3 MB).
    public static let maxZipBytes: Int64 = 64 * 1024 * 1024
    /// Largest `.sha256` file (one line: 64 hex digits, two spaces, the file name).
    public static let maxChecksumBytes: Int64 = 1024

    /// `CleanMyMini-0.8.0.zip` for 0.8.0; nothing else is accepted (not `-unnotarized`).
    public static func zipName(for version: SemanticVersion) -> String { "CleanMyMini-\(version).zip" }

    /// Decodes `releases/latest` (one object) or `releases` (a list).
    public static func decode(_ data: Data) throws -> [GitHubRelease] {
        let decoder = JSONDecoder()
        if let one = try? decoder.decode(GitHubRelease.self, from: data) { return [one] }
        if let list = try? decoder.decode([GitHubRelease].self, from: data) { return list }
        throw FeedError.malformed("The release information could not be read.")
    }

    /// Picks the newest release that is not a draft (nor a pre-release, unless asked) and decides
    /// what to offer against `current`.
    public static func verdict(_ releases: [GitHubRelease], current: SemanticVersion, includePrereleases: Bool = false,
                               source: UpdateSource) -> FeedVerdict {
        let candidates = releases.compactMap { r -> (GitHubRelease, SemanticVersion)? in
            guard !r.draft, let v = SemanticVersion(r.tagName) else { return nil }
            if !includePrereleases && (r.prerelease || v.isPrerelease) { return nil }
            return (r, v)
        }
        guard let (release, version) = candidates.max(by: { $0.1 < $1.1 }) else { return .upToDate(latest: nil) }
        guard current < version else { return .upToDate(latest: version.description) }
        let page = release.htmlURL.flatMap(URL.init(string:)).flatMap { source.isLocal || isRepositoryPage($0) ? $0 : nil }
            ?? source.releasesPage
        let zipName = zipName(for: version)
        guard let zip = release.assets.first(where: { $0.name == zipName }) else {
            return .pageOnly(version: version.description, pageURL: page, reason: "The release has no \(zipName).")
        }
        guard let checksum = release.assets.first(where: { $0.name == zipName + ".sha256" }) else {
            return .pageOnly(version: version.description, pageURL: page, reason: "The release has no checksum file.")
        }
        guard let zipURL = URL(string: zip.browserDownloadURL), source.allowsDownload(zipURL),
              zipURL.lastPathComponent == zipName,
              let sumURL = URL(string: checksum.browserDownloadURL), source.allowsDownload(sumURL),
              sumURL.lastPathComponent == zipName + ".sha256" else {
            return .pageOnly(version: version.description, pageURL: page, reason: "The download is not where CleanMyMini expects it.")
        }
        guard zip.size > 0, zip.size <= maxZipBytes else {
            return .pageOnly(version: version.description, pageURL: page, reason: "The download is larger than expected.")
        }
        guard checksum.size > 0, checksum.size <= maxChecksumBytes else {
            return .pageOnly(version: version.description, pageURL: page, reason: "The checksum file is not as expected.")
        }
        let formatter = ISO8601DateFormatter()
        return .offer(ReleaseOffer(
            version: version.description,
            title: release.name?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "CleanMyMini \(version.short)",
            notes: release.body ?? "",
            pageURL: page,
            publishedAt: release.publishedAt.flatMap(formatter.date(from:)),
            zipName: zipName, zipURL: zipURL, zipSize: zip.size,
            checksumURL: sumURL, checksumSize: checksum.size))
    }

    /// A release page link must stay in the repository on github.com.
    static func isRepositoryPage(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == "github.com"
            && url.path.hasPrefix("/\(UpdateSource.owner)/\(UpdateSource.repository)/releases")
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
