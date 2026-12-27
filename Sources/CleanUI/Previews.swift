import SwiftUI
import CleanCore

#if DEBUG
#Preview("Monitoring") {
    let s = PreviewFixtures.monitoring()
    return PopoverView(state: s, actions: MockActions(state: s))
}

#Preview("Asking") {
    let s = PreviewFixtures.asking()
    return PopoverView(state: s, actions: MockActions(state: s))
}

#Preview("Cleaning") {
    let s = PreviewFixtures.cleaning()
    return PopoverView(state: s, actions: MockActions(state: s))
}

#Preview("Cooldown") {
    let s = PreviewFixtures.cooldown()
    return PopoverView(state: s, actions: MockActions(state: s))
}

#Preview("Root helper off") {
    let s = PreviewFixtures.daemonNotEnabled()
    return PopoverView(state: s, actions: MockActions(state: s))
}

#Preview("Permissions missing") {
    let s = PreviewFixtures.monitoringPermissionsMissing()
    return PopoverView(state: s, actions: MockActions(state: s))
}

#Preview("Permissions window: nothing granted") {
    let s = PreviewFixtures.permissionsState(PreviewFixtures.permissionsNothingGranted())
    return PermissionsView(state: s, actions: MockPermissionActions(state: s), pollSeconds: nil)
}

#Preview("Permissions window: waiting") {
    let s = PreviewFixtures.permissionsState(PreviewFixtures.permissionsWaiting())
    return PermissionsView(state: s, actions: MockPermissionActions(state: s), pollSeconds: nil)
}

#Preview("Permissions window: all granted") {
    let s = PreviewFixtures.permissionsState(PreviewFixtures.permissionsAllGranted())
    return PermissionsView(state: s, actions: MockPermissionActions(state: s), pollSeconds: nil)
}

#Preview("After a run, with log buttons") {
    let s = PreviewFixtures.monitoringAfterRun()
    return PopoverView(state: s, actions: MockActions(state: s))
}

#Preview("Log window: run in progress") {
    let s = PreviewFixtures.logRunInProgress()
    return LogWindowView(state: s, model: PreviewFixtures.logModel(s, cleaner: nil))
}

#Preview("Log window: single run failed") {
    let s = PreviewFixtures.logSingleFailed()
    return LogWindowView(state: s, model: PreviewFixtures.logModel(s, cleaner: .appleAI))
}

#Preview("Log window: no log yet") {
    let s = PreviewFixtures.monitoring()
    return LogWindowView(state: s, model: PreviewFixtures.logModel(s, cleaner: .orbstack))
}

#Preview("Cleaning: Mole, step 5 of 5") {
    let s = PreviewFixtures.cleaningMole()
    return PopoverView(state: s, actions: MockActions(state: s))
}

#Preview("Mole not installed") {
    let s = PreviewFixtures.moleNotInstalled()
    return PopoverView(state: s, actions: MockActions(state: s))
}

#Preview("Log window: Mole after a run") {
    let s = PreviewFixtures.monitoringAfterRun()
    return LogWindowView(state: s, model: PreviewFixtures.logModel(s, cleaner: .mole))
}

#Preview("Settings") {
    let s = PreviewFixtures.monitoring()
    return SettingsView(state: s, actions: MockActions(state: s))
}
#endif
