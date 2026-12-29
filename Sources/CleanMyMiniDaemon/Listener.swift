import CleanRootProtocol
import Foundation
import Security

/// The daemon's own signing team identifier, or nil if unsigned / ad-hoc.
func ownTeamIdentifier() -> String? {
    var code: SecCode?
    guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
    var staticCode: SecStaticCode?
    guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
    var info: CFDictionary?
    guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
          let dict = info as? [String: Any] else { return nil }
    guard let team = dict[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty else { return nil }
    return team
}

/// Team identifiers are 10 uppercase alphanumerics; anything else is refused so
/// nothing odd can be spliced into the requirement string.
func isPlausibleTeamID(_ s: String) -> Bool {
    s.count == 10 && s.allSatisfy { ("A"..."Z").contains($0) || ("0"..."9").contains($0) }
}

func clientRequirement(team: String) -> String {
    #"identifier "\#(CleanRootConstants.appBundleID)" and anchor apple generic and certificate leaf[subject.OU] = "\#(team)""#
}

final class ListenerDelegate: NSObject, NSXPCListenerDelegate {
    private let requirement: String?

    override init() {
        if let team = ownTeamIdentifier(), isPlausibleTeamID(team) {
            requirement = clientRequirement(team: team)
            log.info("accepting clients matching: \(self.requirement!, privacy: .public)")
        } else {
            requirement = nil
            log.error("daemon has no signing team identifier (unsigned or ad-hoc); refusing all connections")
        }
        super.init()
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard let requirement else {
            log.error("rejected connection from pid \(connection.processIdentifier): no team identifier to check against")
            return false
        }
        // The system enforces this on every message; a client that does not
        // satisfy it gets its connection invalidated.
        connection.setCodeSigningRequirement(requirement)
        connection.exportedInterface = NSXPCInterface(with: CleanRootXPC.self)
        connection.exportedObject = RootService.shared
        connection.invalidationHandler = { log.debug("connection invalidated") }
        connection.resume()
        log.info("accepted connection from pid \(connection.processIdentifier)")
        return true
    }
}

/// Vends the three fixed cleaning verbs (one operation at a time) plus read-only checks.
final class RootService: NSObject, CleanRootXPC {
    static let shared = RootService()
    private let queue = DispatchQueue(label: "com.hetge.CleanMyMini.daemon.work")

    func cleanPowerlog(dryRun: Bool, force: Bool, reply: @escaping (Int32, String, Int64) -> Void) {
        queue.async {
            log.info("cleanPowerlog dryRun=\(dryRun) force=\(force)")
            let r = PowerlogTask.run(dryRun: dryRun, force: force)
            log.info("cleanPowerlog exit=\(r.exitCode) bytes=\(r.bytes)")
            reply(r.exitCode, r.output, r.bytes)
        }
    }

    func cleanAppleAIAssets(dryRun: Bool, reply: @escaping (Int32, String, Int64) -> Void) {
        queue.async {
            log.info("cleanAppleAIAssets dryRun=\(dryRun)")
            let r = AppleAIAssetsTask.run(dryRun: dryRun)
            log.info("cleanAppleAIAssets exit=\(r.exitCode) bytes=\(r.bytes)")
            reply(r.exitCode, r.output, r.bytes)
        }
    }

    func cleanSystemLeftovers(staleDays: Int, includeLogStore: Bool, dryRun: Bool, reply: @escaping (Int32, String) -> Void) {
        queue.async {
            log.info("cleanSystemLeftovers staleDays=\(staleDays) logStore=\(includeLogStore) dryRun=\(dryRun)")
            let r = SystemLeftoversTask.run(staleDays: staleDays, includeLogStore: includeLogStore, dryRun: dryRun)
            log.info("cleanSystemLeftovers exit=\(r.exitCode)")
            reply(r.exitCode, r.output)
        }
    }

    func checkAccess(reply: @escaping (Bool, Bool, String) -> Void) {
        // Read-only and quick; not queued behind a running clean.
        let r = AccessCheck.run()
        log.info("checkAccess powerlog=\(r.powerlogReadable) assets=\(r.assetsReadable)")
        reply(r.powerlogReadable, r.assetsReadable, r.detail)
    }

    func version(reply: @escaping (String) -> Void) {
        reply(CleanRootConstants.protocolVersion)
    }

    // MARK: Replaced-binary watch

    /// launchd keeps this process alive, so after the app is updated the old code would go on
    /// running. Every few seconds, between operations (the check runs on the work queue, so
    /// never in the middle of a clean), compare our executable on disk with the one we started
    /// from; when it was replaced or removed, exit. launchd starts the new one on the next request.
    private var watch: DispatchSourceTimer?
    private var startedFrom: (ino: UInt64, mtime: Int)?

    private static func executableIdentity() -> (ino: UInt64, mtime: Int)? {
        guard let path = Bundle.main.executablePath else { return nil }
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        return (UInt64(st.st_ino), Int(st.st_mtimespec.tv_sec))
    }

    func startReplacedBinaryWatch() {
        guard let now = Self.executableIdentity() else { return }
        startedFrom = now
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 5, repeating: 5)
        timer.setEventHandler { [weak self] in
            guard let self, let old = self.startedFrom else { return }
            let current = Self.executableIdentity()
            if current == nil || current!.ino != old.ino || current!.mtime != old.mtime {
                log.info("executable was replaced or removed; exiting so launchd starts the new one")
                exit(0)
            }
        }
        timer.resume()
        watch = timer
    }
}
