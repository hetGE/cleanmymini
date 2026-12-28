import Foundation
import Darwin
import CleanCore
import CleanControl
import CleanEngine

// `cleanmymini`: a thin client of the running CleanMyMini (see CleanControl). It lives at
// CleanMyMini.app/Contents/Helpers/cleanmymini; Settings › General can link it into a folder on PATH.

/// `--json` anywhere on the line: failures of the command itself are printed as a JSON error object
/// on standard output too (also when the rest of the line could not be parsed).
let wantsJSON = CommandLine.arguments.dropFirst().contains("--json")

/// Ends the command. The message always goes to standard error; with `--json` standard output gets
/// `{"ok":false,"exitCode":…,"error":{"code":…,"message":…}}` (codes: see `CLIFormat.jsonError`).
func fail(_ message: String, _ code: ControlExit, errorCode: String = "connection") -> Never {
    FileHandle.standardError.write(Data("cleanmymini: \(message)\n".utf8))
    if wantsJSON {
        let firstLine = message.split(separator: "\n").first.map(String.init) ?? message
        say(CLIFormat.jsonError(code: errorCode, message: firstLine, exit: code))
    }
    exit(code.rawValue)
}

func say(_ text: String) {
    guard !text.isEmpty else { return }
    FileHandle.standardOutput.write(Data((text.hasSuffix("\n") ? text : text + "\n").utf8))
}

func note(_ text: String) {
    FileHandle.standardError.write(Data((text + "\n").utf8))
}

/// The app bundle this command belongs to (through any symlink), or nil when it runs from elsewhere.
func appBundle() -> URL? {
    var size: UInt32 = 0
    _NSGetExecutablePath(nil, &size)
    var buffer = [CChar](repeating: 0, count: Int(size) + 1)
    guard _NSGetExecutablePath(&buffer, &size) == 0, let real = realpath(buffer, nil) else { return nil }
    defer { free(real) }
    let exe = URL(fileURLWithPath: String(cString: real))
    let helpers = exe.deletingLastPathComponent()
    let contents = helpers.deletingLastPathComponent()
    let bundle = contents.deletingLastPathComponent()
    guard helpers.lastPathComponent == "Helpers", contents.lastPathComponent == "Contents",
          bundle.pathExtension == "app" else { return nil }
    return bundle
}

func bundleVersion(_ bundle: URL?) -> (String, String) {
    guard let bundle, let info = NSDictionary(contentsOf: bundle.appendingPathComponent("Contents/Info.plist")) else { return ("?", "?") }
    return (info["CFBundleShortVersionString"] as? String ?? "?", info["CFBundleVersion"] as? String ?? "?")
}

// MARK: - Without the app

/// `status`, `free`, `list` and `last` when CleanMyMini is not running: read here, read-only.
func standalone(_ inv: CLIInvocation, command: ControlRequest.Command, bundle: URL?) -> Never {
    let defaults = inv.dryRun ? (UserDefaults(suiteName: "com.hetge.CleanMyMini.dryrun") ?? .standard)
                              : (UserDefaults(suiteName: AppIdentity.bundleID) ?? .standard)
    let settings = UserDefaultsSettingsStore(defaults: defaults).load()
    CleanerRegistry.install(settings.customCleaners)
    let historyDir = inv.dryRun
        ? URL(fileURLWithPath: ControlSocketPath.userTemporaryDirectory()).appendingPathComponent("CleanMyMini-dryrun", isDirectory: true)
        : FileHistoryStore.defaultDirectory
    let (version, build) = bundleVersion(bundle)
    var r = ControlResult(command: command.rawValue, running: false)
    r.version = version; r.build = build; r.dryRun = inv.dryRun
    if let d = try? SystemDiskReader().read() { r.freeBytes = d.freeBytes; r.totalBytes = d.totalBytes }
    let last = FileHistoryStore(directory: historyDir).recent(limit: 1).first
    switch command {
    case .free:
        break
    case .last:
        r.lastClean = last.map(ControlService.clean)
        if last == nil { r.message = "No clean yet." }
    case .list:
        r.cleaners = CleanerID.allCases.map { ControlService.row($0, settings: settings) }
    case .status:
        r.reviewed = settings.cleaningReviewed
        r.automaticCleaning = settings.autoCleanEnabled
        r.lastClean = last.map(ControlService.clean)
        r.cleaners = CleanerID.allCases.map { ControlService.row($0, settings: settings) }
        if !inv.json, let bundle {
            // The app's own read-only report (`--print-status`), then a word about it not running.
            let p = Process()
            p.executableURL = bundle.appendingPathComponent("Contents/MacOS/CleanMyMini")
            p.arguments = ["--print-status"] + (inv.dryRun ? ["--dry-run"] : [])
            if (try? p.run()) != nil {
                p.waitUntilExit()
                say("CleanMyMini is not running.")
                exit(0)
            }
        }
    default:
        break
    }
    if inv.json { say(CLIFormat.json(r, error: nil, exit: .ok)) } else { say(CLIFormat.result(r)) }
    exit(0)
}

// MARK: - Main

let arguments = Array(CommandLine.arguments.dropFirst())
let invocation: CLIInvocation
switch CLI.parse(arguments, environment: ProcessInfo.processInfo.environment) {
case .failure(let e):
    fail("\(e.message)\nRun cleanmymini --help for the commands.", .usage, errorCode: "usage")
case .success(let inv):
    invocation = inv
}

let bundle = appBundle()
switch invocation.action {
case .help:
    say(CLI.usage)
    exit(0)
case .version:
    let (v, b) = bundleVersion(bundle)
    say("cleanmymini \(v) (build \(b))")
    exit(0)
case .run(let command):
    let usesDefaultSocket = invocation.socket == nil && !invocation.dryRun
    let path = invocation.socket ?? (invocation.dryRun ? ControlSocketPath.dryRun() : ControlSocketPath.standard())

    var client: ControlClient
    do {
        client = try ControlClient(path: path)
    } catch ControlSocketError.notRunning {
        switch command {
        case .status, .free, .list, .last:
            standalone(invocation, command: command, bundle: bundle)
        case .stop:
            say("CleanMyMini is not running; nothing to stop.")
            exit(0)
        case .preview, .clean:
            // Only the real app is started, and only from the command inside it.
            guard usesDefaultSocket, !invocation.noLaunch, let bundle else {
                fail("CleanMyMini is not running" + (usesDefaultSocket ? ". Open it first." : " on \(path)."), .error, errorCode: "notRunning")
            }
            note("Starting CleanMyMini…")
            let open = Process()
            open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            open.arguments = ["-g", bundle.path]
            do { try open.run(); open.waitUntilExit() } catch { fail("could not start CleanMyMini: \(error.localizedDescription)", .error, errorCode: "launchFailed") }
            var started: ControlClient? = nil
            for _ in 0..<60 {
                usleep(500_000)
                if let c = try? ControlClient(path: path) { started = c; break }
            }
            guard let started else { fail("CleanMyMini did not start in 30 s.", .error, errorCode: "launchFailed") }
            client = started
        }
    } catch ControlSocketError.timedOut {
        fail("CleanMyMini did not answer.", .error, errorCode: "timedOut")
    } catch {
        fail("\(error)", .error)
    }

    // Before anything that changes something: which copy of the app is about to act.
    if invocation.isDestructive {
        note("Talking to \(CLIFormat.who(client.hello)).")
    }
    var result: ControlResult? = nil
    var errorInfo: (code: String, message: String)? = nil
    let exitCode: ControlExit
    do {
        exitCode = try client.run(invocation.request!, eventTimeout: invocation.answerTimeout) { event in
            switch event.type {
            case .result: result = event.result
            case .error: errorInfo = (event.code ?? "error", event.message ?? "error")
            default:
                if !invocation.json, let line = CLIFormat.progress(event, verbose: invocation.verbose) { say(line) }
            }
        }
    } catch ControlSocketError.timedOut {
        fail(invocation.answerTimeout > 0 ? "CleanMyMini did not answer in \(Int(invocation.answerTimeout)) s." : "CleanMyMini did not answer.",
             .error, errorCode: "timedOut")
    } catch {
        fail("\(error)." + (invocation.isDestructive || invocation.needsApp ? " A clean that started goes on in the app." : ""), .error)
    }
    if invocation.json {
        say(CLIFormat.json(result ?? ControlResult(command: command.rawValue, running: true), error: errorInfo, exit: exitCode))
    } else {
        if let result { say(CLIFormat.result(result)) }
        if let errorInfo { note("cleanmymini: \(errorInfo.message)") }
    }
    exit(exitCode.rawValue)
}
