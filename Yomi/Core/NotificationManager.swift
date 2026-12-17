import Foundation
import UserNotifications

// MARK: - NotificationManager

@Observable
final class NotificationManager {

    // MARK: - Singleton

    static let shared = NotificationManager()
    init() { }

    // MARK: - State

    var isAuthorized: Bool = false
    /// The user said no (or turned Yomi off in iOS Settings) — Settings shows a way back (S142).
    var isDenied: Bool = false

    // MARK: - Permission

    func requestPermission() async {
        do {
            let granted = try await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .badge, .sound])
            await MainActor.run { isAuthorized = granted }
        } catch {
            isAuthorized = false
        }
        await checkAuthorizationStatus()
    }

    // MARK: - Privacy

    /// True while the user has App Lock or Secure Screen on.
    ///
    /// Both settings exist to keep what they read off an unattended screen, and a notification
    /// preview is exactly that — shown on the lock screen with no authentication, the same threat
    /// model Known Issue #68 already fixed for the Home Screen widget. Titles are replaced with a
    /// neutral string rather than suppressing the notification entirely, so the user still learns
    /// there's something new (and the tap-through still deep-links correctly, behind App Lock).
    private var shouldHideTitles: Bool {
        AppSettings.shared.appLockEnabled || AppSettings.shared.secureScreenEnabled
    }

    // MARK: - Schedule

    // The notification service can block on its first IPC call at launch.
    // Keep reminder mutations ordered across quick background/foreground changes.
    private static let reminderQueue = DispatchQueue(label: "PanelPunk.readingReminders", qos: .utility)
    private static let reminderID = "yomi.readingReminder"

    @MainActor
    func checkAuthorizationStatus() async {
        let status = await Task.detached(priority: .utility) {
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            return settings.authorizationStatus
        }.value
        isAuthorized = status == .authorized
        isDenied = status == .denied
    }

    func scheduleReadingReminder(lastReadTitle: String?, afterDays: Int) {
        guard isAuthorized else { return }

        let content = UNMutableNotificationContent()
        content.title = String(localized: "Time to read")
        if let title = lastReadTitle, !shouldHideTitles {
            content.body = String(localized: "Continue \(title)?")
        } else {
            content.body = String(localized: "Your reading list is waiting.")
        }
        content.sound = .default

        var components = DateComponents()
        components.hour = 10
        let fireDate = Calendar.current.date(byAdding: .day, value: afterDays, to: Date()) ?? Date()
        let fireDateComponents = Calendar.current.dateComponents([.year, .month, .day], from: fireDate)
        components.year  = fireDateComponents.year
        components.month = fireDateComponents.month
        components.day   = fireDateComponents.day

        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        let request = UNNotificationRequest(
            identifier: Self.reminderID,
            content: content,
            trigger: trigger
        )
        // The same identifier replaces the previous pending reminder.
        Self.reminderQueue.async {
            UNUserNotificationCenter.current().add(request)
        }
    }

    func cancelReadingReminder() {
        let id = Self.reminderID
        Self.reminderQueue.async {
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [id])
        }
    }

    func scheduleChapterNotification(mangaTitle: String, newCount: Int,
                                      mediaId: String? = nil, mediaType: String = "manga") {
        guard isAuthorized else { return }

        let content = UNMutableNotificationContent()
        content.title = shouldHideTitles ? "Yomi" : mangaTitle
        content.body  = String(localized: "\(newCount) new chapters available")
        content.sound = .default
        if let id = mediaId {
            content.userInfo = ["mediaId": id, "mediaType": mediaType]
        }

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
        let safeTitle = mangaTitle.filter { $0.isLetter || $0.isNumber || $0 == " " }.prefix(60)
        let identifier = "yomi.update.\(safeTitle)"
        let request = UNNotificationRequest(identifier: identifier,
                                            content: content,
                                            trigger: trigger)

        UNUserNotificationCenter.current().add(request)
    }
}
