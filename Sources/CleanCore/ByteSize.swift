import Foundation

/// The one way sizes are written for people (0.9): decimal units, as Finder, About This Mac and
/// System Settings › Storage count them (1 GB = 1,000,000,000 bytes). The panel, Settings, logs,
/// `--print-status`, the `cleanmymini` command and Shortcuts all use it, so a disk reads "245 GB"
/// everywhere, as About This Mac says. (`CLIFormat` in CleanControl, which cannot import this
/// module, repeats the same rule; a test keeps them equal.)
public enum ByteSize {
    public static let gb: Double = 1_000_000_000
    public static let mb: Double = 1_000_000
    public static let kb: Double = 1_000

    /// "56.0 GB", "1.8 GB", "240 MB", "12 KB", "0 MB".
    public static func text(_ bytes: Int64) -> String {
        let b = Double(max(0, bytes))
        if b == 0 { return "0 MB" }
        if b < mb { return String(format: "%.0f KB", max(1, (b / kb).rounded())) }
        let m = (b / mb).rounded()
        if m >= 1000 { return String(format: "%.1f GB", b / gb) }
        return String(format: "%.0f MB", m)
    }

    /// Gigabytes as a number (thresholds, the menu bar figure).
    public static func gigabytes(_ bytes: Int64) -> Double { Double(bytes) / gb }

    /// Bytes for a figure in gigabytes (`--simulate-free-gb`, demo data).
    public static func bytes(gigabytes: Double) -> Int64 { Int64(gigabytes * gb) }
}
