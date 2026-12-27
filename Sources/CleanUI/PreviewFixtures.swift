import Foundation
import SwiftUI
import CleanCore

/// Populated states for previews, screenshots and clicking through the interface without the engine.
@MainActor
public enum PreviewFixtures {
    static let gb: Int64 = 1_073_741_824
    static let mb: Int64 = 1_048_576
    static let total: Int64 = 228 * gb + 300 * mb

    static func base(free: Int64) -> AppState {
        let s = AppState()
        s.disk = DiskReading(freeBytes: free, totalBytes: total)
        s.estimates = [.powerlog: 1_932 * mb, .appleAI: Int64(4.6 * Double(gb)), .pnpm: 240 * mb, .orbstack: Int64(8.1 * Double(gb))]
        var a = ActivityReport()
        a.orbStackRunning = false
        a.agentSessions = ["Claude Code"]
        s.activity = a
        s.rootDaemon = .enabled
        s.history = [sampleRecord()]
        s.permissions = permissionsAllGranted()
        return s
    }

    // MARK: Permissions

    static func report(_ items: [PermissionItem]) -> PermissionReport {
        PermissionReport(items: items, checkedAt: Date())
    }

    public static func permissionsAllGranted() -> PermissionReport {
        report(PermissionID.allCases.map { PermissionItem(id: $0, state: .granted) })
    }

    /// Fresh install: nothing set up yet.
    public static func permissionsNothingGranted() -> PermissionReport {
        report([
            PermissionItem(id: .rootHelper, state: .needsAction),
            PermissionItem(id: .helperFullDisk, state: .unknown),
            PermissionItem(id: .appFullDisk, state: .needsAction, detail: "Cannot list ~/Library/Biome"),
            PermissionItem(id: .notifications, state: .needsAction),
            PermissionItem(id: .launchAtLogin, state: .needsAction),
        ])
    }

    /// Helper registered and waiting for the switch in Login Items; app disk access missing.
    public static func permissionsWaiting() -> PermissionReport {
        report([
            PermissionItem(id: .rootHelper, state: .waitingApproval),
            PermissionItem(id: .helperFullDisk, state: .unknown),
            PermissionItem(id: .appFullDisk, state: .needsAction, detail: "Cannot list ~/Library/Biome/streams"),
            PermissionItem(id: .notifications, state: .granted),
            PermissionItem(id: .launchAtLogin, state: .granted),
        ])
    }

    public static func permissionsState(_ report: PermissionReport) -> AppState {
        let s = monitoring()
        s.permissions = report
        return s
    }

    /// Monitoring with the helper not enabled: the popover shows the permissions notice.
    public static func monitoringPermissionsMissing() -> AppState {
        let s = base(free: Int64(40.0 * Double(gb)))
        s.rootDaemon = .notRegistered
        s.permissions = report([
            PermissionItem(id: .rootHelper, state: .needsAction),
            PermissionItem(id: .helperFullDisk, state: .unknown),
            PermissionItem(id: .appFullDisk, state: .granted),
            PermissionItem(id: .notifications, state: .granted),
            PermissionItem(id: .launchAtLogin, state: .needsAction),
        ])
        return s
    }

    public static func sampleRecord(daysAgo: Double = 1) -> RunRecord {
        RunRecord(date: Date().addingTimeInterval(-daysAgo * 86_400), trigger: .automatic,
                  freeBytesBefore: Int64(4.1 * Double(gb)), freeBytesAfter: Int64(18.3 * Double(gb)),
                  results: [
                    CleanerResult(cleaner: .powerlog, outcome: .success, freedBytes: 1_900 * mb, seconds: 4),
                    CleanerResult(cleaner: .appleAI, outcome: .success, freedBytes: Int64(4.4 * Double(gb)), seconds: 12),
                    CleanerResult(cleaner: .pnpm, outcome: .skipped("in use"), seconds: 0),
                    CleanerResult(cleaner: .orbstack, outcome: .success, freedBytes: Int64(7.9 * Double(gb)), seconds: 40),
                  ])
    }

    public static func monitoring() -> AppState {
        base(free: Int64(56.0 * Double(gb)))
    }

    public static func warning() -> AppState {
        base(free: Int64(8.2 * Double(gb)))
    }

    public static func asking() -> AppState {
        let s = base(free: Int64(3.1 * Double(gb)))
        var a = ActivityReport()
        a.orbStackRunning = true
        a.runningContainers = 3
        a.agentSessions = ["Claude Code", "Codex"]
        a.busy = [.orbstack]
        a.reasons = [.orbstack: "3 containers are running, started by Claude Code"]
        s.activity = a
        s.phase = .asking(a)
        for id in CleanerID.allCases { s.steps[id] = a.busy.contains(id) ? .held(a.reasons[id] ?? "") : .pending }
        return s
    }

    public static func cleaning() -> AppState {
        let s = base(free: Int64(9.4 * Double(gb)))
        s.phase = .cleaning(.automatic, current: .pnpm)
        s.steps = [.powerlog: .done(freedBytes: 1_900 * mb), .appleAI: .done(freedBytes: Int64(4.4 * Double(gb))),
                   .pnpm: .running, .orbstack: .pending]
        s.freedThisRun = Int64(6.3 * Double(gb))
        s.logTail = [
            "==> clean-appleai.sh --full",
            "removed /System/Library/AssetsV2/com_apple_MobileAsset_UAF_FM_GenerativeModels (3.9G)",
            "removed ~/Library/Caches/com.apple.siri.inference (412M)",
            "==> clean-pnpm.sh",
            "pnpm store path: /Users/me/Library/pnpm/store/v10",
            "Removed 18,214 files",
            "Removed 1,203 packages",
            "pruning metadata cache…",
        ]
        return s
    }

    public static func cooldown() -> AppState {
        let s = base(free: Int64(21.7 * Double(gb)))
        s.phase = .cooldown(until: Date().addingTimeInterval(3 * 3600))
        s.steps = [.powerlog: .done(freedBytes: 1_900 * mb), .appleAI: .done(freedBytes: Int64(4.4 * Double(gb))),
                   .pnpm: .skipped("in use"), .orbstack: .failed("exit 1")]
        return s
    }

    public static func snoozed() -> AppState {
        let s = base(free: Int64(3.4 * Double(gb)))
        s.phase = .snoozed(until: Date().addingTimeInterval(30 * 60))
        return s
    }

    public static func daemonNotEnabled() -> AppState {
        let s = base(free: Int64(12.5 * Double(gb)))
        s.rootDaemon = .notRegistered
        s.permissions = permissionsNothingGranted()
        s.settings.enabledCleaners.remove(.pnpm)
        s.lastError = "Couldn't read OrbStack status: orbctl not found"
        return s
    }
}

/// Fake engine: mutates the state plausibly so the interface can be clicked through.
@MainActor
public final class MockActions: AppActions {
    public let state: AppState
    private var task: Task<Void, Never>?
    /// Seconds per simulated step.
    public var stepSeconds: Double

    public init(state: AppState, stepSeconds: Double = 2) {
        self.state = state
        self.stepSeconds = stepSeconds
    }

    public func cleanAllNow() {
        if let a = state.activity, a.isActive {
            state.phase = .asking(a)
            for id in CleanerID.allCases { state.steps[id] = a.busy.contains(id) ? .held(a.reasons[id] ?? "") : .pending }
            return
        }
        start(state.settings.enabledCleaners, trigger: .manual)
    }

    public func runSingle(_ cleaner: CleanerID) {
        start([cleaner], trigger: .manual)
    }

    public func answer(_ answer: UserAnswer) {
        guard case .asking(let report) = state.phase else { return }
        switch answer {
        case .cleanEverything:
            start(state.settings.enabledCleaners, trigger: .automatic)
        case .skipBusy:
            start(state.settings.enabledCleaners.subtracting(report.busy), trigger: .automatic,
                  skipped: report.busy)
        case .notNow:
            for id in CleanerID.allCases { state.steps[id] = .idle }
            state.phase = .snoozed(until: Date().addingTimeInterval(state.settings.snoozeMinutes * 60))
        }
    }

    public func stopAfterCurrentStep() { state.stopRequested = true }

    public func updateSettings(_ settings: CleanCore.Settings) { state.settings = settings }

    public func refreshEstimates() {}

    public func registerRootDaemon() { state.rootDaemon = .requiresApproval }

    public func unregisterRootDaemon() { state.rootDaemon = .notRegistered }

    private func start(_ run: Set<CleanerID>, trigger: RunTrigger, skipped: Set<CleanerID> = []) {
        task?.cancel()
        let order = CleanerID.allCases.filter(run.contains)
        for id in CleanerID.allCases {
            if run.contains(id) { state.steps[id] = .pending }
            else if skipped.contains(id) { state.steps[id] = .skipped("in use") }
            else { state.steps[id] = .idle }
        }
        state.freedThisRun = 0
        state.stopRequested = false
        state.logTail = []
        let before = state.disk?.freeBytes ?? 0
        task = Task { [weak self] in
            guard let self else { return }
            var results: [CleanerResult] = []
            for id in order {
                if self.state.stopRequested { self.state.steps[id] = .skipped("stopped"); continue }
                self.state.phase = .cleaning(trigger, current: id)
                self.state.steps[id] = .running
                for i in 1...4 {
                    self.state.logTail.append("[\(id.rawValue)] working… \(i)/4")
                    try? await Task.sleep(nanoseconds: UInt64(self.stepSeconds / 4 * 1e9))
                    if Task.isCancelled { return }
                }
                let freed = self.state.estimates[id] ?? 500 * PreviewFixtures.mb
                self.state.steps[id] = .done(freedBytes: freed)
                self.state.freedThisRun += freed
                if var d = self.state.disk { d.freeBytes += freed; self.state.disk = d }
                results.append(CleanerResult(cleaner: id, outcome: .success, freedBytes: freed, seconds: self.stepSeconds))
            }
            let record = RunRecord(date: Date(), trigger: trigger, freeBytesBefore: before,
                                   freeBytesAfter: self.state.disk?.freeBytes ?? before, results: results)
            self.state.history.insert(record, at: 0)
            self.state.stopRequested = false
            self.state.phase = .cooldown(until: Date().addingTimeInterval(self.state.settings.cooldownHours * 3600))
        }
    }
}

/// Fake permission centre for previews and snapshots: fixes flip the item one step forward.
@MainActor
public final class MockPermissionActions: PermissionActions {
    public let state: AppState
    public private(set) var log: [String] = []

    public init(state: AppState) { self.state = state }

    public func refreshPermissions() {
        log.append("refresh")
        if var r = state.permissions { r.checkedAt = Date(); state.permissions = r }
    }

    public func fix(_ id: PermissionID) {
        log.append("fix \(id.rawValue)")
        guard var r = state.permissions, let i = r.items.firstIndex(where: { $0.id == id }) else { return }
        r.items[i].state = (id == .rootHelper && r.items[i].state == .needsAction) ? .waitingApproval : .granted
        r.items[i].detail = nil
        state.permissions = r
    }

    public func revealAppInFinder() { log.append("reveal") }
}
