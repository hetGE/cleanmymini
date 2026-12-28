import Foundation
import CoreGraphics
import CleanCore

public struct CommandResult: Equatable, Sendable {
    public var status: Int32
    public var output: String
    public var timedOut: Bool
    public init(status: Int32, output: String, timedOut: Bool = false) {
        self.status = status; self.output = output; self.timedOut = timedOut
    }
}

/// Runs an executable by absolute path. Returns nil if it could not be launched.
public protocol CommandRunning: Sendable {
    func run(_ executable: String, _ arguments: [String], timeout: Double) async -> CommandResult?
}

/// Process-based runner. No shell, no PATH lookup.
public struct ProcessCommandRunner: CommandRunning {
    public init() {}

    public func run(_ executable: String, _ arguments: [String], timeout: Double) async -> CommandResult? {
        await withCheckedContinuation { (cont: CheckedContinuation<CommandResult?, Never>) in
            DispatchQueue.global(qos: .utility).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: executable)
                p.arguments = arguments
                let out = Pipe()
                p.standardOutput = out
                p.standardError = FileHandle.nullDevice
                p.standardInput = FileHandle.nullDevice
                do { try p.run() } catch { cont.resume(returning: nil); return }

                let flag = TimeoutFlag()
                let kill = DispatchWorkItem {
                    guard p.isRunning else { return }
                    flag.set()
                    p.terminate()
                    DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                        if p.isRunning { Darwin.kill(p.processIdentifier, SIGKILL) }
                    }
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: kill)
                let data = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                kill.cancel()
                cont.resume(returning: CommandResult(status: p.terminationStatus,
                                                     output: String(decoding: data, as: UTF8.self),
                                                     timedOut: flag.value))
            }
        }
    }
}

private final class TimeoutFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = false
    func set() { lock.lock(); _value = true; lock.unlock() }
    var value: Bool { lock.lock(); defer { lock.unlock() }; return _value }
}

/// Thin shell around `ActivityClassifier`: gathers evidence, never changes anything.
public struct SystemActivityProbe: ActivityProbing {
    public var classifier: ActivityClassifier
    public var runner: CommandRunning
    public var orbctlCandidates: [String]
    public var dockerCandidates: [String]
    public var fileExists: @Sendable (String) -> Bool
    /// Docker Desktop's docker command and its engine socket (asked only while its backend runs).
    public var dockerDesktopCLI: String
    public var dockerDesktopSocket: String
    public var idleSeconds: @Sendable () -> Double?

    public static func defaultOrbctlCandidates(home: String = NSHomeDirectory()) -> [String] {
        ["/opt/homebrew/bin/orbctl", "/usr/local/bin/orbctl", "\(home)/.orbstack/bin/orbctl",
         "/Applications/OrbStack.app/Contents/MacOS/bin/orbctl"]
    }
    public static func defaultDockerCandidates(home: String = NSHomeDirectory()) -> [String] {
        ["/usr/local/bin/docker", "/opt/homebrew/bin/docker", "\(home)/.orbstack/bin/docker"]
    }
    public static let systemIdleSeconds: @Sendable () -> Double? = {
        let anyInput = CGEventType(rawValue: UInt32.max) ?? .null
        let s = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
        return s.isFinite && s >= 0 ? s : nil
    }

    public init(agents: [AgentSignature] = AgentSignature.defaults,
                runner: CommandRunning = ProcessCommandRunner(),
                orbctlCandidates: [String] = SystemActivityProbe.defaultOrbctlCandidates(),
                dockerCandidates: [String] = SystemActivityProbe.defaultDockerCandidates(),
                fileExists: @escaping @Sendable (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
                idleSeconds: @escaping @Sendable () -> Double? = SystemActivityProbe.systemIdleSeconds,
                dockerDesktopCLI: String = "/Applications/Docker.app/Contents/Resources/bin/docker",
                dockerDesktopSocket: String = NSHomeDirectory() + "/.docker/run/docker.sock") {
        self.dockerDesktopCLI = dockerDesktopCLI
        self.dockerDesktopSocket = dockerDesktopSocket
        self.classifier = ActivityClassifier(agents: agents)
        self.runner = runner
        self.orbctlCandidates = orbctlCandidates
        self.dockerCandidates = dockerCandidates
        self.fileExists = fileExists
        self.idleSeconds = idleSeconds
    }

    public func probe() async -> ActivityReport {
        let psOut = await runner.run("/bin/ps", ["-axo", "pid=,ppid=,command="], timeout: 5)?.output ?? ""
        let processes = ProcessTableParser.parse(psOut)

        var orbRunning = processes.contains(where: classifier.isOrbStackVMManager)
        if !orbRunning, let orbctl = orbctlCandidates.first(where: fileExists),
           let r = await runner.run(orbctl, ["status"], timeout: 5), !r.timedOut {
            orbRunning = r.output.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "running"
        }

        // Only ask docker when OrbStack is already up: calling docker while it is stopped can start it.
        var containers = 0
        if orbRunning, let docker = dockerCandidates.first(where: fileExists),
           let r = await runner.run(docker, ["ps", "-q"], timeout: 5), !r.timedOut, r.status == 0 {
            containers = r.output.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count
        }

        // Docker Desktop: only while its backend already runs, and always at its own socket, so
        // this never starts it and never counts OrbStack's containers.
        var desktopContainers = 0
        if processes.contains(where: classifier.isDockerDesktopBackend), fileExists(dockerDesktopCLI),
           let r = await runner.run(dockerDesktopCLI, ["--host", "unix://\(dockerDesktopSocket)", "ps", "-q"], timeout: 5),
           !r.timedOut, r.status == 0 {
            desktopContainers = r.output.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count
        }

        return classifier.classify(orbStackRunning: orbRunning, runningContainers: containers,
                                   processes: processes, secondsSinceUserInput: idleSeconds(),
                                   dockerDesktopContainers: desktopContainers)
    }
}
