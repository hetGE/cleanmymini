import XCTest
import CleanCore
@testable import CleanEngine

final class ActivityClassifierTests: XCTestCase {
    let k = ActivityClassifier()

    func table(_ s: String) -> [ProcessEntry] { ProcessTableParser.parse(s) }

    func testParsePsOutput() {
        let rows = table("  1     0 /sbin/launchd\n482     1 /Applications/OrbStack.app/Contents/Frameworks/OrbStack Helper.app/Contents/MacOS/OrbStack Helper vmgr -build-id x\n   garbage line\n  900   482\n")
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows[1].pid, 482)
        XCTAssertEqual(rows[1].ppid, 1)
        XCTAssertTrue(rows[1].command.hasPrefix("/Applications/OrbStack.app"))
        XCTAssertEqual(rows[2].command, "")
        XCTAssertTrue(k.isOrbStackVMManager(rows[1]))
    }

    func testPnpmInstallVersusDevServer() {
        let yes = ["pnpm install", "/opt/homebrew/bin/pnpm i --frozen-lockfile", "pnpm add lodash",
                   "pnpm -C apps/web install", "pnpm --filter web update", "pnpm dlx create-next-app",
                   "node /Users/x/Library/pnpm/pnpm.cjs add react", "/usr/local/bin/node --no-warnings /x/pnpm.mjs install",
                   "node /x/corepack/shims/pnpm store prune"]
        let no = ["pnpm dev", "pnpm run build", "pnpm exec vitest", "pnpm", "node /x/next/dist/bin/next dev",
                  "node /x/pnpm.cjs run dev", "vim pnpm-lock.yaml", "/bin/zsh -c pnpm install"]
        for c in yes { XCTAssertTrue(k.isPnpmInstall(ProcessEntry(pid: 2, ppid: 1, command: c)), c) }
        for c in no { XCTAssertFalse(k.isPnpmInstall(ProcessEntry(pid: 2, ppid: 1, command: c)), c) }
    }

    func testDockerInFlightDetection() {
        let yes = ["docker compose up -d", "/usr/local/bin/docker build .", "docker-compose up",
                   "/Users/x/.docker/cli-plugins/docker-buildx build ."]
        let no = ["docker ps -q", "/Applications/OrbStack.app/Contents/MacOS/xbin/docker system dial-stdio",
                  "dockerd", "/bin/zsh -c docker run x", "grep docker"]
        for c in yes { XCTAssertTrue(k.isDockerCommandInFlight(ProcessEntry(pid: 2, ppid: 1, command: c)), c) }
        for c in no { XCTAssertFalse(k.isDockerCommandInFlight(ProcessEntry(pid: 2, ppid: 1, command: c)), c) }
    }

    func testAgentAncestryAndReasons() {
        let procs = table("""
            100 1 /Users/x/.local/bin/claude --dangerously-skip-permissions
            110 100 /bin/zsh -c docker compose up
            111 110 docker compose up
            200 1 /bin/zsh
            210 200 pnpm install
            211 210 /opt/homebrew/bin/pnpm install
            300 1 node /usr/local/lib/node_modules/@openai/codex/bin/codex.js
            400 1 /Applications/Claude.app/Contents/MacOS/Claude
            """)
        let r = k.classify(orbStackRunning: true, runningContainers: 3, processes: procs, secondsSinceUserInput: 12)
        XCTAssertEqual(r.dockerCommands, [ProcessSummary(pid: 111, command: "docker compose up", startedBy: "Claude Code")])
        XCTAssertEqual(r.pnpmInstalls, [ProcessSummary(pid: 210, command: "pnpm install", startedBy: nil)])
        XCTAssertEqual(r.agentSessions, ["Claude Code", "Codex"])
        XCTAssertEqual(r.busy, [.orbstack, .pnpm, .mole])      // Mole: the pnpm install is a build
        XCTAssertEqual(r.reasons[.orbstack], "3 containers are running, started by Claude Code.")
        XCTAssertEqual(r.reasons[.pnpm], "pnpm install is running in the background.")
        XCTAssertEqual(r.reasons[.mole], "pnpm install is running.")
        XCTAssertEqual(r.secondsSinceUserInput, 12)
        XCTAssertTrue(r.orbStackRunning)
    }

    func testBusyRules() {
        // OrbStack up, no containers, agents and a dev server: nothing busy.
        let procs = table("""
            100 1 claude
            101 100 pnpm dev
            102 1 /Applications/OrbStack.app/Contents/Frameworks/OrbStack Helper.app/Contents/MacOS/OrbStack Helper vmgr
            """)
        let r = k.classify(orbStackRunning: false, runningContainers: 0, processes: procs, secondsSinceUserInput: 0)
        XCTAssertTrue(r.orbStackRunning)      // inferred from vmgr
        XCTAssertTrue(r.busy.isEmpty)
        XCTAssertTrue(r.reasons.isEmpty)
        XCTAssertEqual(r.agentSessions, ["Claude Code"])

        let one = k.classify(orbStackRunning: true, runningContainers: 1, processes: [], secondsSinceUserInput: nil)
        XCTAssertEqual(one.reasons[.orbstack], "1 container is running in OrbStack.")

        let dock = k.classify(orbStackRunning: true, runningContainers: 0,
                              processes: table("5 1 codex\n6 5 docker build ."), secondsSinceUserInput: nil)
        XCTAssertEqual(dock.busy, [.orbstack, .mole])         // docker build is also a build for Mole
        XCTAssertEqual(dock.reasons[.mole], "docker build is running, started by Codex.")
        XCTAssertEqual(dock.reasons[.orbstack], "\"docker build .\" is running, started by Codex.")
    }

    func testCustomAgentList() {
        let k2 = ActivityClassifier(agents: [AgentSignature(executable: "myagent", name: "My Agent")])
        let r = k2.classify(orbStackRunning: false, runningContainers: 0,
                            processes: table("1 0 launchd\n5 1 myagent\n6 5 pnpm add x\n7 1 claude"),
                            secondsSinceUserInput: nil)
        XCTAssertEqual(r.agentSessions, ["My Agent"])
        XCTAssertEqual(r.pnpmInstalls.first?.startedBy, "My Agent")
        XCTAssertEqual(r.reasons[.pnpm], "pnpm add x is running, started by My Agent.")
    }

    func testAncestryCycleTerminates() {
        let procs = table("5 6 a\n6 5 docker run x")
        let r = k.classify(orbStackRunning: true, runningContainers: 0, processes: procs, secondsSinceUserInput: nil)
        XCTAssertEqual(r.dockerCommands.count, 1)
        XCTAssertNil(r.dockerCommands.first?.startedBy)
    }
}

final class ProbeWrapperTests: XCTestCase {
    final class ScriptedRunner: CommandRunning, @unchecked Sendable {
        let responses: [String: CommandResult]
        let calls = Locked<[String]>([])
        init(_ r: [String: CommandResult]) { responses = r }
        func run(_ executable: String, _ arguments: [String], timeout: Double) async -> CommandResult? {
            let key = ([executable] + arguments).joined(separator: " ")
            calls.mutate { $0.append(key) }
            return responses[key]
        }
    }

    func makeProbe(_ runner: ScriptedRunner) -> SystemActivityProbe {
        SystemActivityProbe(runner: runner, orbctlCandidates: ["/missing/orbctl", "/x/orbctl"],
                            dockerCandidates: ["/x/docker"], fileExists: { $0.hasPrefix("/x/") }, idleSeconds: { 5 })
    }

    func testDoesNotCallDockerWhenOrbStackStopped() async {
        let runner = ScriptedRunner([
            "/bin/ps -axo pid=,ppid=,command=": CommandResult(status: 0, output: "1 0 launchd\n"),
            "/x/orbctl status": CommandResult(status: 1, output: "Stopped\n"),
        ])
        let r = await makeProbe(runner).probe()
        XCTAssertFalse(r.orbStackRunning)
        XCTAssertFalse(runner.calls.value.contains { $0.hasPrefix("/x/docker") })
        XCTAssertEqual(r.secondsSinceUserInput, 5)
    }

    func testCountsContainersWhenRunning() async {
        let runner = ScriptedRunner([
            "/bin/ps -axo pid=,ppid=,command=": CommandResult(status: 0, output: "1 0 launchd\n"),
            "/x/orbctl status": CommandResult(status: 0, output: "Running\n"),
            "/x/docker ps -q": CommandResult(status: 0, output: "abc\ndef\n\n"),
        ])
        let r = await makeProbe(runner).probe()
        XCTAssertTrue(r.orbStackRunning)
        XCTAssertEqual(r.runningContainers, 2)
        XCTAssertEqual(r.busy, [.orbstack])
        XCTAssertEqual(runner.calls.value.last, "/x/docker ps -q")
    }
}
