import Foundation
import CryptoKit

/// The `.sha256` file published next to each zip: what `shasum -a 256 <zip>` prints, one line,
/// `<64 lowercase hex digits><two spaces><file name>\n` (tools/release.sh writes it from the
/// folder holding the zip, so the name has no folder). A `*` before the name (binary mode) is
/// accepted; anything else (several lines naming other files, a missing or different name, a
/// short or non-hex digest) is refused.
public enum ChecksumFile {
    public enum Failure: Error, Equatable, Sendable {
        case unreadable
        case wrongName(String)
    }

    /// The digest for `expectedName`, lowercase hex.
    public static func digest(in data: Data, for expectedName: String) throws -> String {
        guard data.count <= ReleaseFeed.maxChecksumBytes, let text = String(data: data, encoding: .utf8) else {
            throw Failure.unreadable
        }
        let lines = text.split(omittingEmptySubsequences: true, whereSeparator: { $0 == "\n" || $0 == "\r\n" })
        guard lines.count == 1, let line = lines.first else { throw Failure.unreadable }
        let chars = Array(line)
        guard chars.count > 66 else { throw Failure.unreadable }
        let hex = String(chars[0..<64])
        guard hex.allSatisfy({ $0.isHexDigit && ($0.isNumber || $0.isLowercase) }) else { throw Failure.unreadable }
        // "<hex>  name" (text mode) or "<hex> *name" (binary mode).
        let separator = String(chars[64..<66])
        guard separator == "  " || separator == " *" else { throw Failure.unreadable }
        let name = String(chars[66...])
        guard name == expectedName else { throw Failure.wrongName(name) }
        return hex
    }

    /// SHA-256 of a file, lowercase hex, read in 1 MiB pieces.
    public static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
