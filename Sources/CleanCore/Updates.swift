import Foundation

/// A newer release, as the interface shows it (0.8). Written by the app's updater.
public struct UpdateOfferInfo: Equatable, Sendable {
    /// `0.9.0`.
    public var version: String
    /// `0.9` (`0.9.1` for a patch).
    public var shortVersion: String
    /// The release's notes without the install steps, as list items.
    public var notes: [String]
    public var pageURL: URL
    public var publishedAt: Date?
    public init(version: String, shortVersion: String, notes: [String], pageURL: URL, publishedAt: Date? = nil) {
        self.version = version
        self.shortVersion = shortVersion
        self.notes = notes
        self.pageURL = pageURL
        self.publishedAt = publishedAt
    }
}

/// Where the updater is.
public struct UpdateStatus: Equatable, Sendable {
    public enum Check: Equatable, Sendable {
        /// Never checked (or nothing to say yet).
        case never
        case checking
        case upToDate
        case available
        /// No release information (the repository has no public releases yet). Quiet.
        case noInformation
        /// Shown only after Check Now; an automatic check that fails says nothing.
        case couldNotCheck(String)
    }

    public enum Install: Equatable, Sendable {
        case idle
        /// `step`: "Downloading", "Checking the download", "Verifying the signature", "Installing".
        case working(step: String, fraction: Double?)
        case relaunching
        /// `notVerified`: refused by the checks (as opposed to a network problem).
        case failed(String, notVerified: Bool)
    }

    /// The running version (`0.8.0`).
    public var currentVersion: String = ""
    public var check: Check = .never
    public var lastChecked: Date? = nil
    public var offer: UpdateOfferInfo? = nil
    /// The offer's version was skipped: no line in the panel, no notification.
    public var skipped: Bool = false
    /// "Later": the panel line stays hidden until then.
    public var laterUntil: Date? = nil
    public var install: Install = .idle
    /// Why this copy cannot update itself in one click (a development build, not in Applications…);
    /// nil when it can. The release page is offered instead.
    public var oneClickUnavailable: String? = nil
    public init() {}

    /// A newer version is on offer that was neither skipped nor put off (Later).
    public func offerStands(now: Date) -> Bool {
        guard offer != nil, !skipped else { return false }
        if let laterUntil, laterUntil > now { return false }
        return true
    }

    /// The panel shows a calm line: a newer version that was neither skipped nor put off, or an
    /// update in progress or failed.
    public func showsInPanel(now: Date) -> Bool {
        if install != .idle { return true }
        return offerStands(now: now)
    }

    /// The menu bar item shows its small update marker (1.1.1): while an offer stands. Skip,
    /// Later and an installed update take it away.
    public func showsMenuBarMarker(now: Date) -> Bool {
        if install == .relaunching { return false }
        return offerStands(now: now)
    }

    public var isInstalling: Bool {
        switch install {
        case .working, .relaunching: true
        default: false
        }
    }
}

/// When the "Update available" window opens by itself (1.1.1). Pure; tested.
///
/// It opens once when an offer is first found and again at every launch while the offer stands,
/// at most once per launch for a version; never for a skipped or put-off offer, never during an
/// update; it waits while a clean, question or preview is going on, while the welcome or What's
/// new is open (or about to open) and while the menu bar panel is open.
public enum UpdateWindowRules {
    public struct Situation: Equatable, Sendable {
        public var status: UpdateStatus
        /// The version the window already opened for (by itself or by hand) at this launch.
        public var shownThisLaunch: String?
        public var busy = false
        public var welcomeOpen = false
        public var whatsNewOpen = false
        public var panelOpen = false
        public var windowOpen = false
        public init(status: UpdateStatus, shownThisLaunch: String? = nil, busy: Bool = false, welcomeOpen: Bool = false,
                    whatsNewOpen: Bool = false, panelOpen: Bool = false, windowOpen: Bool = false) {
            self.status = status
            self.shownThisLaunch = shownThisLaunch
            self.busy = busy
            self.welcomeOpen = welcomeOpen
            self.whatsNewOpen = whatsNewOpen
            self.panelOpen = panelOpen
            self.windowOpen = windowOpen
        }
    }

    public enum Decision: Equatable, Sendable {
        /// Open it now.
        case open
        /// Not yet: ask again in a moment.
        case wait
        /// Not at this launch (or not for this offer).
        case no
    }

    public static func decide(_ s: Situation, now: Date) -> Decision {
        guard let offer = s.status.offer, s.status.offerStands(now: now) else { return .no }
        guard s.shownThisLaunch != offer.version, !s.windowOpen, s.status.install == .idle else { return .no }
        if s.busy || s.welcomeOpen || s.whatsNewOpen || s.panelOpen { return .wait }
        return .open
    }

    /// The window's close button (or Escape): the window does not come back by itself at this
    /// launch, but the offer stands, so the menu bar marker and the panel line stay and the window
    /// opens again at the next launch. Unlike Later, nothing is stored.
    public struct CloseEffect: Equatable, Sendable {
        public var putsOff: Bool
        public var reopensThisLaunch: Bool
        public var reopensNextLaunch: Bool
        public var keepsMarker: Bool
    }

    public static let closeButton = CloseEffect(putsOff: false, reopensThisLaunch: false, reopensNextLaunch: true, keepsMarker: true)
}

/// The "What's new" window after an update: the CHANGELOG entry of the running version.
public struct WhatsNew: Equatable, Sendable {
    public var version: String
    /// "Stays fresh"; empty when the entry has no title.
    public var title: String
    public var items: [String]
    public init(version: String, title: String, items: [String]) {
        self.version = version
        self.title = title
        self.items = items
    }
}

/// What the interface can ask the updater to do. Implemented by the app.
@MainActor
public protocol UpdateActions: AnyObject {
    /// Check Now (Settings › Updates).
    func checkForUpdates()
    /// Download, verify, replace and relaunch. Refused while cleaning, previewing or asking.
    func installUpdate()
    /// Hide the panel line for a day.
    func remindLater()
    /// No line or notification for this version.
    func skipUpdate()
    /// The offered release's page (or the releases page).
    func openReleasePage()
    /// The "What's new" window of the running version.
    func showWhatsNew()
    /// The "Update available" window of the offered version (1.1.1).
    func showUpdateWindow()
}
