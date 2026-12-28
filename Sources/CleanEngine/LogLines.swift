import Foundation
import CleanCore

/// The lines the engine itself writes into a cleaner's log (first and last line, skip lines),
/// so a saved log reads on its own.
public enum LogLines {
    /// "Started 27 Dec 2026 at 14:35:03 (manual run)".
    public static func started(_ date: Date, trigger: RunTrigger, timeZone: TimeZone = .current) -> String {
        "Started \(stamp(date, timeZone: timeZone)) (\(runName(trigger)))"
    }

    /// "Finished in 7.0 s: freed 2.1 GB", "Failed after 1.3 s: exit 1", "Skipped after 0.2 s: root daemon not enabled".
    public static func finished(_ outcome: CleanerOutcome, seconds: Double, freedBytes: Int64) -> String {
        let d = duration(seconds)
        switch outcome {
        case .success: return "Finished in \(d): freed \(bytes(freedBytes))"
        case .failed(let why): return why.isEmpty ? "Failed after \(d)" : "Failed after \(d): \(why)"
        case .skipped(let why): return why.isEmpty ? "Skipped after \(d)" : "Skipped after \(d): \(why)"
        }
    }

    /// One line for a cleaner that was part of a run but did not run.
    /// "Skipped 27 Dec 2026 at 14:35:03 (manual run): it is turned off in Settings."
    public static func notRun(_ reason: String, at date: Date, trigger: RunTrigger, timeZone: TimeZone = .current) -> String {
        "Skipped \(stamp(date, timeZone: timeZone)) (\(runName(trigger))): \(reason)"
    }

    /// Why a cleaner was skipped without running, for the line above.
    public static func explanation(for reason: String) -> String {
        switch reason {
        case "in use": "it was in use and you chose to skip the busy cleaners."
        case "disabled": "it is turned off in Settings."
        case "stopped": "you stopped the run before this step."
        case "target reached": "free space reached the target in Settings before this step."
        case notRunByHandYet: "a command you added joins automatic cleaning once you have run it by hand (its row’s run button)."
        default: reason.hasPrefix("would free less than") ? "its estimate is under the minimum you set (\(reason))." : reason
        }
    }

    /// Reason of a custom command left out of automatic cleaning.
    public static let notRunByHandYet = "not run by hand yet"

    /// "would free less than 200 MB" (decimal, as the minimums are chosen).
    public static func underMinimum(_ bytes: Int64) -> String {
        let b = Double(bytes)
        let size = b >= 1e9 ? String(format: "%g GB", (b / 1e8).rounded() / 10) : String(format: "%.0f MB", b / 1e6)
        return "would free less than \(size)"
    }

    /// "Preview 27 Dec 2026 at 14:35:03: nothing is deleted."
    public static func previewStarted(_ date: Date, timeZone: TimeZone = .current) -> String {
        "Preview \(stamp(date, timeZone: timeZone)): nothing is deleted."
    }

    /// "In use: 2 containers are running. A clean would ask before this step."
    public static func previewBusy(_ reason: String) -> String {
        var r = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        if let last = r.last, !".!?".contains(last) { r += "." }
        return "In use: \(r) A clean would ask before this step."
    }

    /// Last line of a cleaner's preview: "Preview finished in 3.1 s: would free about 3.5 GB",
    /// "… would free at least 783 MB", "… up to 6.7 GB", "… a clean would skip this step (root daemon not enabled)",
    /// "Preview failed after 1.0 s: exit code 1".
    public static func previewFinished(_ r: PreviewResult, seconds: Double) -> String {
        let d = duration(seconds)
        switch r.outcome {
        case .success:
            guard let b = r.bytes else { return "Preview finished in \(d): could not measure what a clean would free" }
            return "Preview finished in \(d): would free \(previewAmount(b, r.bound))"
        case .skipped(let why):
            return why.isEmpty ? "Preview finished in \(d): a clean would skip this step"
                               : "Preview finished in \(d): a clean would skip this step (\(why))"
        case .failed(let why): return why.isEmpty ? "Preview failed after \(d)" : "Preview failed after \(d): \(why)"
        }
    }

    /// "about 3.5 GB", "at least 783 MB", "up to 6.7 GB".
    public static func previewAmount(_ bytes: Int64, _ bound: PreviewBound) -> String {
        switch bound {
        case .about: "about \(Self.bytes(bytes))"
        case .atLeast: "at least \(Self.bytes(bytes))"
        case .atMost: "up to \(Self.bytes(bytes))"
        }
    }

    public static func runName(_ trigger: RunTrigger) -> String {
        switch trigger {
        case .automatic: "low-space run"
        case .scheduled: "scheduled run"
        case .manual: "manual run"
        case .commandLine: "command-line run"
        case .shortcut: "shortcut run"
        }
    }

    /// "27 Dec 2026 at 14:35:03".
    public static func stamp(_ date: Date, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "d MMM yyyy 'at' HH:mm:ss"
        return f.string(from: date)
    }

    /// "0.4 s", "7.0 s", "1 min 5 s", "1 h 2 min".
    public static func duration(_ seconds: Double) -> String {
        let s = max(0, seconds.isFinite ? seconds : 0)
        if s < 60 { return String(format: "%.1f s", (s * 10 + 1e-6).rounded(.down) / 10) }   // 9.4 stays 9.4
        let total = Int(s)
        if total < 3600 { return "\(total / 60) min \(total % 60) s" }
        return "\(total / 3600) h \((total % 3600) / 60) min"
    }

    /// Same units as the interface's `Format.bytes`: "2.1 GB", "240 MB", "12 KB", "0 MB".
    public static func bytes(_ bytes: Int64) -> String {
        let b = Double(max(0, bytes))
        if b == 0 { return "0 MB" }
        if b < 1_048_576 { return String(format: "%.0f KB", max(1, (b / 1_024).rounded())) }
        let mb = (b / 1_048_576).rounded()
        if mb >= 1024 { return String(format: "%.1f GB", b / 1_073_741_824) }
        return String(format: "%.0f MB", mb)
    }
}
