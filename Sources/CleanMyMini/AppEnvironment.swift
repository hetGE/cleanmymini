import Foundation
import AppKit
import Observation
import ServiceManagement
import os
import CleanCore
import CleanEngine
import CleanRunner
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

    static let dryRunDefaultsSuite = "com.hetge.CleanMyMini.dryrun"

    let options: LaunchOptions
    let state = AppState()
    let coordinator: Coordinator
    let permissions: PermissionCenter
    private let log = Logger(subsystem: AppIdentity.bundleID, category: "app")
    private let threshold: ThresholdBox
    private var started = false
    /// Status item + popover + windows; created at launch.
    private(set) var menuBar: MenuBarController?
    private var lastLaunchAtLogin: Bool?

    private init(options: LaunchOptions) {
        self.options = options
        let state = self.state
        let dryRun = options.dryRun

        // Stores
        let settingsStore: UserDefaultsSettingsStore
        let historyStore: FileHistoryStore
        let logStore: LogStoring
        if dryRun {
            let suite = UserDefaults(suiteName: Self.dryRunDefaultsSuite) ?? .standard
            settingsStore = UserDefaultsSettingsStore(defaults: suite)
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("CleanMyMini-dryrun", isDirectory: true)
            historyStore = FileHistoryStore(directory: dir)
            logStore = InMemoryLogStore()          // dry runs never overwrite the real logs
        } else {
            settingsStore = UserDefaultsSettingsStore()
            historyStore = FileHistoryStore()
            logStore = FileLogStore()              // ~/Library/Application Support/CleanMyMini/logs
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
        let probe: ActivityProbing = (dryRun && !options.probeBusy.isEmpty)
            ? FakeBusyProbe(busy: options.probeBusy)
            : SystemActivityProbe()

        // Runner
        let scripts = Bundle.main.resourceURL!.appendingPathComponent("scripts", isDirectory: true)
        let realRunner = ScriptRunner(scriptsDirectory: scripts, rootClient: XPCRootClient())
        let runner: CleanerRunning = dryRun
            ? DryRunRunner(real: realRunner, disk: simulated, currentEstimate: { state.estimates[$0] },
                           fastLines: options.dryRunLogLines, failing: options.dryRunFail,
                           unavailable: options.dryRunUnavailable)
            : realRunner

        // Clock
        let clock: CleanCore.Clock = (dryRun && options.tickSeconds != nil)
            ? FixedTickClock(seconds: options.tickSeconds!)
            : SystemClock()

        // Notifier: answers route to the coordinator, created just below.
        weak var weakCoordinator: Coordinator?
        let notifier = UserNotifier(onAnswer: { answer in weakCoordinator?.answer(answer) },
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
                                      logStore: logStore, notifier: notifier, clock: clock,
                                      registerDaemon: register, unregisterDaemon: unregister)
        weakCoordinator = coordinator
        self.coordinator = coordinator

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
            if let r = options.reopenPopoverAfter { msg += " Popover reopens after \(r) s." }
            if !options.openWindows.isEmpty { msg += " Opens windows: \(options.openWindows.joined(separator: ","))." }
            if let n = options.dryRunLogLines { msg += " \(n) log lines per cleaner at \(Int(DryRunRunner.fastRate)) lines/s." }
            if !options.dryRunFail.isEmpty { msg += " Failing: \(options.dryRunFail.map(\.rawValue).sorted().joined(separator: ","))." }
            if !options.dryRunUnavailable.isEmpty { msg += " Unavailable: \(options.dryRunUnavailable.map(\.rawValue).sorted().joined(separator: ","))." }
            if let c = options.openLog { msg += " Opens the log of \(c.rawValue) after \(Int(options.openWindowAfter)) s." }
            if let c = options.runSingle { msg += " Runs \(c.rawValue) alone after \(Int(options.runSingleAfter)) s." }
            if let q = options.settingsSearch { msg += " Settings search: \(q)." }
            if let r = options.settingsReveal { msg += " Settings reveals \(r)." }
            if options.settingsCheck { msg += " Settings self-check." }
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

        // The binary run outside its bundle has no LSUIElement key: stay out of the Dock anyway.
        NSApp.setActivationPolicy(.accessory)
        switch options.appearance {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: break
        }
        // The Icon setting is a UI preference outside CleanCore's Settings; a dry run keeps it in
        // the dry-run suite so it never changes the real app's choice.
        let iconPreference = IconPreference(defaults: options.dryRun
            ? (UserDefaults(suiteName: Self.dryRunDefaultsSuite) ?? .standard) : .standard)
        if let raw = options.iconDevice {
            if let choice = IconPreference.parse(raw) { iconPreference.choice = choice } else { trace("--icon-device: unknown Mac \(raw)") }
        }
        trace("icon: \(iconPreference.device.rawValue) (\(iconPreference.choice?.rawValue ?? "automatic"); this Mac: \(MacKind.current.rawValue), product \(SystemModel.productName() ?? "?"), model \(SystemModel.hardwareModel() ?? "?"))")
        let menuBar = MenuBarController(state: state, actions: coordinator, permissions: permissions,
                                        iconPreference: iconPreference,
                                        quit: { NSApp.terminate(nil) },
                                        trace: options.dryRun ? { [weak self] in self?.trace($0) } : nil)
        self.menuBar = menuBar
        if let tab = options.settingsTab {
            if let pane = SettingsPane(argument: tab) { menuBar.windows.settingsNavigation.open(pane) } else { trace("--settings-tab: unknown pane \(tab)") }
        }
        if let query = options.settingsSearch { menuBar.windows.settingsNavigation.query = query }
        if !options.dryRunUnavailable.contains(.mole) {
            let runner = ScriptRunner(scriptsDirectory: scripts, rootClient: XPCRootClient())
            Task { menuBar.windows.toolInfo.moleDescription = await runner.moleDescription() }
        }
        if options.iconTour { menuBar.startIconTour() }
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
        if options.settingsCheck {
            let checkTrace: (String) -> Void = { [weak self] in self?.trace($0) }
            DispatchQueue.main.asyncAfter(deadline: .now() + options.openWindowAfter + 1.5) {
                SettingsCheck(windows: menuBar.windows, trace: checkTrace).run()
            }
        }
        if let cleaner = options.openLog {
            DispatchQueue.main.asyncAfter(deadline: .now() + options.openWindowAfter) {
                menuBar.windows.showLog(LogWindowRequest(cleaner: cleaner))
            }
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
        if options.dryRun { startStallMonitor() }

        observePhase()
        observeSettings()
        coordinator.start()
        permissions.start()
    }

    /// The app menu's "About CleanMyMini": Settings › About.
    func showAbout() { menuBar?.windows.showSettings(.about) }

    /// The app menu's "Settings…" (⌘,).
    func showSettings() { menuBar?.windows.showSettings() }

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
        String(format: "%.2f", Double(bytes) / 1_073_741_824)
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
