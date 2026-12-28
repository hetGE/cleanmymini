import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Why a folder can not be emptied by a custom cleaner.
public enum CustomFolderRule: String, Equatable, Sendable, CaseIterable {
    case empty, notAbsolute, outsideHome, homeItself, tooShallow, personal, library, cloud, trash, secrets,
         neverRemoved, gitInternals, gitRoot, holdsRepositories, mountPoint, notAFolder, unresolvable, awkwardSpelling,
         ownedByBuiltIn, ownedByMole, ownedByCustom
}

public struct CustomFolderRefusal: Equatable, Sendable, Error {
    public var rule: CustomFolderRule
    /// One or two plain sentences for the user: what the rule is and why.
    public var message: String
    public init(_ rule: CustomFolderRule, _ message: String) { self.rule = rule; self.message = message }
}

/// The folder rules of "Empty a folder", checked when a custom cleaner is saved or imported and again
/// before every run and preview, on the real path (symbolic links resolved). Conservative by design:
///
/// - Only folders inside the home folder, at least two levels down (`~/.gradle/caches`, not `~/.gradle`).
///   Not the home folder, `/`, a volume, or anything outside the home folder.
/// - Never the personal folders or anything in them: Desktop, Documents, Downloads, Pictures, Movies,
///   Music, Public, Applications.
/// - Inside ~/Library only below Caches, Logs or Developer (`~/Library/Caches/<app>`), or below
///   Application Support when a folder in the path is a cache (`…/Application Support/Code/CachedData`).
///   Never ~/Library itself or any other folder in it (Containers, Mail, Keychains, Preferences, …).
/// - Never iCloud Drive or cloud storage (~/Library/Mobile Documents, ~/Library/CloudStorage), the Trash
///   (its own cleaner owns it), key folders (.ssh, .gnupg, .aws, .azure, .kube, .docker, .password-store),
///   or Xcode archives.
/// - Never a git working tree's root (unless the user confirms it is a build folder), a folder that holds
///   working trees, or anything inside a `.git` folder. Never a mount point.
/// - Never a folder a built-in cleaner, Mole or another custom cleaner already removes ("already
///   handled by …"), in either direction (inside it, or containing it).
///
/// Paths are compared without regard to case or Unicode normalisation, as APFS does.
public struct CustomFolderRules: Sendable {
    /// The home folder as given (the user's real home; tests pass a temporary folder).
    public let home: String

    public init(home: String) {
        self.home = home
    }

    // MARK: Lists

    /// Folders directly in the home folder that hold the user's own files; nothing in them is emptied.
    public static let personalFolders = ["Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music",
                                         "Public", "Applications"]
    /// Folders directly in the home folder that hold keys and credentials.
    public static let secretFolders = [".ssh", ".gnupg", ".aws", ".azure", ".kube", ".docker", ".password-store"]
    /// The only folders of ~/Library a custom cleaner may empty something inside.
    public static let libraryAllowed = ["Caches", "Logs", "Developer"]
    /// Synced elsewhere: emptying them deletes files on other devices too.
    public static let cloudFolders = ["Mobile Documents", "CloudStorage"]
    /// Sync folders some apps keep directly in the home folder (also "OneDrive - Company", "Dropbox (Team)").
    public static let homeCloudFolders = ["Dropbox", "Google Drive", "OneDrive", "Box", "Box Sync", "iCloud Drive (Archive)",
                                          "Creative Cloud Files"]
    /// Key and credential folders below the first level.
    public static let secretPaths = ["~/.config/gh", "~/.config/gcloud", "~/.config/op", "~/.local/share/keyrings",
                                     "~/.cargo/credentials.toml"]
    /// Never removed by any cleaner of this app.
    public static let neverRemoved = ["~/Library/Developer/Xcode/Archives", "~/Library/Developer/Xcode/UserData"]
    /// Version-control folders: never listed as an item, and their presence marks a working tree.
    public static let vcsFolders = [".git", ".hg", ".svn", ".jj"]
    /// What Mole removes on its own that no built-in cleaner declares (docs/DEVELOPMENT.md, "One owner per pile").
    public static let moleOwned = ["~/.npm", "~/Library/Caches/pip", "~/.cache/pip", "~/.cache/uv",
                                   "~/Library/Caches/Yarn", "~/.bun/install/cache", "~/Library/Caches/Homebrew"]

    // MARK: Resolving

    /// A folder as typed, made absolute: `~` expanded, `.` and `..` and repeated or trailing slashes
    /// removed. nil when it is neither `~/…` nor absolute.
    public func expanded(_ folder: String) -> String? {
        let t = folder
        var path: String
        if t == "~" { path = home }
        else if t.hasPrefix("~/") { path = home + "/" + t.dropFirst(2) }
        else if t.hasPrefix("/") { path = t }
        else { return nil }
        return Self.standardized(path)
    }

    /// Lexical clean-up of an absolute path: no empty, `.` or `..` components (`..` at the root stays at the root).
    public static func standardized(_ path: String) -> String {
        var out: [Substring] = []
        for c in path.split(separator: "/", omittingEmptySubsequences: true) {
            if c == "." { continue }
            if c == ".." { if !out.isEmpty { out.removeLast() }; continue }
            out.append(c)
        }
        return "/" + out.joined(separator: "/")
    }

    /// The real path: symbolic links resolved. A tail that does not exist yet is appended as it is,
    /// but only when it truly is missing (ENOENT, and no link of that name). nil when the path cannot
    /// be resolved safely: too many links (libc gives up before the kernel does), a name too long, a
    /// dangling link, or anything else realpath refuses. Such a path is never emptied.
    public static func realPath(_ path: String) -> String? {
        errno = 0
        if let r = realpathOf(path) { return r }
        guard errno == ENOENT else { return nil }
        var comps = components(path)
        var rest: [String] = []
        while !comps.isEmpty {
            let prefix = "/" + comps.joined(separator: "/")
            var st = stat()
            if lstat(prefix, &st) == 0 {
                // It exists (maybe as a link, maybe dangling): it must resolve, or the path is refused.
                guard let r = realpathOf(prefix) else { return nil }
                return standardized(r + "/" + rest.joined(separator: "/"))
            }
            guard errno == ENOENT else { return nil }
            rest.insert(comps.removeLast(), at: 0)
        }
        return standardized("/" + rest.joined(separator: "/"))
    }

    static func realpathOf(_ path: String) -> String? {
        guard let p = realpath(path, nil) else { return nil }
        defer { free(p) }
        return String(cString: p)
    }

    /// The real home folder (resolved once per call).
    var realHome: String { Self.realPath(Self.standardized(home)) ?? Self.standardized(home) }

    /// "~/x/y" for a path inside `base`, else the path itself.
    static func tilde(_ path: String, home: String) -> String {
        if fold(path) == fold(home) { return "~" }
        let prefix = fold(home) + "/"
        guard fold(path).hasPrefix(prefix) else { return path }
        return "~/" + components(path).dropFirst(components(home).count).joined(separator: "/")
    }

    /// Case and Unicode-normalisation insensitive form, for comparisons only.
    public static func fold(_ s: String) -> String {
        s.precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive], locale: nil)
    }

    static func components(_ path: String) -> [String] {
        path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    }

    /// Components of `path` below `base`, or nil when `path` is not `base` or inside it.
    static func relative(_ path: String, to base: String) -> [String]? {
        let p = components(path), b = components(base)
        guard p.count >= b.count else { return nil }
        for (x, y) in zip(p, b) where fold(x) != fold(y) { return nil }
        return Array(p.dropFirst(b.count))
    }

    // MARK: Checking

    /// The first rule `folder` breaks, or nil when it may be emptied.
    /// - Parameters:
    ///   - buildFolderConfirmed: the user ticked "This is a build folder" (only lifts the git-root rule).
    ///   - otherFolders: folders of the other custom cleaners (name, folder), for "already handled by".
    ///   - builtInClaims: (owner title, claim) pairs; defaults to the registry's built-in piles.
    public func check(_ folder: String, buildFolderConfirmed: Bool = false,
                      otherFolders: [(name: String, folder: String)] = [],
                      builtInClaims: [(owner: String, claim: String)] = CustomFolderRules.builtInClaims()) -> CustomFolderRefusal? {
        let trimmed = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return CustomFolderRefusal(.empty, "Choose the folder to empty.") }
        // Never trimmed: "cache " and "cache" are different folders.
        if trimmed != folder || folder.contains(where: { $0.isNewline || $0 == "\0" }) {
            return CustomFolderRefusal(.awkwardSpelling, "The path starts or ends with a space or holds a line break; rename the folder or pick another.")
        }
        guard let lexical = expanded(folder) else {
            return CustomFolderRefusal(.notAbsolute, "Enter a path that starts with ~/ (your home folder) or /.")
        }
        let homeLexical = Self.standardized(home)
        let homeReal = realHome
        guard let real = Self.realPath(lexical) else {
            return CustomFolderRefusal(.unresolvable, "This path goes through links that cannot be followed safely (too many, too long or pointing nowhere), so it is never emptied.")
        }
        // Both the path as written and where it really leads must pass.
        for (path, base) in [(lexical, homeLexical), (real, homeReal)] {
            if let r = placeRule(path, home: base) { return r }
        }
        let tildeForms = [Self.tilde(lexical, home: homeLexical), Self.tilde(real, home: homeReal)]
        for form in tildeForms {
            for p in Self.neverRemoved where Self.overlaps(form, p) {
                return CustomFolderRefusal(.neverRemoved, "Xcode archives and your Xcode settings (UserData) are never removed by CleanMyMini.")
            }
            for p in Self.secretPaths where Self.overlaps(form, p) {
                return CustomFolderRefusal(.secrets, "\(p) holds keys or credentials, so it is never emptied.")
            }
            for (owner, claim) in builtInClaims where claim.hasPrefix("~/") && Self.overlaps(form, claim) {
                if owner == CleanerID.trash.title {
                    return CustomFolderRefusal(.trash, "The Trash has its own cleaner (Settings › Cleaners), which keeps recent items.")
                }
                return CustomFolderRefusal(.ownedByBuiltIn, "Already handled by the \(owner) cleaner.")
            }
            for claim in Self.moleOwned where Self.overlaps(form, claim) {
                return CustomFolderRefusal(.ownedByMole, "Already handled by Mole, which clears this cache when it runs.")
            }
            for other in otherFolders {
                guard let o = expanded(other.folder) else { continue }
                let oForms = [Self.tilde(o, home: homeLexical), Self.tilde(Self.realPath(o) ?? o, home: homeReal)]
                if oForms.contains(where: { Self.overlaps(form, $0) }) {
                    return CustomFolderRefusal(.ownedByCustom, "Already handled by your cleaner “\(other.name)”.")
                }
            }
        }
        return fileSystemRule(real, home: homeReal, buildFolderConfirmed: buildFolderConfirmed)
    }

    /// Rules about where the folder is (no file system access).
    func placeRule(_ path: String, home base: String) -> CustomFolderRefusal? {
        guard let rel = Self.relative(path, to: base) else {
            return CustomFolderRefusal(.outsideHome, "Only folders inside your home folder can be emptied, never the disk, another volume or the system.")
        }
        if rel.isEmpty { return CustomFolderRefusal(.homeItself, "Your home folder itself is never emptied.") }
        let first = Self.fold(rel[0])
        if rel.contains(where: { c in Self.vcsFolders.contains { Self.fold($0) == Self.fold(c) } }) {
            return CustomFolderRefusal(.gitInternals, "This folder is inside a git repository’s .git folder; emptying it would break the repository.")
        }
        if let p = Self.personalFolders.first(where: { Self.fold($0) == first }) {
            return CustomFolderRefusal(.personal, "~/\(p) holds your own files, so nothing in it is emptied by a custom cleaner.")
        }
        if Self.homeCloudFolders.contains(where: { Self.fold($0) == first })
            || first.hasPrefix("onedrive") || first.hasPrefix("dropbox (") || first.hasPrefix("google drive") {
            return CustomFolderRefusal(.cloud, "~/\(rel[0]) syncs to other devices; emptying it would delete files there too.")
        }
        if first == ".trash" {
            return CustomFolderRefusal(.trash, "The Trash has its own cleaner (Settings › Cleaners), which keeps recent items.")
        }
        if let s = Self.secretFolders.first(where: { Self.fold($0) == first }) {
            return CustomFolderRefusal(.secrets, "~/\(s) holds keys or credentials, so it is never emptied.")
        }
        if first == "library" {
            guard rel.count >= 2 else {
                return CustomFolderRefusal(.library, "~/Library itself is never emptied: it holds your apps’ data and settings.")
            }
            let second = Self.fold(rel[1])
            if Self.cloudFolders.contains(where: { Self.fold($0) == second }) {
                return CustomFolderRefusal(.cloud, "iCloud Drive and cloud storage folders sync to your other devices; emptying one would delete files there too.")
            }
            if second == "keychains" {
                return CustomFolderRefusal(.secrets, "~/Library/Keychains holds your passwords and keys, so it is never emptied.")
            }
            if Self.libraryAllowed.contains(where: { Self.fold($0) == second }) {
                if rel.count < 3 {
                    return CustomFolderRefusal(.library, "Pick a folder inside ~/Library/\(rel[1]), such as one app’s folder; never all of it.")
                }
                return nil
            }
            if second == "application support" {
                if rel.count >= 4, rel.dropFirst(3).contains(where: Self.isCacheName) { return nil }
                return CustomFolderRefusal(.library, "In Application Support only cache folders can be emptied (a folder named like Cache inside an app’s folder); the rest is app data.")
            }
            return CustomFolderRefusal(.library, "Inside ~/Library only caches, logs and developer data can be emptied: ~/Library/Caches/…, ~/Library/Logs/… or ~/Library/Developer/….")
        }
        if rel.count < 2 {
            return CustomFolderRefusal(.tooShallow, "Pick a folder at least two levels inside your home folder, such as ~/.gradle/caches. A folder right in your home folder holds too much.")
        }
        return nil
    }

    /// A folder name that says it is a cache: "Cache", "Caches", "CachedData", "Code Cache",
    /// "GPUCache", "CacheStorage", "ShaderCache" (not names that merely contain the word).
    static func isCacheName(_ name: String) -> Bool {
        let n = fold(name)
        return n.hasPrefix("cache") || n.hasSuffix("cache") || n.hasSuffix("caches")
    }

    /// Exists and is a folder (links not followed).
    static func isDirectory(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
    }

    /// A working tree's root (`.git`, `.hg`, `.svn`, `.jj` inside) or a bare git repository.
    static func isRepository(_ path: String) -> Bool {
        var st = stat()
        for v in vcsFolders where lstat(path + "/" + v, &st) == 0 { return true }
        if fold((path as NSString).lastPathComponent).hasSuffix(".git") { return true }
        return lstat(path + "/HEAD", &st) == 0 && isDirectory(path + "/objects") && isDirectory(path + "/refs")
    }

    /// Folders checked for repositories below the folder (two levels) before giving up and refusing.
    static let repositorySearchLimit = 20_000

    /// Rules that look at the folder itself (when it exists).
    func fileSystemRule(_ real: String, home: String, buildFolderConfirmed: Bool) -> CustomFolderRefusal? {
        var st = stat()
        guard lstat(real, &st) == 0 else { return nil }          // not there yet: nothing to empty
        guard (st.st_mode & S_IFMT) == S_IFDIR else {
            return CustomFolderRefusal(.notAFolder, "This is a file, not a folder.")
        }
        var parent = stat()
        if lstat((real as NSString).deletingLastPathComponent, &parent) == 0, parent.st_dev != st.st_dev {
            return CustomFolderRefusal(.mountPoint, "This folder is a separate volume (a mount point), so it is never emptied.")
        }
        // The folder itself, or a folder above it up to the home folder, is a repository.
        if !buildFolderConfirmed {
            if Self.isRepository(real) {
                return CustomFolderRefusal(.gitRoot, "This folder is a repository (git or another version control). Tick “This is a build folder” only if everything in it can be rebuilt.")
            }
            var above = (real as NSString).deletingLastPathComponent
            while let rel = Self.relative(above, to: home), !rel.isEmpty {
                if Self.isRepository(above) {
                    return CustomFolderRefusal(.gitRoot, "This folder is inside the repository \((above as NSString).lastPathComponent). Tick “This is a build folder” only if everything in it can be rebuilt.")
                }
                above = (above as NSString).deletingLastPathComponent
            }
        }
        // Repositories one or two levels down would be deleted with it.
        var checked = 0
        for child in Self.subfolders(real) {
            checked += 1
            if Self.isRepository(child) {
                return CustomFolderRefusal(.holdsRepositories, "This folder holds a repository (\((child as NSString).lastPathComponent)); emptying it would delete it.")
            }
            for grandchild in Self.subfolders(child) {
                checked += 1
                if checked > Self.repositorySearchLimit {
                    return CustomFolderRefusal(.holdsRepositories, "This folder holds too many folders to check for repositories, so it is not emptied. Pick a folder further down.")
                }
                if Self.isRepository(grandchild) {
                    return CustomFolderRefusal(.holdsRepositories, "This folder holds a repository (\((child as NSString).lastPathComponent)/\((grandchild as NSString).lastPathComponent)); emptying it would delete it.")
                }
            }
        }
        return nil
    }

    /// Direct subfolders (links not followed).
    static func subfolders(_ path: String) -> [String] {
        // A version-control folder itself is never an item (it is how the repository is recognised).
        ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? [])
            .filter { n in !vcsFolders.contains { fold($0) == fold(n) } }
            .map { path + "/" + $0 }.filter(isDirectory)
    }

    // MARK: Ownership

    /// One of the two `~/…` paths (claims may use `*` in a component) is the other or inside it.
    public static func overlaps(_ a: String, _ b: String) -> Bool {
        let x = components(a), y = components(b)
        guard let hx = x.first, let hy = y.first, hx == "~", hy == "~" else { return false }
        for (p, q) in zip(x, y) where !componentMatches(p, q) { return false }
        return true
    }

    /// Case-insensitive; either side may be a glob (`*.dev.orbstack`, `com.apple.siri.*`).
    static func componentMatches(_ a: String, _ b: String) -> Bool {
        let fa = fold(a), fb = fold(b)
        if fa == fb { return true }
        if b.contains("*") || b.contains("?") || b.contains("[") { if fnmatch(fb, fa, 0) == 0 { return true } }
        if a.contains("*") || a.contains("?") || a.contains("[") { if fnmatch(fa, fb, 0) == 0 { return true } }
        return false
    }

    /// The built-in cleaners' path claims (and Mole's), with the owner's title.
    public static func builtInClaims() -> [(owner: String, claim: String)] {
        CleanerRegistry.builtIn.flatMap { d in d.piles.flatMap { p in p.claims.map { (d.title, $0) } } }
    }
}
