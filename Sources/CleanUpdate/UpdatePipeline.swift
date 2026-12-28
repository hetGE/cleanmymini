import Foundation

/// The steps of a one-click update, as the interface shows them.
public enum UpdateStep: String, Sendable, Equatable {
    case downloading, checking, verifying, installing, relaunching
}

/// A failure the user is told about in plain words; every one ends with the release page.
public struct UpdateFailure: Error, Equatable, Sendable {
    public let message: String
    /// True when the download was refused by the checks (as opposed to a network problem).
    public let notVerified: Bool
    public init(_ message: String, notVerified: Bool) {
        self.message = message
        self.notVerified = notVerified
    }
}

/// A downloaded, unpacked and verified copy, waiting to be swapped in.
public struct StagedUpdate: Sendable {
    public let version: SemanticVersion
    public let staging: URL
    public let app: URL
}

/// Download → checksum → unpack → verify. Anything that fails deletes what was downloaded.
public struct UpdatePipeline: Sendable {
    public let source: UpdateSource
    public let configuration: URLSessionConfiguration
    public let verifier: CodeVerifier

    public init(source: UpdateSource, configuration: URLSessionConfiguration, verifier: CodeVerifier = .release) {
        self.source = source
        self.configuration = configuration
        self.verifier = verifier
    }

    public func prepare(_ offer: ReleaseOffer, running: SemanticVersion, installedApp: URL,
                        step: @escaping @Sendable (UpdateStep, Double?) -> Void) async throws -> StagedUpdate {
        guard let version = SemanticVersion(offer.version), running < version else {
            throw UpdateFailure("The offered version is not newer than this copy.", notVerified: true)
        }
        let staging: URL
        do { staging = try BundleSwap.stagingDirectory(for: installedApp) } catch {
            throw UpdateFailure("\(error)", notVerified: false)
        }
        do {
            let staged = try await prepare(offer, version: version, running: running, staging: staging, step: step)
            return staged
        } catch {
            try? FileManager.default.removeItem(at: staging)
            if let f = error as? UpdateFailure { throw f }
            if error is CancellationError || (error as? DownloadFailure) == .cancelled {
                throw UpdateFailure("The update was cancelled.", notVerified: false)
            }
            if let d = error as? DownloadFailure {
                switch d {
                case .network, .http: throw UpdateFailure(d.description, notVerified: false)
                default: throw UpdateFailure(d.description, notVerified: true)
                }
            }
            throw UpdateFailure("\(error)", notVerified: true)
        }
    }

    private func prepare(_ offer: ReleaseOffer, version: SemanticVersion, running: SemanticVersion, staging: URL,
                         step: @escaping @Sendable (UpdateStep, Double?) -> Void) async throws -> StagedUpdate {
        guard offer.zipName == ReleaseFeed.zipName(for: version),
              offer.zipURL.lastPathComponent == offer.zipName,
              offer.checksumURL.lastPathComponent == offer.zipName + ".sha256",
              source.allowsDownload(offer.zipURL), source.allowsDownload(offer.checksumURL),
              offer.zipSize > 0, offer.zipSize <= ReleaseFeed.maxZipBytes,
              offer.checksumSize > 0, offer.checksumSize <= ReleaseFeed.maxChecksumBytes else {
            throw UpdateFailure("The download is not where CleanMyMini expects it.", notVerified: true)
        }
        let downloader = AssetDownloader(source: source, configuration: configuration)
        let sumFile = staging.appendingPathComponent(offer.zipName + ".sha256")
        let zipFile = staging.appendingPathComponent(offer.zipName)
        step(.downloading, 0)
        try await downloader.download(offer.checksumURL, to: sumFile, expectedSize: offer.checksumSize)
        try await downloader.download(offer.zipURL, to: zipFile, expectedSize: offer.zipSize) { got, total in
            step(.downloading, total > 0 ? Double(got) / Double(total) : nil)
        }
        try Task.checkCancellation()

        step(.checking, nil)
        let expected: String
        do {
            expected = try ChecksumFile.digest(in: Data(contentsOf: sumFile), for: offer.zipName)
        } catch {
            throw UpdateFailure("The checksum file is not as expected.", notVerified: true)
        }
        guard try ChecksumFile.sha256(of: zipFile) == expected else {
            throw UpdateFailure("The download does not match its checksum.", notVerified: true)
        }
        let unpacked = staging.appendingPathComponent("unpacked", isDirectory: true)
        try FileManager.default.createDirectory(at: unpacked, withIntermediateDirectories: false)
        let app: URL
        do {
            app = try ZipArchive.unpack(zipFile, into: unpacked)
        } catch let failure as ZipArchive.Failure {
            throw UpdateFailure(failure.description, notVerified: true)
        }
        try? FileManager.default.removeItem(at: zipFile)
        try Task.checkCancellation()

        step(.verifying, nil)
        do {
            try verifier.verifyUpdate(at: app, expectedVersion: version, running: running)
        } catch let failure as CodeVerifier.Failure {
            throw UpdateFailure(failure.description, notVerified: true)
        }
        return StagedUpdate(version: version, staging: staging, app: app)
    }

    /// Swaps the staged copy in place of `installed`, checks the signature at its final place
    /// (and swaps back if that fails), and removes the old copy and the staging folder.
    public func install(_ staged: StagedUpdate, over installed: URL) throws {
        do {
            try BundleSwap.swap(installed: installed, with: staged.app)
        } catch {
            try? FileManager.default.removeItem(at: staged.staging)
            throw UpdateFailure("\(error)", notVerified: false)
        }
        do {
            try verifier.checkSignature(installed, identifier: verifier.bundleIdentifier, what: "The installed app")
        } catch {
            // Put the old copy back; if that fails the old copy (at `staged.app`) is all there is
            // to go back to, so the staging folder is kept.
            if (try? BundleSwap.swap(installed: installed, with: staged.app)) != nil {
                try? FileManager.default.removeItem(at: staged.staging)
            }
            throw UpdateFailure("The new copy did not check out in place; the current copy was kept.", notVerified: true)
        }
        try? FileManager.default.removeItem(at: staged.staging)
    }

    /// Deletes a staged copy that will not be installed.
    public func discard(_ staged: StagedUpdate) {
        try? FileManager.default.removeItem(at: staged.staging)
    }
}
