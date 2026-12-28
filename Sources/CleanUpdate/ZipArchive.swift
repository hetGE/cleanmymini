import Foundation

/// One entry of a zip's central directory.
public struct ZipEntry: Equatable, Sendable {
    public let name: String
    public let isDirectory: Bool
    public let isSymlink: Bool
    public let uncompressedSize: UInt64
    public let encrypted: Bool
}

/// Reads a zip's central directory (no data is decompressed) and checks it before anything is
/// unpacked: the archive must hold exactly one top folder, `CleanMyMini.app/`, and nothing that
/// could write outside the folder it is unpacked into.
public enum ZipArchive {
    public enum Failure: Error, Equatable, Sendable, CustomStringConvertible {
        case notAZip
        case unsupported(String)
        case unsafeEntry(String, reason: String)
        case tooLarge
        case unexpectedLayout(String)
        case unpackFailed(String)

        public var description: String {
            switch self {
            case .notAZip: "The download is not a zip archive."
            case .unsupported(let what): "The archive uses \(what)."
            case .unsafeEntry(let name, let reason): "The archive has an unsafe entry (\(name): \(reason))."
            case .tooLarge: "The archive is larger than expected."
            case .unexpectedLayout(let what): "The archive is not laid out as expected (\(what))."
            case .unpackFailed(let why): "The archive could not be unpacked (\(why))."
            }
        }
    }

    /// Unpacked size limit (0.7 unpacks to 12 MB) and entry limit.
    public static let maxUnpackedBytes: UInt64 = 512 * 1024 * 1024
    public static let maxEntries = 20_000

    // MARK: Central directory

    public static func entries(of url: URL) throws -> [ZipEntry] {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { throw Failure.notAZip }
        return try entries(in: data)
    }

    public static func entries(in data: Data) throws -> [ZipEntry] {
        let bytes = [UInt8](data)
        func u16(_ o: Int) -> Int { Int(bytes[o]) | Int(bytes[o + 1]) << 8 }
        func u32(_ o: Int) -> UInt32 {
            UInt32(bytes[o]) | UInt32(bytes[o + 1]) << 8 | UInt32(bytes[o + 2]) << 16 | UInt32(bytes[o + 3]) << 24
        }
        guard bytes.count >= 22 else { throw Failure.notAZip }
        // End of central directory: the last 22 bytes plus a comment of up to 65535 bytes.
        var eocd = -1
        var i = bytes.count - 22
        let lowest = max(0, bytes.count - 22 - 65_535)
        while i >= lowest {
            if bytes[i] == 0x50, bytes[i + 1] == 0x4b, bytes[i + 2] == 0x05, bytes[i + 3] == 0x06,
               i + 22 + u16(i + 20) == bytes.count {
                eocd = i
                break
            }
            i -= 1
        }
        guard eocd >= 0 else { throw Failure.notAZip }
        let disk = u16(eocd + 4), cdDisk = u16(eocd + 6)
        let onDisk = u16(eocd + 8), total = u16(eocd + 10)
        let cdSize = u32(eocd + 12), cdOffset = u32(eocd + 16)
        if total == 0xFFFF || cdSize == 0xFFFF_FFFF || cdOffset == 0xFFFF_FFFF { throw Failure.unsupported("the zip64 format") }
        guard disk == 0, cdDisk == 0, onDisk == total else { throw Failure.unsupported("several parts") }
        guard total > 0 else { throw Failure.unexpectedLayout("it is empty") }
        guard total <= maxEntries else { throw Failure.tooLarge }
        guard Int(cdOffset) + Int(cdSize) <= eocd else { throw Failure.notAZip }

        var entries: [ZipEntry] = []
        var p = Int(cdOffset)
        for _ in 0..<total {
            guard p + 46 <= eocd, u32(p) == 0x0201_4b50 else { throw Failure.notAZip }
            let madeBy = Int(bytes[p + 5])          // host system: 3 = Unix
            let flags = u16(p + 8)
            let uncompressed = u32(p + 24)
            let nameLength = u16(p + 28), extraLength = u16(p + 30), commentLength = u16(p + 32)
            let external = u32(p + 38)
            let nameStart = p + 46
            guard nameStart + nameLength + extraLength + commentLength <= eocd else { throw Failure.notAZip }
            let rawName = Array(bytes[nameStart..<(nameStart + nameLength)])
            guard let name = String(bytes: rawName, encoding: .utf8) else {
                throw Failure.unsafeEntry("?", reason: "the name is not UTF-8")
            }
            let mode = madeBy == 3 ? (external >> 16) & 0xFFFF : 0
            let type = mode & 0o170000
            let isDirectory = name.hasSuffix("/") || type == 0o040000 || (madeBy != 3 && external & 0x10 != 0)
            entries.append(ZipEntry(name: name, isDirectory: isDirectory, isSymlink: type == 0o120000,
                                    uncompressedSize: UInt64(uncompressed), encrypted: flags & 1 != 0))
            p = nameStart + nameLength + extraLength + commentLength
        }
        return entries
    }

    // MARK: Rules

    /// Every entry must be inside `<top>/` (the app bundle's folder name), with a plain relative
    /// path (no `..`, `.`, empty parts, leading `/`, backslashes or control characters), no
    /// symbolic links, no encryption, no name used twice (ignoring case), and the whole must
    /// unpack to at most `maxUnpackedBytes`.
    public static func check(_ entries: [ZipEntry], top: String = "CleanMyMini.app") throws {
        var seen = Set<String>()
        var total: UInt64 = 0
        var hasInfoPlist = false
        for e in entries {
            let name = e.name
            func unsafe(_ reason: String) -> Failure { .unsafeEntry(name, reason: reason) }
            if e.encrypted { throw unsafe("encrypted") }
            if e.isSymlink { throw unsafe("a symbolic link") }
            if name.isEmpty || name.hasPrefix("/") { throw unsafe("an absolute path") }
            if name.contains("\\") { throw unsafe("a backslash") }
            if name.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) { throw unsafe("a control character") }
            var parts = name.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            if e.isDirectory, parts.last == "" { parts.removeLast() }
            if parts.contains(where: { $0.isEmpty }) { throw unsafe("an empty path part") }
            if parts.contains("..") || parts.contains(".") { throw unsafe("a relative path part") }
            if parts.first != top { throw Failure.unexpectedLayout("\(name) is outside \(top)") }
            if parts.count == 1 && !e.isDirectory { throw Failure.unexpectedLayout("\(top) is not a folder") }
            let key = parts.joined(separator: "/").precomposedStringWithCanonicalMapping.lowercased()
            if !seen.insert(key).inserted { throw unsafe("a name used twice") }
            total += e.uncompressedSize
            if total > maxUnpackedBytes { throw Failure.tooLarge }
            if parts == [top, "Contents", "Info.plist"] { hasInfoPlist = true }
        }
        if !hasInfoPlist { throw Failure.unexpectedLayout("no \(top)/Contents/Info.plist") }
    }

    // MARK: Unpacking

    /// Checks the archive, unpacks it into the empty folder `destination` with `ditto` (which keeps
    /// the code signature's extended attributes), and checks the result again on disk: only
    /// `<top>` at the top, no symbolic links or hard-linked files anywhere, nothing larger than
    /// announced. Returns the unpacked bundle.
    public static func unpack(_ zip: URL, into destination: URL, top: String = "CleanMyMini.app") throws -> URL {
        let entries = try entries(of: zip)
        try check(entries, top: top)
        let fm = FileManager.default
        guard (try? fm.contentsOfDirectory(atPath: destination.path))?.isEmpty == true else {
            throw Failure.unpackFailed("the folder is not empty")
        }
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", "--noqtn", zip.path, destination.path]
        let err = Pipe()
        ditto.standardError = err
        ditto.standardOutput = FileHandle.nullDevice
        do { try ditto.run() } catch { throw Failure.unpackFailed("ditto did not start") }
        ditto.waitUntilExit()
        let message = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        guard ditto.terminationStatus == 0 else {
            throw Failure.unpackFailed(message.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "ditto failed")
        }
        try checkTree(destination, top: top)
        return destination.appendingPathComponent(top, isDirectory: true)
    }

    /// The unpacked folder: exactly `<top>` (a real folder), and below it only regular files and
    /// folders, each file with one link.
    public static func checkTree(_ root: URL, top: String = "CleanMyMini.app") throws {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: root.path)) ?? []
        guard names == [top] else { throw Failure.unexpectedLayout("found \(names.sorted().joined(separator: ", "))") }
        var total: UInt64 = 0
        var stack = [root.appendingPathComponent(top).path]
        while let path = stack.popLast() {
            var st = stat()
            guard lstat(path, &st) == 0 else { throw Failure.unpackFailed("cannot read \(path)") }
            switch st.st_mode & S_IFMT {
            case S_IFDIR:
                for child in (try? fm.contentsOfDirectory(atPath: path)) ?? [] {
                    stack.append((path as NSString).appendingPathComponent(child))
                }
            case S_IFREG:
                if st.st_nlink != 1 { throw Failure.unsafeEntry(path, reason: "a hard link") }
                total += UInt64(st.st_size)
                if total > maxUnpackedBytes { throw Failure.tooLarge }
            case S_IFLNK:
                throw Failure.unsafeEntry((path as NSString).lastPathComponent, reason: "a symbolic link")
            default:
                throw Failure.unsafeEntry((path as NSString).lastPathComponent, reason: "a special file")
            }
        }
    }
}
