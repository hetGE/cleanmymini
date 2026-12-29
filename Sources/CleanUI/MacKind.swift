import Foundation
import AppKit
import IOKit
import Observation

// The Mac drawn by the menu bar icon and shown as the app icon (Dock, About), and the UI preferences.

/// The four Macs the icon can draw. A Mac Pro or an unrecognised model uses the Mac mini.
public enum MacKind: String, CaseIterable, Sendable, Identifiable {
    case mini, studio, macbook, imac

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .mini: "Mac mini"
        case .studio: "Mac Studio"
        case .macbook: "MacBook"
        case .imac: "iMac"
        }
    }

    /// The family named by a marketing name ("Mac mini (2024)", "MacBook Pro (14-inch, 2023)") or a
    /// model identifier ("Macmini9,1", "MacBookAir10,1", "iMac21,1"); nil when it names none of the
    /// four (a Mac Pro, an opaque identifier like "Mac16,10", an empty string).
    public static func family(of name: String) -> MacKind? {
        let key = name.lowercased().filter { $0.isLetter }
        if key.contains("macbook") { return .macbook }
        if key.hasPrefix("imac") { return .imac }
        if key.contains("macstudio") { return .studio }
        if key.contains("macmini") { return .mini }
        return nil
    }

    /// The kind for this Mac's product name and model identifier: the product name first (modern
    /// identifiers such as "Mac16,10" say nothing), then the identifier, then the Mac mini.
    public static func detect(productName: String?, model: String?) -> MacKind {
        for name in [productName, model].compactMap({ $0 }) {
            if let kind = family(of: name) { return kind }
        }
        return .mini
    }

    /// This Mac, read once.
    public static let current: MacKind = detect(productName: SystemModel.productName(), model: SystemModel.hardwareModel())
}

/// Reads the model of the running Mac without starting a process.
public enum SystemModel {
    /// `product-name` of IODeviceTree:/product, e.g. "Mac mini (2024)" (Apple silicon; nil on Intel).
    public static func productName() -> String? {
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/product")
        guard entry != MACH_PORT_NULL else { return nil }
        defer { IOObjectRelease(entry) }
        guard let value = IORegistryEntryCreateCFProperty(entry, "product-name" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() else { return nil }
        if let data = value as? Data {
            let text = String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
            return text.isEmpty ? nil : text
        }
        return value as? String
    }

    /// `sysctl hw.model`, e.g. "Mac16,10" or "Macmini8,1".
    public static func hardwareModel() -> String? {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer)
    }
}

// MARK: - Preferences

/// Settings › General › App icon style: which version of the app icon the app shows (Dock, About).
/// The menu bar icon is a template image and always follows the menu bar instead.
public enum AppIconStyle: String, CaseIterable, Sendable, Identifiable {
    /// Follows the system appearance.
    case automatic = "auto"
    case light, dark

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .automatic: "Automatic"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    /// Whether the dark ("Night") icon is shown, given whether the appearance is dark.
    public func usesDarkIcon(appearanceIsDark: Bool) -> Bool {
        switch self {
        case .automatic: appearanceIsDark
        case .light: false
        case .dark: true
        }
    }

    /// "auto", "automatic", "light", "dark" (any case); nil for anything else.
    public init?(argument raw: String?) {
        guard let raw else { return nil }
        let key = raw.lowercased().trimmingCharacters(in: .whitespaces)
        if key == "automatic" { self = .automatic; return }
        self.init(rawValue: key)
    }
}

/// Settings › General › Show app in: where CleanMyMini appears. There is no "neither": the app
/// always keeps a way back to its window.
public enum AppVisibility: String, CaseIterable, Sendable, Identifiable {
    case both
    case menuBar = "menubar"
    case dock

    public var id: String { rawValue }

    /// Today's behaviour (Info.plist keeps LSUIElement).
    public static let defaultValue: AppVisibility = .menuBar

    public var title: String {
        switch self {
        case .both: "Menu bar and Dock"
        case .menuBar: "Menu bar only"
        case .dock: "Dock only"
        }
    }

    /// What the app shows for this choice: the Dock icon (regular activation policy) and the
    /// status item. Pure; at least one of the two is always on.
    public struct Presentation: Equatable, Sendable {
        public let showsDockIcon: Bool
        public let showsStatusItem: Bool
        public var activationPolicy: NSApplication.ActivationPolicy { showsDockIcon ? .regular : .accessory }
    }

    public var presentation: Presentation {
        switch self {
        case .both: Presentation(showsDockIcon: true, showsStatusItem: true)
        case .menuBar: Presentation(showsDockIcon: false, showsStatusItem: true)
        case .dock: Presentation(showsDockIcon: true, showsStatusItem: false)
        }
    }

    /// "both", "menubar" (also "menu-bar", "menu bar", "statusbar"), "dock" (any case); nil otherwise.
    public init?(argument raw: String?) {
        guard let raw else { return nil }
        let key = raw.lowercased().filter { $0.isLetter }
        switch key {
        case "both", "menubaranddock", "all": self = .both
        case "menubar", "menubaronly", "statusbar", "statusitem": self = .menuBar
        case "dock", "dockonly": self = .dock
        default: return nil
        }
    }
}

/// Whether the app shows in the Dock right now (1.1). While the welcome, Settings or the Cleaning
/// log is open, the Dock icon is shown whatever "Show app in" says, so the user can always get back
/// to that window; when the last of them closes, the chosen visibility applies again. Pure.
public enum DockDecision {
    /// The windows that bring the Dock icon with them.
    public static let windowKinds: Set<String> = ["welcome", "settings", "log", "update"]

    public static func showsDockIcon(_ visibility: AppVisibility, openWindows: Set<String>) -> Bool {
        visibility.presentation.showsDockIcon || !openWindows.isDisjoint(with: windowKinds)
    }

    public static func activationPolicy(_ visibility: AppVisibility, openWindows: Set<String>) -> NSApplication.ActivationPolicy {
        showsDockIcon(visibility, openWindows: openWindows) ? .regular : .accessory
    }

    /// Dropping the Dock icon deactivates the app and sends its windows behind other apps'. When the
    /// app was active and one of its windows is still showing (What's New, the main window), that
    /// window is brought back in front (1.1.2); otherwise the app lets go, as any app does when its
    /// last window closes.
    public static func refrontsAfterDroppingDock(wasActive: Bool, windowStillShowing: Bool) -> Bool {
        wasActive && windowStillShowing
    }
}

/// The app's UI preferences, kept in user defaults outside CleanCore's Settings:
/// - `iconDevice`: the Mac the icons draw (auto, mini, studio, macbook, imac),
/// - `iconStyle`: the app icon's light or dark version (auto, light, dark),
/// - `showIn`: where the app appears (both, menubar, dock).
/// Unknown stored values read as the default. The menu bar controller, the Dock and the Settings
/// window share one instance, so a change shows at once.
@MainActor @Observable
public final class UIPreferences {
    public static let iconDeviceKey = "iconDevice"
    public static let iconStyleKey = "iconStyle"
    public static let visibilityKey = "showIn"

    /// The Icon setting; nil: Automatic.
    public var iconChoice: MacKind? {
        didSet {
            guard iconChoice != oldValue else { return }
            defaults.set(iconChoice?.rawValue ?? "auto", forKey: Self.iconDeviceKey)
        }
    }

    /// The App icon style setting.
    public var iconStyle: AppIconStyle {
        didSet {
            guard iconStyle != oldValue else { return }
            defaults.set(iconStyle.rawValue, forKey: Self.iconStyleKey)
        }
    }

    /// The Show app in setting.
    public var visibility: AppVisibility {
        didSet {
            guard visibility != oldValue else { return }
            defaults.set(visibility.rawValue, forKey: Self.visibilityKey)
        }
    }

    /// What Automatic resolves to.
    public let detected: MacKind

    @ObservationIgnored private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard, detected: MacKind = MacKind.current) {
        self.defaults = defaults
        self.detected = detected
        self.iconChoice = Self.parseIconChoice(defaults.string(forKey: Self.iconDeviceKey)) ?? nil
        self.iconStyle = AppIconStyle(argument: defaults.string(forKey: Self.iconStyleKey)) ?? .automatic
        self.visibility = AppVisibility(argument: defaults.string(forKey: Self.visibilityKey)) ?? AppVisibility.defaultValue
    }

    /// The Mac to draw.
    public var device: MacKind { iconChoice ?? detected }

    /// "auto" → .some(nil), a kind's raw value → that kind, anything else → nil (unknown).
    public static func parseIconChoice(_ raw: String?) -> MacKind?? {
        guard let raw else { return nil }
        let key = raw.lowercased().trimmingCharacters(in: .whitespaces)
        if key == "auto" || key == "automatic" { return .some(nil) }
        if let kind = MacKind(rawValue: key) { return .some(kind) }
        return nil
    }

    /// Picker label for an Icon choice: "Automatic (Mac mini)", "Mac Studio".
    public func title(for choice: MacKind?) -> String {
        choice?.name ?? "Automatic (\(detected.name))"
    }

    /// Whether the dark app icon is shown when the appearance is (or is not) dark.
    public func usesDarkIcon(appearanceIsDark: Bool) -> Bool {
        iconStyle.usesDarkIcon(appearanceIsDark: appearanceIsDark)
    }

    /// The app icon for the chosen Mac and style, given whether the appearance is dark.
    public func appIcon(appearanceIsDark: Bool) -> NSImage? {
        AppIconImages.image(for: device, dark: usesDarkIcon(appearanceIsDark: appearanceIsDark))
    }
}

// MARK: - App icon images

/// The app icon drawn around each Mac, in a light ("Paper") and a dark ("Night") version
/// (`tools/make-icon.swift` writes Resources/DeviceIcons/AppIcon-<kind>-<light|dark>.png; the app
/// bundle carries them in Contents/Resources/DeviceIcons). The Finder icon of the bundle stays the
/// light Mac mini: changing it would break the code signature.
@MainActor
public enum AppIconImages {
    private static var cache: [String: NSImage] = [:]
    /// The bundle's own icon, captured before the app replaces `applicationIconImage`.
    private static var bundleIcon: NSImage?

    /// "AppIcon-studio-dark.png".
    public nonisolated static func fileName(for kind: MacKind, dark: Bool) -> String {
        "AppIcon-\(kind.rawValue)-\(dark ? "dark" : "light").png"
    }

    /// True when `appearance` is a dark one (Dark Aqua, or its high-contrast and vibrant variants).
    public static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    /// The PNG for `kind` in the light or dark version, or nil when the bundle has none (e.g. under
    /// `swift run`).
    public static func image(for kind: MacKind, dark: Bool, bundle: Bundle = .main) -> NSImage? {
        let name = fileName(for: kind, dark: dark)
        let key = "\(bundle.bundlePath)/\(name)"
        if let cached = cache[key] { return cached }
        guard let url = bundle.resourceURL?.appendingPathComponent("DeviceIcons/\(name)"),
              let image = NSImage(contentsOf: url) else { return nil }
        cache[key] = image
        return image
    }

    /// Shows the chosen Mac's icon, in the chosen style for the app's current appearance, as the
    /// application icon (the Dock tile while the Dock icon is shown, alerts). Falls back to the
    /// bundle's icon. Returns the file name used (nil: the bundle's icon).
    @discardableResult
    public static func apply(_ preferences: UIPreferences) -> String? {
        guard let app = NSApp else { return nil }
        if bundleIcon == nil { bundleIcon = app.applicationIconImage }
        let dark = preferences.usesDarkIcon(appearanceIsDark: isDark(app.effectiveAppearance))
        if let image = image(for: preferences.device, dark: dark) {
            app.applicationIconImage = image
            return fileName(for: preferences.device, dark: dark)
        }
        if let bundleIcon { app.applicationIconImage = bundleIcon }
        return nil
    }
}
