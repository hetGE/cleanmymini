import Darwin
import Foundation

/// Why macOS will not let anyone (root included) remove something. The decision is pure, so the
/// tests can check every state; the root helper feeds it what the file system says.
public enum ProtectionReason: String, Codable, Sendable, CaseIterable, Comparable {
    /// System Integrity Protection: a `restricted` folder while SIP protects the file system.
    case sip
    /// A secure model image that macOS grafts read-only (Apple AI bundles).
    case secureImage
    /// A read-only file system.
    case readOnly
    /// The file carries an immutable or append-only flag.
    case locked
    /// Refused by macOS for another reason (privacy protection, sandbox).
    case other

    /// "protected by System Integrity Protection".
    public var text: String {
        switch self {
        case .sip: "protected by System Integrity Protection"
        case .secureImage: "secure model images mounted read-only by macOS"
        case .readOnly: "on a read-only file system"
        case .locked: "locked (immutable flag)"
        case .other: "protected by macOS"
        }
    }

    public static func < (a: ProtectionReason, b: ProtectionReason) -> Bool {
        allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
    }

    /// The decision. `accessError`: the errno of `access(path, W_OK)` on the item or its folder
    /// (0 when writable; only meaningful for root). `flags`: `st_flags` of the item and its
    /// folder. `secureMarker`: a secure model image marker inside the item. `sipProtects`:
    /// whether System Integrity Protection guards the file system on this Mac.
    public static func decide(accessError: Int32, flags: UInt32, secureMarker: Bool, sipProtects: Bool) -> ProtectionReason? {
        if secureMarker { return .secureImage }
        if (flags & UInt32(SF_RESTRICTED)) != 0 && sipProtects { return .sip }
        let lockFlags = UInt32(SF_IMMUTABLE) | UInt32(UF_IMMUTABLE) | UInt32(SF_APPEND) | UInt32(UF_APPEND)
        if (flags & lockFlags) != 0 { return .locked }
        switch accessError {
        case EROFS: return .readOnly
        case EPERM: return (flags & UInt32(SF_RESTRICTED)) != 0 ? .sip : .other
        default: return nil
        }
    }

    /// What an unlink or rmdir error means: a protection (counted, never an error), or nil for
    /// anything else.
    public static func fromRemovalError(_ e: Int32, flags: UInt32, sipProtects: Bool) -> ProtectionReason? {
        switch e {
        case EPERM: return (flags & UInt32(SF_RESTRICTED)) != 0 && sipProtects ? .sip : .other
        case EROFS: return .readOnly
        default: return nil
        }
    }

    /// "95 protected by System Integrity Protection, 4 secure model images mounted read-only by
    /// macOS": one part per reason, with its count, most common first.
    public static func summary(_ counts: [ProtectionReason: Int]) -> String {
        counts.filter { $0.value > 0 }.sorted { ($1.value, $0.key) < ($0.value, $1.key) }
            .map { "\($0.value) \($0.key.text)" }.joined(separator: ", ")
    }
}

/// Whether System Integrity Protection guards the file system on this Mac.
public enum SystemIntegrity {
    /// `csr_check(CSR_ALLOW_UNRESTRICTED_FS)` (libsystem; what `csrutil` asks): 0 means the
    /// restriction is lifted. Falls back to `csrutil status` when the symbol is missing.
    /// nil when neither answers.
    public static func filesystemProtected() -> Bool? {
        typealias CSRCheck = @convention(c) (UInt32) -> Int32
        if let handle = dlopen(nil, RTLD_NOW), let sym = dlsym(handle, "csr_check") {
            let check = unsafeBitCast(sym, to: CSRCheck.self)
            let allowUnrestrictedFS: UInt32 = 1 << 1
            return check(allowUnrestrictedFS) != 0
        }
        return statusFromTool()
    }

    static func statusFromTool() -> Bool? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/csrutil")
        p.arguments = ["status"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        return parseStatus(out)
    }

    /// "System Integrity Protection status: enabled." → true; "… disabled." → false. A custom
    /// configuration counts as protected unless its Filesystem line says disabled.
    public static func parseStatus(_ text: String) -> Bool? {
        let t = text.lowercased()
        if t.contains("filesystem protections: disabled") { return false }
        if t.contains("status: enabled") { return true }
        if t.contains("status: disabled") { return false }
        if t.contains("status: unknown") { return true }
        return nil
    }

    /// `st_flags` of a path (not following a link), 0 when it cannot be read.
    public static func flags(_ path: String) -> UInt32 {
        var st = stat()
        return lstat(path, &st) == 0 ? st.st_flags : 0
    }

    /// Apple AI's system model bundles can be removed on this Mac: false when SIP protects the
    /// file system and their folder carries the `restricted` flag (then even root gets EPERM).
    /// Injected values for the tests; the defaults ask this Mac.
    public static func modelBundlesRemovable(assetsRoot: String = "/System/Library/AssetsV2",
                                             sipProtects: Bool? = filesystemProtected(),
                                             flags: UInt32? = nil) -> Bool {
        let f = flags ?? Self.flags(assetsRoot)
        let restricted = (f & UInt32(SF_RESTRICTED)) != 0
        // Unknown SIP state: assume protected (the usual state of a Mac).
        return !(restricted && (sipProtects ?? true))
    }
}
