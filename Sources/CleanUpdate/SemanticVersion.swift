import Foundation

/// A version as the app's releases spell it: `0.8.0`, `v0.8.0`, `1.0`, `1.1.0-beta.2`.
/// Compared by semantic versioning's precedence rules (a pre-release sorts before its release;
/// build metadata after `+` is ignored).
public struct SemanticVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int
    /// Dot-separated pre-release identifiers (`["beta", "2"]`); empty for a release.
    public let prerelease: [String]

    public init(_ major: Int, _ minor: Int, _ patch: Int, prerelease: [String] = []) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.prerelease = prerelease
    }

    /// Parses `X.Y.Z`, `X.Y` (patch 0) or `X` with an optional leading `v` / `V`, an optional
    /// `-pre.release` and an optional `+build`. Anything else (spaces, letters in a number, empty
    /// parts, more than three numbers, numbers with leading zeros) is nil.
    public init?(_ text: String) {
        var s = Substring(text)
        if s.first == "v" || s.first == "V" { s = s.dropFirst() }
        if let plus = s.firstIndex(of: "+") {
            let build = s[s.index(after: plus)...]
            guard !build.isEmpty, build.split(separator: ".", omittingEmptySubsequences: false).allSatisfy(Self.isIdentifier) else { return nil }
            s = s[..<plus]
        }
        var pre: [String] = []
        if let dash = s.firstIndex(of: "-") {
            let tail = s[s.index(after: dash)...]
            let parts = tail.split(separator: ".", omittingEmptySubsequences: false)
            guard !parts.isEmpty, parts.allSatisfy(Self.isIdentifier) else { return nil }
            for p in parts where p.allSatisfy(\.isASCIIDigit) && p.count > 1 && p.first == "0" { return nil }
            pre = parts.map(String.init)
            s = s[..<dash]
        }
        let numbers = s.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(numbers.count) else { return nil }
        var values: [Int] = []
        for n in numbers {
            guard !n.isEmpty, n.count <= 9, n.allSatisfy(\.isASCIIDigit) else { return nil }
            if n.count > 1 && n.first == "0" { return nil }
            values.append(Int(n)!)
        }
        while values.count < 3 { values.append(0) }
        self.init(values[0], values[1], values[2], prerelease: pre)
    }

    private static func isIdentifier(_ s: Substring) -> Bool {
        !s.isEmpty && s.allSatisfy { $0.isASCIIDigit || $0.isASCIILetter || $0 == "-" }
    }

    public var isPrerelease: Bool { !prerelease.isEmpty }

    /// `0.8.0`, `1.1.0-beta.2`.
    public var description: String {
        "\(major).\(minor).\(patch)" + (prerelease.isEmpty ? "" : "-" + prerelease.joined(separator: "."))
    }

    /// `0.8` for `0.8.0`, `0.8.1` otherwise: how the interface names a version.
    public var short: String {
        guard prerelease.isEmpty, patch == 0 else { return description }
        return "\(major).\(minor)"
    }

    public static func < (a: SemanticVersion, b: SemanticVersion) -> Bool {
        if a.major != b.major { return a.major < b.major }
        if a.minor != b.minor { return a.minor < b.minor }
        if a.patch != b.patch { return a.patch < b.patch }
        switch (a.prerelease.isEmpty, b.prerelease.isEmpty) {
        case (true, true), (true, false): return false     // equal, or a release after its pre-release
        case (false, true): return true
        case (false, false): break
        }
        for (x, y) in zip(a.prerelease, b.prerelease) where x != y {
            switch (Int(x), Int(y)) {
            case let (i?, j?): return i < j
            case (_?, nil): return true                    // numeric identifiers sort first
            case (nil, _?): return false
            case (nil, nil): return x < y
            }
        }
        return a.prerelease.count < b.prerelease.count
    }
}

extension Character {
    var isASCIIDigit: Bool { ("0"..."9").contains(self) }
    var isASCIILetter: Bool { ("a"..."z").contains(self) || ("A"..."Z").contains(self) }
}
