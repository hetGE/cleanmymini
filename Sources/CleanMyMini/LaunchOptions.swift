import Foundation
import CleanCore
import CleanEngine

/// Launch flags. Test flags only take effect together with `--dry-run`.
struct LaunchOptions {
    var dryRun = false
    /// `--simulate-free-gb N`. Honoured with or without `--dry-run` (without it, cleaning is REAL).
    var simulatedFreeBytes: Int64? = nil
    /// `--probe-busy orbstack,pnpm` (dry run only).
    var probeBusy: Set<CleanerID> = []
    /// `--tick-seconds N` (dry run only).
    var tickSeconds: Double? = nil
    /// `--fake-permissions rootHelper,appFullDisk` (dry run only): listed items report needsAction,
    /// the rest granted. nil = real (read-only) checks.
    var fakePermissions: Set<PermissionID>? = nil
    /// Test flags given without `--dry-run`, ignored; reported on stderr.
    var ignored: [String] = []

    init(arguments: [String]) {
        dryRun = arguments.contains("--dry-run")
        simulatedFreeBytes = SystemDiskReader.simulatedFreeBytes(from: arguments)

        if let raw = Self.value(after: "--probe-busy", in: arguments) {
            if dryRun {
                probeBusy = Set(raw.split(separator: ",").compactMap {
                    CleanerID(rawValue: $0.trimmingCharacters(in: .whitespaces))
                })
            } else {
                ignored.append("--probe-busy")
            }
        }
        if let raw = Self.value(after: "--tick-seconds", in: arguments) {
            if dryRun {
                if let s = Double(raw), s > 0 { tickSeconds = s }
            } else {
                ignored.append("--tick-seconds")
            }
        }
        if let raw = Self.value(after: "--fake-permissions", in: arguments) {
            if dryRun {
                fakePermissions = Set(raw.split(separator: ",").compactMap {
                    PermissionID(rawValue: $0.trimmingCharacters(in: .whitespaces))
                })
            } else {
                ignored.append("--fake-permissions")
            }
        }
    }

    static func value(after flag: String, in arguments: [String]) -> String? {
        guard let i = arguments.firstIndex(of: flag), i + 1 < arguments.count else { return nil }
        return arguments[i + 1]
    }
}
