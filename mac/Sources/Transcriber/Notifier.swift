import AppKit
import TranscriberCore
import UserNotifications

/// Tells the user a transcription ended, only when they've switched away
/// (`jobNotice`, port of src/notify.js). Clicking the notification brings the window back.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    /// UNUserNotificationCenter needs an app bundle; a bare `swift run` binary has none.
    private var center: UNUserNotificationCenter? {
        Bundle.main.bundleIdentifier == nil ? nil : .current()
    }

    /// At launch: sets the click handler and asks for permission up front, not at the first notice.
    func activate() {
        guard let center else { return }
        center.delegate = self
        Task { _ = try? await center.requestAuthorization(options: [.alert, .sound]) }
    }

    func notify(_ outcome: JobOutcome, name: String) {
        guard let center, let notice = jobNotice(outcome: outcome, name: name, focused: NSApp.isActive) else { return }
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        Task { try? await center.add(request) }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        await MainActor.run {
            NSApp.activate()
            for window in NSApp.windows where window.canBecomeMain {
                window.makeKeyAndOrderFront(nil)
            }
        }
    }
}
