import Foundation

/// Release notes as the app shows them: the CHANGELOG entry of a version (bundled in the app as
/// `Contents/Resources/CHANGELOG.md`) or a release's body, without the install steps.
public enum ReleaseNotes {
    /// The entry of `version` in a CHANGELOG (`## 0.8.0 (build 8) — Stays fresh` up to the next
    /// `## `), without its heading line. nil when there is none.
    public static func changelogEntry(_ changelog: String, version: SemanticVersion) -> (title: String, body: String)? {
        let lines = changelog.components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: { line in
            guard line.hasPrefix("## ") else { return false }
            let first = line.dropFirst(3).split(separator: " ").first.map(String.init) ?? ""
            return SemanticVersion(first) == version
        }) else { return nil }
        let end = lines[(start + 1)...].firstIndex(where: { $0.hasPrefix("## ") }) ?? lines.count
        let heading = String(lines[start].dropFirst(3))
        // "0.8.0 (build 8) — Stays fresh" → "Stays fresh"
        let title = heading.components(separatedBy: " — ").dropFirst().joined(separator: " — ")
        let body = lines[(start + 1)..<end].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return (title, body)
    }

    /// A release body for display: everything before its `## Install` section (the app installs
    /// it itself), headings and HTML comments dropped, at most `maxCharacters`.
    public static func displayText(_ body: String, maxCharacters: Int = 4000) -> String {
        var kept: [String] = []
        var inComment = false
        for raw in body.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if inComment { if line.contains("-->") { inComment = false }; continue }
            if line.hasPrefix("<!--") { if !line.contains("-->") { inComment = true }; continue }
            if line.lowercased().hasPrefix("## install") || line.lowercased().hasPrefix("**full changelog**") { break }
            if line.hasPrefix("#") { continue }
            kept.append(raw)
        }
        var text = kept.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        while text.contains("\n\n\n") { text = text.replacingOccurrences(of: "\n\n\n", with: "\n\n") }
        if text.count > maxCharacters { text = String(text.prefix(maxCharacters)) + "…" }
        return text
    }

    /// Bullet items of a markdown list (`- ` or `* `), continuation lines joined; other paragraphs
    /// are items of their own. What the "What's new" window and the offer list.
    public static func items(_ text: String) -> [String] {
        var items: [String] = []
        var current: String?
        func flush() { if let c = current?.trimmingCharacters(in: .whitespaces), !c.isEmpty { items.append(c) }; current = nil }
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { flush(); continue }
            if line.hasPrefix("- ") || line.hasPrefix("* ") {
                flush()
                current = String(line.dropFirst(2))
            } else if current != nil {
                current! += " " + line
            } else {
                current = line
            }
        }
        flush()
        return items
    }
}

/// When "What's new" opens by itself (1.0 build 11).
public enum WhatsNewRules {
    /// The first public release: updates from builds before it show the welcome, not What's new.
    public static let firstPublic = SemanticVersion(1, 0, 0)

    /// Only at the first launch of a real update after the public release: the version launched
    /// before is 1.0.0 or later and lower than the running one. Never from a 0.x version, without a
    /// stored version, or at a launch that opens the welcome.
    public static func opensAtLaunch(lastLaunched last: SemanticVersion?, running: SemanticVersion,
                                     welcomeOpens: Bool) -> Bool {
        guard !welcomeOpens, let last else { return false }
        return last >= firstPublic && last < running
    }
}
