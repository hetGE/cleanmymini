import Foundation
import CleanCore

/// Pure formatting helpers. Units are binary (GiB shown as "GB"), as `df -h` does.
public enum Format {
    static let gib: Double = 1_073_741_824
    static let mib: Double = 1_048_576
    static let kib: Double = 1_024

    /// "56.0 GB", "1.8 GB", "240 MB", "12 KB", "0 MB".
    public static func bytes(_ bytes: Int64) -> String {
        let b = Double(max(0, bytes))
        if b == 0 { return "0 MB" }
        if b < mib { return String(format: "%.0f KB", max(1, (b / kib).rounded())) }
        let mb = (b / mib).rounded()
        if mb >= 1024 { return String(format: "%.1f GB", b / gib) }
        return String(format: "%.0f MB", mb)
    }

    /// Optional bytes; nil renders as an em dash.
    public static func estimate(_ bytes: Int64?) -> String {
        guard let bytes else { return "—" }
        return Format.bytes(bytes)
    }

    /// Whole gigabytes for capacity figures: "228 GB".
    public static func capacity(_ bytes: Int64) -> String {
        String(format: "%.0f GB", (Double(max(0, bytes)) / gib).rounded())
    }

    /// Menu bar short form: "56 GB" at or above 10 GB, "8.2 GB" below, "—" when unknown.
    public static func menuBar(_ disk: DiskReading?) -> String {
        guard let disk else { return "—" }
        let gb = disk.freeGB
        let oneDecimal = (gb * 10).rounded() / 10
        if oneDecimal < 10 { return String(format: "%.1f GB", max(0, oneDecimal)) }
        return String(format: "%.0f GB", gb.rounded())
    }

    /// A settings figure in GB without a pointless ".0": 5 → "5 GB", 7.5 → "7.5 GB".
    public static func gbSetting(_ gb: Double) -> String {
        if gb == gb.rounded() { return String(format: "%.0f GB", gb) }
        return String(format: "%.1f GB", gb)
    }

    /// "14:30".
    public static func time(_ date: Date, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }

    /// "26 Dec".
    public static func day(_ date: Date, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "d MMM"
        return f.string(from: date)
    }

    /// "26 Dec, 14:30" for history rows.
    public static func dayTime(_ date: Date, timeZone: TimeZone = .current) -> String {
        "\(day(date, timeZone: timeZone)), \(time(date, timeZone: timeZone))"
    }

    /// Used fraction of the disk, clamped to 0...1. 0 when unknown.
    public static func usedFraction(_ disk: DiskReading?) -> Double {
        guard let disk, disk.totalBytes > 0 else { return 0 }
        let used = Double(disk.totalBytes - disk.freeBytes) / Double(disk.totalBytes)
        return min(1, max(0, used))
    }
}

/// How worried the interface should look.
public enum DiskLevel: Equatable, Sendable {
    case unknown, normal, warning, critical

    /// normal at or above warnGB; warning below warnGB; critical below thresholdGB.
    public static func of(freeGB: Double?, settings: Settings) -> DiskLevel {
        guard let freeGB else { return .unknown }
        if freeGB < settings.thresholdGB { return .critical }
        if freeGB < settings.warnGB { return .warning }
        return .normal
    }

    public static func of(_ disk: DiskReading?, settings: Settings) -> DiskLevel {
        of(freeGB: disk?.freeGB, settings: settings)
    }
}
