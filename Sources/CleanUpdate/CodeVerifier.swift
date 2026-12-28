import Foundation
import Security

/// Checks a downloaded copy of the app before it replaces the running one. None of these checks
/// can be switched off: a launch flag changes where an update comes from, never what it must be.
public struct CodeVerifier: Sendable {
    public enum Failure: Error, Equatable, Sendable, CustomStringConvertible {
        case notABundle
        case wrongIdentifier(String?)
        case wrongVersion(found: String?, expected: String)
        case notNewer(found: String, running: String)
        case badSignature(String, status: Int32)
        case notNotarized(String)

        public var description: String {
            switch self {
            case .notABundle: "The download does not contain the app."
            case .wrongIdentifier(let id): "The download is a different app (\(id ?? "no identifier"))."
            case .wrongVersion(let found, let expected): "The download is version \(found ?? "unknown"), not \(expected)."
            case .notNewer(let found, let running): "The download (\(found)) is not newer than this copy (\(running))."
            case .badSignature(let what, let status): "\(what) is not signed by the developer (\(status))."
            case .notNotarized(let what): "\(what) is not notarised by Apple."
            }
        }
    }

    /// The app's bundle identifier and the Developer ID team that signs its releases.
    public let bundleIdentifier: String
    public let teamIdentifier: String
    /// The code inside the bundle that must carry the same signature: path → identifier.
    public let nestedCode: [(path: String, identifier: String)]

    /// The release policy. This is the only verifier the app builds.
    public static let release = CodeVerifier(
        bundleIdentifier: "com.hetge.CleanMyMini", teamIdentifier: "7T4C477WWF",
        nestedCode: [("Contents/MacOS/CleanMyMiniDaemon", "com.hetge.CleanMyMini.daemon"),
                     ("Contents/Helpers/cleanmymini", "com.hetge.CleanMyMini.cli")])

    /// Tests build verifiers for other teams to prove the team is pinned.
    init(bundleIdentifier: String, teamIdentifier: String, nestedCode: [(path: String, identifier: String)]) {
        self.bundleIdentifier = bundleIdentifier
        self.teamIdentifier = teamIdentifier
        self.nestedCode = nestedCode
    }

    /// Code requirement: signed through Apple's Developer ID chain (the intermediate's Developer ID
    /// marker and the leaf's Developer ID Application marker) by this team, with this identifier.
    public func requirement(identifier: String) -> String {
        "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(teamIdentifier)\""
            + " and certificate 1[field.1.2.840.113635.100.6.2.6] exists"
            + " and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
    }

    /// The requirement for notarisation (a stapled or online ticket for this code).
    public static let notarizedRequirement = "notarized"

    /// Strict, deep validation: every architecture, every nested piece of code, no unsigned or
    /// modified resources.
    static let validityFlags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)

    // MARK: The downloaded app

    /// Everything an update must be, in order: an app bundle with exactly our identifier, the
    /// offered version and newer than `running`, signed (deep, strict) by our Developer ID team,
    /// notarised, with the daemon and command signed the same way.
    public func verifyUpdate(at app: URL, expectedVersion: SemanticVersion, running: SemanticVersion) throws {
        let plistURL = app.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw Failure.notABundle
        }
        let identifier = plist["CFBundleIdentifier"] as? String
        guard identifier == bundleIdentifier else { throw Failure.wrongIdentifier(identifier) }
        let versionText = plist["CFBundleShortVersionString"] as? String
        guard let versionText, let version = SemanticVersion(versionText), version == expectedVersion else {
            throw Failure.wrongVersion(found: versionText, expected: expectedVersion.description)
        }
        guard running < version else { throw Failure.notNewer(found: version.description, running: running.description) }
        try checkSignature(app, identifier: bundleIdentifier, what: "The app")
        for nested in nestedCode {
            let url = app.appendingPathComponent(nested.path)
            guard FileManager.default.fileExists(atPath: url.path) else { throw Failure.notABundle }
            try checkSignature(url, identifier: nested.identifier, what: (nested.path as NSString).lastPathComponent)
        }
        try checkNotarized(app, what: "The app")
        try assess(app)
    }

    /// Gatekeeper's own verdict, as `spctl --assess --type execute` gives it: accepted, and
    /// because it is a notarised Developer ID app (not because assessments are turned off).
    public func assess(_ app: URL) throws {
        let spctl = Process()
        spctl.executableURL = URL(fileURLWithPath: "/usr/sbin/spctl")
        spctl.arguments = ["--assess", "--type", "execute", "-vv", app.path]
        let pipe = Pipe()
        spctl.standardError = pipe
        spctl.standardOutput = pipe
        do { try spctl.run() } catch { throw Failure.notNotarized("The app (Gatekeeper did not answer)") }
        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        spctl.waitUntilExit()
        let lines = output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        guard spctl.terminationStatus == 0, lines.contains("source=Notarized Developer ID"),
              lines.contains(where: { $0.hasPrefix("origin=Developer ID Application:") && $0.hasSuffix("(\(teamIdentifier))") }) else {
            throw Failure.notNotarized("The app (Gatekeeper)")
        }
    }

    /// Valid (deep, strict) and satisfying `requirement(identifier:)`.
    public func checkSignature(_ url: URL, identifier: String, what: String) throws {
        let status = Self.validate(url, requirement: requirement(identifier: identifier))
        guard status == errSecSuccess else { throw Failure.badSignature(what, status: status) }
    }

    /// Satisfies the `notarized` requirement (Apple's notary ticket, stapled or looked up).
    public func checkNotarized(_ url: URL, what: String) throws {
        let status = Self.validate(url, requirement: Self.notarizedRequirement)
        guard status == errSecSuccess else { throw Failure.notNotarized(what) }
    }

    static func validate(_ url: URL, requirement text: String) -> OSStatus {
        var code: SecStaticCode?
        var status = SecStaticCodeCreateWithPath(url as CFURL, [], &code)
        guard status == errSecSuccess, let code else { return status }
        var requirement: SecRequirement?
        status = SecRequirementCreateWithString(text as CFString, [], &requirement)
        guard status == errSecSuccess, let requirement else { return status }
        return SecStaticCodeCheckValidity(code, validityFlags, requirement)
    }

    // MARK: The running copy

    /// The running copy is a release build (Developer ID of this team). Debug and development
    /// builds are not replaced in one click: they get the release page.
    public func isReleaseBuild(_ app: URL) -> Bool {
        Self.validate(app, requirement: requirement(identifier: bundleIdentifier)) == errSecSuccess
    }
}
