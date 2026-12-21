import AppKit
import os
import UserNotifications
import WebKit

private let logger = Logger(subsystem: "io.ekstrom.Fastmate", category: "Notifications")

class FastmateNotificationCenter: NSObject {
    var clickHandler: ((_ notificationID: String) -> Void)?

    func registerForNotifications() {
        // Notifications from an earlier launch can't be clicked through anymore: their page objects are gone.
        // (This was also an attempt to fix a crash some users had:
        // https://stackoverflow.com/questions/43840090/calling-unusernotificationcenter-current-getpendingnotificationrequests-crashe)
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        UNUserNotificationCenter.current().delegate = self

        let options: UNAuthorizationOptions = [.alert, .sound, .badge]
        UNUserNotificationCenter.current().requestAuthorization(options: options) { granted, error in
            if let error = error {
                logger.error("Notification authorization failed: \(error.localizedDescription, privacy: .public)")
            } else if !granted {
                logger.notice("Notifications are turned off for Fastmate in System Settings")
            }
        }
    }

    func postNotifification(for message: WKScriptMessage) {
        guard let jsonString = message.body as? String,
              let data = jsonString.data(using: .utf8),
              let notification = try? JSONDecoder().decode(Notification.self, from: data)
        else {
            logger.error("Failed to decode a notification from the page")
            return
        }

        let content = UNMutableNotificationContent()
        content.title = notification.title ?? "Untitled"
        content.body = notification.options?.body ?? ""
        content.sound = .default

        let request = UNNotificationRequest(identifier: notification.notificationID, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error = error {
                logger.error("Failed to post notification: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// The page closed a notification (e.g. the e-mail was read elsewhere): remove it from Notification Center
    func removeNotification(for message: WKScriptMessage) {
        guard let identifier = message.body as? String else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [identifier])
    }
}

extension FastmateNotificationCenter: UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        let identifier = response.notification.request.identifier
        await MainActor.run {
            // The window may be hidden (closing it only hides the app), so bring it back before showing the e-mail
            NSApp.unhide(nil)
            NSApp.activate(ignoringOtherApps: true)
            clickHandler?(identifier)
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}

private struct Notification: Decodable {
    var notificationID: String
    var title: String?
    var options: Options?

    struct Options: Decodable {
        var body: String?
    }
}
