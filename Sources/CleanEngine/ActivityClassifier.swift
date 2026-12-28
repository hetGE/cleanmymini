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
        if p.command.contains("/Docker.app/Contents/MacOS/") { return false }  // Docker Desktop's own helpers
        if Array(args.suffix(2)) == ["ps", "-q"] { return false }       // the probe's own calls
        return true
    }

    /// Docker Desktop's engine side is up (its backend runs only while Docker Desktop does).
    public func isDockerDesktopBackend(_ p: ProcessEntry) -> Bool {
        p.executableName == "com.docker.backend" || p.command.contains("/Docker.app/Contents/MacOS/com.docker.backend")
    }

    /// Compile jobs and build tools that Xcode or SwiftPM run while building.
    static let xcodeBuildExecutables: Set<String> = [
        "xcodebuild", "swift-build", "swift-frontend", "swiftc", "clang", "clang++", "ld", "actool", "ibtool", "xctest",
    ]

    /// "xcodebuild", "swift-build"… when this process is part of an Xcode or Swift build.
    public func xcodeBuildDescription(_ p: ProcessEntry) -> String? {
        let name = p.executableName
        return Self.xcodeBuildExecutables.contains(name) ? name : nil
    }

    /// A Homebrew command (the `brew` launcher, or the Ruby process it hands over to).
    public func isBrew(_ p: ProcessEntry) -> Bool { brewArguments(p) != nil }

    /// The arguments of a brew command (after `brew`, `brew.sh` or `brew.rb`), or nil.
    func brewArguments(_ p: ProcessEntry) -> [String]? {
        let args = p.args
        if p.executableName == "brew" { return Array(args.dropFirst()) }
        if let i = args.firstIndex(where: { $0.hasSuffix("/Library/Homebrew/brew.sh") || $0.hasSuffix("/Library/Homebrew/brew.rb") }) {
            return Array(args[(i + 1)...])
        }
        return nil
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

    // MARK: Builds (Mole)

    /// Executables that are a build, a compile job or a dev server whatever their arguments.
    static let buildExecutables: Set<String> = [
        "xcodebuild", "swift-build", "swift-frontend", "clang", "clang++", "cargo", "rustc",
        "next", "next-server", "vite", "turbo", "webpack", "webpack-cli",
    ]
    /// Node package managers and the subcommands that install or build.
    static let packageManagerBuildCommands: [String: Set<String>] = [
        "pnpm": pnpmInstallCommands.union(["build"]),
        "npm": ["install", "i", "ci", "add", "update", "up", "upgrade", "rebuild", "build", "exec", "x"],
        "yarn": ["install", "add", "upgrade", "build", "dlx"],
    ]
    /// Entry-point script names a node/bun process may run for those tools.
    static let nodeToolScripts: [String: String] = [
        "pnpm": "pnpm", "pnpm.cjs": "pnpm", "pnpm.mjs": "pnpm", "pnpm.js": "pnpm",
        "npm": "npm", "npm-cli.js": "npm", "yarn": "yarn", "yarn.js": "yarn", "yarn.cjs": "yarn",
        "next": "next", "vite": "vite", "vite.js": "vite", "turbo": "turbo", "webpack": "webpack",
        "webpack.js": "webpack", "webpack-cli": "webpack",
    ]

    /// The tool a process is (its argv0 basename, or the script a node/bun/deno process runs) and its arguments.
    func tool(_ p: ProcessEntry) -> (name: String, rest: [String])? {
        let args = p.args
        guard let first = args.first else { return nil }
        let base = (first as NSString).lastPathComponent
        if Self.scriptHosts.contains(base),
           let idx = args.indices.dropFirst().first(where: { !args[$0].hasPrefix("-") }) {
            let script = (args[idx] as NSString).lastPathComponent
            if let name = Self.nodeToolScripts[script], !name.isEmpty { return (name, Array(args[(idx + 1)...])) }
            // .../next/dist/bin/next, .../vite/bin/vite.js, .../webpack/bin/webpack.js
            for name in ["next", "vite", "webpack", "turbo"] where args[idx].contains("/node_modules/\(name)/") {
                return (name, Array(args[(idx + 1)...]))
            }
            return nil
        }
        // Next.js renames its server process "next-server (v15.1.0)".
        if base.hasPrefix("next-server") { return ("next-server", Array(args.dropFirst())) }
        return (base, Array(args.dropFirst()))
    }

    /// Short name of the build this process is ("xcodebuild", "pnpm install", "docker build"), or nil.
    public func buildDescription(_ p: ProcessEntry) -> String? {
        guard let (name, rest) = tool(p) else { return nil }
        if Self.buildExecutables.contains(name) { return name }
        if let subs = Self.packageManagerBuildCommands[name] {
            let sub = pnpmSubcommand(rest)
            if name == "yarn" && sub == nil { return "yarn install" }      // bare `yarn` installs
            guard let sub else { return nil }
            if subs.contains(sub) { return "\(name) \(sub)" }
            if sub == "run", let i = rest.firstIndex(of: "run"), i + 1 < rest.count,
               ["build", "dev", "start"].contains(rest[i + 1]) {
                return "\(name) run \(rest[i + 1])"
            }
            return nil
        }
        let words = rest.filter { !$0.hasPrefix("-") }
        switch name {
        case "docker", "docker-buildx":
            if words.first == "build" || words.prefix(2) == ["buildx", "build"] || words.prefix(2) == ["compose", "build"]
                || (name == "docker-buildx" && words.first == "build") {
                return "docker build"
            }
        case "uv":
            if words.first == "sync" || words.first == "add" || words.prefix(2) == ["pip", "install"] || words.prefix(2) == ["pip", "sync"] {
                return "uv \(words.prefix(2).joined(separator: " "))"
            }
        case "pip", "pip3":
            if words.first == "install" { return "pip install" }
        default:
            if name.hasPrefix("python"), let m = rest.firstIndex(of: "-m"), m + 2 < rest.count,
               rest[m + 1] == "pip", rest[m + 2] == "install" {
                return "pip install"
            }
        }
        return nil
    }

    static func buildReason(_ builds: [ProcessSummary]) -> String {
        let names = builds.map(\.command).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        let base: String
        if builds.count == 1 {
            base = "\(names[0]) is running"
        } else if names.count == 1 {
            base = "\(builds.count) \(names[0]) processes are running"
        } else {
            let shown = names.prefix(2).joined(separator: ", ") + (names.count > 2 ? "…" : "")
            base = "\(builds.count) builds are running (\(shown))"
        }
        return byClause(builds).map { "\(base), started by \($0)." } ?? "\(base)."
    }

    // MARK: Classification

    public func classify(orbStackRunning: Bool, runningContainers: Int,
                         processes: [ProcessEntry], secondsSinceUserInput: Double?,
                         dockerDesktopContainers: Int = 0) -> ActivityReport {
        let table = Dictionary(processes.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        var r = ActivityReport()
        r.orbStackRunning = orbStackRunning || processes.contains(where: isOrbStackVMManager)
        r.runningContainers = max(0, runningContainers)
        r.secondsSinceUserInput = secondsSinceUserInput
        r.processNames = Set(processes.map(\.executableName).filter { !$0.isEmpty })

        var builds: [ProcessSummary] = []
        var xcodeBuilds: [ProcessSummary] = []
        var brews: [ProcessSummary] = []
        for p in processes {
            if let build = xcodeBuildDescription(p) {
                xcodeBuilds.append(ProcessSummary(pid: p.pid, command: build, startedBy: startedBy(p, table: table)))
            }
            if let rest = brewArguments(p) {
                brews.append(ProcessSummary(pid: p.pid, command: Self.shortCommand(p, rest: rest, name: "brew"), startedBy: startedBy(p, table: table)))
            }
            if let build = buildDescription(p) {
                builds.append(ProcessSummary(pid: p.pid, command: build, startedBy: startedBy(p, table: table)))
            }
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

        // A build spawns compile jobs (xcodebuild → clang, swift-build → swift-frontend); name the outermost.
        let buildPIDs = Set(builds.map(\.pid))
        builds.removeAll { b in Self.hasAncestor(b.pid, in: buildPIDs, table: table) }

        let found = Set(processes.compactMap(agentName(for:)))
        r.agentSessions = agents.map(\.name).filter { found.contains($0) }.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }

        let xcodePIDs = Set(xcodeBuilds.map(\.pid))
        xcodeBuilds.removeAll { b in Self.hasAncestor(b.pid, in: xcodePIDs, table: table) }
        let brewPIDs = Set(brews.map(\.pid))
        brews.removeAll { b in Self.hasAncestor(b.pid, in: brewPIDs, table: table) }
        let dockerDesktopUp = processes.contains(where: isDockerDesktopBackend)

        // Each cleaner's busy rule (CleanerRegistry, the user's own cleaners included), with one sentence for the user.
        for d in CleanerRegistry.all {
            let reason: String?
            switch d.busy {
            case .none:
                reason = nil
            case .orbStack:
                reason = r.runningContainers > 0 || !r.dockerCommands.isEmpty
                    ? Self.orbReason(containers: r.runningContainers, docker: r.dockerCommands) : nil
            case .pnpmInstall:
                reason = r.pnpmInstalls.isEmpty ? nil : Self.pnpmReason(r.pnpmInstalls)
            case .anyBuild:
                // Mole deletes developer caches (DerivedData, SwiftPM, npm, uv …): busy while a build runs.
                // An agent session on its own is not a reason, as for pnpm and OrbStack.
                reason = builds.isEmpty ? nil : Self.buildReason(builds)
            case .xcodeBuild:
                reason = xcodeBuilds.isEmpty ? nil : Self.buildReason(xcodeBuilds)
            case .brewRunning:
                reason = brews.isEmpty ? nil : Self.buildReason(brews)
            case .dockerDesktop:
                // A docker command may talk to either engine; while Docker Desktop runs it counts here too.
                reason = dockerDesktopContainers > 0 || (dockerDesktopUp && !r.dockerCommands.isEmpty)
                    ? Self.dockerDesktopReason(containers: dockerDesktopContainers, docker: r.dockerCommands) : nil
            case .processNames:
                let matching = Self.processesNamed(d.busyProcessNames, in: processes)
                reason = matching.isEmpty ? nil : Self.buildReason(matching.map {
                    ProcessSummary(pid: $0.pid, command: $0.executableName, startedBy: startedBy($0, table: table))
                })
            }
            if let reason {
                r.busy.insert(d.id)
                r.reasons[d.id] = reason
            }
        }
        return r
    }

    /// Processes whose executable name is one of `names` (case-insensitive), outermost first.
    static func processesNamed(_ names: [String], in processes: [ProcessEntry]) -> [ProcessEntry] {
        let wanted = Set(names.map { $0.lowercased() })
        guard !wanted.isEmpty else { return [] }
        return processes.filter { wanted.contains($0.executableName.lowercased()) }
    }

    static func hasAncestor(_ pid: Int32, in set: Set<Int32>, table: [Int32: ProcessEntry]) -> Bool {
        var current = table[pid]?.ppid ?? 0
        var seen: Set<Int32> = [pid]
        while current > 1, !seen.contains(current) {
            if set.contains(current) { return true }
            seen.insert(current)
            current = table[current]?.ppid ?? 0
        }
        return false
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

    static func dockerDesktopReason(containers: Int, docker: [ProcessSummary]) -> String {
        if containers > 0 {
            let base = containers == 1 ? "1 container is running" : "\(containers) containers are running"
            return byClause(docker).map { "\(base), started by \($0)." } ?? "\(base) in Docker Desktop."
        }
        return orbReason(containers: 0, docker: docker)
    }

    static func pnpmReason(_ installs: [ProcessSummary]) -> String {
        let cmd = installs.first?.command ?? "pnpm install"
        let base = installs.count == 1 ? cmd : "\(installs.count) pnpm installs"
        let verb = installs.count == 1 ? "is" : "are"
        if let by = byClause(installs) { return "\(base) \(verb) running, started by \(by)." }
        return "\(base) \(verb) running in the background."
    }
}
