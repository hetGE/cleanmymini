import AppKit

// Where one of the app's windows stands on screen (1.1.2), and what a window the user asked for
// still needs. The window server's list (CGWindowList) is the truth about "on screen" and "under
// another app's window"; `NSWindow.isVisible` only says the app ordered it in.

/// One window of the window server's on-screen list, front to back.
public struct WindowStackEntry: Equatable, Sendable {
    public var number: Int
    public var pid: Int32
    public var layer: Int
    public var bounds: CGRect
    public var alpha: Double
    public var owner: String

    public init(number: Int, pid: Int32, layer: Int, bounds: CGRect, alpha: Double = 1, owner: String = "") {
        self.number = number
        self.pid = pid
        self.layer = layer
        self.bounds = bounds
        self.alpha = alpha
        self.owner = owner
    }
}

/// What the window server says about one window. Pure; tested.
public struct WindowStackVerdict: Equatable, Sendable {
    /// In the on-screen list at all.
    public var onScreen: Bool
    /// Other apps' windows in front of it that overlap it (owner names, front first).
    public var coveredBy: [String]
    /// Its bounds as the window server has them (zero when not on screen).
    public var bounds: CGRect

    public var isFrontmost: Bool { onScreen && coveredBy.isEmpty }

    public init(onScreen: Bool, coveredBy: [String], bounds: CGRect = .zero) {
        self.onScreen = onScreen
        self.coveredBy = coveredBy
        self.bounds = bounds
    }
}

public enum WindowStack {
    /// Another app's window counts as covering ours when it hides at least this share of it
    /// (a shadow's or a thin overlay's few pixels do not).
    static let coverShare: CGFloat = 0.02

    /// Where window `number` of process `pid` stands in `entries` (front to back): whether it is
    /// listed, and which other apps' windows of the same or a higher normal layer overlap it from
    /// in front. Menus, the menu bar and the Dock live on layers far above and are not counted.
    public static func verdict(window number: Int, pid: Int32, in entries: [WindowStackEntry]) -> WindowStackVerdict {
        guard let index = entries.firstIndex(where: { $0.number == number }) else {
            return WindowStackVerdict(onScreen: false, coveredBy: [])
        }
        let mine = entries[index]
        let area = mine.bounds.width * mine.bounds.height
        guard area > 0 else { return WindowStackVerdict(onScreen: true, coveredBy: [], bounds: mine.bounds) }
        var covering: [String] = []
        for other in entries[..<index] where other.pid != pid && other.alpha > 0
            && other.layer >= mine.layer && other.layer < mine.layer + normalLayerSpan {
            let overlap = other.bounds.intersection(mine.bounds)
            guard !overlap.isNull, overlap.width * overlap.height >= area * coverShare else { continue }
            let name = other.owner.isEmpty ? "pid \(other.pid)" : other.owner
            if !covering.contains(name) { covering.append(name) }
        }
        return WindowStackVerdict(onScreen: true, coveredBy: covering, bounds: mine.bounds)
    }

    /// Floating and modal-panel levels (3, 8) still sit in front of normal windows as the user sees
    /// them; the status bar (25) and above are not windows that hide ours.
    static let normalLayerSpan = 20

    /// The entries of a `CGWindowListCopyWindowInfo` result.
    public static func entries(_ info: [[String: Any]]) -> [WindowStackEntry] {
        info.compactMap { item in
            guard let number = item[kCGWindowNumber as String] as? Int,
                  let pid = item[kCGWindowOwnerPID as String] as? Int32 ?? (item[kCGWindowOwnerPID as String] as? Int).map(Int32.init),
                  let layer = item[kCGWindowLayer as String] as? Int else { return nil }
            var bounds = CGRect.zero
            if let raw = item[kCGWindowBounds as String] as? NSDictionary {
                bounds = CGRect(dictionaryRepresentation: raw as CFDictionary) ?? .zero
            }
            let alpha = (item[kCGWindowAlpha as String] as? Double) ?? 1
            return WindowStackEntry(number: number, pid: pid, layer: layer, bounds: bounds, alpha: alpha,
                                    owner: item[kCGWindowOwnerName as String] as? String ?? "")
        }
    }

    /// The window server's verdict on `window` now (no screen-recording permission needed: only
    /// numbers, owners, layers and bounds are read).
    @MainActor
    public static func current(_ window: NSWindow) -> WindowStackVerdict {
        guard window.windowNumber > 0 else { return WindowStackVerdict(onScreen: false, coveredBy: []) }
        let info = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]]) ?? []
        return verdict(window: window.windowNumber, pid: ProcessInfo.processInfo.processIdentifier, in: entries(info))
    }
}

/// What a window that was asked for still lacks. Pure; tested.
public enum WindowPresence {
    public enum Problem: String, CaseIterable, Sendable {
        case notVisible = "not visible"
        case miniaturized
        case otherSpace = "on another Space"
        case offScreen = "not on screen"
        /// So small it cannot be seen (its content was replaced and took its size away).
        case collapsed = "collapsed"
        case covered = "under another app's window"
        case notKey = "not key"
        case appInactive = "app not active"
    }

    public struct Reading: Equatable, Sendable {
        public var visible: Bool
        public var miniaturized: Bool
        /// The window's size (`NSWindow.frame`).
        public var size: CGSize
        public var onActiveSpace: Bool
        public var stack: WindowStackVerdict
        public var key: Bool
        public var appActive: Bool
        /// Another window of the app is key (the popover, a window opened since): the keyboard went
        /// there on purpose, so this window not being key is no problem.
        public var anotherOwnWindowKey: Bool

        public init(visible: Bool, miniaturized: Bool, size: CGSize = CGSize(width: 400, height: 300), onActiveSpace: Bool,
                    stack: WindowStackVerdict, key: Bool, appActive: Bool, anotherOwnWindowKey: Bool = false) {
            self.visible = visible
            self.miniaturized = miniaturized
            self.size = size
            self.onActiveSpace = onActiveSpace
            self.stack = stack
            self.key = key
            self.appActive = appActive
            self.anotherOwnWindowKey = anotherOwnWindowKey
        }
    }

    /// How a window comes forward.
    public enum Focus: String, Sendable {
        /// Asked for: the app activates and the window becomes key.
        case take
        /// Opened by itself: the app comes forward only if macOS lets it (it does not take focus
        /// from an app being typed in); the window is on top either way.
        case ifAllowed
        /// Opened by itself while the user works in another of the app's windows: shown on top,
        /// their window keeps the keyboard.
        case keep
    }

    /// The focus rule of `present` (unchanged from 1.1.0, now pure). Pure; tested.
    public static func focus(byItself: Bool, appActive: Bool, anotherOwnWindowIsKey: Bool) -> Focus {
        guard byItself else { return .take }
        return appActive && anotherOwnWindowIsKey ? .keep : .ifAllowed
    }

    /// When `present` looks again whether the window landed (seconds after it asked), bringing it
    /// forward again each time it did not. A last look after that only reports. The first look waits
    /// a tenth of a second: the window server lists a window a moment after it was ordered in.
    public static let verifyDelays: [Double] = [0.1, 0.3, 0.8]
    public static let finalLook: Double = 1.5

    /// What is wrong with a window right after it was presented. A window the user asked for must
    /// be visible on this Space, in front of other apps' windows, and key in the active app. A
    /// window that opened by itself must be visible and on top too, but keyboard focus is macOS's
    /// call (it does not take focus from an app being typed in), so `notKey` and `appInactive`
    /// do not count for it.
    public static func problems(_ r: Reading, byItself: Bool) -> [Problem] {
        var out: [Problem] = []
        if !r.visible { out.append(.notVisible) }
        if r.miniaturized { out.append(.miniaturized) }
        if r.visible && !r.miniaturized && isCollapsed(r.size) { out.append(.collapsed) }
        if r.visible && !r.miniaturized && !r.onActiveSpace { out.append(.otherSpace) }
        if r.visible && !r.miniaturized && r.onActiveSpace {
            if !r.stack.onScreen { out.append(.offScreen) } else if !r.stack.coveredBy.isEmpty { out.append(.covered) }
        }
        if !byItself {
            if !r.appActive { out.append(.appInactive) }
            if !r.key && !r.anotherOwnWindowKey { out.append(.notKey) }
        }
        return out
    }

    /// Smaller than any of the app's windows can be: a window this size cannot be seen. Pure; tested.
    public static func isCollapsed(_ size: CGSize) -> Bool {
        size.width < minimumSide || size.height < minimumSide
    }
    static let minimumSide: CGFloat = 60

    /// The reading of `window` now. A sheet of the window being key counts as the window being key.
    @MainActor
    public static func read(_ window: NSWindow) -> Reading {
        let key = window.isKeyWindow || (NSApp.keyWindow.map { $0.sheetParent === window } ?? false)
        let other = !key && NSApp.keyWindow.map { $0 !== window && $0.isVisible } ?? false
        return Reading(visible: window.isVisible, miniaturized: window.isMiniaturized, size: window.frame.size,
                       onActiveSpace: window.isOnActiveSpace,
                       stack: WindowStack.current(window), key: key, appActive: NSApp.isActive, anotherOwnWindowKey: other)
    }

    /// "visible, key, active, on screen, front" or the problems, for one trace line.
    public static func describe(_ r: Reading, byItself: Bool) -> String {
        let p = problems(r, byItself: byItself)
        if p.isEmpty { return "in front" + (r.key ? ", key" : "") + (r.appActive ? ", active" : "") }
        return p.map { $0 == .covered ? "under \(r.stack.coveredBy.joined(separator: ", "))" : $0.rawValue }.joined(separator: ", ")
    }
}
