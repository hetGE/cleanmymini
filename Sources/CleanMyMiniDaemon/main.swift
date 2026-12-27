import CleanRootProtocol
import Darwin
import Foundation

// Hidden test mode: run the pure selection logic against a fixture tree and
// print what would be selected. Never deletes, refuses to run as root.
let args = CommandLine.arguments
if args.count >= 2, args[1] == "--self-test" {
    exit(SelfTest.run(args.count >= 3 ? args[2] : nil))
}
if args.count >= 2 {
    FileHandle.standardError.write(Data("CleanMyMiniDaemon takes no arguments; it is started by launchd.\n".utf8))
    exit(2)
}

if geteuid() != 0 {
    log.error("not running as root; cleaning verbs will refuse to delete")
}

let delegate = ListenerDelegate()
let listener = NSXPCListener(machServiceName: CleanRootConstants.machServiceName)
listener.delegate = delegate
listener.resume()
RootService.shared.startReplacedBinaryWatch()
log.info("listening on \(CleanRootConstants.machServiceName, privacy: .public)")
dispatchMain()
