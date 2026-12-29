import SwiftUI
import CleanCore

// MARK: - Panes

/// The panes of the Settings window, in sidebar order.
public enum SettingsPane: String, CaseIterable, Hashable, Sendable, Identifiable {
    case general, disk, automatic, cleaners, developer, custom, options, appleAI, orbstack, mole, permissions, history, updates, about
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .general: "General"
        case .disk: "Disk Space"
        case .automatic: "Automatic Cleaning"
        case .cleaners: "Cleaners"
        case .developer: "Developer Tools"
        case .custom: "Your Cleaners"
        case .options: "Cleaner Options"
        case .appleAI: "Apple AI Data"
        case .orbstack: "OrbStack"
        case .mole: "Mole"
        case .permissions: "Permissions"
        case .history: "History"
        case .updates: "Updates"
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
        case .developer: "hammer.fill"
        case .custom: "plus.rectangle.on.folder.fill"
        case .options: "slider.horizontal.3"
        case .appleAI: "brain"
        case .orbstack: "shippingbox.fill"
        case .mole: "pawprint.fill"
        case .permissions: "hand.raised.fill"
        case .history: "clock.arrow.circlepath"
        case .updates: "arrow.down.circle.fill"
        case .about: "info"
        }
    }

    public var tint: Color {
        switch self {
        case .general: .gray
        case .disk: .blue
        case .automatic: .purple
        case .cleaners: .orange
        case .developer: .indigo
        case .custom: .green
        case .options: .gray
        case .appleAI: .pink
        case .orbstack: .teal
        case .mole: .brown
        case .permissions: .blue
        case .history: .indigo
        case .updates: .green
        case .about: .gray
        }
    }

    /// Sidebar groups, separated by a gap like System Settings.
    public static let groups: [[SettingsPane]] = [
        [.general, .disk, .automatic],
        [.cleaners, .developer, .custom, .options, .appleAI, .orbstack, .mole],
        [.permissions, .history],
        [.updates, .about],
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
            "developer": .developer, "developertools": .developer, "dev": .developer, "tools": .developer,
            "custom": .custom, "yourcleaners": .custom, "customcleaners": .custom, "yours": .custom,
            "options": .options, "cleaneroptions": .options, "minimums": .options,
            "appleai": .appleAI, "appleaidata": .appleAI, "ai": .appleAI,
            "orbstack": .orbstack, "orb": .orbstack,
            "mole": .mole,
            "permissions": .permissions,
            "history": .history,
            "updates": .updates, "update": .updates, "softwareupdate": .updates,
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
    case launchAtLogin, showWelcome, iconDevice, iconStyle, showIn, permissionStatus, commandLineTool
    // Disk space
    case warnGB, thresholdGB, stopAtTarget, targetGB
    // Automatic cleaning
    case autoCleanEnabled, firstPreview, cooldownHours, snoozeMinutes, schedule, scheduleWhen
    // Cleaners
    case cleanerPowerlog, cleanerAppleAI, cleanerSystemLeftovers, cleanerTrash, cleanerMole, trashMinAge, newCleaners
    // Developer tools
    case cleanerXcode, cleanerHomebrew, cleanerPnpm, cleanerOrbstack, cleanerDocker
    /// A cleaner this version has no row of its own for (the user's own cleaners are listed in `customCleaners`).
    case cleanerOther
    // Your cleaners
    case customCleaners, customRules
    // Cleaner options
    case xcodeKeepDerived, brewPruneAge, pnpmKeepStore, leftoversStaleAfter, leftoversLogStore, minimums
    // Apple AI
    case appleAIModelBundles
    // OrbStack
    case orbMode
    // Mole
    case moleLeaveTrash, moleKeepPaths, moleInstalled
    // Permissions
    case permRootHelper, permHelperFullDisk, permAppFullDisk, permNotifications, permLaunchAtLogin
    case turnOffRootHelper, checkPermissions
    // Updates (0.8)
    case checkForUpdates, updateStatus, updateOffer, whatsNew
    // History, About
    case history, version, acknowledgements

    public var id: String { rawValue }

    /// The row of a cleaner: `cleaner` + its id with a capital ("xcode" → `cleanerXcode`).
    public static func cleaner(_ c: CleanerID) -> SettingID {
        let raw = c.rawValue
        let name = "cleaner" + raw.prefix(1).uppercased() + raw.dropFirst()
        return SettingID(rawValue: name) ?? .cleanerOther
    }

    /// The cleaner a cleaner row stands for.
    public var cleaner: CleanerID? {
        guard rawValue.hasPrefix("cleaner"), self != .cleanerOther else { return nil }
        let rest = rawValue.dropFirst("cleaner".count)
        let id = CleanerID(rest.prefix(1).lowercased() + rest.dropFirst())
        return CleanerRegistry[id] != nil ? id : nil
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
        case .commandLineTool:
            return e(.general, "Command line tool", "Lets scripts and coding agents ask this app to clean, from Terminal.",
                     ["cli", "command", "command line", "terminal", "shell", "script", "scripts", "agent", "agents",
                      "automation", "path", "install", "symlink", "link", "usr local bin", "shortcuts"])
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
                     ["auto", "automatic", "background", "low space", "on", "off"])
        case .firstPreview:
            return e(.automatic, "Before the first clean", "Automatic cleaning starts after you have seen a preview, or once you allow it here.",
                     ["preview", "first", "dry run", "what would be removed", "allow", "start", "review", "fresh"],
                     fallback: .autoCleanEnabled)
        case .schedule:
            return e(.automatic, "Clean on a schedule", "Also clean weekly or monthly, whatever the free space.",
                     ["schedule", "scheduled", "weekly", "monthly", "every week", "every month", "time", "regular",
                      "routine", "calendar", "sunday", "night", "rhythm", "timer"])
        case .scheduleWhen:
            return e(.automatic, "When", "", ["day", "time", "hour", "weekday", "date", "day of month", "next"],
                     fallback: .schedule)
        case .cooldownHours:
            return e(.automatic, "Wait between automatic cleans", "Automatic and scheduled cleans never run closer together than this.",
                     ["cooldown", "pause", "interval", "hours", "frequency"])
        case .snoozeMinutes:
            return e(.automatic, "Ask again after “Not now”", "Used when a busy tool makes CleanMyMini ask before cleaning.",
                     ["snooze", "not now", "remind", "busy", "ask", "minutes", "postpone"])
        case .cleanerPowerlog:
            return cleanerEntry(.powerlog, ["energy", "battery", "powerlog", "database", "root"])
        case .cleanerAppleAI:
            return cleanerEntry(.appleAI, ["siri", "apple intelligence", "models", "biome", "caches"])
        case .cleanerSystemLeftovers:
            return cleanerEntry(.systemLeftovers, ["temporary", "temp", "tmp", "logs", "log", "diagnostic", "crash reports",
                                                   "caches", "stale", "old", "leftovers", "system", "root", "finder", "nsird"])
        case .cleanerXcode:
            return cleanerEntry(.xcode, ["derived data", "deriveddata", "simulators", "simctl", "device support",
                                         "developer", "build", "ios", "swift", "archives"])
        case .cleanerHomebrew:
            return cleanerEntry(.homebrew, ["brew", "cleanup", "downloads", "formulae", "casks", "old versions", "cache"])
        case .cleanerPnpm:
            return cleanerEntry(.pnpm, ["node", "npm", "javascript", "packages", "cache"])
        case .cleanerOrbstack:
            return cleanerEntry(.orbstack, ["docker", "containers", "images", "volumes", "linux"])
        case .cleanerDocker:
            return cleanerEntry(.docker, ["docker", "docker desktop", "containers", "images", "build cache", "prune"])
        case .cleanerTrash:
            return cleanerEntry(.trash, ["trash", "bin", "deleted", "empty", "old", "days"])
        case .cleanerMole:
            return cleanerEntry(.mole, ["mo", "browser", "caches", "developer"])
        case .cleanerOther:
            // Never drawn (the user's own cleaners are listed in one row); found through `customCleaners`.
            return e(.custom, "Other cleaners", "", ["other"], fallback: .customCleaners)
        case .customCleaners:
            return e(.custom, "Your cleaners", "Empty a folder or run a command, after the built-in cleaners and before Mole.",
                     ["custom", "own", "add", "new", "user", "folder", "empty", "command", "script", "recipe", "import",
                      "export", "share", "gradle", "cache", "edit", "duplicate", "delete"])
        case .customRules:
            return e(.custom, "Safety rules", "Which folders can be emptied, and how commands run.",
                     ["safety", "rules", "refuse", "refused", "protected", "allowed", "home", "library", "documents",
                      "git", "build folder", "symlink", "link", "automatic", "by hand"])
        case .xcodeKeepDerived:
            return e(.options, "Xcode: keep recent projects", "Projects changed in this many days keep their derived data.",
                     ["xcode", "derived data", "deriveddata", "keep", "recent", "projects", "days", "exclude", "exclusion"])
        case .brewPruneAge:
            return e(.options, "Homebrew: keep recent downloads", "brew cleanup --prune; old versions go either way.",
                     ["homebrew", "brew", "prune", "downloads", "cache", "days", "keep", "age"])
        case .pnpmKeepStore:
            return e(.options, "pnpm: keep the package store", "Only prune what no project uses and clear the caches.",
                     ["pnpm", "store", "keep", "cache only", "packages", "prune"])
        case .leftoversStaleAfter:
            return e(.options, "Items are stale after", "",
                     ["system leftovers", "stale", "age", "old", "older than", "days", "day", "week", "month", "temporary",
                      "logs", "diagnostic", "caches", "leftovers"])
        case .leftoversLogStore:
            return e(.options, "Also trim the system log archives",
                     "Older entries in Console and log show go away; macOS also trims these itself.",
                     ["log", "logs", "unified log", "console", "log show", "tracev3", "diagnostics", "archives", "system leftovers"])
        case .minimums:
            return e(.options, "Skip small steps", "In a clean of several cleaners, skip one whose estimate is under its minimum.",
                     ["minimum", "minimums", "skip", "small", "less than", "threshold", "estimate", "mb", "gb", "worth"])
        case .trashMinAge:
            return e(.cleaners, "Remove items trashed more than", "",
                     ["trash", "days", "age", "old", "older than", "bin"], fallback: .cleanerTrash)
        case .newCleaners:
            return e(.cleaners, "New cleaners", "Added by an update; off until you turn them on.",
                     ["new", "update", "added", "announced"], fallback: .cleanerPowerlog)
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
        case .moleKeepPaths:
            return e(.mole, "Paths Mole keeps", "Added to Mole’s whitelist for each of its runs, removed right after.",
                     ["whitelist", "keep", "protect", "exclude", "exclusion", "paths", "folders", "arguments", "options"])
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
            return e(.permissions, "Turn off root helper", "Power log, AI model bundles and system folders are skipped while it is off.",
                     ["remove", "uninstall", "disable", "daemon", "administrator"], fallback: .permRootHelper)
        case .checkPermissions:
            return e(.permissions, "Check again", "", ["refresh", "recheck", "permissions"])
        case .history:
            return e(.history, "Past cleans", "", ["history", "log", "freed", "runs", "previous", "record",
                                                   "total", "totals", "since", "per cleaner", "scheduled", "low space"])
        case .checkForUpdates:
            return e(.updates, "Check for updates automatically", "Once a day, CleanMyMini asks GitHub for its latest release.",
                     ["update", "updates", "check", "automatic", "daily", "new version", "release", "github", "software update",
                      "upgrade", "latest"])
        case .updateStatus:
            return e(.updates, "Check now", "", ["check", "now", "update", "version", "latest", "up to date", "last checked",
                                                 "upgrade", "new version"])
        case .updateOffer:
            return e(.updates, "New version", "", ["update", "install", "download", "later", "skip", "release notes",
                                                   "release page", "new version", "upgrade", "show", "update window",
                                                   "update available"], fallback: .updateStatus)
        case .whatsNew:
            return e(.updates, "What’s new", "The changes in this version.", ["whats new", "what's new", "changes", "changelog",
                                                                              "release notes", "new", "version"])
        case .version:
            return e(.about, "Version", "", ["about", "build", "release", "hetge", "copyright"])
        case .acknowledgements:
            return e(.about, "Acknowledgements", "", ["mole", "license", "gpl", "open source", "credits", "third party"])
        }
    }

    /// A cleaner's row: its registry title and subtitle, in Cleaners or Developer Tools.
    static func cleanerEntry(_ c: CleanerID, _ words: [String]) -> SettingEntry {
        SettingEntry(id: .cleaner(c), pane: pane(of: c), title: c.title, detail: c.subtitle,
                     keywords: words + ["script", "show script", "command", "mole handles this"], fallback: nil)
    }

    /// Developer tools have their own pane; the rest are under Cleaners.
    public static func pane(of c: CleanerID) -> SettingsPane {
        if c.isCustom { return .custom }
        return c.descriptor?.group == .developer ? .developer : .cleaners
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
