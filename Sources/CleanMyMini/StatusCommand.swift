import Foundation
import CleanCore
import CleanEngine
import CleanRunner
import CleanRootProtocol
import CleanUI

/// `CleanMyMini --print-status`: prints a read-only report and exits, before any interface,
/// status item or engine exists. It reads settings, history and the disk, runs the permission
/// checks (which never prompt or register), asks the root helper for its version (the harmless
/// handshake verb), and looks for developer tools. It writes, registers, deletes and launches
/// nothing, and it does not disturb a copy of the app that is already running.
///
/// With `--dry-run` it reads the dry-run settings suite and honours `--detect`.
enum StatusCommand {
    static func runAndExit(arguments: [String]) -> Never {
        let box = OutputBox()
        Task.detached {
            let text = await collect(arguments: arguments).render()
            box.set(text)
        }
        // The XPC and notification-centre replies need the main run loop turning.
        while box.get() == nil {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        FileHandle.standardOutput.write(Data(box.get()!.utf8))
        exit(0)
    }

    static func collect(arguments: [String]) async -> StatusReport {
        let dryRun = arguments.contains("--dry-run")
        let suiteName = dryRun ? "com.hetge.CleanMyMini.dryrun" : AppIdentity.bundleID
        let defaults = dryRun ? (UserDefaults(suiteName: suiteName) ?? .standard) : .standard
        let store = UserDefaultsSettingsStore(defaults: defaults)
        let settings = store.load()
        CleanerRegistry.install(settings.customCleaners)
        let historyDirectory = dryRun
            ? FileManager.default.temporaryDirectory.appendingPathComponent("CleanMyMini-dryrun", isDirectory: true)
            : FileHistoryStore.defaultDirectory
        let history = FileHistoryStore(directory: historyDirectory).recent(limit: 10_000).count

        let info = Bundle.main.infoDictionary ?? [:]
        let home = SystemPermissionChecker.userHome

        // Root helper: the read-only version verb, timed.
        let client = XPCRootClient()
        let start = Date()
        let ping: StatusReport.HelperPing
        switch await client.daemonVersion() {
        case .success(let v): ping = .answered(version: v, milliseconds: Int(Date().timeIntervalSince(start) * 1000))
        case .failure(let e): ping = .failed(e.message)
        }
        let permissions = await SystemPermissionChecker(root: client).check(settings: settings)

        let detected: Detected
        if dryRun, let raw = LaunchOptions.value(after: "--detect", in: arguments) {
            detected = await FakeDetector(tools: LaunchOptions.parseTools(raw)).detect()
        } else {
            detected = ToolDetector(home: home).detectNow()
        }
        var unavailable: [CleanerID: String] = [:]
        for c in CleanerID.allCases { if let why = detected.unavailableReason(c) { unavailable[c] = why } }

        let keys = await MainActor.run { (UIPreferences.iconDeviceKey, UIPreferences.iconStyleKey, UIPreferences.visibilityKey) }
        let interface: [(String, String)] = [
            ("icon", defaults.string(forKey: keys.0) ?? "default"),
            ("app icon style", defaults.string(forKey: keys.1) ?? "default"),
            ("show in", defaults.string(forKey: keys.2) ?? "default"),
        ]
        return StatusReport(
            version: info["CFBundleShortVersionString"] as? String ?? "?",
            build: info["CFBundleVersion"] as? String ?? "?",
            settingsSource: suiteName,
            disk: try? SystemDiskReader().read(),
            permissions: permissions,
            helperPing: ping,
            expectedProtocol: CleanRootConstants.protocolVersion,
            detected: detected,
            unavailable: unavailable,
            settings: settings,
            hasSavedSettings: store.hasSavedSettings,
            historyCount: history,
            welcomeDone: defaults.bool(forKey: WelcomeRules.doneKey),
            interface: interface,
            home: home)
    }
}

private final class OutputBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?
    func set(_ v: String) { lock.lock(); value = v; lock.unlock() }
    func get() -> String? { lock.lock(); defer { lock.unlock() }; return value }
}
