import Foundation
import AppKit
import IOKit
import Observation

// The Mac drawn by the menu bar icon and shown as the app icon inside the app.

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

// MARK: - Preference

/// The "Icon" setting: Automatic (this Mac) or one of the four. A UI preference kept in user
/// defaults (key `iconDevice`: auto, mini, studio, macbook, imac), outside the app's Settings.
/// The menu bar icon and the Settings pane share one instance, so a change shows at once.
@MainActor @Observable
public final class IconPreference {
    public static let defaultsKey = "iconDevice"

    /// nil: Automatic.
    public var choice: MacKind? {
        didSet {
            guard choice != oldValue else { return }
            defaults.set(choice?.rawValue ?? "auto", forKey: Self.defaultsKey)
        }
    }

    /// What Automatic resolves to.
    public let detected: MacKind

    @ObservationIgnored private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard, detected: MacKind = MacKind.current) {
        self.defaults = defaults
        self.detected = detected
        self.choice = Self.parse(defaults.string(forKey: Self.defaultsKey)) ?? nil
    }

    /// The Mac to draw.
    public var device: MacKind { choice ?? detected }

    /// "auto" → .some(nil), a kind's raw value → that kind, anything else → nil (unknown).
    public static func parse(_ raw: String?) -> MacKind?? {
        guard let raw else { return nil }
        let key = raw.lowercased().trimmingCharacters(in: .whitespaces)
        if key == "auto" || key == "automatic" { return .some(nil) }
        if let kind = MacKind(rawValue: key) { return .some(kind) }
        return nil
    }

    /// Picker label for a choice: "Automatic (Mac mini)", "Mac Studio".
    public func title(for choice: MacKind?) -> String {
        choice?.name ?? "Automatic (\(detected.name))"
    }

    /// The app icon for the chosen Mac.
    public var appIcon: NSImage? { AppIconImages.image(for: device) }
}

// MARK: - App icon images

/// The app icon drawn around each Mac (`tools/make-icon.swift` writes
/// Resources/DeviceIcons/AppIcon-<kind>.png; the app bundle carries them in Contents/Resources/DeviceIcons).
/// The Finder icon of the bundle stays the Mac mini: changing it would break the code signature.
@MainActor
public enum AppIconImages {
    private static var cache: [MacKind: NSImage] = [:]
    /// The bundle's own icon, captured before the app replaces `applicationIconImage`.
    private static var bundleIcon: NSImage?

    /// The PNG for `kind`, or nil when the bundle has none (e.g. under `swift run`).
    public static func image(for kind: MacKind, bundle: Bundle = .main) -> NSImage? {
        if let cached = cache[kind] { return cached }
        guard let url = bundle.resourceURL?.appendingPathComponent("DeviceIcons/AppIcon-\(kind.rawValue).png"),
              let image = NSImage(contentsOf: url) else { return nil }
        cache[kind] = image
        return image
    }

    /// Shows `kind`'s icon in the app (alerts, About). Falls back to the bundle's icon.
    public static func apply(_ kind: MacKind) {
        guard let app = NSApp else { return }
        if bundleIcon == nil { bundleIcon = app.applicationIconImage }
        if let image = image(for: kind) ?? bundleIcon { app.applicationIconImage = image }
    }
}
