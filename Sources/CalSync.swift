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

    // 按鈕觸發：把勾選的事項帶入，重複的覆蓋
    static func importNow(_ context: ModelContext) -> String {
        let items = (try? context.fetch(FetchDescriptor<TodoItem>())) ?? []
        let chosen = Set(titles)
        var seen = Set<String>()
        var added = 0, updated = 0
        for event in candidates() where chosen.contains(event.title ?? "") {
            guard let id = event.eventIdentifier else { continue }
            var title = event.title ?? ""
            if title.hasPrefix("✅ ") { title.removeFirst(2) }
            let minute = Int(event.startDate.timeIntervalSince1970 / 60)
            guard seen.insert("\(title)|\(minute)").inserted else { continue }
            let match = items.first { !$0.trashed && $0.eventID == id }
                ?? items.first { item in
                    !item.trashed && item.title == title
                        && item.due.map { Int($0.timeIntervalSince1970 / 60) } == minute
                }
                ?? items.first { $0.trashed && $0.eventID == id }
            let item: TodoItem
            if let match {
                item = match
                if match.trashed { added += 1 } else { updated += 1 }
                item.trashed = false
            } else {
                item = TodoItem()
                context.insert(item)
                item.remind = false
                added += 1
            }
            ignored.removeAll { $0 == id }
            item.eventID = id
            item.sync = true
            apply(event, to: item)
            if item.done { write(item, to: event) }
        }
        try? context.save()
        return "新增 \(added) 筆、覆蓋 \(updated) 筆"
    }

    static var titles: [String] {
        get { UserDefaults.standard.stringArray(forKey: "calTitles") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "calTitles") }
    }

    // 依日期範圍列出可帶入的行程
    static func candidates() -> [EKEvent] {
        let calendars = picked.compactMap { store.calendar(withIdentifier: $0) }
        guard allowed, !calendars.isEmpty else { return [] }
        let d = UserDefaults.standard
        let today = Calendar.current.startOfDay(for: Date())
        var from = today.addingTimeInterval(-Double(d.object(forKey: "calPast") as? Int ?? 0) * 86400)
        var to = today.addingTimeInterval(Double((d.object(forKey: "calDays") as? Int ?? 30) + 1) * 86400)
        if d.bool(forKey: "calCustom") {
            from = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: d.double(forKey: "calFrom")))
            to = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: d.double(forKey: "calTo"))).addingTimeInterval(86400)
        }
        guard from < to else { return [] }
        let range = store.predicateForEvents(withStart: from, end: to, calendars: calendars)
        return store.events(matching: range).filter { !$0.isAllDay && !$0.hasRecurrenceRules }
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
                guard sig(item) != item.snapshot else { continue }
                if sig(item).split(separator: "|", omittingEmptySubsequences: false).dropLast()
                    == item.snapshot.split(separator: "|", omittingEmptySubsequences: false).dropLast() {
                    // 只改完成狀態：僅更新標記，不蓋掉行事曆的時間
                    var title = event.title ?? ""
                    if title.hasPrefix("✅ ") { title.removeFirst(2) }
                    event.title = (item.done ? "✅ " : "") + title
                    if (try? store.save(event, span: .thisEvent)) != nil { item.snapshot = sig(item) }
                } else {
                    write(item, to: event)
                }
            } else if let calendar = target() {
                let event = EKEvent(eventStore: store)
                event.calendar = calendar
                write(item, to: event)
            }
        }
        return missing
    }
}

struct CalendarSync: ViewModifier {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var phase
    @AppStorage("calRev") private var rev = 0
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
            .onChange(of: rev) { sync() }
            .onChange(of: items.map { "\($0.sync)|" + CalSync.sig($0) }) { sync() }
            .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged).receive(on: RunLoop.main)) { _ in sync() }
            .alert("行事曆刪除了 \(missing.count) 筆行程", isPresented: Binding(get: { !missing.isEmpty }, set: { _ in })) {
                Button("App 也刪除", role: .destructive) {
                    let gone = missing
                    missing = []
                    drop(gone)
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
            } message: { Text("刪除後無法復原") }
    }

    private func sync() {
        if missing.isEmpty { missing = CalSync.run(context) }
    }

    private func remove(both: Bool) {
        guard let item = deleting else { return }
        deleting = nil
        if let id = item.eventID {
            item.sync = false
            if both, let event = CalSync.store.event(withIdentifier: id) {
                try? CalSync.store.remove(event, span: .thisEvent)
            }
        }
        drop([item])
    }

    // 等確認視窗關閉後再刪除，避免畫面讀到已刪除的資料
    private func drop(_ gone: [TodoItem]) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            for item in gone { item.discard() }
            try? context.save()
        }
    }
}

struct CalendarSettings: View {
    @AppStorage("calIDs") private var calIDs = ""
    @AppStorage("calRev") private var rev = 0
    @AppStorage("calPast") private var past = 0
    @AppStorage("calDays") private var days = 30
    @AppStorage("calCustom") private var custom = false
    @AppStorage("calFrom") private var from = Date().timeIntervalSince1970
    @AppStorage("calTo") private var to = Date().timeIntervalSince1970 + 30 * 86400
    @State private var status = "需要「完整取用」權限"

    private func date(_ value: Binding<Double>) -> Binding<Date> {
        Binding(get: { Date(timeIntervalSince1970: value.wrappedValue) },
                set: { value.wrappedValue = $0.timeIntervalSince1970 })
    }

    var body: some View {
        Section("帶入日期") {
            Toggle("自訂起訖日期", isOn: $custom)
            if custom {
                DatePicker("從", selection: date($from), displayedComponents: .date)
                DatePicker("到", selection: date($to), displayedComponents: .date)
            } else {
                Picker("過去", selection: $past) {
                    ForEach([0, 7, 30], id: \.self) { Text($0 == 0 ? "不帶入" : "\($0) 天") }
                }
                Picker("未來", selection: $days) {
                    ForEach([0, 7, 14, 30, 90], id: \.self) { Text($0 == 0 ? "只有今天" : "\($0) 天") }
                }
            }
            NavigationLink("選擇要帶入的事項") { PickView() }
        }
        .onChange(of: [Double(past), Double(days), custom ? 1 : 0, from, to]) { rev += 1 }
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
                        rev += 1
                    }))
            }
        }
    }
}

struct PickView: View {
    @Environment(\.modelContext) private var context
    @AppStorage("calRev") private var rev = 0
    @State private var chosen = Set(CalSync.titles)
    @State private var confirm = false
    @State private var result = ""

    var body: some View {
        let groups = Dictionary(grouping: CalSync.candidates()) { $0.title ?? "" }
        List {
            Section("打勾的才帶入（依名稱合併）") {
                if groups.isEmpty {
                    Text("沒有行程，請先勾選行事曆並確認日期範圍")
                }
                ForEach(groups.keys.sorted(), id: \.self) { title in
                    Toggle("\(title)（\(groups[title]?.count ?? 0) 筆）", isOn: Binding(
                        get: { chosen.contains(title) },
                        set: { on in
                            if on { chosen.insert(title) } else { chosen.remove(title) }
                            CalSync.titles = Array(chosen)
                            rev += 1
                        }))
                }
            }
            Section {
                Button("立即同步") { result = CalSync.importNow(context) }
                    .font(.headline)
                    .disabled(chosen.isEmpty)
                if !result.isEmpty { Text(result).font(.caption) }
            }
            Button("移除未勾選的已帶入事項", role: .destructive) { confirm = true }
        }
        .navigationTitle("選擇事項")
        .alert("只從 App 移除，行事曆不受影響", isPresented: $confirm) {
            Button("移除", role: .destructive, action: clean)
            Button("取消", role: .cancel) {}
        }
    }

    private func clean() {
        let items = (try? context.fetch(FetchDescriptor<TodoItem>())) ?? []
        let target = UserDefaults.standard.string(forKey: "target")
        for item in items {
            guard let id = item.eventID, let event = CalSync.store.event(withIdentifier: id),
                  CalSync.picked.contains(event.calendar.calendarIdentifier),
                  event.calendar.calendarIdentifier != target,
                  !chosen.contains(event.title ?? "") else { continue }
            item.eventID = nil
            item.discard()
        }
        try? context.save()
    }
}
