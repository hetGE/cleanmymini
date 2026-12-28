import Foundation
import CleanCore

/// Free space for the volume holding the home directory, as `df` reports it
/// (`f_bavail * f_bsize`), not Finder's purgeable-inclusive figure.
public struct SystemDiskReader: DiskSpaceReading {
    public let path: String
    /// When set (from `--simulate-free-gb`), replaces only `freeBytes`.
    public let simulatedFreeBytes: Int64?

    public init(path: String = NSHomeDirectory(), simulatedFreeBytes: Int64? = nil) {
        self.path = path
        self.simulatedFreeBytes = simulatedFreeBytes
    }

    /// Parses `--simulate-free-gb <n>` from launch arguments into bytes.
    public static func simulatedFreeBytes(from arguments: [String]) -> Int64? {
        guard let i = arguments.firstIndex(of: "--simulate-free-gb"), i + 1 < arguments.count,
              let gb = Double(arguments[i + 1]), gb >= 0 else { return nil }
        return ByteSize.bytes(gigabytes: gb)
    }

    public func read() throws -> DiskReading {
        var s = statfs()
        guard statfs(path, &s) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno),
                          userInfo: [NSLocalizedDescriptionKey: "statfs failed for \(path)"])
        }
        let bsize = Int64(s.f_bsize)
        let free = Int64(s.f_bavail) * bsize
        let total = Int64(s.f_blocks) * bsize
        return DiskReading(freeBytes: simulatedFreeBytes ?? free, totalBytes: total)
    }
}

public struct SystemClock: CleanCore.Clock {
    public init() {}
    public func now() -> Date { Date() }
    public func sleep(seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
    }
}
