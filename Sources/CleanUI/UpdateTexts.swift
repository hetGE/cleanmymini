import Foundation
import CleanCore

/// Words of the update check, the offer and the "What's new" window (0.8).
public enum UpdateTexts {
    /// `0.9` for `0.9.0`; other versions as they are.
    public static func short(_ version: String) -> String {
        version.hasSuffix(".0") && version.split(separator: ".").count == 3 ? String(version.dropLast(2)) : version
    }

    public static func available(_ offer: UpdateOfferInfo) -> String { "CleanMyMini \(offer.shortVersion) is available." }

    /// The panel's line.
    public static func panelLine(_ status: UpdateStatus) -> String? {
        switch status.install {
        case .working(let step, let fraction):
            let to = status.offer.map { " to \($0.shortVersion)" } ?? ""
            return "Updating\(to): \(step.lowercased())\(fraction.map { " \(Int(($0 * 100).rounded())) %" } ?? "")…"
        case .relaunching:
            return "Restarting CleanMyMini…"
        case .failed(let message, let notVerified):
            return notVerified ? "The update could not be verified, so it was not installed. \(message)"
                               : "The update did not finish. \(message)"
        case .idle:
            return status.offer.map(available)
        }
    }

    /// Settings › Updates, the status next to Check Now.
    public static func statusLine(_ status: UpdateStatus) -> String {
        switch status.check {
        case .checking: return "Checking…"
        case .available: return status.offer.map(available) ?? "Up to date."
        case .upToDate: return "CleanMyMini \(short(status.currentVersion)) is up to date."
        case .couldNotCheck(let why): return "Could not check. \(why)"
        case .never, .noInformation: return "This is CleanMyMini \(short(status.currentVersion))."
        }
    }

    public static func lastChecked(_ date: Date?, now: Date, calendar: Calendar = .current) -> String {
        guard let date else { return "Not checked yet." }
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDate(date, inSameDayAs: now) { return "Last checked today at \(time)." }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Last checked yesterday at \(time)."
        }
        return "Last checked \(date.formatted(date: .abbreviated, time: .omitted))."
    }

    public static let verificationFooter =
        "Updates come from the app’s GitHub releases. The check sends only the app’s name and version. An update is installed only if its checksum matches and it is signed by the developer and notarised by Apple; otherwise the release page opens."

    public static func whatsNewTitle(_ w: WhatsNew) -> String { "What’s new in CleanMyMini \(short(w.version))" }

    /// The update window's title (1.1.1).
    public static func windowTitle(_ offer: UpdateOfferInfo) -> String { "CleanMyMini \(offer.shortVersion) is available" }
    /// "You have 1.0."
    public static func youHave(_ status: UpdateStatus) -> String { "You have \(short(status.currentVersion))." }
    /// This copy cannot replace itself, or the release can only be downloaded from its page.
    public static func releasePageOnly(_ why: String) -> String { "\(why) Download it from the release page." }
    /// The menu bar item's accessibility text while an offer stands.
    public static let markerAccessibility = "Update available"

    public static let releasePageButton = "Release Page"
    public static let releasePageLink = "Release page"
    public static let showButton = "Show…"
    public static let detailsButton = "Details…"
    public static let hideButton = "Hide"
    public static let updateButton = "Update"
    public static let laterButton = "Later"
    public static let skipButton = "Skip This Version"
}
