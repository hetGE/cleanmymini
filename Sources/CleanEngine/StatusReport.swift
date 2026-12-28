import Foundation
import CleanCore

/// What `CleanMyMini --print-status` prints: a read-only snapshot for checking an install.
/// Paths under the home folder are shown as `~`; nothing personal beyond that is included.
public struct StatusReport: Sendable {
    /// The root helper's answer to the version handshake (the read-only `version` verb).
    public enum HelperPing: Equatable, Sendable {
        case answered(version: String, milliseconds: Int)
        case failed(String)
    }

    public var version: String
    public var build: String
    /// Where settings were read: the app's defaults domain or the dry-run suite.
    public var settingsSource: String
    public var disk: DiskReading?
    public var permissions: PermissionReport?
    public var helperPing: HelperPing
    /// The protocol version this build speaks.
    public var expectedProtocol: String
    public var detected: Detected
    public var unavailable: [CleanerID: String]
    public var settings: Settings
    public var hasSavedSettings: Bool
    public var historyCount: Int
    public var welcomeDone: Bool
    /// Icon, app icon style, show app in (raw stored values, "default" when unset).
    public var interface: [(String, String)]
    public var home: String
    /// 0.6: when the next scheduled clean would be tried (nil while the schedule is off).
    public var scheduleNext: Date? = nil
    /// 0.6: the running totals (nil: none recorded).
    public var totals: CleaningTotals? = nil
    public var timeZone: TimeZone = .current

    public init(version: String, build: String, settingsSource: String, disk: DiskReading?,
                permissions: PermissionReport?, helperPing: HelperPing, expectedProtocol: String,
                detected: Detected, unavailable: [CleanerID: String], settings: Settings,
                hasSavedSettings: Bool, historyCount: Int, welcomeDone: Bool,
                interface: [(String, String)], home: String) {
        self.version = version; self.build = build; self.settingsSource = settingsSource; self.disk = disk
        self.permissions = permissions; self.helperPing = helperPing; self.expectedProtocol = expectedProtocol
        self.detected = detected; self.unavailable = unavailable; self.settings = settings
        self.hasSavedSettings = hasSavedSettings; self.historyCount = historyCount; self.welcomeDone = welcomeDone
        self.interface = interface; self.home = home
    }

    /// `/Users/x/Library` → `~/Library`.
    public func abbreviate(_ path: String) -> String {
        guard !home.isEmpty else { return path }
        if path == home { return "~" }
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    /// Every home path inside a line of text, shortened the same way.
    public func abbreviateText(_ text: String) -> String {
        guard !home.isEmpty else { return text }
        return text.replacingOccurrences(of: home + "/", with: "~/")
    }

    static func gb(_ bytes: Int64) -> String {
        String(format: "%.1f GB", ByteSize.gigabytes(bytes))
    }

    static func gbSetting(_ v: Double) -> String {
        v == v.rounded() ? "\(Int(v)) GB" : String(format: "%.1f GB", v)
    }

    static func pad(_ s: String, _ width: Int) -> String {
        s.count >= width ? s + " " : s + String(repeating: " ", count: width - s.count)
    }

    static func onOff(_ b: Bool) -> String { b ? "on" : "off" }

    /// "seen", "not needed (set up before)" for an install that existed before the welcome did, or
    /// "not shown yet" (0.9; was "welcome done no", which read like something was unfinished).
    static func welcomeState(done: Bool, reviewed: Bool, historyCount: Int, hasSavedSettings: Bool) -> String {
        if done { return "seen" }
        if reviewed || historyCount > 0 || hasSavedSettings { return "not needed (set up before)" }
        return "not shown yet"
    }

    public func render() -> String {
        var out: [String] = []
        out.append("CleanMyMini \(version) (build \(build)) — status, read-only")
        out.append("Settings from: \(settingsSource)\(hasSavedSettings ? "" : " (nothing saved yet: defaults)")")
        if let disk {
            out.append("Free space: \(Self.gb(disk.freeBytes)) of \(Self.gb(disk.totalBytes))")
        } else {
            out.append("Free space: could not be read")
        }

        out.append("")
        out.append("Permissions")
        if let permissions {
            for item in permissions.items {
                var line = "  " + Self.pad(Self.permissionName(item.id), 26) + item.state.rawValue
                if let d = item.detail { line += " (\(abbreviateText(d)))" }
                out.append(line)
            }
        } else {
            out.append("  not checked")
        }
        switch helperPing {
        case .answered(let v, let ms):
            let match = v == expectedProtocol ? "matches this build" : "this build speaks \(expectedProtocol)"
            out.append("  " + Self.pad("Root helper ping", 26) + "answered: protocol \(v) (\(match)), \(ms) ms")
        case .failed(let why):
            out.append("  " + Self.pad("Root helper ping", 26) + "no answer: \(abbreviateText(why))")
        }

        out.append("")
        out.append("Detected")
        for tool in DevTool.allCases {
            let t = detected.tools[tool]
            let state: String
            var where_: [String] = []
            if let t, t.isInstalled {
                state = "installed"
                if let a = t.app { where_.append(abbreviate(a)) }
                if let e = t.executable { where_.append(abbreviate(e)) }
            } else if let t, !t.dataFolders.isEmpty {
                state = "data only"
            } else {
                state = "not found"
            }
            if let t { where_ += t.dataFolders.map(abbreviate) }
            out.append("  " + Self.pad(tool.title, 16) + Self.pad(state, 11) + where_.joined(separator: ", "))
        }

        out.append("")
        out.append("Cleaners")
        let moleInstalled = unavailable[.mole] == nil && detected.isInstalled(.mole)
        for c in CleanerID.allCases {
            var state: String
            if let why = unavailable[c] { state = "unavailable: \(why)" } else { state = Self.onOff(settings.enabledCleaners.contains(c)) }
            if unavailable[c] == nil, settings.enabledCleaners.contains(c) {
                let toMole = CleanerRegistry.pilesLeftToMole(c, settings: settings, moleInstalled: moleInstalled)
                if !toMole.isEmpty {
                    state += CleanerRegistry.entirelyLeftToMole(c, settings: settings, moleInstalled: moleInstalled)
                        ? " (Mole handles this)"
                        : " (Mole handles " + toMole.map { $0.title.lowercased() }.joined(separator: ", ") + ")"
                }
            }
            if settings.newCleanersNotice.contains(c) { state += ", new in this version" }
            if let custom = settings.custom(c) {
                state += ", yours: " + (custom.kind == .emptyFolder ? "empty \(custom.summary)" : "command")
                if custom.kind == .command { state += custom.ranByHand ? ", run by hand" : ", not yet run by hand (left out of automatic cleaning)" }
                if !custom.busyProcessNames.isEmpty { state += ", busy while \(custom.busyProcessNames.joined(separator: ", ")) runs" }
            }
            if let min = settings.minimum(c) { state += ", skipped under \(Self.decimalSize(min))" }
            out.append("  " + Self.pad(c.title, 16) + state)
        }

        out.append("")
        out.append("Settings")
        let s = settings
        out.append("  Warn under \(Self.gbSetting(s.warnGB)), clean under \(Self.gbSetting(s.thresholdGB)), stop at target \(s.stopAtTargetGB.map(Self.gbSetting) ?? "off")")
        out.append("  Cooldown \(Int(s.cooldownHours)) h, snooze \(Int(s.snoozeMinutes)) min")
        out.append("  Schedule \(scheduleDescription(s.schedule))" + (scheduleNext.map { ", next run \(stamp($0))" } ?? ""))
        out.append("  Automatic cleaning \(Self.onOff(s.autoCleanEnabled)), launch at login \(Self.onOff(s.launchAtLogin)), check for updates \(Self.onOff(s.checkForUpdates))")
        out.append("  OrbStack mode \(s.orbMode.rawValue), Apple AI model bundles \(Self.onOff(s.appleAIIncludeModelBundles)), Mole leaves the Trash \(Self.onOff(s.moleLeaveTrash))")
        out.append("  Trash: items older than \(s.trashMinAgeDays) days")
        out.append("  Xcode keeps derived data \(s.xcodeKeepDerivedDays == 0 ? "of no project" : "built in the last \(s.xcodeKeepDerivedDays) days"), Homebrew prune \(s.brewPruneDays == 0 ? "all" : "\(s.brewPruneDays) days"), pnpm keeps the store \(Self.onOff(s.pnpmKeepStore)), Mole keeps \(s.moleKeepPaths.count) extra path\(s.moleKeepPaths.count == 1 ? "" : "s")")
        out.append("  Custom cleaners \(s.customCleaners.count) of \(CustomCleaner.maximumCount)")
        out.append("  Cleaning reviewed \(s.cleaningReviewed ? "yes" : "no"), welcome \(Self.welcomeState(done: welcomeDone, reviewed: s.cleaningReviewed, historyCount: historyCount, hasSavedSettings: hasSavedSettings)), history \(historyCount) clean\(historyCount == 1 ? "" : "s")")
        if let t = totals, !t.isEmpty, let since = t.since {
            out.append("  Freed \(Self.gb(t.freedBytes)) in \(t.cleans) clean\(t.cleans == 1 ? "" : "s") since \(day(since))")
        }
        if !interface.isEmpty {
            out.append("  " + interface.map { "\($0.0) \($0.1)" }.joined(separator: ", "))
        }
        return out.map { line in
            var l = line
            while l.hasSuffix(" ") { l.removeLast() }
            return l
        }.joined(separator: "\n") + "\n"
    }

    /// "off", "weekly, Sunday 03:00", "monthly, day 1 03:00".
    func scheduleDescription(_ s: CleaningSchedule) -> String {
        let time = String(format: "%02d:%02d", s.hour, s.minute)
        switch s.kind {
        case .off: return "off"
        case .weekly:
            let names = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
            return "weekly, \(names[(s.weekday - 1 + 7) % 7]) \(time)"
        case .monthly: return "monthly, day \(s.dayOfMonth) \(time)"
        }
    }

    /// "Sun 3 Jan 2027 03:00" in the report's time zone.
    func stamp(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "EEE d MMM yyyy HH:mm"
        return f.string(from: d)
    }

    func day(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "d MMM yyyy"
        return f.string(from: d)
    }

    /// "200 MB", "1.5 GB" (decimal, as minimums are chosen).
    static func decimalSize(_ bytes: Int64) -> String {
        let b = Double(bytes)
        return b >= 1e9 ? String(format: "%g GB", (b / 1e8).rounded() / 10) : String(format: "%.0f MB", b / 1e6)
    }

    static func permissionName(_ id: PermissionID) -> String {
        switch id {
        case .rootHelper: "Root helper"
        case .helperFullDisk: "Helper Full Disk Access"
        case .appFullDisk: "App Full Disk Access"
        case .notifications: "Notifications"
        case .launchAtLogin: "Launch at login"
        }
    }
}
