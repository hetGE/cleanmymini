import Foundation
import CleanCore

/// One row of `ps -axo pid=,ppid=,command=`.
public struct ProcessEntry: Equatable, Sendable {
    public var pid: Int32
    public var ppid: Int32
    public var command: String
    public init(pid: Int32, ppid: Int32, command: String) {
        self.pid = pid; self.ppid = ppid; self.command = command
    }
    /// Whitespace-split arguments (ps joins argv with spaces, so paths with spaces split too).
    public var args: [String] { command.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init) }
    public var executableName: String { (args.first.map { ($0 as NSString).lastPathComponent }) ?? "" }
}

public enum ProcessTableParser {
    public static func parse(_ output: String) -> [ProcessEntry] {
        output.split(separator: "\n").compactMap { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard parts.count >= 2, let pid = Int32(parts[0]), let ppid = Int32(parts[1]) else { return nil }
            let cmd = parts.count == 3 ? String(parts[2]).trimmingCharacters(in: .whitespaces) : ""
            return ProcessEntry(pid: pid, ppid: ppid, command: cmd)
        }
    }
}

/// An agent CLI recognised by its executable basename.
public struct AgentSignature: Equatable, Sendable {
    public var executable: String
    public var name: String
    public init(executable: String, name: String) { self.executable = executable; self.name = name }

    public static let defaults: [AgentSignature] = [
        .init(executable: "claude", name: "Claude Code"),
        .init(executable: "codex", name: "Codex"),
        .init(executable: "cursor-agent", name: "Cursor Agent"),
        .init(executable: "aider", name: "Aider"),
        .init(executable: "gemini", name: "Gemini CLI"),
        .init(executable: "opencode", name: "opencode"),
        .init(executable: "amp", name: "Amp"),
    ]
}

/// Pure classification: evidence in, ActivityReport out.
public struct ActivityClassifier: Sendable {
    public var agents: [AgentSignature]
    public static let pnpmInstallCommands: Set<String> = [
        "install", "i", "add", "update", "up", "upgrade", "dlx", "create", "import", "rebuild", "fetch", "store",
    ]
    static let dockerNames: Set<String> = ["docker", "docker-compose", "docker-buildx"]
    static let scriptHosts: Set<String> = ["node", "bun", "deno"]
    /// pnpm flags that take a value as the next argument.
    static let pnpmValueFlags: Set<String> = ["-C", "--dir", "-F", "--filter", "--workspace-dir", "--reporter", "--loglevel"]

    public init(agents: [AgentSignature] = AgentSignature.defaults) { self.agents = agents }

    // MARK: Matching

    /// Name an agent signature for this process, if it is one (argv0 basename, or node running a script of that name).
    func agentName(for p: ProcessEntry) -> String? {
        let args = p.args
        guard let first = args.first else { return nil }
        var candidates = [(first as NSString).lastPathComponent]
        if Self.scriptHosts.contains(candidates[0]), let script = args.dropFirst().first(where: { !$0.hasPrefix("-") }) {
            let base = (script as NSString).lastPathComponent
            candidates.append(base)
            let ext = (base as NSString).pathExtension
            if ["js", "cjs", "mjs", "ts"].contains(ext) { candidates.append((base as NSString).deletingPathExtension) }
        }
        for sig in agents where candidates.contains(sig.executable) { return sig.name }
        return nil
    }

    /// Arguments after the pnpm entry point, or nil if the process is not pnpm.
    func pnpmArguments(_ p: ProcessEntry) -> [String]? {
        let args = p.args
        guard let first = args.first else { return nil }
        let base = (first as NSString).lastPathComponent
        if base == "pnpm" { return Array(args.dropFirst()) }
        if Self.scriptHosts.contains(base),
           let idx = args.indices.dropFirst().first(where: { !args[$0].hasPrefix("-") }) {
            let script = (args[idx] as NSString).lastPathComponent
            if script == "pnpm" || script == "pnpm.cjs" || script == "pnpm.mjs" || script == "pnpm.js" {
                return Array(args[(idx + 1)...])
            }
        }
        return nil
    }

    /// First pnpm subcommand, skipping flags (and the values of flags that take one).
    func pnpmSubcommand(_ rest: [String]) -> String? {
        var i = 0
        while i < rest.count {
            let a = rest[i]
            if a.hasPrefix("-") {
                if Self.pnpmValueFlags.contains(a) { i += 2 } else { i += 1 }
                continue
            }
            return a
        }
        return nil
    }

    public func isPnpmInstall(_ p: ProcessEntry) -> Bool {
        guard let rest = pnpmArguments(p), let sub = pnpmSubcommand(rest) else { return false }
        return Self.pnpmInstallCommands.contains(sub)
    }

    public func isDockerCommandInFlight(_ p: ProcessEntry) -> Bool {
        let args = p.args
        guard Self.dockerNames.contains(p.executableName) else { return false }
        if p.command.contains("/OrbStack.app/") { return false }      // OrbStack's own helpers
        if Array(args.dropFirst()) == ["ps", "-q"] { return false }    // the probe's own call
        return true
    }

    public func isOrbStackVMManager(_ p: ProcessEntry) -> Bool {
        p.command.contains("OrbStack Helper") && p.args.contains("vmgr")
    }

    func startedBy(_ p: ProcessEntry, table: [Int32: ProcessEntry]) -> String? {
        var current = p.ppid
        var seen: Set<Int32> = [p.pid]
        while current > 1, !seen.contains(current), let parent = table[current] {
            if let name = agentName(for: parent) { return name }
            seen.insert(current)
            current = parent.ppid
        }
        return nil
    }

    static func shortCommand(_ p: ProcessEntry, rest: [String]? = nil, name: String? = nil) -> String {
        let head = name ?? p.executableName
        let tail = (rest ?? Array(p.args.dropFirst())).filter { !$0.hasPrefix("-") }.prefix(3)
        let s = ([head] + tail).joined(separator: " ")
        return s.count > 60 ? String(s.prefix(57)) + "..." : s
    }

    // MARK: Classification

    public func classify(orbStackRunning: Bool, runningContainers: Int,
                         processes: [ProcessEntry], secondsSinceUserInput: Double?) -> ActivityReport {
        let table = Dictionary(processes.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        var r = ActivityReport()
        r.orbStackRunning = orbStackRunning || processes.contains(where: isOrbStackVMManager)
        r.runningContainers = max(0, runningContainers)
        r.secondsSinceUserInput = secondsSinceUserInput

        for p in processes {
            if isDockerCommandInFlight(p) {
                r.dockerCommands.append(ProcessSummary(pid: p.pid, command: Self.shortCommand(p),
                                                       startedBy: startedBy(p, table: table)))
            } else if isPnpmInstall(p) {
                r.pnpmInstalls.append(ProcessSummary(pid: p.pid,
                                                     command: Self.shortCommand(p, rest: pnpmArguments(p), name: "pnpm"),
                                                     startedBy: startedBy(p, table: table)))
            }
        }
        // A pnpm install spawns child pnpm processes; keep only the outermost.
        let pnpmPIDs = Set(r.pnpmInstalls.map(\.pid))
        r.pnpmInstalls.removeAll { s in table[s.pid].map { pnpmPIDs.contains($0.ppid) } ?? false }
        let dockerPIDs = Set(r.dockerCommands.map(\.pid))
        r.dockerCommands.removeAll { s in table[s.pid].map { dockerPIDs.contains($0.ppid) } ?? false }

        let found = Set(processes.compactMap(agentName(for:)))
        r.agentSessions = agents.map(\.name).filter { found.contains($0) }.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }

        if r.runningContainers > 0 || !r.dockerCommands.isEmpty {
            r.busy.insert(.orbstack)
            r.reasons[.orbstack] = Self.orbReason(containers: r.runningContainers, docker: r.dockerCommands)
        }
        if !r.pnpmInstalls.isEmpty {
            r.busy.insert(.pnpm)
            r.reasons[.pnpm] = Self.pnpmReason(r.pnpmInstalls)
        }
        return r
    }

    static func byClause(_ items: [ProcessSummary]) -> String? {
        let names = items.compactMap(\.startedBy).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        return names.isEmpty ? nil : names.joined(separator: " and ")
    }

    static func orbReason(containers: Int, docker: [ProcessSummary]) -> String {
        let by = byClause(docker)
        if containers > 0 {
            let base = containers == 1 ? "1 container is running" : "\(containers) containers are running"
            return by.map { "\(base), started by \($0)." } ?? "\(base) in OrbStack."
        }
        let cmd = docker.first?.command ?? "docker"
        let base = docker.count == 1 ? "\"\(cmd)\" is running" : "\(docker.count) docker commands are running"
        return by.map { "\(base), started by \($0)." } ?? "\(base)."
    }

    static func pnpmReason(_ installs: [ProcessSummary]) -> String {
        let cmd = installs.first?.command ?? "pnpm install"
        let base = installs.count == 1 ? cmd : "\(installs.count) pnpm installs"
        let verb = installs.count == 1 ? "is" : "are"
        if let by = byClause(installs) { return "\(base) \(verb) running, started by \(by)." }
        return "\(base) \(verb) running in the background."
    }
}
