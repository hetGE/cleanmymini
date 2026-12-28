import Foundation
import CleanCore
import CleanControl

/// What a Shortcuts action hands back: a few lines of text and a size in bytes.
public struct ShortcutOutcome: Equatable, Sendable {
    public var summary: String
    /// Clean: freed; Preview: would free; Last clean: freed.
    public var bytes: Int64
    public var date: Date?
    /// A refusal the action reports as an error (a rule held it back, a cleaner cannot run here).
    public var error: String?

    public init(summary: String, bytes: Int64 = 0, date: Date? = nil, error: String? = nil) {
        self.summary = summary; self.bytes = bytes; self.date = date; self.error = error
    }
}

/// The Shortcuts actions, as plain functions of the control service (the App Intents in the app
/// are thin shells around these). They take the same path as the command: same rules, the history
/// says "Shortcut", and a busy tool is skipped or waited for, never asked about.
extension ControlService {
    /// How long "Wait for busy tools" waits.
    public static let shortcutWaitSeconds: Double = 600

    /// "Clean Now". `cleaners`: nil for every cleaner that is on.
    public func shortcutClean(cleaners: [String]?, waitForBusy: Bool) async -> ShortcutOutcome {
        var request = ControlRequest(cmd: .clean, cleaners: cleaners?.isEmpty == false ? cleaners : nil,
                                     busy: waitForBusy ? .wait : .skip)
        if waitForBusy { request.waitSeconds = Self.shortcutWaitSeconds }
        let reply = await perform(request, trigger: .shortcut)
        let r = reply.result
        var lines: [String] = []
        if let b = r?.bytes {
            lines.append("Freed \(CLIFormat.bytes(b))" + (r?.freeBytes.map { ". \(CLIFormat.bytes($0)) free now." } ?? "."))
        }
        let skipped = Set((r?.skipped ?? []).map(\.id))
        for c in r?.cleaners ?? [] where !skipped.contains(c.id) { lines.append(CLIFormat.sentence(c)) }
        for c in r?.skipped ?? [] { lines.append(CLIFormat.sentence(c)) }
        switch reply.exit {
        case .ok:
            return ShortcutOutcome(summary: lines.joined(separator: "\n"), bytes: r?.bytes ?? 0, date: r?.lastClean?.date)
        case .busy:
            // Nothing ran because something was busy: an answer, not an error.
            lines.insert(reply.errorMessage ?? "Nothing ran: something is busy.", at: 0)
            return ShortcutOutcome(summary: lines.joined(separator: "\n"), bytes: 0)
        default:
            return ShortcutOutcome(summary: lines.joined(separator: "\n"), bytes: r?.bytes ?? 0, date: r?.lastClean?.date,
                                   error: reply.errorMessage ?? "CleanMyMini could not clean.")
        }
    }

    /// "Preview Clean": what a clean would free, nothing deleted.
    public func shortcutPreview(cleaners: [String]?) async -> ShortcutOutcome {
        let request = ControlRequest(cmd: .preview, cleaners: cleaners?.isEmpty == false ? cleaners : nil)
        let reply = await perform(request, trigger: .shortcut)
        guard reply.exit == .ok, let r = reply.result else {
            return ShortcutOutcome(summary: reply.errorMessage ?? "No preview.", error: reply.errorMessage ?? "No preview.")
        }
        return ShortcutOutcome(summary: CLIFormat.result(r), bytes: r.bytes ?? 0, date: nil)
    }

    /// "Get Free Space": (free, total) in bytes, read now.
    public func shortcutFreeSpace() -> (free: Int64, total: Int64)? {
        coordinator.readDiskNow().map { ($0.freeBytes, $0.totalBytes) }
    }

    /// "Get Last Clean".
    public func shortcutLastClean() -> ShortcutOutcome {
        guard let record = coordinator.state.history.first else { return ShortcutOutcome(summary: "No clean yet.") }
        let c = Self.clean(record)
        var lines = ["\(Self.triggerTitle(record.trigger)) clean, \(Self.stamp(record.date)): freed \(CLIFormat.bytes(c.freedBytes)), \(CLIFormat.bytes(c.freeBytesAfter)) free after."]
        for row in c.cleaners {
            lines.append(CLIFormat.sentence(row))
        }
        return ShortcutOutcome(summary: lines.joined(separator: "\n"), bytes: c.freedBytes, date: record.date)
    }

    nonisolated static func triggerTitle(_ t: RunTrigger) -> String {
        switch t {
        case .manual: "Manual"
        case .automatic: "Low space"
        case .scheduled: "Scheduled"
        case .commandLine: "Command line"
        case .shortcut: "Shortcut"
        }
    }

    nonisolated static func stamp(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "d MMM yyyy 'at' HH:mm"
        return f.string(from: d)
    }
}
