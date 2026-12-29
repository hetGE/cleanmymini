import CleanCore
import CleanRootProtocol
import CleanSweep
import Foundation
import ServiceManagement

/// Reply of one root daemon verb.
public struct RootReply: Equatable, Sendable {
    public var exitCode: Int32
    public var output: String
    public var bytes: Int64
    public init(exitCode: Int32, output: String, bytes: Int64) {
        self.exitCode = exitCode; self.output = output; self.bytes = bytes
    }
}

public enum RootClientError: Error, Equatable, Sendable {
    case timedOut
    case connection(String)

    public var message: String {
        switch self {
        case .timedOut: "root daemon did not reply in time"
        case .connection(let s): "root daemon connection failed: \(s)"
        }
    }
}

/// Reply of the read-only `checkAccess` verb.
public struct RootAccess: Equatable, Sendable {
    public var powerlogReadable: Bool
    public var assetsReadable: Bool
    /// One line per directory that could not be listed; empty when both can.
    public var detail: String
    public init(powerlogReadable: Bool, assetsReadable: Bool, detail: String) {
        self.powerlogReadable = powerlogReadable; self.assetsReadable = assetsReadable; self.detail = detail
    }
}

/// What ScriptRunner and the permission checker need from the root daemon. Injectable so tests can fake it.
public protocol RootClient: Sendable {
    func status() async -> RootDaemonStatus
    func cleanPowerlog(dryRun: Bool, force: Bool) async -> Result<RootReply, RootClientError>
    func cleanAppleAIAssets(dryRun: Bool) async -> Result<RootReply, RootClientError>
    /// Read-only: whether the daemon can list the directories its two cleaners work in.
    func checkAccess() async -> Result<RootAccess, RootClientError>
    /// The protocol version the running daemon reports.
    func daemonVersion() async -> Result<String, RootClientError>
    /// System leftovers (1.1): the helper's fixed system folders. `output` is the JSON report
    /// (`SystemSweepReport`), `bytes` what went (or would go). Only the age, the log store switch
    /// and dryRun are sent.
    func cleanSystemLeftovers(staleDays: Int, includeLogStore: Bool, dryRun: Bool) async -> Result<RootReply, RootClientError>
}

extension RootClient {
    public func cleanSystemLeftovers(staleDays: Int, includeLogStore: Bool, dryRun: Bool) async -> Result<RootReply, RootClientError> {
        .failure(.connection("not supported"))
    }
}

/// Registers / unregisters the root daemon with launchd through SMAppService.
/// Called by the app target only (never by the runner or its tests).
public enum RootDaemonRegistration {
    public static func register() throws {
        try SMAppService.daemon(plistName: AppIdentity.daemonPlistName).register()
    }
    public static func unregister() throws {
        try SMAppService.daemon(plistName: AppIdentity.daemonPlistName).unregister()
    }
    /// Opens System Settings > Login Items so the user can approve the daemon.
    public static func openApprovalSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

/// Real client: SMAppService status + NSXPCConnection to the privileged Mach service.
public struct XPCRootClient: RootClient {
    public var dryRunTimeout: TimeInterval = 30
    public var realRunTimeout: TimeInterval = 300
    public var versionTimeout: TimeInterval = 3
    public var accessTimeout: TimeInterval = 5

    public init() {}

    public func status() async -> RootDaemonStatus {
        let registration: RootDaemonStatus
        switch SMAppService.daemon(plistName: AppIdentity.daemonPlistName).status {
        case .enabled: registration = .enabled
        case .requiresApproval: registration = .requiresApproval
        case .notRegistered, .notFound: registration = .notRegistered
        @unknown default: registration = .notRegistered
        }
        guard registration == .enabled else { return registration }

        let v = await daemonVersion()
        if case .success(let version) = v, version == CleanRootConstants.protocolVersion { return .enabled }
        // No reply, or a daemon from another build speaking a different protocol.
        return .unreachable
    }

    public func cleanPowerlog(dryRun: Bool, force: Bool) async -> Result<RootReply, RootClientError> {
        await call(timeout: dryRun ? dryRunTimeout : realRunTimeout) { proxy, done in
            proxy.cleanPowerlog(dryRun: dryRun, force: force) { code, output, bytes in
                done(.success(RootReply(exitCode: code, output: output, bytes: bytes)))
            }
        }
    }

    public func cleanAppleAIAssets(dryRun: Bool) async -> Result<RootReply, RootClientError> {
        await call(timeout: dryRun ? dryRunTimeout : realRunTimeout) { proxy, done in
            proxy.cleanAppleAIAssets(dryRun: dryRun) { code, output, bytes in
                done(.success(RootReply(exitCode: code, output: output, bytes: bytes)))
            }
        }
    }

    public func cleanSystemLeftovers(staleDays: Int, includeLogStore: Bool, dryRun: Bool) async -> Result<RootReply, RootClientError> {
        await call(timeout: dryRun ? 60 : realRunTimeout) { proxy, done in
            proxy.cleanSystemLeftovers(staleDays: staleDays, includeLogStore: includeLogStore, dryRun: dryRun) { code, json in
                done(.success(RootReply(exitCode: code, output: json, bytes: SystemSweepReport.decode(json)?.bytes ?? 0)))
            }
        }
    }

    public func checkAccess() async -> Result<RootAccess, RootClientError> {
        await call(timeout: accessTimeout) { proxy, done in
            proxy.checkAccess { powerlog, assets, detail in
                done(.success(RootAccess(powerlogReadable: powerlog, assetsReadable: assets, detail: detail)))
            }
        }
    }

    public func daemonVersion() async -> Result<String, RootClientError> {
        await call(timeout: versionTimeout) { proxy, done in
            proxy.version { done(.success($0)) }
        }
    }

    /// One connection per call; the continuation is resumed exactly once, by
    /// whichever comes first: the reply, a connection error, or the timeout.
    private func call<T: Sendable>(
        timeout: TimeInterval,
        _ body: @escaping (CleanRootXPC, @escaping (Result<T, RootClientError>) -> Void) -> Void
    ) async -> Result<T, RootClientError> {
        await withCheckedContinuation { (cont: CheckedContinuation<Result<T, RootClientError>, Never>) in
            let connection = NSXPCConnection(machServiceName: CleanRootConstants.machServiceName, options: .privileged)
            connection.remoteObjectInterface = NSXPCInterface(with: CleanRootXPC.self)
            let once = ResumeOnce<Result<T, RootClientError>> { result in
                cont.resume(returning: result)
                connection.invalidate()
            }
            connection.interruptionHandler = { once.resume(.failure(.connection("interrupted"))) }
            connection.invalidationHandler = { once.resume(.failure(.connection("invalidated"))) }
            connection.resume()

            let proxy = connection.remoteObjectProxyWithErrorHandler { error in
                once.resume(.failure(.connection(error.localizedDescription)))
            }
            guard let root = proxy as? CleanRootXPC else {
                once.resume(.failure(.connection("bad proxy")))
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                once.resume(.failure(.timedOut))
            }
            body(root) { once.resume($0) }
        }
    }
}

/// Guards a continuation against double resume.
final class ResumeOnce<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    private let action: (T) -> Void
    init(_ action: @escaping (T) -> Void) { self.action = action }
    func resume(_ value: T) {
        lock.lock()
        if done { lock.unlock(); return }
        done = true
        lock.unlock()
        action(value)
    }
}
