import Foundation
import UserNotifications
import os
import CleanCore

/// Posts the app's notifications through UserNotifications.
///
/// UNUserNotificationCenter crashes in a process without a bundle identifier (`swift test`,
/// a bare SwiftPM executable). In that case this class is a no-op that only logs.
public final class UserNotifier: NSObject, Notifying, UNUserNotificationCenterDelegate, @unchecked Sendable {
    public static let questionCategory = "CLEAN_QUESTION"
    public static let questionID = "clean-question"
    public static let updateID = "update"

    /// What a click on a notification itself opens (1.1.1). Pure; tested.
    public enum ClickTarget: Equatable { case updateWindow, mainInterface }
    public static func clickTarget(identifier: String) -> ClickTarget {
        identifier == updateID ? .updateWindow : .mainInterface
    }
    static let actionIDs: [UserAnswer: String] = [
        .cleanEverything: "CLEAN_EVERYTHING",
        .skipBusy: "SKIP_BUSY",
        .notNow: "NOT_NOW",
    ]

    /// Maps a notification action identifier to an answer. Pure; tested.
    public static func answer(forAction identifier: String) -> UserAnswer? {
        actionIDs.first { $0.value == identifier }?.key
    }

    private let onAnswer: @MainActor (UserAnswer) -> Void
    private let onOpen: @MainActor () -> Void
    private let onOpenUpdate: @MainActor () -> Void
    private let thresholdGB: @Sendable () -> Double
    private let log = Logger(subsystem: AppIdentity.bundleID, category: "notifications")
    private let lock = NSLock()
    private var authorizationRequested = false
    private let center: UNUserNotificationCenter?

    /// - Parameters:
    ///   - onAnswer: called on the main actor when the user picks an action on the question.
    ///   - onOpen: called on the main actor when the user clicks a notification itself (opens the
    ///     popover, or the main window when there is no menu bar item).
    ///   - onOpenUpdate: called instead of `onOpen` for the "update available" notification (1.1.1:
    ///     opens the update window).
    ///   - thresholdGB: current threshold, used in the notification wording.
    public init(onAnswer: @escaping @MainActor (UserAnswer) -> Void,
                onOpen: @escaping @MainActor () -> Void = {},
                onOpenUpdate: (@MainActor () -> Void)? = nil,
                thresholdGB: @escaping @Sendable () -> Double = { Settings().thresholdGB }) {
        self.onAnswer = onAnswer
        self.onOpen = onOpen
        self.onOpenUpdate = onOpenUpdate ?? onOpen
        self.thresholdGB = thresholdGB
        self.center = Bundle.main.bundleIdentifier == nil ? nil : UNUserNotificationCenter.current()
        super.init()
        guard let center else {
            log.notice("No bundle identifier; notifications are disabled")
            return
        }
        center.delegate = self
        let actions = [
            UNNotificationAction(identifier: Self.actionIDs[.cleanEverything]!, title: "Clean everything", options: [.destructive]),
            UNNotificationAction(identifier: Self.actionIDs[.skipBusy]!, title: "Skip busy", options: []),
            UNNotificationAction(identifier: Self.actionIDs[.notNow]!, title: "Not now", options: []),
        ]
        let category = UNNotificationCategory(identifier: Self.questionCategory, actions: actions,
                                              intentIdentifiers: [], options: [])
        center.setNotificationCategories([category])
    }

    // MARK: Notifying

    public func post(_ notification: AppNotification) {
        let text = Texts.notificationText(notification, thresholdGB: thresholdGB())
        guard let center else {
            log.notice("Would notify: \(text.title, privacy: .public) — \(text.body, privacy: .public)")
            return
        }
        requestAuthorizationOnce(center)

        let content = UNMutableNotificationContent()
        content.title = text.title
        content.body = text.body
        let identifier: String
        switch notification {
        case .question:
            content.categoryIdentifier = Self.questionCategory
            content.sound = .default
            identifier = Self.questionID
        case .stillLow:
            content.sound = .default
            identifier = "still-low"
        case .previewFirst:
            content.sound = .default
            identifier = "preview-first"
        case .cleaningStarted:
            identifier = "cleaning"
        case .cleaningFinished:
            identifier = "cleaning"   // replaces "started"
        case .updateAvailable:
            identifier = Self.updateID
        }
        center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil)) { [log] error in
            if let error { log.error("Notification failed: \(error.localizedDescription, privacy: .public)") }
        }
    }

    public func withdrawQuestion() {
        guard let center else { return }
        center.removePendingNotificationRequests(withIdentifiers: [Self.questionID])
        center.removeDeliveredNotifications(withIdentifiers: [Self.questionID])
    }

    private func requestAuthorizationOnce(_ center: UNUserNotificationCenter) {
        lock.lock()
        let first = !authorizationRequested
        authorizationRequested = true
        lock.unlock()
        guard first else { return }
        center.requestAuthorization(options: [.alert, .sound]) { [log] granted, error in
            if let error { log.error("Authorization error: \(error.localizedDescription, privacy: .public)") }
            else if !granted { log.notice("Notifications not allowed by the user") }
        }
    }

    // MARK: UNUserNotificationCenterDelegate

    public func userNotificationCenter(_ center: UNUserNotificationCenter,
                                       willPresent notification: UNNotification,
                                       withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    public func userNotificationCenter(_ center: UNUserNotificationCenter,
                                       didReceive response: UNNotificationResponse,
                                       withCompletionHandler completionHandler: @escaping () -> Void) {
        if response.notification.request.content.categoryIdentifier == Self.questionCategory,
           let answer = Self.answer(forAction: response.actionIdentifier) {
            let onAnswer = self.onAnswer
            Task { @MainActor in onAnswer(answer) }
        }
        // Clicking the banner itself shows the app (the question stays open there).
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            let open = Self.clickTarget(identifier: response.notification.request.identifier) == .updateWindow ? onOpenUpdate : onOpen
            Task { @MainActor in open() }
        }
        completionHandler()
    }
}
