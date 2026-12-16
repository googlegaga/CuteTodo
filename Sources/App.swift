import SwiftUI
import SwiftData
import UserNotifications

@Model final class Category {
    var name: String
    var emoji: String
    @Relationship(deleteRule: .nullify, inverse: \TodoItem.category) var items: [TodoItem] = []
    init(name: String, emoji: String) { self.name = name; self.emoji = emoji }
}

@Model final class TodoItem {
    var uid: String = UUID().uuidString
    var title: String = ""
    var note: String = ""
    var done: Bool = false
    var due: Date?
    var end: Date?
    var remind: Bool = false
    var priority: Int = 1
    var order: Double = Date().timeIntervalSince1970
    var category: Category?
    init() {}
}

enum Reminder {
    static func update(_ item: TodoItem) {
        cancel(item)
        guard item.remind, !item.done else { return }
        schedule(item.uid, "⏰ 時間到囉", item.title, item.due)
        schedule(item.uid + "-end", "⌛️ 期限到了", item.title, item.end)
    }
    private static func schedule(_ id: String, _ head: String, _ body: String, _ date: Date?) {
        guard let date, date > Date() else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { ok, _ in
            guard ok else { return }
            let content = UNMutableNotificationContent()
            content.title = head
            content.body = body
            content.sound = .default
            let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
            center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
        }
    }
    static func cancel(_ item: TodoItem) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [item.uid, item.uid + "-end"])
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler handler: @escaping (UNNotificationPresentationOptions) -> Void) {
        handler([.banner, .sound])
    }
}

@main struct CuteTodoApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var delegate
    var body: some Scene {
        WindowGroup {
            HomeView().tint(.pink).fontDesign(.rounded)
        }
        .modelContainer(for: [TodoItem.self, Category.self])
    }
}
