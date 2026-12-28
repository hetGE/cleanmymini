import SwiftUI
import CleanCore

// MARK: - Panes

/// The panes of the Settings window, in sidebar order.
public enum SettingsPane: String, CaseIterable, Hashable, Sendable, Identifiable {
    case general, disk, automatic, cleaners, appleAI, orbstack, mole, permissions, history, about
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .general: "General"
        case .disk: "Disk Space"
        case .automatic: "Automatic Cleaning"
        case .cleaners: "Cleaners"
        case .appleAI: "Apple AI Data"
        case .orbstack: "OrbStack"
        case .mole: "Mole"
        case .permissions: "Permissions"
        case .history: "History"
        case .about: "About"
        }
    }

    /// SF Symbol drawn white on the coloured tile (all exist on macOS 14).
    public var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .disk: "internaldrive.fill"
        case .automatic: "sparkles"
        case .cleaners: "checklist"
        case .appleAI: "brain"
        case .orbstack: "shippingbox.fill"
        case .mole: "pawprint.fill"
        case .permissions: "hand.raised.fill"
        case .history: "clock.arrow.circlepath"
        case .about: "info"
        }
    }

    public var tint: Color {
        switch self {
        case .general: .gray
        case .disk: .blue
        case .automatic: .purple
        case .cleaners: .orange
        case .appleAI: .pink
        case .orbstack: .teal
        case .mole: .brown
        case .permissions: .blue
        case .history: .indigo
        case .about: .gray
        }
    }

    /// Sidebar groups, separated by a gap like System Settings.
    public static let groups: [[SettingsPane]] = [
        [.general, .disk, .automatic],
        [.cleaners, .appleAI, .orbstack, .mole],
        [.permissions, .history],
        [.about],
    ]

    /// Name used by `--settings-tab` and `--open-window`. Accepts the raw value in any case and a
    /// few spellings; `mole` stays valid from the tabbed window (it opened Cleaners at Mole).
    public init?(argument: String) {
        let key = argument.lowercased().filter { $0.isLetter }
        let aliases: [String: SettingsPane] = [
            "general": .general,
            "disk": .disk, "diskspace": .disk, "space": .disk,
            "automatic": .automatic, "auto": .automatic, "automaticcleaning": .automatic, "autoclean": .automatic,
            "cleaners": .cleaners,
            "appleai": .appleAI, "appleaidata": .appleAI, "ai": .appleAI,
            "orbstack": .orbstack, "orb": .orbstack,
            "mole": .mole,
            "permissions": .permissions,
            "history": .history,
            "about": .about,
        ]
        guard let pane = aliases[key] else { return nil }
        self = pane
    }
}

// MARK: - Settings rows

/// Every row of the Settings window that search can find. Rows are built from these ids (their
/// label text comes from `SettingsCatalog`), so a row cannot exist without a search entry.
public enum SettingID: String, CaseIterable, Hashable, Sendable, Identifiable {
    // General
    case launchAtLogin, showWelcome, iconDevice, iconStyle, showIn, permissionStatus
    // Disk space
    case warnGB, thresholdGB, stopAtTarget, targetGB
    // Automatic cleaning
    case autoCleanEnabled, firstPreview, cooldownHours, snoozeMinutes
    // Cleaners
    case cleanerPowerlog, cleanerAppleAI, cleanerPnpm, cleanerOrbstack, cleanerMole
    // Apple AI
    case appleAIModelBundles
    // OrbStack
    case orbMode
    // Mole
    case moleLeaveTrash, moleInstalled
    // Permissions
    case permRootHelper, permHelperFullDisk, permAppFullDisk, permNotifications, permLaunchAtLogin
    case turnOffRootHelper, checkPermissions
    // History, About
    case history, version, acknowledgements

    public var id: String { rawValue }

    public static func cleaner(_ c: CleanerID) -> SettingID {
        switch c {
        case .powerlog: .cleanerPowerlog
        case .appleAI: .cleanerAppleAI
        case .pnpm: .cleanerPnpm
        case .orbstack: .cleanerOrbstack
        case .mole: .cleanerMole
        }
    }

    public static func permission(_ p: PermissionID) -> SettingID {
        switch p {
        case .rootHelper: .permRootHelper
        case .helperFullDisk: .permHelperFullDisk
        case .appFullDisk: .permAppFullDisk
        case .notifications: .permNotifications
        case .launchAtLogin: .permLaunchAtLogin
        }
    }
}

/// One searchable row: where it lives and the words that find it.
public struct SettingEntry: Equatable, Sendable, Identifiable {
    public let id: SettingID
    public let pane: SettingsPane
    public let title: String
    /// The short helper line under the row (also searched); empty when the row has none.
    public let detail: String
    public let keywords: [String]
    /// Row revealed instead when this one is hidden (e.g. the target value while the target is off).
    public let fallback: SettingID?
}

/// The single declarative list behind the Settings rows and the sidebar search.
public enum SettingsCatalog {
    public static let entries: [SettingEntry] = SettingID.allCases.map(entry)

    public static subscript(id: SettingID) -> SettingEntry { entry(id) }

    public static func entries(in pane: SettingsPane) -> [SettingEntry] {
        entries.filter { $0.pane == pane }
    }

    static func entry(_ id: SettingID) -> SettingEntry {
        func e(_ pane: SettingsPane, _ title: String, _ detail: String = "", _ keywords: [String] = [],
               fallback: SettingID? = nil) -> SettingEntry {
            SettingEntry(id: id, pane: pane, title: title, detail: detail, keywords: keywords, fallback: fallback)
        }
        switch id {
        case .launchAtLogin:
            return e(.general, "Launch at login", "Watches free space from the moment you log in.",
                     ["startup", "start", "login items", "boot", "open at login"])
        case .showWelcome:
            return e(.general, "Welcome", "What was found on this Mac, permissions and what a clean could free.",
                     ["welcome", "onboarding", "setup", "set up", "tour", "first run", "start", "detect", "found",
                      "xcode", "homebrew", "docker", "getting started"])
        case .iconDevice:
            return e(.general, "Icon", "The Mac in the menu bar, the Dock and the app’s windows.",
                     ["icon", "mac", "mac mini", "mac studio", "macbook", "imac", "menu bar", "status bar",
                      "device", "model", "computer", "laptop", "desktop", "app icon", "appearance", "automatic"])
        case .iconStyle:
            return e(.general, "App icon style", "For the Dock and About. The menu bar icon follows the menu bar.",
                     ["icon", "app icon", "light", "dark", "appearance", "dark mode", "light mode", "paper", "night",
                      "dock", "style", "theme", "automatic"])
        case .showIn:
            return e(.general, "Show app in", "Without the menu bar item, the Dock icon opens the window.",
                     ["dock", "menu bar", "status bar", "status item", "visibility", "hide", "show", "visible",
                      "dock icon", "icon", "menu bar only", "dock only"])
        case .permissionStatus:
            return e(.general, "Permissions", "", ["status", "access", "setup", "privacy"])
        case .warnGB:
            return e(.disk, "Warn when free space is under", "The menu bar icon turns orange and space is checked more often.",
                     ["warning", "low space", "amber", "orange", "alert", "gb", "threshold", "level"])
        case .thresholdGB:
            return e(.disk, "Clean when free space is under", "Automatic cleaning starts below this level.",
                     ["threshold", "low space", "trigger", "gb", "level", "critical"])
        case .stopAtTarget:
            return e(.disk, "Stop once free space reaches a target", "Remaining cleaners are skipped when the target is reached.",
                     ["goal", "enough", "stop early", "skip", "gb"])
        case .targetGB:
            return e(.disk, "Target free space", "", ["goal", "gb", "stop"], fallback: .stopAtTarget)
        case .autoCleanEnabled:
            return e(.automatic, "Clean automatically when space runs low", "Runs the enabled cleaners when free space drops under the clean level.",
                     ["auto", "automatic", "background", "schedule", "on", "off"])
        case .firstPreview:
            return e(.automatic, "Before the first clean", "Automatic cleaning starts after you have seen a preview, or once you allow it here.",
                     ["preview", "first", "dry run", "what would be removed", "allow", "start", "review", "fresh"],
                     fallback: .autoCleanEnabled)
        case .cooldownHours:
            return e(.automatic, "Wait between automatic cleans", "Automatic cleans never run closer together than this.",
                     ["cooldown", "pause", "interval", "hours", "frequency"])
        case .snoozeMinutes:
            return e(.automatic, "Ask again after “Not now”", "Used when a busy tool makes CleanMyMini ask before cleaning.",
                     ["snooze", "not now", "remind", "busy", "ask", "minutes", "postpone"])
        case .cleanerPowerlog:
            return e(.cleaners, CleanerID.powerlog.title, CleanerID.powerlog.subtitle,
                     ["energy", "battery", "powerlog", "database", "root", "script", "show script", "command"])
        case .cleanerAppleAI:
            return e(.cleaners, CleanerID.appleAI.title, CleanerID.appleAI.subtitle,
                     ["siri", "apple intelligence", "models", "biome", "caches", "script", "show script", "command"])
        case .cleanerPnpm:
            return e(.cleaners, CleanerID.pnpm.title, CleanerID.pnpm.subtitle,
                     ["node", "npm", "javascript", "packages", "cache", "script", "show script", "command"])
        case .cleanerOrbstack:
            return e(.cleaners, CleanerID.orbstack.title, CleanerID.orbstack.subtitle,
                     ["docker", "containers", "images", "volumes", "linux", "script", "show script", "command"])
        case .cleanerMole:
            return e(.cleaners, CleanerID.mole.title, CleanerID.mole.subtitle,
                     ["mo", "browser", "caches", "developer", "script", "show script", "command"])
        case .appleAIModelBundles:
            return e(.appleAI, "Remove Apple AI model bundles",
                     "Coding assistance and Siri voices may be limited until macOS downloads them again.",
                     ["models", "assets", "siri", "apple intelligence", "bundles", "root helper"])
        case .orbMode:
            return e(.orbstack, "Cleaning mode", "", ["docker", "prune", "reset", "full reset", "volumes", "machines", "keep",
                                                      "confirm", "containers", "images", "databases"])
        case .moleLeaveTrash:
            return e(.mole, Texts.moleTrashToggle, "Mole empties the Trash when it cleans. While this is on, CleanMyMini keeps it out of Mole’s runs.",
                     ["trash", "bin", "whitelist", "empty", "keep", "protect"])
        case .moleInstalled:
            return e(.mole, "Installed copy", "", ["version", "path", "homebrew", "brew install", "mo", "not installed"])
        case .permRootHelper:
            return e(.permissions, Texts.permissionTitle(.rootHelper), Texts.permissionWhy(.rootHelper),
                     ["administrator", "admin", "daemon", "privileged", "login items", "background"])
        case .permHelperFullDisk:
            return e(.permissions, Texts.permissionTitle(.helperFullDisk), Texts.permissionWhy(.helperFullDisk),
                     ["full disk access", "privacy", "fda"])
        case .permAppFullDisk:
            return e(.permissions, Texts.permissionTitle(.appFullDisk), Texts.permissionWhy(.appFullDisk),
                     ["full disk access", "privacy", "fda", "biome"])
        case .permNotifications:
            return e(.permissions, Texts.permissionTitle(.notifications), Texts.permissionWhy(.notifications),
                     ["alerts", "banners", "ask"])
        case .permLaunchAtLogin:
            return e(.permissions, "Launch at login approval", Texts.permissionWhy(.launchAtLogin),
                     ["login items", "startup"])
        case .turnOffRootHelper:
            return e(.permissions, "Turn off root helper", "Power log and AI model bundles are skipped while it is off.",
                     ["remove", "uninstall", "disable", "daemon", "administrator"], fallback: .permRootHelper)
        case .checkPermissions:
            return e(.permissions, "Check again", "", ["refresh", "recheck", "permissions"])
        case .history:
            return e(.history, "Past cleans", "", ["history", "log", "freed", "runs", "previous", "record"])
        case .version:
            return e(.about, "Version", "", ["about", "build", "release", "hetge", "copyright"])
        case .acknowledgements:
            return e(.about, "Acknowledgements", "", ["mole", "license", "gpl", "open source", "credits", "third party"])
        }
    }

    // MARK: Search

    /// Entries matching `query`: every word of the query must appear in the title, helper line,
    /// keywords or pane name (case and accent insensitive). Title matches come first, then sidebar order.
    public static func search(_ query: String) -> [SettingEntry] {
        let words = normalize(query).split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !words.isEmpty else { return [] }
        let paneOrder = Dictionary(uniqueKeysWithValues: SettingsPane.allCases.enumerated().map { ($1, $0) })
        var scored: [(SettingEntry, Int, Int)] = []
        for (index, entry) in entries.enumerated() {
            let title = normalize(entry.title)
            let haystack = [title, normalize(entry.detail), normalize(entry.pane.title)]
                + entry.keywords.map(normalize)
            let all = haystack.joined(separator: " ")
            guard words.allSatisfy({ all.contains($0) }) else { continue }
            let score: Int
            if words.allSatisfy({ w in title.split(separator: " ").contains { $0.hasPrefix(w) } }) {
                score = 0
            } else if words.allSatisfy({ title.contains($0) }) {
                score = 1
            } else {
                score = 2
            }
            scored.append((entry, score, (paneOrder[entry.pane] ?? 0) * 100 + index))
        }
        return scored.sorted { ($0.1, $0.2) < ($1.1, $1.2) }.map(\.0)
    }

    static func normalize(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "“", with: "")
            .replacingOccurrences(of: "”", with: "")
            .replacingOccurrences(of: "’", with: "'")
    }
}
