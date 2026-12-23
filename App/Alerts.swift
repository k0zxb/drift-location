import Foundation
import UserNotifications

/// Notifications: arriving, and the app being about to expire.
@MainActor
enum Alerts {
    private static let expiryID = "expiry"

    static var arrivalIsOn: Bool { UserDefaults.standard.object(forKey: "arrivalAlert") as? Bool ?? true }
    static var expiryIsOn: Bool { UserDefaults.standard.object(forKey: "expiryAlert") as? Bool ?? true }

    /// iOS only shows its question once; later calls return the earlier answer.
    @discardableResult
    static func ask() async -> Bool {
        let allowed = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
        if allowed { await scheduleExpiry() }
        return allowed
    }

    static func isDenied() async -> Bool {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
    }

    /// iOS doesn't show this while Drift is on screen, where the panel already says it.
    static func arrived(at name: String?) {
        guard arrivalIsOn else { return }
        let content = UNMutableNotificationContent()
        content.title = "You've arrived"
        content.body = name.map { "Your simulated location is now at \($0)." } ?? "Your route has finished."
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "arrival", content: content, trigger: nil))
    }

    /// Reminds a day ahead. Replaced on every launch, because reinstalling moves the date.
    static func scheduleExpiry() async {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [expiryID])
        guard expiryIsOn, let date = Expiry.date else { return }
        let lead = date.addingTimeInterval(-86_400).timeIntervalSinceNow
        guard lead > 60 else { return }
        let content = UNMutableNotificationContent()
        content.title = "Drift stops opening tomorrow"
        content.body = "Install it again over the top to keep it. If it has renewed itself since you last opened it, ignore this."
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: lead, repeats: false)
        try? await center.add(UNNotificationRequest(identifier: expiryID, content: content, trigger: trigger))
    }
}

/// When this install stops working. Apple's signing profile says so.
enum Expiry {
    static let date: Date? = {
        #if DEBUG
        if let days = UserDefaults.standard.object(forKey: "demoExpiry") {
            return Date.now.addingTimeInterval((Double("\(days)") ?? 5) * 86_400 + 3600)
        }
        #endif
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              // The profile is a signed envelope with a plain property list inside.
              let start = data.range(of: Data("<?xml".utf8)), let end = data.range(of: Data("</plist>".utf8)),
              start.lowerBound < end.upperBound,
              let plist = try? PropertyListSerialization.propertyList(from: Data(data[start.lowerBound..<end.upperBound]), format: nil)
        else { return nil }
        return (plist as? [String: Any])?["ExpirationDate"] as? Date
    }()

    static var secondsLeft: Double? { date?.timeIntervalSinceNow }
    static var isSoon: Bool { secondsLeft.map { $0 < 2 * 86_400 } ?? false }

    /// "Stops opening in 5 days"
    static var text: String? {
        guard let left = secondsLeft else { return nil }
        if left <= 0 { return "Has expired" }
        let hours = Int(left / 3600), days = Int((left / 86_400).rounded(.down))
        if hours < 1 { return "Stops opening within an hour" }
        if hours < 24 { return "Stops opening in \(hours) \(hours == 1 ? "hour" : "hours")" }
        return "Stops opening in \(days) \(days == 1 ? "day" : "days")"
    }
}
