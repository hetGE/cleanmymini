import Darwin
import Foundation

// The System leftovers cleaner (1.1): shared by the app (the user part, in process) and the root
// helper (the system part). Foundation and Darwin only, so the helper can link it and the tests
// can run every rule as the user against fixture folders.

/// "Items are stale after": the only values the cleaner and the root helper accept.
public enum StaleDays {
    public static let allowed = [1, 7, 30]
    public static let defaultValue = 7

    /// The value when it is one of `allowed`, else nil (the helper refuses the request).
    public static func validated(_ days: Int) -> Int? { allowed.contains(days) ? days : nil }

    /// A stored value read back: anything not allowed becomes the default.
    public static func sanitized(_ days: Int) -> Int { validated(days) ?? defaultValue }
}

/// An item is stale only when its modification time, its creation (birth) time AND its status
/// change time (ctime) are all older than the cutoff. Access time is never used. The ctime matters
/// because tar, unzip, `cp -p`, ditto and `rsync -t` give a fresh copy old modification times, and
/// APFS then moves its birth time back too; only the ctime, which nobody can set, still says "new".
/// A file system without a birth time (0) has only the other two.
public struct StaleRule: Sendable, Equatable {
    public let days: Int
    /// Seconds since 1970; an item must be older than this in all three times.
    public let cutoff: Double

    public init(days: Int, now: Date) {
        self.days = days
        cutoff = now.timeIntervalSince1970 - Double(days) * 86_400
    }

    static func seconds(_ t: timespec) -> Double { Double(t.tv_sec) + Double(t.tv_nsec) / 1e9 }

    /// The latest of the three times that decide (modification, birth, status change).
    public static func newestTime(_ st: stat) -> Double {
        var newest = max(seconds(st.st_mtimespec), seconds(st.st_ctimespec))
        if st.st_birthtimespec.tv_sec > 0 { newest = max(newest, seconds(st.st_birthtimespec)) }
        return newest
    }

    public func isStale(_ st: stat) -> Bool { Self.newestTime(st) < cutoff }
    public func isStale(newest: Double) -> Bool { newest < cutoff }
}

/// The clock looks wrong when something on disk changed in the future: an item's status change
/// time (set by the kernel from the clock, never by a program) more than a day ahead of now means
/// the clock went back since, and ages measured from now cannot be trusted. No reliable build date
/// is available to the library, so that second check is not made.
public enum ClockCheck {
    public static let tolerance: Double = 86_400

    public static func looksWrong(newestStatusChange: Double, now: Date) -> Bool {
        newestStatusChange > now.timeIntervalSince1970 + tolerance
    }

    public static let message = "This Mac's clock looks wrong (files changed in the future), so nothing was judged stale."
}
