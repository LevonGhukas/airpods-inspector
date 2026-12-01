import AppKit
import UserNotifications

/// Shows macOS notifications for overnight-watch events.
@MainActor
enum Notifier {
    /// `UNUserNotificationCenter` only works inside a real .app bundle; `swift run` has none
    /// and would crash, so we fall back to an AppleScript notification there.
    private static var hasBundle: Bool { Bundle.main.bundleIdentifier != nil }

    static func requestPermission() {
        guard hasBundle else { return }
        Task {
            do {
                _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            } catch {
                FileHandle.standardError.write(Data("Notification permission request failed: \(error)\n".utf8))
            }
        }
    }

    static func notify(title: String, body: String) {
        // Bounce the Dock icon as well, in case notifications are disabled.
        NSApplication.shared.requestUserAttention(.criticalRequest)

        if hasBundle {
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
            return
        }

        // Fallback: the texts are passed as script arguments (argv), never spliced into the
        // script source, so their content cannot change what the script does.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = [
            "-e", "on run argv",
            "-e", "display notification (item 2 of argv) with title (item 1 of argv) sound name \"Glass\"",
            "-e", "end run",
            title, body,
        ]
        do {
            try process.run()
        } catch {
            FileHandle.standardError.write(Data("Could not show notification: \(error)\n".utf8))
        }
    }
}
