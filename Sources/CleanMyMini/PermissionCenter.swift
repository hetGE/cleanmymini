import Foundation
import AppKit
import ServiceManagement
import UserNotifications
import CleanCore
import CleanEngine
import CleanRunner

/// Owns the permission checker, publishes `state.permissions`, and starts the fix for each item.
/// In dry-run mode the checks still run (read-only) but no fix registers, prompts, opens or changes anything.
@MainActor
final class PermissionCenter: PermissionActions {
    static let fullDiskAccessURLs = [
        URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles")!,
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!,
    ]
    static let notificationSettingsURL =
        URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(AppIdentity.bundleID)")!

    /// Background re-check interval while the permissions window is closed. The window itself
    /// asks for a refresh every 2 s while it is open (PermissionsView), and the popover on appear.
    static let backgroundInterval: Double = 60

    private let state: AppState
    private let checker: PermissionChecking
    private let dryRun: Bool
    private let trace: (String) -> Void
    weak var coordinator: Coordinator?

    private var checking = false
    private var loop: Task<Void, Never>?
    private var lastLogged: [PermissionItem]?

    init(state: AppState, checker: PermissionChecking, dryRun: Bool, trace: @escaping (String) -> Void) {
        self.state = state
        self.checker = checker
        self.dryRun = dryRun
        self.trace = trace
    }

    func start() {
        guard loop == nil else { return }
        refreshPermissions()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(Self.backgroundInterval * 1_000_000_000))
                self?.refreshPermissions()
            }
        }
    }

    // MARK: PermissionActions

    func refreshPermissions() {
        guard !checking else { return }      // one check at a time; the next tick picks up changes
        checking = true
        let settings = state.settings
        let checker = self.checker
        Task {
            let report = await checker.check(settings: settings)
            self.publish(report)
            self.checking = false
        }
    }

    func fix(_ id: PermissionID) {
        let item = state.permissions?[id] ?? PermissionItem(id: id, state: .needsAction)
        if dryRun {
            trace("dry run: permission fix \(id.rawValue) (\(item.state.rawValue)): would \(Self.describeFix(item)); nothing changed")
            return
        }
        switch id {
        case .rootHelper:
            if item.state == .waitingApproval {
                SMAppService.openSystemSettingsLoginItems()
            } else {
                enableRootHelper(reinstall: item.detail == SystemPermissionChecker.olderHelperDetail
                                     || item.detail == SystemPermissionChecker.unreachableDetail)
            }
        case .helperFullDisk, .appFullDisk:
            openFirst(Self.fullDiskAccessURLs, what: "Full Disk Access settings")
        case .notifications:
            if item.detail == nil {
                requestNotificationPermission()
            } else {
                openFirst([Self.notificationSettingsURL], what: "Notification settings")
            }
        case .launchAtLogin:
            enableLaunchAtLogin()
        }
    }

    func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    // MARK: Fixes

    /// Remembered so that a helper the user turned on is put back if a re-registration is
    /// interrupted (for example by quitting between the unregister and the register).
    static let helperWantedKey = "rootHelperWanted"

    private var enablingHelper = false

    private func enableRootHelper(reinstall: Bool) {
        guard !enablingHelper else { return }
        enablingHelper = true
        UserDefaults.standard.set(true, forKey: Self.helperWantedKey)
        Task { @MainActor in
            defer { self.enablingHelper = false }
            let service = SMAppService.daemon(plistName: AppIdentity.daemonPlistName)
            if reinstall {
                do { try await service.unregister() }
                catch { self.trace("permissions: unregistering the old helper: \(error.localizedDescription)") }
            }
            // launchd can still be tearing the old job down; a register straight after an
            // unregister fails now and then, so try a few times.
            var lastError: Error?
            for attempt in 1...5 {
                do {
                    try service.register()
                    lastError = nil
                    break
                } catch {
                    lastError = error
                    self.trace("permissions: register attempt \(attempt) failed: \(error.localizedDescription) (status \(service.status.rawValue))")
                    if service.status == .requiresApproval || service.status == .enabled { lastError = nil; break }
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
            }
            if let lastError {
                self.state.lastError = "Could not enable the root helper: \(lastError.localizedDescription)"
                self.refreshPermissions()
                return
            }
            if service.status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
            }
            self.state.lastError = nil
            self.refreshPermissions()
            self.coordinator?.refreshEstimates(force: true)
        }
    }

    private func enableLaunchAtLogin() {
        let service = SMAppService.mainApp
        do {
            try service.register()
        } catch {
            if service.status != .requiresApproval {
                state.lastError = "Could not turn on launch at login: \(error.localizedDescription)"
            }
        }
        if service.status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
        }
        refreshPermissions()
    }

    /// The one place that may show the system prompt, and only after the user's click.
    private func requestNotificationPermission() {
        guard Bundle.main.bundleIdentifier != nil else {
            state.lastError = "Notifications are not available outside the app bundle"
            return
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { [weak self] _, error in
            Task { @MainActor in
                if let error { self?.state.lastError = "Could not ask for notifications: \(error.localizedDescription)" }
                self?.refreshPermissions()
            }
        }
    }

    private func openFirst(_ urls: [URL], what: String) {
        for url in urls where NSWorkspace.shared.open(url) { return }
        state.lastError = "Could not open \(what). Open System Settings and look for it there."
    }

    // MARK: Publishing

    private var isCleaning: Bool { if case .cleaning = state.phase { return true } else { return false } }

    /// The one automatic fix: a helper left running from an older copy of the app is replaced
    /// without asking, once per launch. It was already approved; this only restarts it.
    private var replacedOldHelper = false
    /// The first launch after an update (0.8): a helper that is registered but does not answer
    /// (launchd still holds the old job) is re-registered once, as an older one is.
    private var afterUpdate = false

    /// Called once on the first launch of a newer version.
    func recheckAfterUpdate() {
        afterUpdate = true
        trace("permissions: first launch of this version; checking the root helper")
        refreshPermissions()
    }

    private func publish(_ report: PermissionReport) {
        let previous = state.permissions
        state.permissions = report
        if !dryRun, !replacedOldHelper,
           report[.rootHelper]?.detail == SystemPermissionChecker.olderHelperDetail
               || (afterUpdate && UserDefaults.standard.bool(forKey: Self.helperWantedKey)
                   && report[.rootHelper]?.detail == SystemPermissionChecker.unreachableDetail),
           !isCleaning {
            replacedOldHelper = true
            trace("permissions: root helper is an older version or not answering after an update; re-registering it")
            enableRootHelper(reinstall: true)
        } else if !dryRun, !replacedOldHelper, !isCleaning,
                  UserDefaults.standard.bool(forKey: Self.helperWantedKey),
                  report[.rootHelper]?.state == .needsAction, report[.rootHelper]?.detail == nil {
            // Turned on earlier but not registered now: an interrupted re-registration. Put it back once.
            replacedOldHelper = true
            trace("permissions: root helper was on but is not registered; registering it again")
            enableRootHelper(reinstall: false)
        }
        if lastLogged != report.items {
            lastLogged = report.items
            trace("permissions: " + Self.describe(report))
        }
        // The helper just became usable (e.g. the switch was flipped in System Settings):
        // let the coordinator pick up the new status and estimate the rows it skipped.
        if let previous, previous[.rootHelper]?.state != .granted, report[.rootHelper]?.state == .granted {
            coordinator?.refreshEstimates(force: true)
        }
    }

    static func describe(_ report: PermissionReport) -> String {
        report.items.map { item in
            "\(item.id.rawValue)=\(item.state.rawValue)" + (item.detail.map { " (\($0))" } ?? "")
        }.joined(separator: ", ")
    }

    static func describeFix(_ item: PermissionItem) -> String {
        switch (item.id, item.state) {
        case (.rootHelper, .waitingApproval): return "open Login Items settings"
        case (.rootHelper, _): return "register the root helper and open Login Items settings if approval is needed"
        case (.helperFullDisk, _), (.appFullDisk, _): return "open \(fullDiskAccessURLs[0].absoluteString)"
        case (.notifications, _):
            return item.detail == nil ? "ask for notification permission" : "open \(notificationSettingsURL.absoluteString)"
        case (.launchAtLogin, _): return "register the app as a login item"
        }
    }
}

/// Dry run + `--fake-permissions`: the listed items need action, everything else is granted.
struct FakePermissionChecker: PermissionChecking {
    let outstanding: Set<PermissionID>

    func check(settings: Settings) async -> PermissionReport {
        let items = PermissionID.allCases.map { id -> PermissionItem in
            guard outstanding.contains(id) else { return PermissionItem(id: id, state: .granted) }
            switch id {
            case .helperFullDisk:
                return PermissionItem(id: id, state: .needsAction,
                                      detail: "Dry run: cannot list /private/var/db/powerlog/Library/PerfPowerTelemetry/BackgroundProcessing")
            case .appFullDisk:
                return PermissionItem(id: id, state: .needsAction, detail: "Dry run: cannot list ~/Library/Biome")
            default:
                return PermissionItem(id: id, state: .needsAction)
            }
        }
        return PermissionReport(items: items, checkedAt: Date())
    }
}
