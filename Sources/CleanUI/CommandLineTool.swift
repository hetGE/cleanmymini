import SwiftUI
import AppKit

/// Settings › General › Command line tool: a `cleanmymini` symlink to the command inside the app,
/// in a folder the user can write to without an administrator password.
@MainActor @Observable
public final class CommandLineTool {
    public static let linkName = "cleanmymini"

    public enum Status: Equatable, Sendable {
        case notInstalled
        /// The link is there and points at this app's command.
        case installed(directory: String, onPath: Bool)
        /// A `cleanmymini` that is not a link to a CleanMyMini app is in the way: left alone.
        case blocked(directory: String)
    }

    /// The command inside the app (`CleanMyMini.app/Contents/Helpers/cleanmymini`).
    public let toolPath: String
    /// Where the link may go, in order of preference (`/usr/local/bin`, `~/.local/bin`).
    public let directories: [String]
    public let home: String
    /// The shell startup files read to guess whether a folder is on PATH.
    private let shellFiles: [String]
    private let systemPathFiles: [String]
    public private(set) var status: Status = .notInstalled
    public private(set) var lastError: String?

    /// Folders that may be created when missing (by default those in the home folder).
    private let creatable: [String]

    public init(toolPath: String, directories: [String]? = nil, creatable: [String]? = nil, home: String = NSHomeDirectory(),
                shellFiles: [String]? = nil, systemPathFiles: [String]? = nil) {
        self.toolPath = toolPath
        self.home = home
        let dirs = directories ?? ["/usr/local/bin", (home as NSString).appendingPathComponent(".local/bin")]
        self.directories = dirs
        self.creatable = creatable ?? dirs.filter { $0.hasPrefix(home + "/") }
        self.shellFiles = shellFiles ?? [".zshrc", ".zprofile", ".zshenv", ".bash_profile", ".bashrc", ".profile"]
            .map { (home as NSString).appendingPathComponent($0) }
        if let systemPathFiles {
            self.systemPathFiles = systemPathFiles
        } else {
            let extra = ((try? FileManager.default.contentsOfDirectory(atPath: "/etc/paths.d")) ?? []).sorted()
                .map { "/etc/paths.d/" + $0 }
            self.systemPathFiles = ["/etc/paths"] + extra
        }
        refresh()
    }

    // MARK: Reading

    public func refresh() {
        status = currentStatus()
    }

    func currentStatus() -> Status {
        var blocked: String? = nil
        for dir in directories {
            switch linkState(dir) {
            case .ours(let current) where current: return .installed(directory: dir, onPath: isOnPath(dir))
            case .other: blocked = blocked ?? dir
            default: break
            }
        }
        return blocked.map { .blocked(directory: $0) } ?? .notInstalled
    }

    enum LinkState: Equatable { case none, ours(current: Bool), other }

    /// What `dir/cleanmymini` is: nothing, a link to a CleanMyMini command (this copy's or
    /// another's), or something else.
    func linkState(_ dir: String) -> LinkState {
        let fm = FileManager.default
        let link = (dir as NSString).appendingPathComponent(Self.linkName)
        guard let attrs = try? fm.attributesOfItem(atPath: link) else { return .none }
        guard attrs[.type] as? FileAttributeType == .typeSymbolicLink,
              let target = try? fm.destinationOfSymbolicLink(atPath: link) else { return .other }
        if resolved(target, in: dir) == standardized(toolPath) { return .ours(current: true) }
        return Self.isOurs(target) ? .ours(current: false) : .other
    }

    /// A link made by some CleanMyMini (this copy or another): `…/Contents/Helpers/cleanmymini`.
    static func isOurs(_ target: String) -> Bool {
        target.hasSuffix("/Contents/Helpers/\(linkName)")
    }

    private func resolved(_ target: String, in dir: String) -> String {
        standardized(target.hasPrefix("/") ? target : (dir as NSString).appendingPathComponent(target))
    }

    private func standardized(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }

    /// The folder the link goes to: the first one that exists and is writable, else
    /// `~/.local/bin` (created). nil when there is none.
    public var installDirectory: String? {
        let fm = FileManager.default
        if case .installed(let dir, _) = status { return dir }
        for dir in directories where linkState(dir) != .other {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: dir, isDirectory: &isDir), isDir.boolValue, fm.isWritableFile(atPath: dir) {
                return dir
            }
        }
        // A folder that does not exist yet is created (by default only in the home folder).
        for dir in creatable where linkState(dir) != .other && !fm.fileExists(atPath: dir) {
            return dir
        }
        return nil
    }

    /// Whether `dir` is probably on the PATH of a new Terminal window: listed in /etc/paths or
    /// /etc/paths.d, or named in one of the user's shell startup files.
    public func isOnPath(_ dir: String) -> Bool {
        let fm = FileManager.default
        for file in systemPathFiles {
            guard let text = fm.contents(atPath: file).map({ String(decoding: $0, as: UTF8.self) }) else { continue }
            if text.split(whereSeparator: \.isNewline).contains(where: { $0.trimmingCharacters(in: .whitespaces) == dir }) { return true }
        }
        var forms = [dir]
        if dir.hasPrefix(home + "/") {
            let rest = String(dir.dropFirst(home.count))
            forms += ["$HOME" + rest, "${HOME}" + rest, "~" + rest]
        }
        for file in shellFiles {
            guard let text = fm.contents(atPath: file).map({ String(decoding: $0, as: UTF8.self) }) else { continue }
            for line in text.split(whereSeparator: \.isNewline) {
                let l = line.trimmingCharacters(in: .whitespaces)
                if l.hasPrefix("#") { continue }
                if l.lowercased().contains("path"), forms.contains(where: { l.contains($0) }) { return true }
            }
        }
        return false
    }

    /// The line that puts `dir` on PATH in ~/.zshrc.
    public func pathLine(for dir: String) -> String {
        let shown = dir.hasPrefix(home + "/") ? "$HOME" + dir.dropFirst(home.count) : dir
        return "export PATH=\"\(shown):$PATH\""
    }

    /// "~/.local/bin" for display.
    public func display(_ path: String) -> String {
        path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    // MARK: Changing

    /// Creates (or replaces a CleanMyMini link with) the link. Never replaces anything else.
    @discardableResult
    public func install() -> Bool {
        lastError = nil
        guard FileManager.default.isExecutableFile(atPath: toolPath) else {
            lastError = "The command is missing from the app (\(toolPath))."
            return false
        }
        guard let dir = installDirectory else { lastError = "No folder to put the link in."; return false }
        let fm = FileManager.default
        let link = (dir as NSString).appendingPathComponent(Self.linkName)
        do {
            if !fm.fileExists(atPath: dir) {
                try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
            }
            if let attrs = try? fm.attributesOfItem(atPath: link) {
                guard attrs[.type] as? FileAttributeType == .typeSymbolicLink,
                      let target = try? fm.destinationOfSymbolicLink(atPath: link), Self.isOurs(target) else {
                    lastError = "\(display(link)) already exists and is not a CleanMyMini link; it was left alone."
                    refresh()
                    return false
                }
                try fm.removeItem(atPath: link)
            }
            try fm.createSymbolicLink(atPath: link, withDestinationPath: toolPath)
        } catch {
            lastError = "Could not create \(display(link)): \(error.localizedDescription)"
            refresh()
            return false
        }
        refresh()
        return true
    }

    /// Removes the links to a CleanMyMini command from the folders; leaves anything else alone.
    public func remove() {
        lastError = nil
        let fm = FileManager.default
        for dir in directories {
            let link = (dir as NSString).appendingPathComponent(Self.linkName)
            guard let attrs = try? fm.attributesOfItem(atPath: link),
                  attrs[.type] as? FileAttributeType == .typeSymbolicLink,
                  let target = try? fm.destinationOfSymbolicLink(atPath: link), Self.isOurs(target) else { continue }
            do { try fm.removeItem(atPath: link) } catch {
                lastError = "Could not remove \(display(link)): \(error.localizedDescription)"
            }
        }
        refresh()
    }
}

// MARK: - Views

/// The row's state: "Not installed", "In /usr/local/bin", "In ~/.local/bin (not on PATH)".
@MainActor
enum CommandLineToolTexts {
    static func status(_ tool: CommandLineTool) -> String {
        switch tool.status {
        case .notInstalled: "Not installed"
        case .installed(let dir, let onPath): "In \(tool.display(dir))" + (onPath ? "" : ", not on PATH")
        case .blocked(let dir): "\(tool.display(dir))/cleanmymini is something else"
        }
    }

    static let explanation =
        "Lets scripts and coding agents run cleanmymini status, preview or clean. It asks this app to act, so the same rules apply: busy tools are skipped and reported."
}

/// "Install…": where the link goes, whether that folder is on PATH, and the full path to copy.
struct CommandLineToolSheet: View {
    let tool: CommandLineTool
    let onDone: () -> Void
    @State private var copied: String?

    var body: some View {
        let dir = tool.installDirectory
        VStack(alignment: .leading, spacing: 10) {
            Text("Command line tool").font(.headline)
            Text(CommandLineToolTexts.explanation)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if case .installed(let installed, let onPath) = tool.status {
                Label("Installed in \(tool.display(installed)).", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Color.freedText)
                if !onPath { pathHint(installed) }
            } else if let dir {
                Text("Creates a link named cleanmymini in \(tool.display(dir)). No administrator password is needed.")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                if !tool.isOnPath(dir) { pathHint(dir) }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Or run it by its full path:").font(.caption).foregroundStyle(.secondary)
                copyRow(shellQuoted(tool.toolPath))
            }
            if let error = tool.lastError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                if case .installed = tool.status {
                    Button("Done", action: onDone).keyboardShortcut(.defaultAction)
                } else {
                    Button("Cancel", action: onDone).keyboardShortcut(.cancelAction)
                    Button("Install") { tool.install() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(dir == nil)
                }
            }
        }
        .padding(20)
        .frame(width: 500)
    }

    @ViewBuilder
    private func pathHint(_ dir: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(tool.display(dir)) is not on your PATH. Add this line to ~/.zshrc, then open a new Terminal window:")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            copyRow(tool.pathLine(for: dir))
        }
    }

    private func copyRow(_ text: String) -> some View {
        HStack(spacing: 8) {
            Text(text)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .lineLimit(2)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(copied == text ? "Copied" : "Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                copied = text
            }
            .controlSize(.small)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.5)))
    }

    private func shellQuoted(_ path: String) -> String {
        path.contains(" ") ? "\"\(path)\"" : path
    }
}
