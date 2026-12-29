import Foundation
import AppKit
import Observation
import ServiceManagement
import os
import CleanCore
import CleanControl
import CleanEngine
import CleanRunner
import CleanSweep
import CleanUI

/// Current threshold, readable from any thread (the notifier's wording).
final class ThresholdBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Double
    init(_ value: Double) { self.value = value }
    func get() -> Double { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ v: Double) { lock.lock(); value = v; lock.unlock() }
}

/// Builds and owns every long-lived object. One per process.
@MainActor
final class AppEnvironment {
    static let shared = AppEnvironment(options: LaunchOptions(arguments: CommandLine.arguments))

    nonisolated static let dryRunDefaultsSuite = "com.hetge.CleanMyMini.dryrun"

    /// The defaults a dry run uses: the dry-run suite, or with `--data-dir` a suite file of its own.
    nonisolated static func dryRunDefaults(_ options: LaunchOptions) -> UserDefaults {
        if let dir = options.dataDir {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            return UserDefaults(suiteName: (dir as NSString).appendingPathComponent("defaults")) ?? .standard
        }
        return UserDefaults(suiteName: dryRunDefaultsSuite) ?? .standard
    }

    let options: LaunchOptions
    let state = AppState()
    let coordinator: Coordinator
    /// Answers the `cleanmymini` command (through the control socket) and the Shortcuts actions.
    let control: ControlService
    private var controlServer: ControlServer?
    let permissions: PermissionCenter
    /// Update check and one-click update (0.8).
    let updater: Updater
    private let log = Logger(subsystem: AppIdentity.bundleID, category: "app")
    /// The runner of a real launch (the coordinator's), so the launch clean-up of Mole's whitelist
    /// waits for its Mole estimate, preview or run. nil in a dry run.
    private let realScriptRunner: ScriptRunner?
    private let threshold: ThresholdBox
    private var started = false
    /// Status item + popover + windows; created at launch.
    private(set) var menuBar: MenuBarController?
    private var lastLaunchAtLogin: Bool?

    /// Settings or a launched version were stored before this launch: not a fresh install (0.9).
    private let existingInstall: Bool

    private init(options: LaunchOptions) {
        self.options = options
        let launchDefaults = options.dryRun ? Self.dryRunDefaults(options) : .standard
        existingInstall = launchDefaults.object(forKey: UserDefaultsSettingsStore.defaultKey) != nil
            || launchDefaults.object(forKey: Updater.lastLaunchedKey) != nil
        let state = self.state
        let dryRun = options.dryRun

        // Stores
        let settingsStore: UserDefaultsSettingsStore
        let historyStore: FileHistoryStore
        let logStore: LogStoring
        let totalsStore: TotalsStoring
        let trendStore: TrendStoring
        var dryRunDirectory: URL? = nil
        if dryRun {
            let suite = Self.dryRunDefaults(options)
            settingsStore = UserDefaultsSettingsStore(defaults: suite)
            var dir = FileManager.default.temporaryDirectory.appendingPathComponent("CleanMyMini-dryrun", isDirectory: true)
            if options.firstPreview == "needed" {
                // A fresh install has no history: start from an empty one (an install with history
                // counts as reviewed).
                dir = FileManager.default.temporaryDirectory.appendingPathComponent("CleanMyMini-dryrun-fresh", isDirectory: true)
                try? FileManager.default.removeItem(at: dir.appendingPathComponent("history.jsonl"))
            }
            if let dataDir = options.dataDir {
                dir = URL(fileURLWithPath: dataDir, isDirectory: true)
            }
            if options.historyFixture != nil || options.trendFixture != nil {
                // Fixtures go to a folder of their own, so they never mix with other dry runs' history.
                dir = FileManager.default.temporaryDirectory.appendingPathComponent("CleanMyMini-dryrun-fixture", isDirectory: true)
                try? FileManager.default.removeItem(at: dir)
            }
            historyStore = FileHistoryStore(directory: dir)
            logStore = InMemoryLogStore()          // dry runs never overwrite the real logs
            totalsStore = FileTotalsStore(directory: dir)
            trendStore = FileTrendStore(directory: dir)
            dryRunDirectory = dir
        } else {
            settingsStore = UserDefaultsSettingsStore()
            historyStore = FileHistoryStore()
            logStore = FileLogStore()              // ~/Library/Application Support/CleanMyMini/logs
            totalsStore = FileTotalsStore()        // next to history.jsonl
            trendStore = FileTrendStore()
        }
        // Clock: `--now` moves it, `--tick-seconds` sets how often the engine checks.
        let clock: CleanCore.Clock = (dryRun && (options.tickSeconds != nil || options.now != nil))
            ? FixedTickClock(seconds: options.tickSeconds, offset: options.now.map { $0.timeIntervalSinceNow } ?? 0)
            : SystemClock()
        if dryRun, options.firstPreview != nil || options.orbMode != nil || options.cleaners != nil
            || options.newCleanersNote != nil || options.moleLeaveTrash != nil || options.customCleaners != nil
            || options.schedule != nil || options.scheduleLast != nil {
            // `--first-preview needed|seen`, `--orb-mode`, `--cleaners`, `--new-cleaners-note`,
            // `--mole-leave-trash`: what a dry run starts with (dry-run suite only).
            var s = settingsStore.load()
            if let raw = options.firstPreview { s.cleaningReviewed = raw != "needed" }
            if let mode = options.orbMode { s.orbMode = mode }
            if let set = options.cleaners { s.enabledCleaners = set }
            if let note = options.newCleanersNote { s.newCleanersNotice = note }
            if let leave = options.moleLeaveTrash { s.moleLeaveTrash = leave }
            if let file = options.customCleaners { Self.stageCustomCleaners(file, into: &s) }
            if let schedule = options.schedule {
                // As if switched on just now: only slots from now on are owed.
                s.schedule = schedule
                s.scheduleLastSlot = schedule.isOn ? clock.now() : nil
            }
            if let last = options.scheduleLast { s.scheduleLastSlot = last }
            settingsStore.save(s)
        }
        let threshold = ThresholdBox(settingsStore.load().thresholdGB)
        self.threshold = threshold

        // Disk
        let disk: DiskSpaceReading
        var simulated: SimulatedDisk? = nil
        if dryRun, let bytes = options.simulatedFreeBytes {
            let s = SimulatedDisk(freeBytes: bytes, real: SystemDiskReader())
            simulated = s
            disk = s
        } else {
            disk = SystemDiskReader(simulatedFreeBytes: options.simulatedFreeBytes)
        }

        // Probe
        let probe: ActivityProbing = (dryRun && (!options.probeBusy.isEmpty || !options.probeProcesses.isEmpty))
            ? FakeBusyProbe(busy: options.probeBusy, processNames: options.probeProcesses)
            : SystemActivityProbe()

        // Apple AI's model bundles on a Mac whose System Integrity Protection guards them (1.1).
        state.appleAIBundlesProtected = !SystemIntegrity.modelBundlesRemovable() || (dryRun && options.appleAIProtected)

        // Runner
        let scripts = Bundle.main.resourceURL!.appendingPathComponent("scripts", isDirectory: true)
        let realRunner = ScriptRunner(scriptsDirectory: scripts, rootClient: XPCRootClient())
        let runner: CleanerRunning = dryRun
            ? DryRunRunner(real: realRunner, disk: simulated, currentEstimate: { state.estimates[$0] },
                           fastLines: options.dryRunLogLines, failing: options.dryRunFail,
                           unavailable: options.dryRunUnavailable, hold: options.dryRunHold, estimates: options.simulatedEstimates,
                           realPreview: options.previewReal, fakeDetection: options.detect != nil,
                           moleInstalled: !options.dryRunUnavailable.contains(.mole)
                               && (options.detect.map { $0.contains(.mole) } ?? (realRunner.moleExecutable() != nil)))
            : realRunner

        // Detection: what is on this Mac (read-only); faked in a dry run with --detect.
        let detector: ToolDetecting = (dryRun && options.detect != nil)
            ? FakeDetector(tools: options.detect!)
            : ToolDetector()

        if let dir = dryRunDirectory {
            Self.stageFixtures(options, directory: dir, history: historyStore, trend: trendStore, now: clock.now(),
                               freeBytes: (try? disk.read())?.freeBytes ?? 40_000_000_000)
        }

        // Notifier: answers route to the coordinator, created just below.
        weak var weakCoordinator: Coordinator?
        let notifier = UserNotifier(onAnswer: { answer in weakCoordinator?.answer(answer) },
                                    onOpen: { AppEnvironment.shared.menuBar?.showMainInterface() },
                                    onOpenUpdate: {
                                        // The update window while the offer is there; otherwise the panel.
                                        if !AppEnvironment.shared.updater.notificationClicked() {
                                            AppEnvironment.shared.menuBar?.showMainInterface()
                                        }
                                    },
                                    thresholdGB: { threshold.get() })

        // Root daemon registration
        let register: () async -> Void
        let unregister: () async -> Void
        if dryRun {
            register = { state.lastError = "Dry run: root helper not changed" }
            unregister = { state.lastError = "Dry run: root helper not changed" }
        } else {
            register = {
                UserDefaults.standard.set(true, forKey: PermissionCenter.helperWantedKey)
                do {
                    try RootDaemonRegistration.register()
                    if await realRunner.rootDaemonStatus() == .requiresApproval {
                        RootDaemonRegistration.openApprovalSettings()
                    }
                } catch {
                    // Registering an already-approved daemon may report "requires approval".
                    if await realRunner.rootDaemonStatus() == .requiresApproval {
                        RootDaemonRegistration.openApprovalSettings()
                    }
                    state.lastError = "Could not install the root helper: \(error.localizedDescription)"
                }
            }
            unregister = {
                UserDefaults.standard.set(false, forKey: PermissionCenter.helperWantedKey)
                do {
                    try RootDaemonRegistration.unregister()
                } catch {
                    state.lastError = "Could not remove the root helper: \(error.localizedDescription)"
                }
            }
        }

        let coordinator = Coordinator(state: state, disk: disk, probe: probe, runner: runner,
                                      settingsStore: settingsStore, history: historyStore,
                                      logStore: logStore, totals: totalsStore, trend: trendStore,
                                      notifier: notifier, clock: clock,
                                      registerDaemon: register, unregisterDaemon: unregister,
                                      detector: detector)
        weakCoordinator = coordinator
        self.coordinator = coordinator
        self.realScriptRunner = dryRun ? nil : realRunner
        let info = Bundle.main.infoDictionary ?? [:]
        self.control = ControlService(coordinator: coordinator, info: .init(
            version: info["CFBundleShortVersionString"] as? String ?? "?",
            build: info["CFBundleVersion"] as? String ?? "?",
            dryRun: dryRun))
        if dryRun {
            coordinator.trace = { message in
                Logger(subsystem: AppIdentity.bundleID, category: "app").notice("\(message, privacy: .public)")
                FileHandle.standardError.write(Data((message + "\n").utf8))
            }
        }

        // Permissions: always read-only checks; a fake report only in dry run with --fake-permissions.
        let checker: PermissionChecking = (dryRun && options.fakePermissions != nil)
            ? FakePermissionChecker(outstanding: options.fakePermissions!)
            : SystemPermissionChecker(root: XPCRootClient())
        let logger = Logger(subsystem: AppIdentity.bundleID, category: "permissions")
        let permissions = PermissionCenter(state: state, checker: checker, dryRun: dryRun) { message in
            logger.notice("\(message, privacy: .public)")
            FileHandle.standardError.write(Data((message + "\n").utf8))
        }
        permissions.coordinator = coordinator
        self.permissions = permissions

        let updaterTrace: (String) -> Void = { message in
            Logger(subsystem: AppIdentity.bundleID, category: "update").notice("\(message, privacy: .public)")
            if dryRun { FileHandle.standardError.write(Data((message + "\n").utf8)) }
        }
        self.updater = Updater(state: state, options: options,
                               defaults: dryRun ? Self.dryRunDefaults(options) : .standard,
                               notifier: notifier, trace: updaterTrace)
    }

    // MARK: Launch

    func launch() {
        guard !started else { return }
        started = true

        if options.dryRun {
            var msg = "CleanMyMini: DRY-RUN mode is on. No cleaner runs, the root helper and launch at login are not changed."
            if let b = options.simulatedFreeBytes { msg += " Simulated free space: \(Self.gb(b)) GB." }
            if !options.probeBusy.isEmpty { msg += " Busy: \(options.probeBusy.map(\.rawValue).sorted().joined(separator: ","))." }
            if let t = options.tickSeconds { msg += " Tick: \(t) s." }
            if let f = options.fakePermissions { msg += " Fake permissions missing: \(f.map(\.rawValue).sorted().joined(separator: ","))." }
            if options.openPopover { msg += " Popover opens after 1 s." }
            if options.iconTour { msg += " Menu bar icon tour." }
            if let d = options.iconDevice { msg += " Icon: \(d)." }
            if let st = options.iconStyle { msg += " Icon style: \(st)." }
            if let v = options.showIn { msg += " Show in: \(v)." }
            if !options.switchShowIn.isEmpty { msg += " Switches Show app in: \(options.switchShowIn.joined(separator: ","))." }
            if let r = options.reopenPopoverAfter { msg += " Popover reopens after \(r) s." }
            if !options.openWindows.isEmpty { msg += " Opens windows: \(options.openWindows.joined(separator: ","))." }
            if let n = options.dryRunLogLines { msg += " \(n) log lines per cleaner at \(Int(DryRunRunner.fastRate)) lines/s." }
            if !options.dryRunFail.isEmpty { msg += " Failing: \(options.dryRunFail.map(\.rawValue).sorted().joined(separator: ","))." }
            if !options.dryRunUnavailable.isEmpty { msg += " Unavailable: \(options.dryRunUnavailable.map(\.rawValue).sorted().joined(separator: ","))." }
            if let c = options.openLog { msg += " Opens the log of \(c.rawValue) after \(Int(options.openWindowAfter)) s." }
            if let c = options.runSingle { msg += " Runs \(c.rawValue) alone after \(Int(options.runSingleAfter)) s." }
            if let q = options.settingsSearch { msg += " Settings search: \(q)." }
            if let f = options.firstPreview { msg += " First preview: \(f)." }
            if let m = options.orbMode { msg += " OrbStack mode: \(m.rawValue)." }
            if !options.simulatedEstimates.isEmpty {
                msg += " Simulated estimates: \(options.simulatedEstimates.keys.sorted().map(\.rawValue).joined(separator: ","))."
            }
            if let c = options.cleaners { msg += " Cleaners on: \(c.sorted().map(\.rawValue).joined(separator: ","))." }
            if let p = options.openPreview { msg += " Opens a preview of \(p) after \(Int(options.openWindowAfter)) s." }
            if let c = options.showScript { msg += " Shows the script of \(c.rawValue)." }
            if let r = options.settingsReveal { msg += " Settings reveals \(r)." }
            if options.welcome { msg += " Welcome opens on step \(options.welcomeStep ?? 1)." }
            if let w = options.welcomeWalk { msg += " Welcome walk every \(w) s." }
            if let d = options.detect { msg += " Detection faked: \(d.isEmpty ? "none" : d.map(\.rawValue).joined(separator: ","))." }
            if options.settingsCheck { msg += " Settings self-check." }
            if let w = options.windowCycleCheck { msg += " Window cycle check: \(w.sorted().joined(separator: ","))." }
            if let c = options.customCleaners { msg += " Custom cleaners from \(c)." }
            if let e = options.customEdit { msg += " Opens the editor of \(e)." }
            if !options.probeProcesses.isEmpty { msg += " Processes running: \(options.probeProcesses.sorted().joined(separator: ","))." }
            if let n = options.now { msg += " Clock starts at \(n)." }
            if let sch = options.schedule { msg += " Schedule: \(sch.kind.rawValue) \(sch.weekday)/\(sch.dayOfMonth) \(sch.hour):\(sch.minute)." }
            if let l = options.scheduleLast { msg += " Schedule last slot: \(l)." }
            if let h = options.historyFixture { msg += " History fixture: \(h)." }
            if let t = options.trendFixture { msg += " Trend fixture: \(t)." }
            if let c = options.controlSocket { msg += " Control socket: \(c)." }
            if let d = options.cliInstallDir { msg += " Command line tool goes to \(d)." }
            if let f = options.updateFeed { msg += " Update feed: \(f)." }
            if let v = options.updateCurrentVersion { msg += " Pretends to be version \(v)." }
            if options.updateAllowAnyLocation { msg += " Updates allowed from any location." }
            if let a = options.updateAutoInstall { msg += " Presses Update \(Int(a)) s after an offer." }
            trace(msg)
        } else {
            if let b = options.simulatedFreeBytes {
                trace("CleanMyMini: WARNING: --simulate-free-gb \(Self.gb(b)) without --dry-run. The app will see low space and REALLY clean (delete data). Quit now if that is not what you want.")
            }
            for f in options.ignored {
                trace("CleanMyMini: \(f) has no effect without --dry-run; ignored.")
            }
        }

        let scripts = Bundle.main.resourceURL!.appendingPathComponent("scripts", isDirectory: true)
        let found = ((try? FileManager.default.contentsOfDirectory(atPath: scripts.path)) ?? []).filter { $0.hasSuffix(".sh") }
        trace("scripts: \(scripts.path) (\(found.count) found)")

        // The activation policy (Dock icon or not) is set by MenuBarController from Settings ›
        // General › Show app in; the binary run outside its bundle has no LSUIElement key, which
        // does not matter since the policy is always set explicitly.
        switch options.appearance {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: break
        }
        // Icon, app icon style and visibility are UI preferences outside CleanCore's Settings; a
        // dry run keeps them in the dry-run suite so it never changes the real app's choices.
        let preferences = UIPreferences(defaults: options.dryRun
            ? Self.dryRunDefaults(options) : .standard)
        if let raw = options.iconDevice {
            if let choice = UIPreferences.parseIconChoice(raw) { preferences.iconChoice = choice } else { trace("--icon-device: unknown Mac \(raw)") }
        }
        if let raw = options.iconStyle {
            if let style = AppIconStyle(argument: raw) { preferences.iconStyle = style } else { trace("--icon-style: unknown style \(raw)") }
        }
        if let raw = options.showIn {
            if let visibility = AppVisibility(argument: raw) { preferences.visibility = visibility } else { trace("--show-in: unknown value \(raw)") }
        }
        trace("icon: \(preferences.device.rawValue) (\(preferences.iconChoice?.rawValue ?? "automatic"); this Mac: \(MacKind.current.rawValue), product \(SystemModel.productName() ?? "?"), model \(SystemModel.hardwareModel() ?? "?")), style \(preferences.iconStyle.rawValue), show in \(preferences.visibility.rawValue)")
        let menuBar = MenuBarController(state: state, actions: coordinator, permissions: permissions,
                                        preferences: preferences, updates: updater,
                                        quit: { NSApp.terminate(nil) },
                                        trace: options.dryRun ? { [weak self] in self?.trace($0) } : nil,
                                        // 1.1.2: window and Dock icon events reach the system log in a real run
                                        // too (one line each), so a window that did not show can be diagnosed.
                                        windowTrace: options.dryRun ? nil : { [log] in log.notice("\($0, privacy: .public)") })
        self.menuBar = menuBar
        menuBar.windows.autosavesFrames = !options.dryRun
        if options.appearance == "light" || options.appearance == "dark" { menuBar.setPopoverAppearance(NSApp.appearance) }
        if let tab = options.settingsTab {
            if let pane = SettingsPane(argument: tab) { menuBar.windows.settingsNavigation.open(pane) } else { trace("--settings-tab: unknown pane \(tab)") }
        }
        if let query = options.settingsSearch { menuBar.windows.settingsNavigation.query = query }
        let scriptInfo = ScriptRunner(scriptsDirectory: scripts, rootClient: XPCRootClient())
        menuBar.windows.toolInfo.script = { cleaner, settings in scriptInfo.script(cleaner, settings: settings) }
        // Settings › General › Command line tool. A dry run links into a folder of its own, never
        // /usr/local/bin or ~/.local/bin.
        let toolPath = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/cleanmymini").path
        if options.dryRun {
            let dir = options.cliInstallDir.map { ($0 as NSString).expandingTildeInPath }
                ?? (ControlSocketPath.userTemporaryDirectory() as NSString).appendingPathComponent("CleanMyMini-dryrun-bin")
            menuBar.windows.toolInfo.commandLineTool = CommandLineTool(toolPath: toolPath, directories: [dir], creatable: [dir])
            trace("cli: links into \(dir)")
        } else {
            menuBar.windows.toolInfo.commandLineTool = CommandLineTool(toolPath: toolPath)
        }
        if !options.dryRunUnavailable.contains(.mole) {
            Task { menuBar.windows.toolInfo.moleDescription = await scriptInfo.moleDescription() }
        }
        if options.iconTour { menuBar.startIconTour() }
        // "Dock only": nothing in the menu bar, so the window opens at launch.
        if !menuBar.hasStatusItem { menuBar.showMainInterface() }
        let welcomeOpens = setUpWelcome(menuBar: menuBar)
        NSWindow.allowsAutomaticWindowTabbing = false      // no Show Tab Bar items: the windows are single panels
        MainMenuTidy.start()
        if options.dryRun { traceMainMenu() }
        if options.openPopover {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { menuBar.showPopover() }
        }
        for (i, name) in options.openWindows.enumerated() {
            let at = DispatchTime.now() + options.openWindowAfter + 2 * Double(i)
            if let kind = AppWindows.Kind(rawValue: name) {
                DispatchQueue.main.asyncAfter(deadline: at) { menuBar.windows.show(kind) }
            } else if let pane = SettingsPane(argument: name) {
                DispatchQueue.main.asyncAfter(deadline: at) { menuBar.windows.showSettings(pane) }
            } else {
                trace("--open-window: unknown window \(name)")
            }
        }
        if let raw = options.settingsReveal {
            if let id = SettingID(rawValue: raw) {
                DispatchQueue.main.asyncAfter(deadline: .now() + options.openWindowAfter + 0.8) {
                    menuBar.windows.settingsNavigation.highlightSeconds = 30      // long enough for a screenshot
                    menuBar.windows.revealSetting(id)
                }
            } else {
                trace("--settings-reveal: unknown setting \(raw)")
            }
        }
        for (i, raw) in options.switchShowIn.enumerated() {
            guard let visibility = AppVisibility(argument: raw) else { trace("--switch-show-in: unknown value \(raw)"); continue }
            let at = DispatchTime.now() + options.openWindowAfter + 2 + 5 * Double(i)
            DispatchQueue.main.asyncAfter(deadline: at) { [weak self] in self?.switchVisibility(to: visibility, menuBar: menuBar) }
        }
        if options.settingsCheck {
            let checkTrace: (String) -> Void = { [weak self] in self?.trace($0) }
            DispatchQueue.main.asyncAfter(deadline: .now() + options.openWindowAfter + 1.5) {
                SettingsCheck(windows: menuBar.windows, trace: checkTrace).run()
            }
        }
        if let sequences = options.windowCycleCheck {
            let checkTrace: (String) -> Void = { [weak self] in self?.trace($0) }
            let coordinator = self.coordinator
            let state = self.state
            let startClean: () -> (() -> Bool) = {
                // The check needs a finished clean, not the first-clean preview.
                coordinator.allowAutomaticCleaning()
                let before = state.history.count
                coordinator.runSingle(.trash)
                return {
                    if case .cleaning = state.phase { return false }
                    return state.history.count > before
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                WindowCycleCheck(menuBar: menuBar, sequences: sequences, startClean: startClean, trace: checkTrace).run()
            }
        }
        if let cleaner = options.openLog {
            DispatchQueue.main.asyncAfter(deadline: .now() + options.openWindowAfter) {
                menuBar.windows.showLog(LogWindowRequest(cleaner: cleaner))
            }
        }
        if let raw = options.openPreview {
            let coordinator = self.coordinator
            let cleaner = CleanerID(known: raw)
            if cleaner == nil && raw != "all" { trace("--open-preview: unknown cleaner \(raw)") }
            DispatchQueue.main.asyncAfter(deadline: .now() + options.openWindowAfter) { coordinator.preview(cleaner) }
        }
        if let edit = options.customEdit {
            DispatchQueue.main.asyncAfter(deadline: .now() + options.openWindowAfter) { menuBar.windows.showCustomEditor(edit) }
        }
        if options.showCLIInstall {
            DispatchQueue.main.asyncAfter(deadline: .now() + options.openWindowAfter) { menuBar.windows.showCommandLineToolInstall() }
        }
        if let cleaner = options.showScript {
            DispatchQueue.main.asyncAfter(deadline: .now() + options.openWindowAfter) { menuBar.windows.showScript(cleaner) }
        }
        if let after = options.reopenPopoverAfter {
            DispatchQueue.main.asyncAfter(deadline: .now() + after) {
                menuBar.closePopover()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { menuBar.showPopover() }
            }
        }

        if let single = options.runSingle {
            let coordinator = self.coordinator
            DispatchQueue.main.asyncAfter(deadline: .now() + options.runSingleAfter) { coordinator.runSingle(single) }
        }
        if options.dryRun && !options.noStallMonitor { startStallMonitor() }

        cleanUpMoleLeftovers(scripts: scripts)
        observePhase()
        observeSettings()
        if options.dryRun { observePreview() }
        coordinator.start()
        permissions.start()
        startControlChannel()
        let permissions = self.permissions
        updater.showWhatsNewWindow = { menuBar.windows.show(.whatsNew) }
        updater.onFirstLaunchOfNewVersion = { permissions.recheckAfterUpdate() }
        let coordinator = self.coordinator
        updater.appIsBusy = { !coordinator.isIdleForUpdate }
        updater.holdCleaning = { coordinator.holdForUpdate = $0 }
        updater.welcomeOpensAtLaunch = welcomeOpens       // the welcome and What's new never open together
        let updater = self.updater
        updater.showUpdateWindowHandler = { byItself in menuBar.windows.showUpdate(byItself: byItself) }
        updater.isWelcomeOpen = { menuBar.windows.isVisible(.welcome) }
        updater.isWhatsNewOpen = { menuBar.windows.isVisible(.whatsNew) }
        updater.isPanelOpen = { menuBar.isPopoverShown }
        updater.isUpdateWindowOpen = { menuBar.windows.isVisible(.update) }
        menuBar.windows.onUpdateWindowClosed = { updater.updateWindowDidClose() }
        let welcomeClosed = menuBar.windows.onWelcomeClosed
        menuBar.windows.onWelcomeClosed = {
            welcomeClosed?()
            updater.welcomeDidClose()
        }
        updater.start()
    }

    // MARK: Mole whitelist left behind

    /// Takes out the Mole whitelist lines a run that did not finish left behind (the app quit or
    /// crashed during Mole), at launch rather than at the next Mole run. Only the app's own marked
    /// lines, never while a Mole process runs. A dry run never touches the real whitelist: only the
    /// one under `--mole-leftovers-home`, if given.
    private func cleanUpMoleLeftovers(scripts: URL) {
        var configuration = ScriptRunner.Configuration()
        if options.dryRun {
            guard let dir = options.moleLeftoversHome else { return }
            configuration.homeDirectory = (dir as NSString).expandingTildeInPath
        }
        let runner = options.dryRun ? ScriptRunner(scriptsDirectory: scripts, configuration: configuration) : realScriptRunner
        let dryRun = options.dryRun
        Task { [weak self] in
            let result = await runner?.removeMoleLeftoversAtLaunch(moleProcess: { command in
                if dryRun { DispatchQueue.main.async { self?.trace("mole leftovers: Mole runs: \(command.prefix(160))") } }
            }) ?? .none
            if dryRun { self?.trace("mole leftovers: \(result)") }
            else if result != .none { self?.log.notice("Mole whitelist lines left by an earlier run: \(String(describing: result), privacy: .public)") }
        }
    }

    // MARK: Control channel

    /// The socket the `cleanmymini` command talks to. The real app's is in Application Support; a
    /// dry run's is its own (never the real app's), or `--control-socket <path>|off`.
    private func startControlChannel() {
        let path: String
        if options.dryRun {
            if options.controlSocket == "off" { trace("control: off"); return }
            path = options.controlSocket.map { ($0 as NSString).expandingTildeInPath } ?? ControlSocketPath.dryRun()
        } else {
            path = ControlSocketPath.standard()
        }
        let service = control
        let dryRun = options.dryRun
        let logger = Logger(subsystem: AppIdentity.bundleID, category: "control")
        let log: @Sendable (String) -> Void = { message in
            logger.notice("\(message, privacy: .public)")
            if dryRun { FileHandle.standardError.write(Data((message + "\n").utf8)) }
        }
        let server = ControlServer(path: path, hello: service.hello, log: log) { request, emit in
            log("control: \(request.cmd.rawValue)\(request.cleaners.map { " " + $0.joined(separator: ",") } ?? "")\(request.busy.map { " busy \($0.rawValue)" } ?? "")\(request.waitSeconds.map { " wait \(Int($0))" } ?? "")\(request.forceOrbStackReset == true ? " force-orbstack-reset" : "")")
            let reply = await service.perform(request, trigger: .commandLine, emit: emit)
            log("control: \(request.cmd.rawValue) -> exit \(reply.exit.rawValue)\(reply.errorCode.map { " (\($0))" } ?? "")")
            return reply
        }
        do {
            try server.start()
            controlServer = server
        } catch {
            trace("control: not started: \(error)")
        }
    }

    /// Removes the socket when the app quits.
    func stopControlChannel() {
        controlServer?.stop()
        controlServer = nil
    }

    /// `--history-fixture` and `--trend-fixture`: written into the dry run's own folder before the
    /// engine loads it (the totals are then built from the history, as on a first 0.6 launch).
    static func stageFixtures(_ options: LaunchOptions, directory: URL, history: FileHistoryStore,
                              trend: TrendStoring, now: Date, freeBytes: Int64) {
        let demo = (options.historyFixture == "demo" || options.trendFixture == "demo")
            ? DemoFixtures.make(now: now, endFreeBytes: freeBytes) : nil
        func fail(_ message: String) { FileHandle.standardError.write(Data((message + "\n").utf8)) }
        if let raw = options.historyFixture {
            var records: [RunRecord] = []
            if raw == "demo" {
                records = demo?.history ?? []
            } else if let data = FileManager.default.contents(atPath: (raw as NSString).expandingTildeInPath) {
                let decoder = JSONDecoder()
                records = String(decoding: data, as: UTF8.self).split(separator: "\n")
                    .compactMap { try? decoder.decode(RunRecord.self, from: Data($0.utf8)) }
                if records.isEmpty { fail("--history-fixture: no history lines in \(raw)") }
            } else {
                fail("--history-fixture: cannot read \(raw)")
            }
            for r in records.sorted(by: { $0.date < $1.date }) { history.append(r) }
            FileHandle.standardError.write(Data("history fixture: \(records.count) cleans in \(directory.path)\n".utf8))
        }
        if let raw = options.trendFixture {
            var samples: [FreeSpaceSample] = []
            if raw == "demo" {
                samples = demo?.trend ?? []
            } else if let data = FileManager.default.contents(atPath: (raw as NSString).expandingTildeInPath) {
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .secondsSince1970
                struct Payload: Decodable { var samples: [FreeSpaceSample] }
                if let p = try? decoder.decode(Payload.self, from: data) { samples = p.samples }
                else if let list = try? decoder.decode([FreeSpaceSample].self, from: data) { samples = list }
                else { fail("--trend-fixture: \(raw) is not a list of readings") }
            } else {
                fail("--trend-fixture: cannot read \(raw)")
            }
            trend.save(TrendRules.pruned(samples, now: now))
            FileHandle.standardError.write(Data("trend fixture: \(samples.count) readings\n".utf8))
        }
    }

    /// `--custom-cleaners <file>`: a recipe (`.cleanmymini-recipe`) or a JSON list of cleaners
    /// replaces the dry run's own cleaners; every one starts switched on. `none` removes them.
    static func stageCustomCleaners(_ file: String, into s: inout Settings) {
        for c in s.customCleaners { s.removeCustom(c.id) }
        guard file != "none" else { return }
        guard let data = FileManager.default.contents(atPath: (file as NSString).expandingTildeInPath) else {
            FileHandle.standardError.write(Data("--custom-cleaners: cannot read \(file)\n".utf8))
            return
        }
        var staged: [(CustomCleaner, Int64?)] = []
        if let list = try? JSONDecoder().decode([CustomCleaner].self, from: data) {
            staged = list.map { ($0, nil) }
        } else if let recipe = try? CustomCleanerRecipe.read(data) {
            // Stable ids, so other flags (--open-log, --custom-edit) can name them: custom-1, custom-2, …
            staged = recipe.importedCleaners().enumerated().map { i, pair in
                var c = pair.cleaner
                c.id = CleanerID("custom-\(i + 1)")
                return (c, pair.minimumBytes)
            }
        } else {
            FileHandle.standardError.write(Data("--custom-cleaners: \(file) is neither a recipe nor a list of cleaners\n".utf8))
            return
        }
        for (c, minimum) in staged.prefix(CustomCleaner.maximumCount) {
            s.customCleaners.append(c)
            s.enabledCleaners.insert(c.id)
            s.setMinimum(c.id, minimum)
        }
    }

    // MARK: Welcome

    /// The defaults the welcome's "done" flag lives in (the dry-run suite in a dry run).
    private var welcomeDefaults: UserDefaults {
        options.dryRun ? Self.dryRunDefaults(options) : .standard
    }

    /// Opens the welcome once per Mac from 1.0 (a dry run: only with --welcome, or --welcome-auto to
    /// decide as a real launch does from the dry run's own defaults), and records that it was seen
    /// when it closes, however it was closed. Returns whether it opens at this launch.
    @discardableResult
    private func setUpWelcome(menuBar: MenuBarController) -> Bool {
        let defaults = welcomeDefaults
        menuBar.windows.onWelcomeClosed = { [weak self] in
            defaults.set(true, forKey: WelcomeRules.doneKey)
            self?.trace("welcome: done (detected \(self?.state.detected?.installed.map(\.rawValue).joined(separator: ",") ?? "-"), cleaners on \(self?.state.settings.enabledCleaners.map(\.rawValue).sorted().joined(separator: ",") ?? "-"), reviewed \(self?.state.settings.cleaningReviewed ?? false), orbstack \(self?.state.settings.orbMode.rawValue ?? "-"))")
        }
        let shows: Bool
        if options.dryRun && !options.welcomeAuto {
            shows = options.welcome
        } else {
            shows = options.welcome || WelcomeRules.showsAtLaunch(welcomeDone: defaults.bool(forKey: WelcomeRules.doneKey))
        }
        trace("welcome: \(shows ? "opens" : "stays closed") at launch (seen \(defaults.bool(forKey: WelcomeRules.doneKey)), earlier install \(existingInstall), history \(state.history.count), reviewed \(state.settings.cleaningReviewed), cleaners on \(state.settings.enabledCleaners.map(\.rawValue).sorted().joined(separator: ",")), orbstack \(state.settings.orbMode.rawValue))")
        guard shows else { return false }
        let step = options.welcomeStep.flatMap(WelcomeStep.init(number:)) ?? .welcome
        // After the status item and the Dock icon are in place, so the window can come to the front.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            menuBar.windows.showWelcome(step: step)
        }
        if let every = options.welcomeWalk {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8 + every) { [weak self] in
                self?.walkWelcome(menuBar: menuBar, every: every)
            }
        }
        return true
    }

    /// Dry run (`--welcome-walk N`): Continue every N s; Done once the welcome's preview has finished.
    private func walkWelcome(menuBar: MenuBarController, every: Double) {
        guard let step = menuBar.windows.welcomeStep else { trace("welcome walk: closed"); return }
        let window = NSApp.windows.first { $0.identifier?.rawValue == "welcome" }
        trace("welcome walk: step \(step.rawValue + 1) key \(window?.isKeyWindow ?? false) active \(NSApp.isActive) detected \(state.detected?.installed.map(\.rawValue).joined(separator: ",") ?? "-") unavailable \(state.unavailable.keys.map(\.rawValue).sorted().joined(separator: ","))")
        if step != WelcomeStep.allCases.last {
            menuBar.windows.advanceWelcome()
        } else if let p = state.preview, !p.isRunning {
            trace("welcome walk: preview \(Texts.welcomeTotal(p)) of \(p.cleaners.map(\.rawValue).joined(separator: ",")); Done")
            menuBar.windows.closeWelcome()
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + every) { [weak self] in self?.walkWelcome(menuBar: menuBar, every: every) }
    }

    /// The app menu's "About CleanMyMini": Settings › About.
    func showAbout() { menuBar?.windows.showSettings(.about) }

    /// The app menu's "Settings…" (⌘,).
    func showSettings() { menuBar?.windows.showSettings() }

    /// Dry run (`--switch-show-in`): the Settings window in front and key, as after a click in its
    /// picker; then the change; then where that window ended up.
    private func switchVisibility(to visibility: AppVisibility, menuBar: MenuBarController) {
        let window = menuBar.windows.settingsWindow
        if let window, window.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
        trace("switch: show in \(visibility.rawValue) (settings key \(window?.isKeyWindow ?? false), active \(NSApp.isActive))")
        menuBar.preferences.visibility = visibility
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            let front = NSApp.orderedWindows.first { $0.isVisible }
            self?.trace("switch: after \(visibility.rawValue): policy \(NSApp.activationPolicy().rawValue), status item \(menuBar.hasStatusItem), icon timers \(menuBar.iconTimersRunning), settings visible \(window?.isVisible ?? false) key \(window?.isKeyWindow ?? false) onActiveSpace \(window?.isOnActiveSpace ?? false), app active \(NSApp.isActive), hidden \(NSApp.isHidden), front window \(front?.identifier?.rawValue ?? "none")")
            self?.traceMenuNow()
        }
    }

    /// Dry run: the main menu's items, once SwiftUI has built it ("menu: …").
    private func traceMainMenu() {
        DispatchQueue.main.asyncAfter(deadline: .now() + options.openWindowAfter + 2.5) { [weak self] in
            self?.traceMenuNow()
        }
    }

    private func traceMenuNow() {
        do {
            guard let menu = NSApp.mainMenu else { trace("menu: none"); return }
            for top in menu.items {
                let titles = (top.submenu?.items ?? []).map { item -> String in
                    if item.isSeparatorItem { return "—" }
                    let m = item.keyEquivalentModifierMask
                    let mods = (m.contains(.option) ? "⌥" : "") + (m.contains(.shift) ? "⇧" : "") + (m.contains(.command) ? "⌘" : "")
                    return item.title + (item.keyEquivalent.isEmpty ? "" : " " + mods + item.keyEquivalent)
                }
                trace("menu: \(top.title): \(titles.joined(separator: " | "))")
            }
        }
    }

    // MARK: Dry run diagnostics

    private var stallTimer: Timer?
    private var stallLast = Date()
    private var stallWorst: Double = 0
    private var stallWindowStart = Date()

    /// Dry run only: measures how late a 50 ms main-thread timer fires and prints the worst delay
    /// of every 5 s window ("main thread: worst stall …"), to check the interface stays smooth.
    private func startStallMonitor() {
        stallLast = Date()
        stallWindowStart = stallLast
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.stallTick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        stallTimer = timer
    }

    private func stallTick() {
        let now = Date()
        let late = now.timeIntervalSince(stallLast) - 0.05
        stallLast = now
        stallWorst = max(stallWorst, late)
        if now.timeIntervalSince(stallWindowStart) >= 5 {
            let lines = state.logs.values.filter(\.isRunning).map { "\($0.cleaner.rawValue) \($0.lines.count + $0.droppedLines) lines" }
            trace("main thread: worst stall \(Int((stallWorst * 1000).rounded())) ms in the last 5 s\(lines.isEmpty ? "" : " (" + lines.joined(separator: ", ") + ")")")
            stallWorst = 0
            stallWindowStart = now
        }
    }

    // MARK: Observation

    private func observePhase() {
        let phase = withObservationTracking { state.phase } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.observePhase() } }
        }
        trace("phase: \(Self.describe(phase))")
    }

    /// Dry run: "preview: …" lines when a Preview starts and ends.
    private var lastPreviewTrace: String?
    private func observePreview() {
        let p = withObservationTracking { state.preview } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.observePreview() } }
        }
        guard let p else { return }
        let line: String
        if p.isRunning {
            line = "preview: running \(p.cleaners.map(\.rawValue).joined(separator: ",")) (\(p.results.count) done)"
        } else {
            let figures = p.cleaners.map { c in "\(c.rawValue)=\(p.results[c].map { Texts.previewAmount($0) } ?? "-")" }
            line = "preview: finished, \(Texts.previewTotal(p)) [\(figures.joined(separator: ", "))]; reviewed \(state.settings.cleaningReviewed)"
        }
        if line != lastPreviewTrace { lastPreviewTrace = line; trace(line) }
    }

    private func observeSettings() {
        let settings = withObservationTracking { state.settings } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.observeSettings() } }
        }
        threshold.set(settings.thresholdGB)
        if lastLaunchAtLogin != settings.launchAtLogin {
            lastLaunchAtLogin = settings.launchAtLogin
            syncLaunchAtLogin(settings.launchAtLogin)
        }
    }

    private func syncLaunchAtLogin(_ enabled: Bool) {
        if options.dryRun {
            trace("launch at login: skipped (dry run), setting is \(enabled)")
            return
        }
        let service = SMAppService.mainApp
        do {
            if enabled {
                if service.status != .enabled { try service.register() }
            } else {
                if service.status == .enabled || service.status == .requiresApproval { try service.unregister() }
            }
        } catch {
            state.lastError = "Could not \(enabled ? "turn on" : "turn off") launch at login: \(error.localizedDescription)"
            log.error("Launch at login: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Tracing

    func trace(_ message: String) {
        log.notice("\(message, privacy: .public)")
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }

    static func gb(_ bytes: Int64) -> String {
        String(format: "%.2f", ByteSize.gigabytes(bytes))
    }

    private static func describe(_ phase: Phase) -> String {
        switch phase {
        case .monitoring: return "monitoring"
        case .asking(let r):
            return "asking (busy: \(r.busy.map(\.rawValue).sorted().joined(separator: ",")))"
        case .cleaning(let trigger, let current):
            return "cleaning \(trigger.rawValue) step: \(current?.rawValue ?? "-")"
        case .cooldown(let until): return "cooldown until \(until)"
        case .snoozed(let until): return "snoozed until \(until)"
        }
    }
}
