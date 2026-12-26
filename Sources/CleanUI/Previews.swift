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

#Preview("Settings") {
    let s = PreviewFixtures.monitoring()
    return SettingsView(state: s, actions: MockActions(state: s))
}
#endif
