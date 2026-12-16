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
    var sync: Bool = false
    var trashed: Bool = false
    var eventID: String?
    var snapshot: String = ""
    init() { sync = true }

    // 只做標記並隱藏，下次啟動才真正刪除
    func discard() {
        Reminder.cancel(self)
        if let eventID { CalSync.ignored.append(eventID) }
        sync = false
        remind = false
        trashed = true
    }
}

enum Reminder {
    static func update(_ item: TodoItem) {
        cancel(item)
        guard item.remind, !item.done else { return }
        schedule(item.uid, "⏰ 時間到囉", item.title, item.due)
        schedule(item.uid + "-end", "⌛️ 期限到了", item.title, item.end)
    }
    private static func schedule(_ id: String, _ head: String, _ body: String, _ date: Date?) {
        guard let raw = date else { return }
        let date = Date(timeIntervalSinceReferenceDate: (raw.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60)
        guard date > Date() else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { ok, _ in
            guard ok else { return }
                let content = UNMutableNotificationContent()
                content.title = head
                content.body = body
                content.sound = UNNotificationSound(named: UNNotificationSoundName("ring.wav"))
                content.userInfo = ["base": id]
                let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
                let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
                center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
        }
    }
    static func ids(_ base: String) -> [String] {
        [base] + (0..<6).map { "\(base)#\($0)" }
    }
    static func cancel(_ item: TodoItem) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids(item.uid) + ids(item.uid + "-end"))
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler done: @escaping () -> Void) {
        if let base = response.notification.request.content.userInfo["base"] as? String {
            center.removePendingNotificationRequests(withIdentifiers: Reminder.ids(base))
        }
        done()
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler handler: @escaping (UNNotificationPresentationOptions) -> Void) {
        handler([.banner, .sound])
    }
}

@main struct CuteTodoApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var delegate
    private let container: ModelContainer

    init() {
        container = try! ModelContainer(for: TodoItem.self, Category.self)
        let context = ModelContext(container)
        for item in (try? context.fetch(FetchDescriptor<TodoItem>())) ?? [] where item.trashed {
            context.delete(item)
        }
        try? context.save()
    }

    var body: some Scene {
        WindowGroup {
            HomeView().tint(.pink).fontDesign(.rounded)
        }
        .modelContainer(container)
    }
}
