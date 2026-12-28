import Foundation
import CleanCore

// MARK: - Schedule, totals and trend (0.6)

extension Format {
    static func formatter(_ format: String, _ timeZone: TimeZone) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = format
        return f
    }

    /// "March 2026".
    public static func monthYear(_ date: Date, timeZone: TimeZone = .current) -> String {
        formatter("MMMM yyyy", timeZone).string(from: date)
    }

    /// "Sunday", or "Sun" when `short`.
    public static func weekday(_ date: Date, timeZone: TimeZone = .current, short: Bool = false) -> String {
        formatter(short ? "EEE" : "EEEE", timeZone).string(from: date)
    }

    /// 1 → "1st", 22 → "22nd".
    public static func ordinal(_ n: Int) -> String {
        let suffix: String
        switch (n % 10, n % 100) {
        case (_, 11...13): suffix = "th"
        case (1, _): suffix = "st"
        case (2, _): suffix = "nd"
        case (3, _): suffix = "rd"
        default: suffix = "th"
        }
        return "\(n)\(suffix)"
    }

    /// "03:00" for an hour and minute.
    public static func clockTime(hour: Int, minute: Int) -> String {
        String(format: "%02d:%02d", hour, minute)
    }
}

extension Texts {
    // MARK: Schedule

    public static let weekdayNames = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]

    /// The weekday picker's order: Monday first, as the calendar on the wall.
    public static let weekdayOrder = [2, 3, 4, 5, 6, 7, 1]

    /// The times a schedule offers, every 30 minutes: (hour, minute).
    public static let scheduleTimes: [(Int, Int)] = (0..<48).map { ($0 / 2, ($0 % 2) * 30) }

    public static func scheduleKindName(_ k: CleaningSchedule.Kind) -> String {
        switch k {
        case .off: "Off"
        case .weekly: "Weekly"
        case .monthly: "Monthly"
        }
    }

    /// "Sundays at 03:00", "On the 1st of each month at 03:00", "Off".
    public static func scheduleSummary(_ s: CleaningSchedule) -> String {
        let time = Format.clockTime(hour: s.hour, minute: s.minute)
        switch s.kind {
        case .off: return "Off"
        case .weekly: return "\(weekdayNames[(s.weekday - 1 + 7) % 7])s at \(time)"
        case .monthly: return "On the \(Format.ordinal(s.dayOfMonth)) of each month at \(time)"
        }
    }

    /// When the next scheduled clean is tried: "now" (owed, about to start or waiting for an answer),
    /// "today 03:00", "tomorrow 03:00", "Sunday 03:00" within a week, else "3 Jan 03:00".
    /// `short`: "Sun 03:00" (the panel's footer).
    public static func scheduleWhen(_ date: Date, now: Date, timeZone: TimeZone = .current, short: Bool = false) -> String {
        if date <= now.addingTimeInterval(30) { return "now" }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let time = Format.time(date, timeZone: timeZone)
        if cal.isDate(date, inSameDayAs: now) { return "today \(time)" }
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: now), to: cal.startOfDay(for: date)).day ?? 99
        if days == 1 { return "tomorrow \(time)" }
        if days < 7 { return "\(Format.weekday(date, timeZone: timeZone, short: short)) \(time)" }
        return "\(Format.day(date, timeZone: timeZone)) \(time)"
    }

    /// "Next: Sunday 03:00." or nil while the schedule is off.
    public static func scheduleNextLine(_ next: Date?, now: Date, timeZone: TimeZone = .current) -> String? {
        guard let next else { return nil }
        return "Next: \(scheduleWhen(next, now: now, timeZone: timeZone))."
    }

    /// How a scheduled clean behaves, under the schedule rows.
    public static let scheduleRules =
        "Runs like a low-space clean: if a tool is busy it asks first and waits, and cleans once the tool is idle or you answer. A missed time (Mac asleep or off) runs once at the next chance, never within the wait after another clean."

    // MARK: Totals

    /// "Freed 212 GB since March 2026"; nil before the first clean.
    public static func totalsLine(_ t: CleaningTotals, timeZone: TimeZone = .current) -> String? {
        guard !t.isEmpty, let since = t.since else { return nil }
        return "Freed \(Format.bytes(t.freedBytes)) since \(Format.monthYear(since, timeZone: timeZone))"
    }

    /// "212 GB freed since Mar 2026" (the panel's trend caption, shorter).
    public static func totalsCaption(_ t: CleaningTotals, timeZone: TimeZone = .current) -> String? {
        guard !t.isEmpty, let since = t.since else { return nil }
        return "\(Format.bytes(t.freedBytes)) freed since \(Format.formatter("MMM yyyy", timeZone).string(from: since))"
    }

    /// "in 38 cleans: 21 low space, 12 scheduled, 5 manual".
    public static func totalsDetail(_ t: CleaningTotals) -> String {
        let parts: [(RunTrigger, String)] = [(.automatic, "low space"), (.scheduled, "scheduled"), (.manual, "manual"),
                                             (.commandLine, "command line"), (.shortcut, "shortcut")]
        let split = parts.compactMap { trig, name in t.byTrigger[trig.rawValue].flatMap { $0 > 0 ? "\($0) \(name)" : nil } }
        let head = "in \(t.cleans) clean\(t.cleans == 1 ? "" : "s")"
        return split.count > 1 ? head + ": " + split.joined(separator: ", ") : head
    }

    /// "Xcode", "84.2 GB in 12 cleans".
    public static func perCleanerTotal(_ id: CleanerID, _ p: CleaningTotals.PerCleaner) -> (name: String, figure: String) {
        let name = p.name ?? id.title
        return (name, "\(Format.bytes(p.freedBytes)) in \(p.runs) clean\(p.runs == 1 ? "" : "s")")
    }

    public static let totalsHonesty =
        "Measured as free space gained around each step, as in the list below. Space something else used during a clean is not counted."

    // MARK: Trend

    public static let trendTitle = "Free space, 8 weeks"

    /// VoiceOver: "Free space over 8 weeks: lowest 3.1 GB, now 47.0 GB, 4 cleans."
    public static func trendAccessibility(_ points: [FreeSpaceSample], now: Int64?) -> String {
        guard let low = points.map(\.freeBytes).min() else { return "Free space over 8 weeks: no readings yet." }
        let cleans = points.filter(\.clean).count
        var s = "Free space over 8 weeks: lowest \(Format.bytes(low))"
        if let now { s += ", now \(Format.bytes(now))" }
        s += cleans == 0 ? "." : ", \(cleans) clean\(cleans == 1 ? "" : "s")."
        return s
    }
}
