import CleanCore
import CleanRootProtocol
import Darwin
import Foundation
import ServiceManagement
import UserNotifications

/// Read-only check of everything macOS has to allow. Never prompts, registers or changes anything.
/// Every system lookup is injected so tests cover the mappings without touching the system.
public struct SystemPermissionChecker: PermissionChecking {

    // MARK: Lookup results

    /// Outcome of trying to list one directory.
    public enum Listing: Equatable, Sendable {
        case readable
        case missing                 // does not exist (nothing to clean there)
        case denied                  // EPERM / EACCES: privacy protection or file permissions
        case failed(Int32)           // any other errno; not a permission problem
    }

    public enum NotificationStatus: Equatable, Sendable {
        case authorized, provisional, notDetermined, denied
        case unavailable             // no bundle (swift test, bare executable): cannot be checked
    }

    public enum LoginItemStatus: Equatable, Sendable {
        case enabled, requiresApproval, notRegistered, notFound
    }

    // MARK: Details (the permission centre compares against these)

    public static let olderHelperDetail = "Helper is an older version; turn it off and on again"
    public static let unreachableDetail = "Helper is registered but not answering"
    public static let notificationsDeniedDetail = "Turned off in System Settings"

    // MARK: Dependencies

    let root: RootClient
    let listDirectory: @Sendable (String) -> Listing
    let notificationStatus: @Sendable () async -> NotificationStatus
    let loginItemStatus: @Sendable () -> LoginItemStatus
    let home: String
    let now: @Sendable () -> Date

    public init(root: RootClient,
                listDirectory: @escaping @Sendable (String) -> Listing = SystemPermissionChecker.listDirectory,
                notificationStatus: @escaping @Sendable () async -> NotificationStatus = SystemPermissionChecker.systemNotificationStatus,
                loginItemStatus: @escaping @Sendable () -> LoginItemStatus = SystemPermissionChecker.mainAppLoginItemStatus,
                home: String = SystemPermissionChecker.userHome,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.root = root
        self.listDirectory = listDirectory
        self.notificationStatus = notificationStatus
        self.loginItemStatus = loginItemStatus
        self.home = home
        self.now = now
    }

    // MARK: PermissionChecking

    public func check(settings: Settings) async -> PermissionReport {
        let (rootItem, helperEnabled) = await rootHelper()
        let helperDisk = helperEnabled
            ? await helperFullDisk()
            : PermissionItem(id: .helperFullDisk, state: .unknown)
        let items = [
            rootItem,
            helperDisk,
            appFullDisk(settings: settings),
            await notifications(),
            launchAtLogin(settings: settings),
        ]
        return PermissionReport(items: items, checkedAt: now())
    }

    // MARK: Items

    func rootHelper() async -> (PermissionItem, enabled: Bool) {
        switch await root.status() {
        case .enabled:
            return (PermissionItem(id: .rootHelper, state: .granted), true)
        case .requiresApproval:
            return (PermissionItem(id: .rootHelper, state: .waitingApproval), false)
        case .notRegistered:
            return (PermissionItem(id: .rootHelper, state: .needsAction), false)
        case .unreachable:
            // Registered and approved, but the version check failed: either no answer,
            // or a daemon from an older build speaking another protocol.
            if case .success(let v) = await root.daemonVersion(), v != CleanRootConstants.protocolVersion {
                return (PermissionItem(id: .rootHelper, state: .needsAction, detail: Self.olderHelperDetail), false)
            }
            return (PermissionItem(id: .rootHelper, state: .needsAction, detail: Self.unreachableDetail), false)
        }
    }

    func helperFullDisk() async -> PermissionItem {
        switch await root.checkAccess() {
        case .success(let access):
            if access.powerlogReadable && access.assetsReadable {
                return PermissionItem(id: .helperFullDisk, state: .granted)
            }
            let detail = access.detail.split(separator: "\n").first.map(String.init)
            return PermissionItem(id: .helperFullDisk, state: .needsAction,
                                  detail: detail ?? "The helper cannot list the folders it cleans")
        case .failure(let error):
            return PermissionItem(id: .helperFullDisk, state: .unknown,
                                  detail: "The helper did not answer the access check (\(error.message))")
        }
    }

    /// The user-level folders the Apple AI cleaner works in that macOS privacy-protects.
    var appleAIProtectedDirectories: [String] {
        let biome = "\(home)/Library/Biome"
        return [biome] + AppleAIUserPaths.biomeSubdirs.map { "\(biome)/\($0)" }
    }

    /// Needed for the Apple AI data (Biome) and for the Trash cleaner (macOS keeps ~/.Trash private).
    func appFullDisk(settings: Settings) -> PermissionItem {
        let appleAI = settings.enabledCleaners.contains(.appleAI), trash = settings.enabledCleaners.contains(.trash)
        guard appleAI || trash else {
            return PermissionItem(id: .appFullDisk, state: .notNeeded)
        }
        let dirs = (appleAI ? appleAIProtectedDirectories : []) + (trash ? ["\(home)/.Trash"] : [])
        for dir in dirs where listDirectory(dir) == .denied {
            return PermissionItem(id: .appFullDisk, state: .needsAction, detail: "Cannot list \(abbreviate(dir))")
        }
        return PermissionItem(id: .appFullDisk, state: .granted)
    }

    func notifications() async -> PermissionItem {
        switch await notificationStatus() {
        case .authorized, .provisional:
            return PermissionItem(id: .notifications, state: .granted)
        case .notDetermined:
            return PermissionItem(id: .notifications, state: .needsAction)
        case .denied:
            return PermissionItem(id: .notifications, state: .needsAction, detail: Self.notificationsDeniedDetail)
        case .unavailable:
            return PermissionItem(id: .notifications, state: .unknown, detail: "Not available outside the app bundle")
        }
    }

    func launchAtLogin(settings: Settings) -> PermissionItem {
        guard settings.launchAtLogin else { return PermissionItem(id: .launchAtLogin, state: .notNeeded) }
        switch loginItemStatus() {
        case .enabled: return PermissionItem(id: .launchAtLogin, state: .granted)
        case .requiresApproval: return PermissionItem(id: .launchAtLogin, state: .waitingApproval)
        case .notRegistered, .notFound: return PermissionItem(id: .launchAtLogin, state: .needsAction)
        }
    }

    func abbreviate(_ path: String) -> String {
        path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    // MARK: System lookups (defaults)

    public static var userHome: String {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir { return String(cString: dir) }
        return NSHomeDirectory()
    }

    /// opendir + one readdir. Read-only.
    @Sendable public static func listDirectory(_ path: String) -> Listing {
        guard let dir = opendir(path) else {
            let e = errno
            switch e {
            case ENOENT, ENOTDIR: return .missing
            case EPERM, EACCES: return .denied
            default: return .failed(e)
            }
        }
        defer { closedir(dir) }
        errno = 0
        if readdir(dir) == nil, errno != 0 {
            let e = errno
            return (e == EPERM || e == EACCES) ? .denied : .failed(e)
        }
        return .readable
    }

    /// UNUserNotificationCenter crashes in a process without a bundle identifier,
    /// so this is guarded the same way UserNotifier is.
    @Sendable public static func systemNotificationStatus() async -> NotificationStatus {
        guard Bundle.main.bundleIdentifier != nil else { return .unavailable }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized: return .authorized
        case .provisional: return .provisional
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        @unknown default: return .notDetermined
        }
    }

    @Sendable public static func mainAppLoginItemStatus() -> LoginItemStatus {
        switch SMAppService.mainApp.status {
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        case .notRegistered: return .notRegistered
        case .notFound: return .notFound
        @unknown default: return .notRegistered
        }
    }
}
