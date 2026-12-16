import SwiftUI
import SwiftData
import EventKit

enum CalSync {
    static let store = EKEventStore()
    static var allowed: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }
    static var picked: [String] { (UserDefaults.standard.string(forKey: "calIDs") ?? "").split(separator: ",").map(String.init) }
    static var ignored: [String] {
        get { UserDefaults.standard.stringArray(forKey: "ignored") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "ignored") }
    }

    static func target() -> EKCalendar? {
        if let id = UserDefaults.standard.string(forKey: "target"), let cal = store.calendar(withIdentifier: id) { return cal }
        let fallback = store.defaultCalendarForNewEvents
        let cal = EKCalendar(for: .event, eventStore: store)
        cal.title = "皮皮待辦"
        cal.source = fallback?.source
        do { try store.saveCalendar(cal, commit: true) } catch { return fallback }
        UserDefaults.standard.set(cal.calendarIdentifier, forKey: "target")
        return cal
    }

    static func sig(_ title: String, _ start: Date?, _ end: Date?, _ note: String, _ done: Bool) -> String {
        let minute = { (d: Date?) in d.map { String(Int($0.timeIntervalSince1970 / 60)) } ?? "" }
        return [title, minute(start), minute(end), note, String(done)].joined(separator: "|")
    }
    static func sig(_ item: TodoItem) -> String { sig(item.title, item.due, item.end, item.note, item.done) }

    private static func read(_ event: EKEvent, hadEnd: Bool) -> (String, Date, Date?, String) {
        var title = event.title ?? ""
        if title.hasPrefix("✅ ") { title.removeFirst(2) }
        let short = !hadEnd && event.endDate.timeIntervalSince(event.startDate) == 1800
        return (title, event.startDate, short ? nil : event.endDate, event.notes ?? "")
    }

    private static func apply(_ event: EKEvent, to item: TodoItem) {
        (item.title, item.due, item.end, item.note) = read(event, hadEnd: item.end != nil)
        item.snapshot = sig(item)
        Reminder.update(item)
    }

    private static func write(_ item: TodoItem, to event: EKEvent) {
        guard let start = item.due else { return }
        event.title = (item.done ? "✅ " : "") + item.title
        event.startDate = start
        event.endDate = max(item.end ?? start.addingTimeInterval(1800), start)
        event.notes = item.note
        do {
            try store.save(event, span: .thisEvent)
            item.eventID = event.eventIdentifier
            item.snapshot = sig(item)
        } catch {}
    }

    // 回傳在行事曆裡已被刪除的事項
    static func run(_ context: ModelContext) -> [TodoItem] {
        guard allowed, let items = try? context.fetch(FetchDescriptor<TodoItem>()) else { return [] }
        var missing: [TodoItem] = []
        // 舊行事曆名稱一併改名
        if let id = UserDefaults.standard.string(forKey: "target"),
           let old = store.calendar(withIdentifier: id), old.title == "萌萌待辦" {
            old.title = "皮皮待辦"
            try? store.saveCalendar(old, commit: true)
        }
        for item in items where item.sync {
            if let id = item.eventID {
                guard let event = store.event(withIdentifier: id) else { missing.append(item); continue }
                let (title, start, end, note) = read(event, hadEnd: item.end != nil)
                if sig(title, start, end, note, item.done) != sig(item.title, item.due, item.end, item.note, item.done),
                   sig(title, start, end, note, false).dropLast(5) != item.snapshot.split(separator: "|", omittingEmptySubsequences: false).dropLast().joined(separator: "|") + "|" {
                    apply(event, to: item)
                } else if sig(item) != item.snapshot {
                    write(item, to: event)
                }
            } else if let calendar = target() {
                let event = EKEvent(eventStore: store)
                event.calendar = calendar
                write(item, to: event)
            }
        }
        let calendars = picked.compactMap { store.calendar(withIdentifier: $0) }
        guard !calendars.isEmpty else { return missing }
        let range = store.predicateForEvents(withStart: Date().addingTimeInterval(-7 * 86400),
                                             end: Date().addingTimeInterval(90 * 86400), calendars: calendars)
        let known = Set(items.compactMap(\.eventID) + ignored)
        for event in store.events(matching: range) where !event.isAllDay && !event.hasRecurrenceRules {
            guard let id = event.eventIdentifier, !known.contains(id) else { continue }
            let item = TodoItem()
            context.insert(item)
            item.eventID = id
            item.remind = false
            apply(event, to: item)
        }
        return missing
    }
}

struct CalendarSync: ViewModifier {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var phase
    @AppStorage("calIDs") private var calIDs = ""
    let items: [TodoItem]
    @Binding var deleting: TodoItem?
    @State private var missing: [TodoItem] = []

    func body(content: Content) -> some View {
        content
            .task {
                _ = try? await CalSync.store.requestFullAccessToEvents()
                sync()
            }
            .onChange(of: phase) { _, now in if now == .active { sync() } }
            .onChange(of: calIDs) { sync() }
            .onChange(of: items.map { "\($0.sync)|" + CalSync.sig($0) }) { sync() }
            .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged).receive(on: RunLoop.main)) { _ in sync() }
            .alert("行事曆刪除了 \(missing.count) 筆行程", isPresented: Binding(get: { !missing.isEmpty }, set: { _ in })) {
                Button("App 也刪除", role: .destructive) {
                    for item in missing { Reminder.cancel(item); context.delete(item) }
                    missing = []
                }
                Button("保留在 App") {
                    for item in missing { item.sync = false; item.eventID = nil }
                    missing = []
                }
            } message: { Text(missing.map(\.title).joined(separator: "、")) }
            .alert("要刪除行事曆的行程嗎？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
                Button("兩邊都刪除", role: .destructive) { remove(both: true) }
                Button("只刪除 App") { remove(both: false) }
                Button("取消", role: .cancel) {}
            } message: { Text(deleting?.title ?? "") }
    }

    private func sync() {
        if missing.isEmpty { missing = CalSync.run(context) }
    }

    private func remove(both: Bool) {
        guard let item = deleting, let id = item.eventID else { return }
        CalSync.ignored.append(id)
        if both, let event = CalSync.store.event(withIdentifier: id) {
            try? CalSync.store.remove(event, span: .thisEvent)
        }
        Reminder.cancel(item)
        context.delete(item)
        deleting = nil
    }
}

struct CalendarSettings: View {
    @AppStorage("calIDs") private var calIDs = ""
    @State private var status = "需要「完整取用」權限"

    var body: some View {
        Section("從這些行事曆帶入 App") {
            if !CalSync.allowed {
                Button("允許行事曆權限") {
                    Task { @MainActor in
                        if EKEventStore.authorizationStatus(for: .event) == .notDetermined {
                            do {
                                _ = try await CalSync.store.requestFullAccessToEvents()
                                CalSync.store.reset()
                                status = CalSync.allowed ? "已允許" : "尚未允許"
                            } catch {
                                status = "要求失敗：" + error.localizedDescription
                            }
                        } else if let url = URL(string: UIApplication.openSettingsURLString) {
                            _ = await UIApplication.shared.open(url)
                        }
                    }
                }
                Text(status).font(.caption)
            }
            ForEach(CalSync.store.calendars(for: .event).filter(\.allowsContentModifications), id: \.calendarIdentifier) { cal in
                Toggle(cal.title, isOn: Binding(
                    get: { CalSync.picked.contains(cal.calendarIdentifier) },
                    set: { on in
                        var ids = CalSync.picked.filter { $0 != cal.calendarIdentifier }
                        if on { ids.append(cal.calendarIdentifier) }
                        calIDs = ids.joined(separator: ",")
                    }))
            }
        }
    }
}
