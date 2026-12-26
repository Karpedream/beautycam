import Foundation
import UserNotifications

/// Apps installed from Xcode stop opening when their signing profile expires.
enum AppExpiry {
    static let reminderDays = 2
    private static let reminderID = "expiry"

    static var date: Date? {
        Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision")
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap(date(inProfile:))
    }

    /// A profile is a signed container with a readable property list inside.
    static func date(inProfile data: Data) -> Date? {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
              let plist = try? PropertyListSerialization.propertyList(
                from: data.subdata(in: start.lowerBound..<end.upperBound), format: nil) as? [String: Any]
        else { return nil }
        return plist["ExpirationDate"] as? Date
    }

    static func reminderDate(for expiry: Date) -> Date {
        expiry.addingTimeInterval(-Double(reminderDays) * 86_400)
    }

    static func cancelReminder() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [reminderID])
    }

    /// Replaces any earlier reminder, so opening the app after a renewal clears the old one.
    static func scheduleReminder() async {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [reminderID])
        guard let expiry = date else { return }
        let wait = reminderDate(for: expiry).timeIntervalSinceNow
        guard wait > 1, (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "\(AppInfo.name) may stop opening soon")
        let end = expiry.formatted(date: .abbreviated, time: .shortened)
        content.body = String(localized: "The installed copy runs until \(end). If it has been renewed since you last opened it, open it once to clear this.")
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: wait, repeats: false)
        try? await center.add(UNNotificationRequest(identifier: reminderID, content: content, trigger: trigger))
    }
}
