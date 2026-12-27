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
    private var lastLaunchAtLogin: Bool?

    private init(options: LaunchOptions) {
        self.options = options
        let state = self.state
        let dryRun = options.dryRun

        // Stores
        let settingsStore: UserDefaultsSettingsStore
        let historyStore: FileHistoryStore
        if dryRun {
            let suite = UserDefaults(suiteName: Self.dryRunDefaultsSuite) ?? .standard
            settingsStore = UserDefaultsSettingsStore(defaults: suite)
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("CleanMyMini-dryrun", isDirectory: true)
            historyStore = FileHistoryStore(directory: dir)
        } else {
            settingsStore = UserDefaultsSettingsStore()
            historyStore = FileHistoryStore()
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
            ? DryRunRunner(real: realRunner, disk: simulated, currentEstimate: { state.estimates[$0] })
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
                do {
                    try RootDaemonRegistration.unregister()
                } catch {
                    state.lastError = "Could not remove the root helper: \(error.localizedDescription)"
                }
            }
        }

        let coordinator = Coordinator(state: state, disk: disk, probe: probe, runner: runner,
                                      settingsStore: settingsStore, history: historyStore,
                                      notifier: notifier, clock: clock,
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

        observePhase()
        observeSettings()
        coordinator.start()
        permissions.start()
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
