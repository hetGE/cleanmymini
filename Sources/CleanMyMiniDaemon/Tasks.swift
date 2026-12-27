import Darwin
import Foundation
import os

let log = Logger(subsystem: "com.hetge.CleanMyMini.daemon", category: "daemon")

struct TaskReply {
    var exitCode: Int32
    var lines: [String] = []
    var bytes: Int64 = 0
    var output: String { lines.joined(separator: "\n") }
}

/// Runs a fixed system binary with a fixed minimal environment; returns exit code and output.
@discardableResult
func runSystemTool(_ path: String, _ args: [String]) -> (Int32, String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    p.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "C"]
    p.standardInput = FileHandle.nullDevice
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    do { try p.run() } catch { return (-1, "cannot run \(path): \(error.localizedDescription)") }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(decoding: data, as: UTF8.self))
}

func processName(_ pid: pid_t) -> String {
    var buf = [CChar](repeating: 0, count: 256)
    let n = proc_name(pid, &buf, UInt32(buf.count))
    return n > 0 ? String(cString: buf) : "unknown"
}

// MARK: - Power log (port of clean-powerlog.sh)

enum PowerlogTask {
    static func run(dryRun: Bool, force: Bool) -> TaskReply {
        var r = TaskReply(exitCode: 0)
        let db = PathRules.powerlogDB
        r.lines.append("powerlog total: \(PathRules.human(PathRules.allocatedSize(PathRules.powerlogRoot)))")

        let dbSize: Int64
        switch PathRules.powerlogDBState(db) {
        case .missing:
            r.lines.append("DB not found: \(db) (nothing to do)")
            return r
        case .symlink:
            r.lines.append("Refusing: \(db) is a symlink.")
            r.exitCode = 1
            return r
        case .notRegular:
            r.lines.append("Refusing: \(db) is not a regular file.")
            r.exitCode = 1
            return r
        case .regular(let size):
            dbSize = size
        }
        let wal = PathRules.regularFileSize(db + "-wal")
        let shm = PathRules.regularFileSize(db + "-shm")
        r.lines.append("DB size: \(PathRules.human(dbSize))  (\(db))")
        let wouldRemove = PathRules.powerlogWouldRemove(dbSize: dbSize, walSize: wal, shmSize: shm, force: force)

        if dryRun {
            r.bytes = wouldRemove
            if wouldRemove == 0 { r.lines.append("Below threshold (1 GB); a run would not delete it.") }
            return r
        }
        guard geteuid() == 0 else {
            r.lines.append("The daemon is not running as root.")
            r.exitCode = 1
            return r
        }
        if wouldRemove == 0 {
            r.lines.append("Below threshold (1 GB). Nothing removed.")
            return r
        }

        r.lines.append("Removing DB + WAL/SHM...")
        // Re-check right before unlinking; unlink never follows a symlink anyway.
        guard case .regular = PathRules.powerlogDBState(db) else {
            r.lines.append("Refusing: \(db) changed type before removal.")
            r.exitCode = 1
            return r
        }
        var removed: Int64 = 0
        for (path, size) in [(db, dbSize), (db + "-wal", wal), (db + "-shm", shm)] {
            guard case .regular = PathRules.powerlogDBState(path) else { continue }
            if unlink(path) == 0 {
                removed += size
            } else {
                r.lines.append("Could not remove \(path): \(String(cString: strerror(errno)))")
                r.exitCode = 1
            }
        }
        r.bytes = removed

        r.lines.append("Restarting PerfPowerServices...")
        runSystemTool("/bin/launchctl", ["kickstart", "-k", PathRules.powerlogService])
        sleep(3)

        // Release processes still holding the deleted DB open (twice at most).
        if !releaseHandles(&r) && !releaseHandles(&r) {
            r.lines.append("Warning: a process still holds the deleted DB open; space will be freed after a reboot.")
        }
        r.lines.append("Done.")
        return r
    }

    /// Returns true when nothing holds the deleted DB (script: release_handles).
    static func releaseHandles(_ r: inout TaskReply) -> Bool {
        let (_, out) = runSystemTool("/usr/sbin/lsof", ["+L1"])
        var pids = Set<pid_t>()
        for line in out.split(separator: "\n") where line.contains("CurrentBackgroundProcessingDB") {
            let cols = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            if cols.count > 1, let pid = pid_t(cols[1]), pid > 1 { pids.insert(pid) }
        }
        if pids.isEmpty { return true }
        for pid in pids.sorted() {
            r.lines.append("Releasing deleted DB held by: \(processName(pid)) (pid \(pid))")
            kill(pid, SIGTERM)
        }
        sleep(3)
        return false
    }
}

// MARK: - Apple AI system model bundles (system part of clean-appleai.sh)

enum AppleAIAssetsTask {
    static func run(dryRun: Bool) -> TaskReply {
        run(dryRun: dryRun, root: PathRules.assetsRoot)
    }

    /// `root` is PathRules.assetsRoot in production; only the self-test passes another value,
    /// and the self-test always uses dryRun.
    static func run(dryRun: Bool, root: String) -> TaskReply {
        var r = TaskReply(exitCode: 0)
        var failed = false
        let selection = PathRules.selectAssetBundles(root: root)
        for s in selection.skipped {
            r.lines.append("Skipping redirected path: \(s)")
            failed = true
        }
        var sizes: [(String, Int64)] = []
        for item in selection.selected {
            sizes.append((item, PathRules.allocatedSize(item)))
        }
        let total = sizes.reduce(0) { $0 + $1.1 }
        r.lines.append("System model bundles (\(sizes.count))")
        for (item, size) in sizes { r.lines.append("  \(PathRules.human(size))\t\(item)") }
        if !sizes.isEmpty { r.lines.append("  \(PathRules.human(total))\ttotal") }

        if dryRun {
            r.bytes = total
            r.exitCode = failed ? 1 : 0
            return r
        }
        guard geteuid() == 0 else {
            r.lines.append("The daemon is not running as root.")
            r.exitCode = 1
            return r
        }
        var removed: Int64 = 0
        for (item, size) in sizes {
            // Re-validate immediately before removal.
            guard PathRules.isSafeAssetPath(item, root: root) else {
                r.lines.append("Skipping (changed): \(item)")
                failed = true
                continue
            }
            let (code, out) = runSystemTool("/bin/rm", ["-rf", "--", item])
            if code == 0 {
                removed += size
                r.lines.append("Removed \(item)")
            } else {
                failed = true
                r.lines.append("Could not fully remove \(item): \(out.trimmingCharacters(in: .whitespacesAndNewlines))")
            }
        }
        r.bytes = removed
        if failed {
            r.lines.append("Cleanup incomplete. macOS may protect some files.")
            r.exitCode = 1
        } else {
            r.lines.append("System model bundles removed.")
        }
        return r
    }
}

// MARK: - Access check (read-only)

/// Whether the daemon can list the directories its two cleaners work in.
/// Never changes anything. A directory that does not exist counts as readable (nothing to clean).
enum AccessCheck {
    enum Listing: Equatable {
        case readable
        case missing
        case denied(String)     // strerror text
    }

    static func list(_ path: String) -> Listing {
        guard let dir = opendir(path) else {
            let e = errno
            if e == ENOENT || e == ENOTDIR { return .missing }
            return .denied(String(cString: strerror(e)))
        }
        defer { closedir(dir) }
        errno = 0
        if readdir(dir) == nil, errno != 0 { return .denied(String(cString: strerror(errno))) }
        return .readable
    }

    struct Result: Equatable {
        var powerlogReadable: Bool
        var assetsReadable: Bool
        var detail: String
    }

    /// Production paths are the compile-time constants; only the self-test passes others.
    static func run(powerlogDir: String = PathRules.powerlogDir, assetsRoot: String = PathRules.assetsRoot) -> Result {
        var lines: [String] = []
        func readable(_ path: String) -> Bool {
            if case .denied(let why) = list(path) {
                lines.append("Cannot list \(path): \(why)")
                return false
            }
            return true
        }
        let p = readable(powerlogDir)
        let a = readable(assetsRoot)
        return Result(powerlogReadable: p, assetsReadable: a, detail: lines.joined(separator: "\n"))
    }
}
