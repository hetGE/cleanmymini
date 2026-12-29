import SwiftUI
import AppKit
import Observation
import CleanCore

/// The menu bar item and its popover, in AppKit, and the app's presence (menu bar, Dock).
///
/// SwiftUI's `MenuBarExtra(.window)` draws a plain panel with no arrow, a gap under the menu bar,
/// and does not shrink when its content gets shorter. This uses the standard pieces instead:
/// an `NSStatusItem` and an `NSPopover` shown from its button (arrow on the top edge pointing at
/// the item). The popover's size follows the SwiftUI content both ways through the hosting
/// controller's `preferredContentSize`.
///
/// Settings › General › Show app in decides whether the status item exists and whether the app
/// has a Dock icon (regular activation policy). Without the status item, the popover's content
/// is shown in the main window instead (`AppWindows.Kind.main`).
///
/// The Settings and Permissions windows are owned by `AppWindows` (plain NSWindows with
/// hosting controllers), so the popover can open them without a SwiftUI scene environment.
@MainActor
public final class MenuBarController: NSObject, NSPopoverDelegate {
    private let state: AppState
    private let actions: any AppActions
    private let permissions: any PermissionActions
    private let trace: ((String) -> Void)?
    /// Window and Dock icon events ("window:", "visibility:"): also in a real run (1.1.2), one line each.
    private let windowTrace: ((String) -> Void)?

    public let windows: AppWindows
    /// nil while Settings › General › Show app in is "Dock only".
    private var statusItem: NSStatusItem?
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
    /// Icon, app icon style and visibility (Settings > General); shared with the Settings window.
    public let preferences: UIPreferences
    /// What the status item shows; kept so a re-created status item starts with it.
    private var currentContent: MenuBarLabel.Content?
    private var lastIconDevice: MacKind?
    private var lastAppIcon: String??
    private var appliedVisibility: AppVisibility?
    private var frameTimer: Timer?
    private var wakeTimer: Timer?
    private var appearanceObservation: NSKeyValueObservation?
    /// The app's appearance: the app icon has a light and a dark version.
    private var appAppearanceObservation: NSKeyValueObservation?
    private var reduceMotionObserver: NSObjectProtocol?
    private var lastIconFrame: MiniIconFrame?
    private var lastIconAppearance: NSAppearance.Name?
    /// `--icon-tour`: the icon and title follow a scripted tour instead of the app's state.
    private var tour: MiniIconTour?
    /// The small update marker at the icon's corner (1.1.1), and the one drawn last.
    private var updateMarker = false
    private var lastIconMarker = false

    /// - Parameter trace: if given, every popover size change is reported (dry run diagnostics).
    /// - Parameter windowTrace: window and Dock icon events (the system log in a real run); `trace` when nil.
    /// - Parameter preferences: the UI preferences; shared with the Settings window.
    public init(state: AppState, actions: any AppActions, permissions: any PermissionActions,
                preferences: UIPreferences? = nil, updates: (any UpdateActions)? = nil,
                quit: @escaping () -> Void, trace: ((String) -> Void)? = nil,
                windowTrace: ((String) -> Void)? = nil) {
        self.state = state
        self.actions = actions
        self.permissions = permissions
        self.trace = trace
        self.windowTrace = windowTrace ?? trace
        let preferences = preferences ?? UIPreferences()
        self.preferences = preferences
        self.windows = AppWindows(state: state, actions: actions, permissions: permissions,
                                  preferences: preferences, quit: quit)
        self.windows.updates = updates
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
            openSettingsPane: { windows.showSettings($0) },
            openLog: { windows.showLog($0) },
            quit: quit,
            ui: popoverUI,
            updates: updates)
        hosting.sizingOptions = .preferredContentSize
        windows.beforeShow = { [weak self] in self?.closePopover() }
        windows.showPanel = { [weak self] in self?.showMainInterfaceFromWindow() }
        windows.dockWindowsChanged = { [weak self] open in self?.dockWindowsChanged(open) }
        windows.trace = self.windowTrace
        windows.observePreviews()

        popover.contentViewController = hosting
        popover.behavior = .transient
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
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

        icon.trace = trace
        icon.onChange = { [weak self] in self?.iconChanged() }
        reduceMotionObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.icon.setReduceMotion(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
                self?.popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            }
        }
        observeVisibility()
        observeUpdateMarker()
        updateStatusItem()
        observeIconPreferences()
        if let app = NSApp {
            appAppearanceObservation = app.observe(\.effectiveAppearance) { [weak self] _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.applyAppIcon() } }
            }
        }
    }

    // MARK: Visibility (menu bar, Dock)

    /// Applies Settings › General › Show app in now and whenever it changes.
    private func observeVisibility() {
        let visibility = withObservationTracking { preferences.visibility } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.observeVisibility() } }
        }
        applyVisibility(visibility)
    }

    private func applyVisibility(_ visibility: AppVisibility) {
        guard visibility != appliedVisibility else { return }
        let initial = appliedVisibility == nil
        appliedVisibility = visibility
        let presentation = visibility.presentation
        guard let app = NSApp else { return }

        // The window the user is working in (Settings, when the change comes from its picker).
        let front = app.keyWindow ?? app.orderedWindows.first { $0.isVisible && !($0 is NSPanel) }
        let policy = DockDecision.activationPolicy(visibility, openWindows: openDockWindows)
        let policyChanges = app.activationPolicy() != policy
        if presentation.showsStatusItem { installStatusItem() } else { removeStatusItem() }
        if policyChanges {
            app.setActivationPolicy(policy)
        }
        // The Dock tile shows `applicationIconImage`; set it again once the app is regular.
        lastAppIcon = nil
        applyAppIcon()
        windowTrace?("visibility: \(visibility.rawValue) (dock \(presentation.showsDockIcon), status item \(presentation.showsStatusItem))")

        guard !initial, policyChanges, let front else { return }
        // Becoming an accessory app deactivates it and sends its windows behind other apps';
        // becoming regular does not activate it. Bring the window that was in front back, key.
        DispatchQueue.main.async { [weak self] in self?.refront(front) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.refront(front) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.refront(front) }
    }

    /// The welcome, Settings and Cleaning log windows that are open (`DockDecision`).
    private var openDockWindows: Set<String> = []

    /// A window that brings the Dock icon opened or closed: show or hide the Dock icon. Hiding it
    /// never re-fronts anything (the app may lose focus, as any app does when its last window closes).
    func dockWindowsChanged(_ open: Set<String>) {
        openDockWindows = open
        guard let app = NSApp, let visibility = appliedVisibility else { return }
        let policy = DockDecision.activationPolicy(visibility, openWindows: open)
        guard app.activationPolicy() != policy else { return }
        // Becoming an accessory app deactivates it and sends its windows behind other apps'. A
        // window of the app that is still showing (What's New, the main window) was in front a
        // moment ago: it comes back, as it would in an app that keeps its Dock icon (1.1.2).
        let wasActive = app.isActive
        let keep = policy == .accessory && !popover.isShown ? windows.frontWindow : nil
        app.setActivationPolicy(policy)
        if policy == .regular {
            lastAppIcon = nil
            applyAppIcon()
        }
        windowTrace?("visibility: dock \(policy == .regular) (open windows: \(open.sorted().joined(separator: ",")))\(keep.map { " keeps \($0.identifier?.rawValue ?? "window") in front" } ?? "")")
        guard DockDecision.refrontsAfterDroppingDock(wasActive: wasActive, windowStillShowing: keep != nil), let keep else { return }
        DispatchQueue.main.async { [weak self] in self?.refront(keep) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.refront(keep) }
    }

    private func refront(_ window: NSWindow) {
        guard window.isVisible, !(window.isKeyWindow && NSApp.isActive) else { return }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        windowTrace?("visibility: re-fronted \(window.identifier?.rawValue ?? "window") key \(window.isKeyWindow) active \(NSApp.isActive)")
    }

    /// Whether the menu bar item exists right now.
    public var hasStatusItem: Bool { statusItem != nil }

    private func installStatusItem() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item
        if let button = item.button {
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
        item.behavior = []
        lastIconFrame = nil
        applyContent()
        scheduleIconTimers()
    }

    /// Removes the menu bar item (never only hides it: `isVisible` would be saved in the app's
    /// defaults) and stops the icon's timers.
    private func removeStatusItem() {
        guard let item = statusItem else { return }
        closePopover()
        appearanceObservation = nil
        statusItem = nil
        NSStatusBar.system.removeStatusItem(item)
        scheduleIconTimers()
    }

    /// The popover from the status item; in "Dock only", the main window.
    public func showMainInterface() {
        if statusItem != nil { showPopover() } else { windows.show(.main) }
    }

    /// The Dock icon was clicked (or the app opened again while running).
    public func handleReopen() {
        trace?("reopen: \(statusItem != nil ? "popover" : "main window")")
        if statusItem != nil {
            if !popover.isShown { showPopover() }
        } else {
            windows.show(.main)
        }
    }

    // MARK: Dock menu

    /// The Dock icon's menu: free space, Clean Now, Settings… (the Dock adds its own items).
    public func dockMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for entry in DockMenuModel.items(phase: state.phase, disk: state.disk, previewing: state.previewInProgress) {
            let item: NSMenuItem
            switch entry {
            case .freeSpace(let text):
                item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
                item.isEnabled = false
            case .cleanNow(let enabled):
                item = NSMenuItem(title: DockMenuModel.cleanNowTitle, action: #selector(dockCleanNow(_:)), keyEquivalent: "")
                item.target = self
                item.isEnabled = enabled
            case .settings:
                item = NSMenuItem(title: DockMenuModel.settingsTitle, action: #selector(dockSettings(_:)), keyEquivalent: "")
                item.target = self
                item.isEnabled = true
            case .separator:
                item = .separator()
            }
            menu.addItem(item)
        }
        return menu
    }

    /// Same call as the popover's "Clean all now" button (asks first when something is busy).
    @objc private func dockCleanNow(_ sender: Any?) {
        guard DockMenuModel.canCleanNow(state.phase) else { return }
        trace?("dock menu: clean now")
        actions.cleanAllNow()
    }

    @objc private func dockSettings(_ sender: Any?) { windows.showSettings() }

    // MARK: Status item

    /// Redraws the menu bar icon and swaps the app icon whenever the chosen Mac or style changes.
    private func observeIconPreferences() {
        let device = withObservationTracking { () -> MacKind in
            _ = preferences.iconStyle
            return preferences.device
        } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.observeIconPreferences() } }
        }
        applyAppIcon()
        if device != lastIconDevice, lastIconDevice != nil { trace?("icon: \(device.rawValue)") }
        renderIcon()
    }

    /// Sets the application icon (Dock tile, About, alerts) for the chosen Mac, style and appearance.
    private func applyAppIcon() {
        let applied = AppIconImages.apply(preferences)
        if lastAppIcon != .some(applied) {
            lastAppIcon = .some(applied)
            trace?("app icon: \(applied ?? "bundle icon") (style \(preferences.iconStyle.rawValue))")
        }
    }

    /// Gives the cleaner rows the room the screen leaves (0.9): measures the panel, takes away the
    /// rows' box, and lets the rows scroll when the rest would not fit. Followed while the panel is
    /// open, since a question or a clean changes its height.
    private func fitPanelToScreen() {
        let count = Texts.visibleCleaners(state.unavailable).count
        let ui = popoverUI
        _ = withObservationTracking { () -> Int in
            _ = state.phase; _ = state.unavailable; _ = state.trend.count; _ = state.lastError
            return 0
        } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let self, self.popover.isShown else { return }
                self.fitPanelToScreen()
            } }
        }
        guard ui.maxHeight.isFinite, count > PopoverView.compactAbove else {
            if ui.rowsRoom != nil { ui.rowsRoom = nil }
            return
        }
        let total = hosting.view.fittingSize.height
        let others = total - PopoverView.rowsBoxHeight(rows: count, room: ui.rowsRoom)
        let room = ui.maxHeight - others
        let natural = CGFloat(count) * (CleanerRow<EmptyView>.compactHeight + 1)
        let wanted: CGFloat? = natural > room ? room.rounded(.down) : nil
        if wanted != ui.rowsRoom {
            ui.rowsRoom = wanted
            trace?("popover: rows room \(wanted.map { "\(Int($0)) pt" } ?? "unlimited") (screen allows \(Int(ui.maxHeight)) pt)")
        }
    }

    /// The update marker follows `UpdateStatus.showsMenuBarMarker`, apart from the animated icon's
    /// inputs, so the tour and the animator are untouched.
    private func observeUpdateMarker() {
        let marker = withObservationTracking {
            state.update.showsMenuBarMarker(now: state.now())
        } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.observeUpdateMarker() } }
        }
        guard marker != updateMarker else { return }
        updateMarker = marker
        trace?("icon: update marker \(marker ? "shown" : "hidden")")
        applyContent()
    }

    /// Whether the menu bar icon shows the update marker (dry-run diagnostics).
    public var showsUpdateMarker: Bool { updateMarker }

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
        announceChange(from: currentContent, to: content)
        currentContent = content
        icon.update(content.icon)
        applyContent()
    }

    /// VoiceOver hears a clean start and end and a question appear, wherever focus is (0.9).
    private func announceChange(from old: MenuBarLabel.Content?, to new: MenuBarLabel.Content) {
        guard let old else { return }
        var text: String?
        if !old.icon.cleaning && new.icon.cleaning {
            text = "CleanMyMini is cleaning"
        } else if old.icon.cleaning && !new.icon.cleaning {
            if let last = state.history.first {
                text = "Clean finished, freed \(Format.bytes(Texts.freedBytes(last))). \(new.title) free"
            } else {
                text = "Clean finished. \(new.title) free"
            }
        } else if !old.asking && new.asking, case .asking(let report) = state.phase {
            text = Texts.bannerTitle(report, scheduled: state.askingFor == .scheduled) + ". CleanMyMini is waiting for your answer"
        }
        guard let text else { return }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// Puts the current content on the status item's button, if there is one.
    private func applyContent() {
        guard let button = statusItem?.button, let content = currentContent else { return }
        if button.title != content.title { button.title = content.title }
        button.setAccessibilityLabel(MenuBarLabel.accessibilityLabel(content, updateMarker: updateMarker))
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
        guard let button = statusItem?.button else { return }
        let appearance = button.effectiveAppearance
        let frame = icon.frame
        let device = preferences.device
        let marker = updateMarker
        guard frame != lastIconFrame || appearance.name != lastIconAppearance || device != lastIconDevice
                || marker != lastIconMarker || button.image == nil else { return }
        lastIconFrame = frame
        lastIconAppearance = appearance.name
        lastIconDevice = device
        lastIconMarker = marker
        button.image = MiniIconRenderer.image(frame, device: device, appearance: appearance, updateMarker: marker)
    }

    /// A ~30 fps timer only while something moves; otherwise at most one wake-up for the next
    /// change. No timers at all without a status item.
    private func scheduleIconTimers() {
        switch statusItem == nil ? .none : icon.schedule {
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

    /// Dry-run diagnostics: whether the icon's timers run.
    public var iconTimersRunning: Bool { frameTimer != nil || wakeTimer != nil }

    @objc private func statusItemClicked(_ sender: Any?) {
        if closedByItemClick {
            closedByItemClick = false
            return
        }
        if popover.isShown { closePopover() } else { showPopover() }
    }

    // MARK: Popover

    public var isPopoverShown: Bool { popover.isShown }

    /// Forces the popover's appearance (dry-run `--appearance`): NSPopover otherwise follows the
    /// menu bar's appearance, not `NSApp.appearance`.
    public func setPopoverAppearance(_ appearance: NSAppearance?) { popover.appearance = appearance }

    /// Shows the popover from the status item; in "Dock only" (no status item), the main window.
    public func showPopover() {
        guard let button = statusItem?.button else {
            windows.show(.main)
            return
        }
        guard !popover.isShown else { return }
        windows.stopChecking()
        actions.refreshEstimates()
        permissions.refreshPermissions()
        // LSUIElement app: activate so the popover window becomes key (buttons, Return, Esc, ⌘Q).
        NSApp.activate(ignoringOtherApps: true)
        // The panel never gets taller than the screen under the menu bar (0.9).
        if let screen = button.window?.screen ?? NSScreen.main { popoverUI.maxHeight = screen.visibleFrame.height - 24 }
        fitPanelToScreen()
        // Start at the content's size so the first opening does not animate from NSPopover's default.
        let fitting = hosting.view.fittingSize
        if fitting.width > 0, fitting.height > 0 { popover.contentSize = fitting }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        button.highlight(true)
        trace?("popover: shown \(Self.describe(popover.contentSize))")
    }

    /// The log window's "Show panel" (a clean started from the preview is asking): the popover,
    /// shown after the window gives way, or the main window without a status item.
    private func showMainInterfaceFromWindow() {
        DispatchQueue.main.async { [weak self] in self?.showPopover() }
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
           let itemWindow = statusItem?.button?.window, event.window === itemWindow {
            closedByItemClick = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.closedByItemClick = false }
        }
    }

    public func popoverDidClose(_ notification: Notification) {
        popoverUI.popoverClosed()
        statusItem?.button?.highlight(false)
        trace?("popover: closed")
    }

    public func popoverDidShow(_ notification: Notification) {
        statusItem?.button?.highlight(true)
        if let frame = popover.contentViewController?.view.window?.frame {
            trace?("popover: window frame \(Self.describe(frame.size)) at x \(Int(frame.minX)) y \(Int(frame.minY))")
        }
    }

    static func describe(_ size: NSSize) -> String {
        "\(Int(size.width.rounded()))×\(Int(size.height.rounded()))"
    }

    // MARK: Dry-run self-check (`--window-cycle-check`)

    /// The popover's buttons that open a window.
    public enum PopoverButton {
        case settings
        /// The "Review…" banner's button (Settings › Cleaners).
        case review
        /// A cleaner row's log button, or the log box's expand button (nil cleaner).
        case log(CleanerID?)
    }

    /// Clicks the menu bar item the way a click does (its button's action).
    public func clickStatusItem() { statusItem?.button?.performClick(nil) }

    /// Calls what the popover's button calls. False when the popover is not shown (no button to press).
    @discardableResult
    public func pressPopoverButton(_ button: PopoverButton) -> Bool {
        guard popover.isShown else { return false }
        let view = hosting.rootView
        switch button {
        case .settings: view.openSettings()
        case .review: view.openSettingsPane(.cleaners)
        case .log(let cleaner): view.openLog(LogWindowRequest(cleaner: cleaner))
        }
        return true
    }
}

// MARK: - Dock menu

/// What the Dock icon's menu lists, from the app's state. Pure; tested.
public enum DockMenuModel {
    public enum Item: Equatable, Sendable {
        /// "182.4 GB free" (disabled).
        case freeSpace(String)
        case cleanNow(enabled: Bool)
        case settings
        case separator
    }

    public static let cleanNowTitle = "Clean Now"
    public static let settingsTitle = "Settings…"

    /// Clean Now is offered when the popover would show its "Clean all now" button: not while a
    /// clean runs, nor while the app is asking about busy tools.
    public static func canCleanNow(_ phase: Phase) -> Bool {
        PopoverMode.of(phase) == .monitoring
    }

    /// - Parameter previewing: a Preview is listing; Clean Now waits for it.
    public static func items(phase: Phase, disk: DiskReading?, previewing: Bool = false) -> [Item] {
        [.freeSpace(disk.map { "\(Format.bytes($0.freeBytes)) free" } ?? "Reading disk…"),
         .cleanNow(enabled: canCleanNow(phase) && !previewing),
         .separator,
         .settings]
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
        /// The popover's content in a window, for "Dock only" (no status item to anchor a popover).
        case main
        case settings, permissions, log
        /// The first-run welcome (also from Settings › General).
        case welcome
        /// "What's new" after an update (0.8; also from Settings › Updates).
        case whatsNew
        /// "Update available" (1.1.1): opens by itself while an offer stands; also from the
        /// panel, Settings › Updates and the notification.
        case update

        var title: String {
            switch self {
            case .main: Texts.appName
            case .settings, .permissions: "CleanMyMini Settings"
            case .log: Texts.logWindowTitle
            case .welcome: Texts.welcomeWindowTitle
            case .whatsNew: "What’s New"
            case .update: "Update Available"
            }
        }
    }

    private let state: AppState
    private let actions: any AppActions
    private let permissions: any PermissionActions
    private var windows: [Kind: NSWindow] = [:]
    /// Icon, app icon style and visibility (Settings > General).
    public let preferences: UIPreferences
    /// The popover's power button (quits, unless a clean is running).
    private let quit: () -> Void
    /// The main window's per-opening state (the OrbStack confirmation).
    private let mainUI = PopoverUIState()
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
    /// Shows the popover (or the main window); the preview's footer uses it while the app asks.
    var showPanel: (() -> Void)?
    private var lastPreviewID: UUID?
    /// The step the next opening of the welcome starts on.
    private var welcomeModel = WelcomeModel()
    /// Called when the welcome window closes (Done, Skip or its close button).
    public var onWelcomeClosed: (() -> Void)?
    /// The welcome, Settings, Cleaning log and update windows that are open (1.1: they bring the Dock icon).
    private var openDockWindows: Set<Kind> = []
    var dockWindowsChanged: ((Set<String>) -> Void)?

    private func dockWindowOpened(_ kind: Kind) {
        guard DockDecision.windowKinds.contains(kind.rawValue), !openDockWindows.contains(kind) else { return }
        openDockWindows.insert(kind)
        dockWindowsChanged?(Set(openDockWindows.map(\.rawValue)))
    }
    /// The app's updater, handed to the panels and Settings (0.8).
    public var updates: (any UpdateActions)?

    /// Every new Preview opens the log window on it, wherever it was started (popover, Dock
    /// menu, Settings, or a first clean that shows the preview first).
    func observePreviews() {
        let id = withObservationTracking { state.preview?.id } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.observePreviews() } }
        }
        guard let id, id != lastPreviewID else { return }
        let first = lastPreviewID == nil && state.preview?.isRunning == false
        lastPreviewID = id
        if first { return }               // a finished preview from before the observation started
        if state.preview?.remote == true {
            // Asked for by the command line or a shortcut: the answer goes there, no window opens.
            trace?("window: none for a remote preview")
            return
        }
        if isVisible(.welcome) {
            // The welcome shows the preview itself; its "Show details" opens the log.
            trace?("window: preview shown in the welcome")
            return
        }
        showLog(LogWindowRequest(preview: true))
    }
    var trace: ((String) -> Void)?
    /// Whether the log window remembers its frame (in the standard defaults). Off in a dry run, which
    /// must not write to the real app's preferences (0.9).
    public var autosavesFrames = true

    init(state: AppState, actions: any AppActions, permissions: any PermissionActions,
         preferences: UIPreferences, quit: @escaping () -> Void = {}) {
        self.state = state
        self.actions = actions
        self.permissions = permissions
        self.preferences = preferences
        self.quit = quit
    }

    /// Opens the log window on `request` (nil cleaner: follow the current or last run).
    /// Opening it never touches the run.
    public func showLog(_ request: LogWindowRequest) {
        logModel.open(request, logs: state.logs)
        present(.log, detail: " on \(request.preview ? "preview" : request.cleaner?.rawValue ?? "current run")")
    }

    /// Brings the window to the front and makes it key, creating it the first time.
    /// `.log` opens the log window following the current run; `.permissions` opens Settings on that pane.
    public func show(_ kind: Kind) {
        switch kind {
        case .welcome: showWelcome()
        case .whatsNew: present(.whatsNew)
        case .update: showUpdate(byItself: false)
        case .log: showLog(LogWindowRequest())
        case .permissions: showSettings(.permissions)
        case .settings: present(.settings)
        case .main:
            actions.refreshEstimates()
            permissions.refreshPermissions()
            present(.main)
        }
    }

    /// Opens the welcome on `step`, in front, even without a Dock icon (menu bar only).
    public func showWelcome(step: WelcomeStep = .welcome) {
        if !isVisible(.welcome) {
            welcomeModel = WelcomeModel(step: step)
            windows[.welcome]?.contentViewController = nil      // new content for the new model
        } else {
            welcomeModel.step = step
        }
        permissions.refreshPermissions()
        present(.welcome)
    }

    /// Opens the "Update available" window. `byItself`: not asked for (an offer was found, or a
    /// launch while one stands): the app comes forward only if macOS lets it (cooperative
    /// activation), so typing in another app keeps its focus; the window still shows on top.
    public func showUpdate(byItself: Bool = false) {
        present(.update, byItself: byItself)
    }

    /// Called when the update window closes (any way).
    public var onUpdateWindowClosed: (() -> Void)?

    /// Dry run (`--welcome-walk`): the welcome's Continue, and its Done.
    public func advanceWelcome() { welcomeModel.next() }
    public func closeWelcome() { windows[.welcome]?.performClose(nil) }

    /// The welcome's step right now (dry-run diagnostics); nil when it is closed.
    public var welcomeStep: WelcomeStep? { isVisible(.welcome) ? welcomeModel.step : nil }

    /// Opens Settings on `pane` (the current pane when nil), with the search cleared.
    public func showSettings(_ pane: SettingsPane? = nil) {
        if let pane { settingsNavigation.open(pane) }
        if !isVisible(.settings) { settingsNavigation.clearSearch() }
        present(.settings, detail: " on \(settingsNavigation.pane.rawValue)")
    }

    /// Opens Settings › Cleaners with the read-only script viewer of `cleaner`, as its Script… button does.
    /// Opens Settings › General with the command line tool's Install sheet.
    public func showCommandLineToolInstall() {
        settingsNavigation.open(.general)
        settingsNavigation.commandLineToolRequest = true
        showSettings(.general)
    }

    public func showScript(_ cleaner: CleanerID) {
        let pane = SettingsCatalog.pane(of: cleaner)
        settingsNavigation.open(pane)
        settingsNavigation.scriptRequest = cleaner
        showSettings(pane)
    }

    /// Opens Settings › Your Cleaners with the editor of a custom cleaner (`new`: a new one).
    /// `minimums` opens Settings › Cleaner Options with its minimums sheet; `import:<file>` the review
    /// of a recipe file.
    public func showCustomEditor(_ id: String) {
        let pane: SettingsPane = id == "minimums" ? .options : .custom
        settingsNavigation.open(pane)
        settingsNavigation.customEditRequest = id
        showSettings(pane)
    }

    /// Opens Settings on the pane of `id` and highlights that row, as choosing a search result does.
    public func revealSetting(_ id: SettingID) {
        present(.settings)
        settingsNavigation.reveal(id) { [state] in SettingsVisibility.isVisible($0, state: state) }
    }

    /// The Settings window, when it exists (dry-run diagnostics).
    public var settingsWindow: NSWindow? { windows[.settings] }

    /// The window of `kind`, when it exists (dry-run diagnostics).
    public func window(_ kind: Kind) -> NSWindow? { windows[kind] }

    /// Brings `kind` forward, creating it the first time, and makes sure it lands (1.1.2): visible on
    /// this Space, in front of other apps' windows, and, when asked for, key in the active app.
    /// Shortly afterwards it looks again (`WindowPresence.verifyDelays`) and brings the window forward
    /// once more only while it is not where it should be.
    /// - Parameter detail: added to the one trace line of this opening ("on cleaners").
    private func present(_ kind: Kind, byItself: Bool = false, detail: String = "") {
        beforeShow?()
        let reused = windows[kind] != nil
        let window = windows[kind] ?? makeWindow(kind)
        if !reused { window.collectionBehavior.formUnion(Self.spaceBehavior(kind)) }
        windows[kind] = window
        // The newest request wins: an earlier window still being checked stops being pulled forward.
        presentation += 1
        verifying = [kind: presentation]
        if kind == .main, window.isVisible {
            // Already showing: just bring it forward (keeps the OrbStack confirmation).
            bringForward(window, focus: .take)
            trace?("window: main reused \(MenuBarController.describe(window.frame.size)) key \(window.isKeyWindow) active \(NSApp.isActive)")
            verify(kind, window, focus: .take, token: presentation, step: 0)
            return
        }
        // Before activating, so the app is already in the Dock when the window comes forward.
        dockWindowOpened(kind)
        if window.contentViewController == nil {
            let frame = window.frame
            window.contentViewController = makeContent(kind)
            // Setting new content sizes the window to the content's view, which a hosting controller
            // without sizing options reports as zero: the window would come back 0 pt wide, on screen
            // but invisible (1.1.2: a reopened Settings window did that). Give it its size back.
            restoreSize(kind, window, previous: frame)
        }
        let otherKey = NSApp.keyWindow.map { $0 !== window && $0.isVisible } ?? false
        let focus = WindowPresence.focus(byItself: byItself, appActive: NSApp.isActive, anotherOwnWindowIsKey: otherKey)
        bringForward(window, focus: focus)
        trace?("window: \(kind.rawValue) \(reused ? "reused" : "created")\(byItself ? " by itself" : "")\(detail) \(MenuBarController.describe(window.frame.size)) key \(window.isKeyWindow) active \(NSApp.isActive) policy \(NSApp.activationPolicy() == .regular ? "regular" : "accessory")")
        verify(kind, window, focus: focus, token: presentation, step: 0)
    }

    /// Where a window shows when it is asked for while the user is on another Space (1.1.2): it
    /// comes to the Space the user is on, also over an app in full screen, instead of staying (or
    /// sending the user back) where it was last. The resizable log window keeps its own full screen.
    public static func spaceBehavior(_ kind: Kind) -> NSWindow.CollectionBehavior {
        kind == .log ? [.moveToActiveSpace] : [.moveToActiveSpace, .fullScreenAuxiliary]
    }

    /// The content size a window of `kind` is made with (nil: the main window follows its content).
    static func defaultContentSize(_ kind: Kind) -> NSSize? {
        switch kind {
        case .settings, .permissions: SettingsView.windowSize
        case .log: logDefaultSize
        case .welcome: WelcomeView.windowSize
        case .whatsNew: WhatsNewView.windowSize
        case .update: UpdateWindowView.windowSize
        case .main: nil
        }
    }

    /// Puts `window` back at `previous` (the user's size and place) after its content was replaced,
    /// or, when that frame is no use, at the size it is made with, keeping its top-left corner.
    private func restoreSize(_ kind: Kind, _ window: NSWindow, previous: NSRect) {
        if kind == .main {
            if let size = window.contentViewController?.view.fittingSize, size.width > 0, size.height > 0 {
                window.setContentSize(size)
            }
            window.setFrameTopLeftPoint(NSPoint(x: previous.minX, y: previous.maxY))
        } else if !WindowPresence.isCollapsed(previous.size) {
            window.setFrame(previous, display: false)
        } else if let size = Self.defaultContentSize(kind) {
            window.setContentSize(size)
            window.center()
        }
    }

    /// The popover opened (a new click): no window being checked is pulled forward over it.
    func stopChecking() { verifying = [:] }

    /// Counts `present` calls; `verifying` holds the one whose window is still being checked.
    private var presentation = 0
    private var verifying: [Kind: Int] = [:]

    /// Out of the Dock, onto this Space, in front of every app's windows; key when `focus` allows.
    private func bringForward(_ window: NSWindow, focus: WindowPresence.Focus) {
        if window.isMiniaturized { window.deminiaturize(nil) }
        switch focus {
        case .keep:
            // Someone is working in another of the app's windows: show it, keep their focus.
            window.orderFrontRegardless()
        case .ifAllowed:
            // macOS decides whether the app may become active (it does not take focus from an
            // app being typed in); the window comes to the top either way.
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
        case .take:
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            // On top even if macOS has not (yet) let the app become active: an inactive app's
            // `makeKeyAndOrderFront` leaves the window behind the active app's windows.
            window.orderFrontRegardless()
        }
    }

    /// Looks whether `window` landed, `WindowPresence.verifyDelays[step]` s after it was presented,
    /// and brings it forward again if not. Stops when the window is in place, was closed or
    /// minimised, or another window was asked for since.
    private func verify(_ kind: Kind, _ window: NSWindow, focus: WindowPresence.Focus, token: Int, step: Int) {
        let delays = WindowPresence.verifyDelays
        let last = step >= delays.count
        let wait = last ? WindowPresence.finalLook - (delays.last ?? 0) : delays[step] - (step > 0 ? delays[step - 1] : 0)
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, wait)) { [weak self] in
            guard let self, self.verifying[kind] == token, self.windows[kind] === window else { return }
            let reading = WindowPresence.read(window)
            let problems = WindowPresence.problems(reading, byItself: focus != .take)
            guard !problems.isEmpty else {
                self.verifying[kind] = nil
                if step > 0 { self.trace?("window: \(kind.rawValue) in front after another try") }
                return
            }
            let what = WindowPresence.describe(reading, byItself: focus != .take)
            if last {
                self.verifying[kind] = nil
                self.trace?("window: \(kind.rawValue) still not in front (\(what))")
                return
            }
            self.trace?("window: \(kind.rawValue) not in front after \(Int(delays[step] * 1000)) ms (\(what)); bringing it forward again")
            if problems.contains(.collapsed) { self.restoreSize(kind, window, previous: .zero) }
            self.bringForward(window, focus: focus)
            self.verify(kind, window, focus: focus, token: token, step: step + 1)
        }
    }

    public func isVisible(_ kind: Kind) -> Bool { windows[kind]?.isVisible ?? false }

    private func makeWindow(_ kind: Kind) -> NSWindow {
        if kind == .log { return makeLogWindow() }
        if kind == .settings { return makeSettingsWindow() }
        if kind == .main { return makeMainWindow() }
        if kind == .welcome { return makeWelcomeWindow() }
        if kind == .whatsNew { return makeWhatsNewWindow() }
        if kind == .update { return makeUpdateWindow() }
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

    /// The popover's width; the height follows the content (the window is not user-resizable).
    static let mainWidth: CGFloat = 340

    /// "Dock only": the popover's content in a small titled window, created once and reused.
    private func makeMainWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: NSSize(width: Self.mainWidth, height: 400)),
                              styleMask: [.titled, .closable, .miniaturizable],
                              backing: .buffered, defer: true)
        window.title = Kind.main.title
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier(Kind.main.rawValue)
        window.delegate = self
        window.contentViewController = makeContent(.main)
        if let size = window.contentViewController?.view.fittingSize, size.width > 0, size.height > 0 {
            window.setContentSize(size)
        }
        window.center()          // no autosaved frame: dry runs share the app's defaults domain
        return window
    }

    /// Fixed size, the content running under a transparent title bar (as Settings).
    private func makeWelcomeWindow() -> NSWindow {
        let size = WelcomeView.windowSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .fullSizeContentView],
                              backing: .buffered, defer: true)
        window.title = Kind.welcome.title
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier(Kind.welcome.rawValue)
        window.delegate = self
        window.contentViewController = makeContent(.welcome)
        window.setContentSize(size)
        window.center()
        return window
    }

    private func makeWhatsNewWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: WhatsNewView.windowSize),
                              styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.title = Kind.whatsNew.title
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier(Kind.whatsNew.rawValue)
        window.delegate = self
        window.contentViewController = makeContent(.whatsNew)
        window.setContentSize(WhatsNewView.windowSize)
        window.center()
        return window
    }

    private func makeUpdateWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: UpdateWindowView.windowSize),
                              styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.title = Kind.update.title
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier(Kind.update.rawValue)
        window.delegate = self
        window.contentViewController = makeContent(.update)
        window.setContentSize(UpdateWindowView.windowSize)
        window.center()
        return window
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
        if autosavesFrames { window.setFrameAutosaveName(Self.logAutosaveName) }
        return window
    }

    private func makeContent(_ kind: Kind) -> NSViewController {
        switch kind {
        case .settings, .permissions:
            let open = OpenAppWindowAction { [weak self] kind in self?.show(kind) }
            return Self.settingsHostingController(
                SettingsView(state: state, actions: actions, permissions: permissions,
                             toolInfo: toolInfo, navigation: settingsNavigation, preferences: preferences)
                    .environment(\.openAppWindow, open)
                    .environment(\.updateActions, updates))
        case .main:
            let controller = NSHostingController(rootView: PopoverView(
                state: state, actions: actions,
                openSettings: { [weak self] in self?.show(.settings) },
                openPermissions: { [weak self] in self?.showSettings(.permissions) },
                openSettingsPane: { [weak self] in self?.showSettings($0) },
                openLog: { [weak self] in self?.showLog($0) },
                quit: quit,
                ui: mainUI,
                updates: updates))
            // The window follows the content's height, as the popover does.
            controller.sizingOptions = .preferredContentSize
            return controller
        case .welcome:
            let controller = NSHostingController(rootView: WelcomeView(
                state: state, actions: actions, permissions: permissions, preferences: preferences,
                model: welcomeModel,
                showPreviewLog: { [weak self] in self?.showLog(LogWindowRequest(preview: true)) },
                close: { [weak self] in self?.windows[.welcome]?.performClose(nil) }))
            controller.sizingOptions = []
            return controller
        case .whatsNew:
            let whatsNew = state.whatsNew ?? WhatsNew(version: "", title: "", items: [])
            let controller = NSHostingController(rootView: WhatsNewView(
                whatsNew: whatsNew, icon: preferences.appIcon(appearanceIsDark: NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua),
                close: { [weak self] in self?.windows[.whatsNew]?.performClose(nil) }))
            controller.sizingOptions = []
            return controller
        case .update:
            let controller = NSHostingController(rootView: UpdateWindowView(
                state: state, updates: updates,
                icon: preferences.appIcon(appearanceIsDark: NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua),
                close: { [weak self] in self?.windows[.update]?.performClose(nil) }))
            controller.sizingOptions = []
            return controller
        case .log:
            let controller = NSHostingController(rootView: LogWindowView(
                state: state, model: logModel, actions: actions, toolInfo: toolInfo,
                showPanel: { [weak self] in self?.showPanel?() }))
            controller.sizingOptions = []        // the user sizes this window
            return controller
        }
    }

    public func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === windows[.settings] { settingsNavigation.clearSearch() }
        if window === windows[.main] { mainUI.popoverClosed() }
        if window === windows[.welcome] {
            trace?("window: welcome closed on step \(welcomeModel.step.rawValue + 1)")
            onWelcomeClosed?()
        }
        if window === windows[.update] {
            trace?("window: update closed")
            onUpdateWindowClosed?()
        }
        let kind = windows.first(where: { $0.value === window })?.key
        if let kind {
            verifying[kind] = nil
            if kind != .welcome && kind != .update { trace?("window: \(kind.rawValue) closed") }
        }
        if let kind, openDockWindows.remove(kind) != nil {
            // On the next turn: a window opened right after this one closed keeps the Dock icon
            // without it disappearing and coming back.
            DispatchQueue.main.async { [weak self] in self?.settleDockWindows() }
        }
        // Drop the SwiftUI content (stops its tasks); the window itself is kept for reuse. Not when
        // it was opened again in the same turn: `present` kept the content it found.
        DispatchQueue.main.async {
            guard !window.isVisible, !window.isMiniaturized else { return }
            window.contentViewController = nil
        }
    }

    /// The user minimised a window: it is not pulled out of the Dock again by a pending check.
    public func windowWillMiniaturize(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              let kind = windows.first(where: { $0.value === window })?.key else { return }
        verifying[kind] = nil
    }

    /// Tells the menu bar controller which Dock windows are still open, and which of the app's
    /// windows is in front among those still showing (`AppWindows.frontWindow`), so dropping the
    /// Dock icon can bring that one back.
    private func settleDockWindows() {
        dockWindowsChanged?(Set(openDockWindows.map(\.rawValue)))
    }

    /// The frontmost of the app's own windows that is showing (not minimised), if any.
    var frontWindow: NSWindow? {
        let own = Set(windows.values.map(ObjectIdentifier.init))
        return NSApp.orderedWindows.first { own.contains(ObjectIdentifier($0)) && $0.isVisible && !$0.isMiniaturized }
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
