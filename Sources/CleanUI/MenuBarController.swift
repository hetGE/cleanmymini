import SwiftUI
import AppKit
import Observation
import CleanCore

/// The menu bar item and its popover, in AppKit.
///
/// SwiftUI's `MenuBarExtra(.window)` draws a plain panel with no arrow, a gap under the menu bar,
/// and does not shrink when its content gets shorter. This uses the standard pieces instead:
/// an `NSStatusItem` and an `NSPopover` shown from its button (arrow on the top edge pointing at
/// the item). The popover's size follows the SwiftUI content both ways through the hosting
/// controller's `preferredContentSize`.
///
/// The Settings and Permissions windows are owned by `AppWindows` (plain NSWindows with
/// hosting controllers), so the popover can open them without a SwiftUI scene environment.
@MainActor
public final class MenuBarController: NSObject, NSPopoverDelegate {
    private let state: AppState
    private let actions: any AppActions
    private let permissions: any PermissionActions
    private let trace: ((String) -> Void)?

    public let windows: AppWindows
    private let statusItem: NSStatusItem
    private let popover = NSPopover()
    private let hosting: NSHostingController<PopoverView>
    /// Popover state that must not outlive one opening (the OrbStack confirmation).
    private let popoverUI = PopoverUIState()
    private var lastTracedSize: NSSize = .zero
    /// Set when the popover closed because of a mouse-down on the status item itself, so the
    /// click's action does not reopen it at once.
    private var closedByItemClick = false

    /// The animated Mac icon and the timers that drive it (only while something moves).
    private let icon: MiniIconAnimator
    /// Which Mac the icon draws (Settings > General > Icon).
    public let iconPreference: IconPreference
    private var lastIconDevice: MacKind?
    private var frameTimer: Timer?
    private var wakeTimer: Timer?
    private var appearanceObservation: NSKeyValueObservation?
    /// The app's appearance: the in-app icon has a light and a dark version.
    private var appAppearanceObservation: NSKeyValueObservation?
    private var reduceMotionObserver: NSObjectProtocol?
    private var lastIconFrame: MiniIconFrame?
    private var lastIconAppearance: NSAppearance.Name?
    /// `--icon-tour`: the icon and title follow a scripted tour instead of the app's state.
    private var tour: MiniIconTour?

    /// - Parameter trace: if given, every popover size change is reported (dry run diagnostics).
    /// - Parameter iconPreference: the Mac the icon draws; shared with the Settings window.
    public init(state: AppState, actions: any AppActions, permissions: any PermissionActions,
                iconPreference: IconPreference? = nil,
                quit: @escaping () -> Void, trace: ((String) -> Void)? = nil) {
        self.state = state
        self.actions = actions
        self.permissions = permissions
        self.trace = trace
        let iconPreference = iconPreference ?? IconPreference()
        self.iconPreference = iconPreference
        self.windows = AppWindows(state: state, actions: actions, permissions: permissions, iconPreference: iconPreference)
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.icon = MiniIconAnimator(now: { ProcessInfo.processInfo.systemUptime },
                                     reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)

        // Placeholder root; the real one needs `self` for its closures.
        self.hosting = NSHostingController(rootView: PopoverView(state: state, actions: actions))
        super.init()

        let windows = self.windows
        hosting.rootView = PopoverView(
            state: state, actions: actions,
            openSettings: { windows.show(.settings) },        // closes the popover first (beforeShow)
            openPermissions: { windows.showSettings(.permissions) },
            openLog: { windows.showLog($0) },
            quit: quit,
            ui: popoverUI)
        hosting.sizingOptions = .preferredContentSize
        windows.beforeShow = { [weak self] in self?.closePopover() }
        windows.trace = trace

        popover.contentViewController = hosting
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self

        // `.preferredContentSize` is what keeps the popover exactly as big as its content, growing
        // and shrinking, while open and across reopenings: NSPopover resizes itself to the
        // hosting controller's ideal size (verified on screen). The frame-change hook below only
        // reports the resulting size (dry-run diagnostics).
        if trace != nil {
            hosting.view.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: hosting.view,
                                                   queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.contentFrameChanged() }
            }
        }

        if let button = statusItem.button {
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.imagePosition = .imageLeading
            button.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            button.imageScaling = .scaleNone
            // The menu bar can be dark while the app is light: colour icons follow the button.
            appearanceObservation = button.observe(\.effectiveAppearance) { [weak self] _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.renderIcon() } }
            }
        }
        statusItem.behavior = []
        icon.trace = trace
        icon.onChange = { [weak self] in self?.iconChanged() }
        reduceMotionObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.icon.setReduceMotion(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
            }
        }
        updateStatusItem()
        observeIconDevice()
        if let app = NSApp {
            appAppearanceObservation = app.observe(\.effectiveAppearance) { [weak self] _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    guard let self else { return }
                    AppIconImages.apply(self.iconPreference.device)
                } }
            }
        }
    }

    // MARK: Status item

    /// Redraws the icon and swaps the in-app icon whenever the chosen Mac changes.
    private func observeIconDevice() {
        let device = withObservationTracking { iconPreference.device } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.observeIconDevice() } }
        }
        AppIconImages.apply(device)
        if device != lastIconDevice, lastIconDevice != nil { trace?("icon: \(device.rawValue)") }
        renderIcon()
    }

    /// Mirrors what `MenuBarLabel` shows: the Mac icon (animated) and the free-space text.
    private func updateStatusItem() {
        let content = withObservationTracking {
            MenuBarLabel.Content(state: state)
        } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.updateStatusItem() } }
        }
        guard tour == nil else { return }
        show(content)
    }

    private func show(_ content: MenuBarLabel.Content) {
        guard let button = statusItem.button else { return }
        if button.title != content.title { button.title = content.title }
        button.setAccessibilityLabel(content.accessibilityLabel)
        icon.update(content.icon)
        renderIcon()
    }

    /// Dry run (`--icon-tour`): plays the mockup's tour of every state, in a loop.
    public func startIconTour() {
        guard tour == nil else { return }
        let tour = MiniIconTour { [weak self] content in self?.show(content) }
        tour.trace = trace
        self.tour = tour
        tour.start()
    }

    private func iconChanged() {
        renderIcon()
        scheduleIconTimers()
    }

    private func renderIcon() {
        guard let button = statusItem.button else { return }
        let appearance = button.effectiveAppearance
        let frame = icon.frame
        let device = iconPreference.device
        guard frame != lastIconFrame || appearance.name != lastIconAppearance || device != lastIconDevice
                || button.image == nil else { return }
        lastIconFrame = frame
        lastIconAppearance = appearance.name
        lastIconDevice = device
        button.image = MiniIconRenderer.image(frame, device: device, appearance: appearance)
    }

    /// A ~30 fps timer only while something moves; otherwise at most one wake-up for the next change.
    private func scheduleIconTimers() {
        switch icon.schedule {
        case .frames:
            wakeTimer?.invalidate(); wakeTimer = nil
            guard frameTimer == nil else { return }
            let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.icon.tick() }
            }
            timer.tolerance = 0.005
            RunLoop.main.add(timer, forMode: .common)
            frameTimer = timer
        case .wake(let at):
            frameTimer?.invalidate(); frameTimer = nil
            wakeTimer?.invalidate()
            let delay = max(0.01, at - ProcessInfo.processInfo.systemUptime)
            let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.wakeTimer = nil
                    self.icon.tick()
                    self.scheduleIconTimers()      // woke a little early: the schedule may not have changed
                }
            }
            timer.tolerance = 0.02
            RunLoop.main.add(timer, forMode: .common)
            wakeTimer = timer
        case .none:
            frameTimer?.invalidate(); frameTimer = nil
            wakeTimer?.invalidate(); wakeTimer = nil
        }
    }

    @objc private func statusItemClicked(_ sender: Any?) {
        if closedByItemClick {
            closedByItemClick = false
            return
        }
        if popover.isShown { closePopover() } else { showPopover() }
    }

    // MARK: Popover

    public var isPopoverShown: Bool { popover.isShown }

    public func showPopover() {
        guard let button = statusItem.button, !popover.isShown else { return }
        actions.refreshEstimates()
        permissions.refreshPermissions()
        // LSUIElement app: activate so the popover window becomes key (buttons, Return, Esc, ⌘Q).
        NSApp.activate(ignoringOtherApps: true)
        // Start at the content's size so the first opening does not animate from NSPopover's default.
        let fitting = hosting.view.fittingSize
        if fitting.width > 0, fitting.height > 0 { popover.contentSize = fitting }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        button.highlight(true)
        trace?("popover: shown \(Self.describe(popover.contentSize))")
    }

    public func closePopover() {
        guard popover.isShown else { return }
        popover.performClose(nil)
    }

    private func contentFrameChanged() {
        let size = hosting.view.frame.size
        guard popover.isShown, size.width > 0, size.height > 0, size != lastTracedSize else { return }
        lastTracedSize = size
        trace?("popover: content size \(Self.describe(size)) (open, ideal \(Self.describe(hosting.view.fittingSize)))")
    }

    public func popoverWillClose(_ notification: Notification) {
        // A transient popover closes on the mouse-down; the status item's action follows on mouse-up.
        if let event = NSApp.currentEvent, event.type == .leftMouseDown,
           let itemWindow = statusItem.button?.window, event.window === itemWindow {
            closedByItemClick = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.closedByItemClick = false }
        }
    }

    public func popoverDidClose(_ notification: Notification) {
        popoverUI.popoverClosed()
        statusItem.button?.highlight(false)
        trace?("popover: closed")
    }

    public func popoverDidShow(_ notification: Notification) {
        statusItem.button?.highlight(true)
        if let frame = popover.contentViewController?.view.window?.frame {
            trace?("popover: window frame \(Self.describe(frame.size)) at x \(Int(frame.minX)) y \(Int(frame.minY))")
        }
    }

    static func describe(_ size: NSSize) -> String {
        "\(Int(size.width.rounded()))×\(Int(size.height.rounded()))"
    }
}

// MARK: - Windows

/// The Settings and Cleaning log windows: one NSWindow each, created on first use and reused.
///
/// The SwiftUI view inside is created when the window is shown and dropped when it closes, the
/// way a SwiftUI `Window` scene behaves, so the permissions pane's 2 s re-check stops on close.
/// Settings has a fixed size (`SettingsView.windowSize`); the log window is resizable and
/// remembers its frame. Permissions is a pane of Settings: `.permissions` opens Settings there.
@MainActor
public final class AppWindows: NSObject, NSWindowDelegate {
    public enum Kind: String, CaseIterable {
        case settings, permissions, log

        var title: String {
            switch self {
            case .settings, .permissions: "CleanMyMini Settings"
            case .log: Texts.logWindowTitle
            }
        }
    }

    private let state: AppState
    private let actions: any AppActions
    private let permissions: any PermissionActions
    private var windows: [Kind: NSWindow] = [:]
    /// Which Mac the icons show (Settings > General > Icon).
    public let iconPreference: IconPreference
    /// Selection state of the log window; reset every time it is opened.
    public let logModel = LogWindowModel()
    /// Tool versions and paths shown in Settings; the app fills it in.
    public let toolInfo = ToolInfo()
    /// Pane, search and highlight of the Settings window; kept while the window is closed.
    public let settingsNavigation = SettingsNavigation()
    static let logDefaultSize = NSSize(width: 760, height: 520)
    static let logMinSize = NSSize(width: 560, height: 360)
    static let logAutosaveName = "CleanMyMini.LogWindow"
    /// Called before a window is brought forward (the menu bar controller closes the popover).
    var beforeShow: (() -> Void)?
    var trace: ((String) -> Void)?

    init(state: AppState, actions: any AppActions, permissions: any PermissionActions, iconPreference: IconPreference) {
        self.state = state
        self.actions = actions
        self.permissions = permissions
        self.iconPreference = iconPreference
    }

    /// Opens the log window on `request` (nil cleaner: follow the current or last run).
    /// Opening it never touches the run.
    public func showLog(_ request: LogWindowRequest) {
        logModel.open(request, logs: state.logs)
        present(.log)
        trace?("window: log on \(request.cleaner?.rawValue ?? "current run")")
    }

    /// Brings the window to the front and makes it key, creating it the first time.
    /// `.log` opens the log window following the current run; `.permissions` opens Settings on that pane.
    public func show(_ kind: Kind) {
        switch kind {
        case .log: showLog(LogWindowRequest())
        case .permissions: showSettings(.permissions)
        case .settings: present(.settings)
        }
    }

    /// Opens Settings on `pane` (the current pane when nil), with the search cleared.
    public func showSettings(_ pane: SettingsPane? = nil) {
        if let pane { settingsNavigation.open(pane) }
        if !isVisible(.settings) { settingsNavigation.clearSearch() }
        present(.settings)
        trace?("window: settings on \(settingsNavigation.pane.rawValue)")
    }

    /// Opens Settings on the pane of `id` and highlights that row, as choosing a search result does.
    public func revealSetting(_ id: SettingID) {
        present(.settings)
        settingsNavigation.reveal(id) { [state] in SettingsVisibility.isVisible($0, state: state) }
    }

    /// The Settings window, when it exists (dry-run diagnostics).
    public var settingsWindow: NSWindow? { windows[.settings] }

    private func present(_ kind: Kind) {
        beforeShow?()
        let reused = windows[kind] != nil
        let window = windows[kind] ?? makeWindow(kind)
        windows[kind] = window
        if window.contentViewController == nil {
            let frame = window.frame
            window.contentViewController = makeContent(kind)
            if kind == .log {
                window.setFrame(frame, display: false)       // keep the user's size
            } else {
                window.setFrameTopLeftPoint(NSPoint(x: frame.minX, y: frame.maxY))
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        trace?("window: \(kind.rawValue) \(reused ? "reused" : "created") \(MenuBarController.describe(window.frame.size)) key \(window.isKeyWindow)")
    }

    public func isVisible(_ kind: Kind) -> Bool { windows[kind]?.isVisible ?? false }

    private func makeWindow(_ kind: Kind) -> NSWindow {
        if kind == .log { return makeLogWindow() }
        if kind == .settings { return makeSettingsWindow() }
        let window = NSWindow(contentViewController: makeContent(kind))
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.title = kind.title
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier(kind.rawValue)
        window.delegate = self
        // The hosting view sizes the window on its first layout; do it now so centring uses the real size.
        if let size = window.contentViewController?.view.fittingSize, size.width > 0, size.height > 0 {
            window.setContentSize(size)
        }
        window.center()
        return window
    }

    /// System Settings style: the sidebar runs under the title bar, the pane title sits level with
    /// the traffic lights over the detail column. Fixed size; every pane fits without scrolling.
    private func makeSettingsWindow() -> NSWindow {
        let window = Self.makeSettingsWindow(content: makeContent(.settings))
        window.delegate = self
        return window
    }

    /// The Settings window around `content` (also used by the layout tests and snapshots).
    public static func makeSettingsWindow(content: NSViewController) -> NSWindow {
        let size = SettingsView.windowSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                              backing: .buffered, defer: true)
        window.title = Kind.settings.title
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier(Kind.settings.rawValue)
        // An empty unified toolbar only makes the title bar as tall as System Settings'; it is
        // transparent, so the sidebar runs under the traffic lights and the view draws the pane title.
        window.toolbar = NSToolbar(identifier: "CleanMyMini.Settings")
        window.toolbarStyle = .unified
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.contentViewController = content
        window.setContentSize(size)
        window.center()
        return window
    }

    /// Hosting controller for the Settings view (fixed size, set by the window).
    public static func settingsHostingController<V: View>(_ view: V) -> NSHostingController<V> {
        let controller = NSHostingController(rootView: view)
        controller.sizingOptions = []
        return controller
    }

    private func makeLogWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.logDefaultSize),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: true)
        window.contentViewController = makeContent(.log)
        window.title = Kind.log.title
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier(Kind.log.rawValue)
        window.delegate = self
        window.contentMinSize = Self.logMinSize
        window.setContentSize(Self.logDefaultSize)
        window.center()
        // Restores the saved frame when there is one, and saves every change from now on.
        window.setFrameAutosaveName(Self.logAutosaveName)
        return window
    }

    private func makeContent(_ kind: Kind) -> NSViewController {
        switch kind {
        case .settings, .permissions:
            let open = OpenAppWindowAction { [weak self] kind in self?.show(kind) }
            return Self.settingsHostingController(
                SettingsView(state: state, actions: actions, permissions: permissions,
                             toolInfo: toolInfo, navigation: settingsNavigation, iconPreference: iconPreference)
                    .environment(\.openAppWindow, open))
        case .log:
            let controller = NSHostingController(rootView: LogWindowView(state: state, model: logModel))
            controller.sizingOptions = []        // the user sizes this window
            return controller
        }
    }

    public func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === windows[.settings] { settingsNavigation.clearSearch() }
        // Drop the SwiftUI content (stops its tasks); the window itself is kept for reuse.
        DispatchQueue.main.async { window.contentViewController = nil }
    }
}

/// Opens one of the app's windows from inside a SwiftUI view hosted by AppKit
/// (where `openWindow` has no scene to open).
public struct OpenAppWindowAction {
    let handler: @MainActor (AppWindows.Kind) -> Void
    public init(_ handler: @escaping @MainActor (AppWindows.Kind) -> Void) { self.handler = handler }
    @MainActor public func callAsFunction(_ kind: AppWindows.Kind) { handler(kind) }
}

private struct OpenAppWindowKey: EnvironmentKey {
    static let defaultValue = OpenAppWindowAction { _ in }
}

extension EnvironmentValues {
    public var openAppWindow: OpenAppWindowAction {
        get { self[OpenAppWindowKey.self] }
        set { self[OpenAppWindowKey.self] = newValue }
    }
}
