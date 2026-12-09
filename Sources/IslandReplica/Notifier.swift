import AppKit
import UserNotifications

/// macOS notifications as a fallback for when the island can't be seen: lid closed, working on
/// another display, or the island hidden by a fullscreen app. Clicking one jumps to the session.
/// Notifications for approvals are withdrawn as soon as the request is answered anywhere.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    /// Called with a session id when the user clicks a notification.
    var onOpen: ((String) -> Void)?

    private var center: UNUserNotificationCenter? {
        // UNUserNotificationCenter traps when the process isn't an app bundle (e.g. `swift run`).
        Bundle.main.bundleIdentifier == nil ? nil : UNUserNotificationCenter.current()
    }
    private var asked = false
    private var posted: Set<String> = []

    func start() {
        center?.delegate = self
    }

    func post(id: String, sessionId: String, title: String, body: String, sound: Bool) {
        guard let center else { return }
        let send = {
            let c = UNMutableNotificationContent()
            c.title = title
            c.body = body
            c.userInfo = ["sessionId": sessionId]
            c.threadIdentifier = sessionId
            if sound { c.sound = .default }
            center.add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
        }
        posted.insert(id)
        if asked { send(); return }
        asked = true
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            if granted { DispatchQueue.main.async(execute: send) }
        }
    }

    /// Withdraws notifications whose request is no longer pending.
    func withdraw(keeping live: Set<String>) {
        let gone = posted.filter { $0.hasPrefix("req-") && !live.contains($0) }
        guard !gone.isEmpty, let center else { return }
        posted.subtract(gone)
        center.removeDeliveredNotifications(withIdentifiers: Array(gone))
        center.removePendingNotificationRequests(withIdentifiers: Array(gone))
    }

    // Show banners even though Island is the "active" app at times (it's an accessory app).
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        if let sid = response.notification.request.content.userInfo["sessionId"] as? String {
            DispatchQueue.main.async { self.onOpen?(sid) }
        }
        completionHandler()
    }
}
