import Foundation

/// Where the running copy lives, and whether it may be replaced in one click.
public enum InstallPlace {
    public enum Refusal: Error, Equatable, Sendable, CustomStringConvertible {
        case notABundle
        case translocated
        case readOnly
        case notWritable(String)
        case unusualLocation(String)
        case notReleaseBuild

        public var description: String {
            switch self {
            case .notABundle: "This copy is not running from an app bundle."
            case .translocated: "macOS runs this copy from a temporary read-only place. Move CleanMyMini to Applications and open it from there."
            case .readOnly: "This copy is on a read-only disk (a disk image, for example)."
            case .notWritable: "CleanMyMini cannot replace itself where it is (no permission to write there)."
            case .unusualLocation: "This copy is not in the Applications folder."
            case .notReleaseBuild: "This copy is a development build, not a signed release."
            }
        }
    }

    /// The folders a one-click update replaces a copy in: `/Applications` and `~/Applications`.
    public static func normalFolders(home: URL) -> [String] {
        ["/Applications", home.appendingPathComponent("Applications").path]
    }

    /// nil when `app` may be replaced: an `.app` bundle in a normal folder (unless
    /// `anyLocation`, a dry-run test override), not translocated, on a writable volume, its folder
    /// and itself writable, and a release build (Developer ID of the team), unless
    /// `allowDevelopmentBuild` (dry run only; the download is still checked in full).
    public static func refusal(for app: URL, home: URL, anyLocation: Bool, allowDevelopmentBuild: Bool,
                               verifier: CodeVerifier = .release) -> Refusal? {
        let app = app.standardizedFileURL
        guard app.pathExtension == "app" else { return .notABundle }
        if app.path.contains("/AppTranslocation/") { return .translocated }
        if let values = try? app.resourceValues(forKeys: [.volumeIsReadOnlyKey]), values.volumeIsReadOnly == true {
            return .readOnly
        }
        let folder = app.deletingLastPathComponent().path
        if !anyLocation && !normalFolders(home: home).contains(folder) { return .unusualLocation(folder) }
        if access(folder, W_OK) != 0 { return .notWritable(folder) }
        if access(app.path, W_OK) != 0 || access(app.appendingPathComponent("Contents").path, W_OK) != 0 {
            return .notWritable(app.path)
        }
        if !allowDevelopmentBuild && !verifier.isReleaseBuild(app) { return .notReleaseBuild }
        return nil
    }
}

/// Swapping the new bundle in place of the running one.
public enum BundleSwap {
    public enum Failure: Error, Equatable, Sendable, CustomStringConvertible {
        case staging(String)
        case swap(String)
        public var description: String {
            switch self {
            case .staging(let why): "No room to prepare the update (\(why))."
            case .swap(let why): "The app could not be replaced (\(why)). The current copy was kept."
            }
        }
    }

    /// A new empty folder on the same volume as `app` (the system's "item replacement" folder),
    /// so the final step is a rename, never a copy.
    public static func stagingDirectory(for app: URL) throws -> URL {
        do {
            // A new, empty, private folder each time; the whole folder goes when the update is done.
            return try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                               appropriateFor: app, create: true)
        } catch {
            throw Failure.staging(error.localizedDescription)
        }
    }

    /// Exchanges `installed` and `new` in one step (`renamex_np` with `RENAME_SWAP`): afterwards
    /// `installed` is the new app and `new` holds the old one. Where the file system cannot swap,
    /// the old bundle is renamed aside first and put back if the new one cannot be moved in.
    public static func swap(installed: URL, with new: URL) throws {
        if renamex_np(new.path, installed.path, UInt32(RENAME_SWAP)) == 0 { return }
        let swapError = errno
        guard swapError == ENOTSUP || swapError == EINVAL else {
            throw Failure.swap(String(cString: strerror(swapError)))
        }
        let aside = installed.deletingLastPathComponent()
            .appendingPathComponent(".\(installed.deletingPathExtension().lastPathComponent)-old-\(getpid()).app")
        guard rename(installed.path, aside.path) == 0 else { throw Failure.swap(String(cString: strerror(errno))) }
        guard rename(new.path, installed.path) == 0 else {
            let moveError = errno
            _ = rename(aside.path, installed.path)
            throw Failure.swap(String(cString: strerror(moveError)))
        }
        // Leave the old copy where the caller expects it (at `new`), to remove it.
        _ = rename(aside.path, new.path)
    }
}

/// Starts the new copy once this process has quit: a tiny shell, in a session of its own (so it
/// outlives the app), waits for this pid to exit (at most 30 s), then runs `command`. If no process
/// of the new copy's executable is running `retryAfter` s later (`open` can find the old copy still
/// registered as running and do nothing), it runs `command` again, `tries` times in all (1.1.2).
public enum Relauncher {
    /// $1 the pid to wait for, $2 the executable that must be running afterwards, $3 seconds
    /// between tries, $4 tries; then the command. Exits 0 once the executable runs, 1 otherwise.
    static let script = """
        pid=$1; exe=$2; pause=$3; tries=$4; shift 4; i=0
        while /bin/kill -0 "$pid" 2>/dev/null && [ $i -lt 300 ]; do /bin/sleep 0.1; i=$((i+1)); done
        n=0
        while [ $n -lt "$tries" ]; do
          n=$((n+1))
          "$@" </dev/null &
          /bin/sleep "$pause"
          if /bin/ps -axww -o comm= | /usr/bin/grep -qxF -- "$exe"; then exit 0; fi
          echo "relauncher: $exe is not running after try $n" >&2
        done
        exit 1
        """

    public static let retryAfter: Double = 2
    public static let tries = 3

    /// `open <app>` for an installed copy.
    public static func openCommand(app: URL) -> [String] { ["/usr/bin/open", app.path] }

    /// The bundle's executable with `arguments` (dry run: the new copy runs with the same test flags).
    public static func directCommand(app: URL, executable: String = "CleanMyMini", arguments: [String]) -> [String] {
        [executablePath(app: app, executable: executable)] + arguments
    }

    /// The path the new copy's process runs from (what `ps` lists for it).
    public static func executablePath(app: URL, executable: String = "CleanMyMini") -> String {
        app.appendingPathComponent("Contents/MacOS/\(executable)").path
    }

    /// The shell's arguments (for tests and the dry run's log).
    public static func arguments(waitingFor pid: pid_t, expecting executable: String, retryAfter: Double = retryAfter,
                                 tries: Int = tries, command: [String]) -> [String] {
        ["/bin/sh", "-c", script, "sh", String(pid), executable, String(retryAfter), String(max(1, tries))] + command
    }

    /// Spawns the waiter and returns its pid. stdin is /dev/null; stdout and stderr are this
    /// process's (a dry run's log keeps going).
    @discardableResult
    public static func spawn(waitingFor pid: pid_t, expecting executable: String, retryAfter: Double = retryAfter,
                             tries: Int = tries, command: [String]) throws -> pid_t {
        let argv = arguments(waitingFor: pid, expecting: executable, retryAfter: retryAfter, tries: tries, command: command)
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addinherit_np(&actions, 1)
        posix_spawn_file_actions_addinherit_np(&actions, 2)
        var cargs = argv.map { strdup($0) } + [nil]
        defer { for p in cargs { free(p) } }
        var child: pid_t = 0
        let status = posix_spawn(&child, "/bin/sh", &actions, &attr, &cargs, environ)
        guard status == 0 else { throw BundleSwap.Failure.swap("the relauncher did not start (\(status))") }
        return child
    }
}
