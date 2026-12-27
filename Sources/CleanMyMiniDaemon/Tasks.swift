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
    ///
    /// Exit codes: 0 when everything removable was removed, including runs where some bundles
    /// are protected by macOS (left alone, reported, not counted). 1 for redirected paths,
    /// a bundle that changed before removal, or an rm error other than a protection error.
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
            sizes.append((item, PathRules.assetBundleSize(item)))
        }
        let total = sizes.reduce(0) { $0 + $1.1 }
        r.lines.append("System model bundles (\(sizes.count))")
        for (item, size) in sizes { r.lines.append("  \(PathRules.human(size))\t\(item)") }
        if !sizes.isEmpty { r.lines.append("  \(PathRules.human(total))\ttotal") }
        if !selection.protected.isEmpty {
            r.lines.append("Left alone, protected by macOS (\(selection.protected.count)):")
            for item in selection.protected {
                r.lines.append("  \(item) (\(PathRules.protectionReason(item) ?? "protected"))")
            }
        }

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
        var removedCount = 0
        var protectedCount = selection.protected.count
        var protectedReasons: [String] = selection.protected.isEmpty ? [] : ["secure model images that macOS keeps mounted read-only"]
        var failedCount = 0
        var failedReasons: [String] = []
        for (item, size) in sizes {
            // Re-validate immediately before removal.
            guard PathRules.isSafeAssetPath(item, root: root) else {
                r.lines.append("Skipping (changed): \(item)")
                log.error("appleAI skip (changed before removal): \(item, privacy: .public)")
                failed = true
                failedCount += 1
                continue
            }
            if let why = PathRules.protectionReason(item) {
                r.lines.append("Left alone (\(why)): \(item)")
                protectedCount += 1
                if !protectedReasons.contains(why) { protectedReasons.append(why) }
                continue
            }
            let (code, out) = runSystemTool("/bin/rm", ["-rf", "--", item])
            if code == 0 {
                removed += size
                removedCount += 1
                r.lines.append("Removed \(item)")
                continue
            }
            // Count only what really went: whatever is left of the bundle is subtracted.
            let left = PathRules.lstatMode(item) == nil ? 0 : PathRules.assetBundleSize(item)
            removed += max(0, size - left)
            let trimmed = Self.trimmedErrorText(out)
            log.error("appleAI rm failed (exit \(code)) for \(item, privacy: .public): \(trimmed, privacy: .public)")
            let errors = PathRules.classifyRemovalErrors(out)
            r.lines.append("Could not fully remove \(item): \(errors.reasons.isEmpty ? "exit code \(code)" : errors.reasons.joined(separator: "; "))")
            if errors.onlyProtection && !errors.reasons.isEmpty {
                protectedCount += 1
                for why in errors.reasons where !protectedReasons.contains(why) { protectedReasons.append(why) }
            } else {
                failed = true
                failedCount += 1
                for why in errors.reasons where !failedReasons.contains(why) { failedReasons.append(why) }
                if errors.reasons.isEmpty, !failedReasons.contains("exit code \(code)") { failedReasons.append("exit code \(code)") }
            }
        }
        r.bytes = removed
        let summary = Self.summary(removedCount: removedCount, removedBytes: removed,
                                   protectedCount: protectedCount, protectedReasons: protectedReasons,
                                   failedCount: failedCount + selection.skipped.count,
                                   failedReasons: failedReasons + (selection.skipped.isEmpty ? [] : ["redirected path"]))
        r.lines.append(summary)
        log.info("appleAI result: \(summary, privacy: .public)")
        r.exitCode = failed ? 1 : 0
        return r
    }

    /// stderr of rm, whitespace-trimmed and capped so one huge tree cannot flood the log.
    static func trimmedErrorText(_ out: String, maxLines: Int = 20) -> String {
        let lines = out.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var text = lines.prefix(maxLines).joined(separator: " | ")
        if lines.count > maxLines { text += " | (\(lines.count - maxLines) more lines)" }
        return text
    }

    /// One human-readable line; the app shows the last output line as the step's result.
    /// e.g. "Removed 14 bundles (558.3 MB). 4 left alone: protected by macOS (read-only file system)."
    static func summary(removedCount: Int, removedBytes: Int64, protectedCount: Int, protectedReasons: [String],
                        failedCount: Int, failedReasons: [String]) -> String {
        func bundles(_ n: Int) -> String { n == 1 ? "1 bundle" : "\(n) bundles" }
        var parts: [String] = []
        if removedCount > 0 || removedBytes > 0 {
            parts.append("Removed \(bundles(removedCount)) (\(PathRules.human(removedBytes))).")
        } else {
            parts.append("Removed nothing.")
        }
        if protectedCount > 0 {
            let why = protectedReasons.isEmpty ? "" : " (\(protectedReasons.joined(separator: "; ")))"
            parts.append("\(protectedCount) left alone: protected by macOS\(why).")
        }
        if failedCount > 0 {
            let why = failedReasons.isEmpty ? "" : ": \(failedReasons.joined(separator: "; "))"
            parts.append("\(failedCount) could not be removed\(why).")
        }
        return parts.joined(separator: " ")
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
