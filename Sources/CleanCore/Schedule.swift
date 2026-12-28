import Foundation

// MARK: - Scheduled cleaning (0.6)

/// An optional clean at a fixed time, alongside the low-space trigger. Off by default.
public struct CleaningSchedule: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case off, weekly, monthly
    }

    public var kind: Kind = .off
    /// Weekly: the day, as `Calendar` numbers it (1 Sunday … 7 Saturday).
    public var weekday: Int = 1
    /// Monthly: the day of the month, 1 to 28 (every month has it).
    public var dayOfMonth: Int = 1
    /// Local time of day.
    public var hour: Int = 3
    public var minute: Int = 0

    public static let dayOfMonthRange: ClosedRange<Int> = 1...28

    public init(kind: Kind = .off, weekday: Int = 1, dayOfMonth: Int = 1, hour: Int = 3, minute: Int = 0) {
        self.kind = kind; self.weekday = weekday; self.dayOfMonth = dayOfMonth; self.hour = hour; self.minute = minute
    }

    public var isOn: Bool { kind != .off }

    /// Values kept in range (a stored blob from a later version, or a hand-edited one).
    public var validated: CleaningSchedule {
        var s = self
        s.weekday = min(7, max(1, weekday))
        s.dayOfMonth = min(Self.dayOfMonthRange.upperBound, max(Self.dayOfMonthRange.lowerBound, dayOfMonth))
        s.hour = min(23, max(0, hour))
        s.minute = min(59, max(0, minute))
        return s
    }

    enum CodingKeys: String, CodingKey { case kind, weekday, dayOfMonth, hour, minute }

    /// Every key optional; an unknown kind (a later version's) reads as off.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = CleaningSchedule()
        kind = (try? c.decodeIfPresent(Kind.self, forKey: .kind)) ?? d.kind
        weekday = (try? c.decodeIfPresent(Int.self, forKey: .weekday)) ?? d.weekday
        dayOfMonth = (try? c.decodeIfPresent(Int.self, forKey: .dayOfMonth)) ?? d.dayOfMonth
        hour = (try? c.decodeIfPresent(Int.self, forKey: .hour)) ?? d.hour
        minute = (try? c.decodeIfPresent(Int.self, forKey: .minute)) ?? d.minute
        self = validated
    }

    /// `weekly:sun:03:00`, `monthly:1:03:00`, `off` (the `--schedule` dry-run flag).
    public init?(argument: String) {
        let parts = argument.lowercased().split(separator: ":").map(String.init)
        guard let first = parts.first else { return nil }
        switch first {
        case "off" where parts.count == 1:
            self.init()
        case "weekly" where parts.count == 4:
            let days = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]
            guard let i = days.firstIndex(where: { parts[1].hasPrefix($0) }) ?? Int(parts[1]).map({ $0 - 1 }),
                  (0..<7).contains(i), let h = Int(parts[2]), let m = Int(parts[3]),
                  (0...23).contains(h), (0...59).contains(m) else { return nil }
            self.init(kind: .weekly, weekday: i + 1, hour: h, minute: m)
        case "monthly" where parts.count == 4:
            guard let d = Int(parts[1]), Self.dayOfMonthRange.contains(d), let h = Int(parts[2]), let m = Int(parts[3]),
                  (0...23).contains(h), (0...59).contains(m) else { return nil }
            self.init(kind: .monthly, dayOfMonth: d, hour: h, minute: m)
        default:
            return nil
        }
    }
}

/// When scheduled cleans fall due. Pure: the calendar (time zone, DST rules) and the dates are
/// passed in, so tests can pin both.
///
/// A schedule's *slots* are the moments it names ("every Sunday at 03:00" in the calendar's time
/// zone). A slot at a time that does not exist that day (the hour skipped when clocks go forward)
/// falls at the next time that exists; a time that happens twice (clocks go back) is the first.
public enum ScheduleCalendar {
    /// How far to look for a slot (a monthly schedule's slots are at most 31 days apart).
    static let searchDays = 40

    /// The slot on the day that starts at `dayStart`, when the schedule has one that day.
    static func slot(onDayStarting dayStart: Date, _ s: CleaningSchedule, calendar: Calendar) -> Date? {
        switch s.kind {
        case .off: return nil
        case .weekly: guard calendar.component(.weekday, from: dayStart) == s.weekday else { return nil }
        case .monthly: guard calendar.component(.day, from: dayStart) == s.dayOfMonth else { return nil }
        }
        let time = DateComponents(hour: s.hour, minute: s.minute, second: 0)
        guard let d = calendar.nextDate(after: dayStart.addingTimeInterval(-1), matching: time,
                                        matchingPolicy: .nextTime, repeatedTimePolicy: .first, direction: .forward)
        else { return nil }
        return d
    }

    /// The first slot strictly after `date`.
    public static func nextSlot(after date: Date, _ s: CleaningSchedule, calendar: Calendar) -> Date? {
        guard s.isOn else { return nil }
        var day = calendar.startOfDay(for: date)
        for _ in 0..<searchDays {
            if let slot = slot(onDayStarting: day, s, calendar: calendar), slot > date { return slot }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { return nil }
            day = calendar.startOfDay(for: next.addingTimeInterval(3600))     // robust to 23/25-hour days
        }
        return nil
    }

    /// The latest slot at or before `date`.
    public static func latestSlot(atOrBefore date: Date, _ s: CleaningSchedule, calendar: Calendar) -> Date? {
        guard s.isOn else { return nil }
        var day = calendar.startOfDay(for: date)
        for _ in 0..<searchDays {
            if let slot = slot(onDayStarting: day, s, calendar: calendar), slot <= date { return slot }
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { return nil }
            day = calendar.startOfDay(for: previous.addingTimeInterval(3600))
        }
        return nil
    }

    /// The slot a scheduled clean is owed for, or nil. `lastSlot` is the latest slot already dealt
    /// with (cleaned, or passed before the schedule was set). However many slots were missed (the Mac
    /// was asleep or off, the app not running), only the latest is owed: one clean, not several.
    public static func dueSlot(_ s: CleaningSchedule, lastSlot: Date?, now: Date, calendar: Calendar) -> Date? {
        guard s.isOn, let latest = latestSlot(atOrBefore: now, s, calendar: calendar) else { return nil }
        if let lastSlot, latest <= lastSlot { return nil }
        return latest
    }

    /// The stored "last slot", corrected: a schedule that has none yet starts counting now (slots
    /// before it was set are not owed), and one in the future (the clock was set back) is brought
    /// back to now, so the schedule does not stall until the clock catches up.
    public static func normalizedLastSlot(_ lastSlot: Date?, now: Date) -> Date {
        guard let lastSlot, lastSlot <= now else { return now }
        return lastSlot
    }

    /// When the next scheduled clean will be tried: `notBefore` when a slot is owed but waits (for the
    /// cooldown after another clean), the owed slot's time when it can go now, else the next slot.
    public static func nextRun(_ s: CleaningSchedule, lastSlot: Date?, now: Date, notBefore: Date?,
                               calendar: Calendar) -> Date? {
        guard s.isOn else { return nil }
        let last = normalizedLastSlot(lastSlot, now: now)
        if dueSlot(s, lastSlot: last, now: now, calendar: calendar) != nil {
            if let notBefore, notBefore > now { return notBefore }
            return now
        }
        return nextSlot(after: now, s, calendar: calendar)
    }
}
