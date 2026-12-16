import SwiftUI
import SwiftData

let cream = Color(UIColor { $0.userInterfaceStyle == .dark
    ? UIColor(red: 0.13, green: 0.10, blue: 0.14, alpha: 1)
    : UIColor(red: 1.0, green: 0.95, blue: 0.96, alpha: 1) })

struct HomeView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var phase
    @Query(sort: \TodoItem.order) private var items: [TodoItem]
    @Query(sort: \Category.name) private var categories: [Category]
    @State private var search = ""
    @State private var filter: Category?
    @State private var sort = 0
    @State private var byPriority = false
    @State private var checking: Set<String> = []
    @State private var editing: TodoItem?
    @State private var showCategories = false
    @State private var showVoice = false
    @State private var pending: TodoItem?
    @State private var drafts: [Draft] = []
    @State private var showConfirm = false
    @State private var showSettings = false
    @State private var deleting: TodoItem?
    @State private var suggested: Category?

    private var shown: [TodoItem] {
        let list = items.filter {
            (filter == nil || $0.category == filter) &&
            (search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) || $0.note.localizedCaseInsensitiveContains(search))
        }
        let byTime = list.sorted { ($0.due ?? .distantPast) > ($1.due ?? .distantPast) }
        if byPriority {
            return byTime.sorted {
                $0.priority != $1.priority ? $0.priority > $1.priority : ($0.due ?? .distantPast) > ($1.due ?? .distantPast)
            }
        }
        return sort == 1 ? list : byTime
    }

    var body: some View {
        NavigationStack {
            List {
                Picker("分類", selection: $filter) {
                    Text("🌈 全部").tag(Category?.none)
                    ForEach(categories) { Text("\($0.emoji) \($0.name)").tag(Optional($0)) }
                }
                section("🌸 待完成", shown.filter { !$0.done }, movable: sort == 1 && !byPriority && filter == nil && search.isEmpty)
                section("🎉 已完成", shown.filter { $0.done }, movable: false)
            }
            .scrollContentBackground(.hidden)
            .background(cream)
            .overlay {
                if items.isEmpty {
                    ContentUnavailableView("還沒有待辦 🐣", systemImage: "heart", description: Text("按右上角 ＋ 新增"))
                        .allowsHitTesting(false)
                }
            }
            .navigationTitle("皮皮待辦")
            .searchable(text: $search, prompt: "搜尋待辦")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { EditButton() }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu {
                        Picker("排序", selection: $sort) {
                            Text("依時間（新到舊）").tag(0)
                            Text("手動").tag(1)
                        }
                        Button("管理分類") { showCategories = true }
                        Button("設定") { showSettings = true }
                    } label: { Image(systemName: "ellipsis.circle") }
                    Button { withAnimation { byPriority.toggle() } } label: {
                        Image(systemName: byPriority ? "flag.fill" : "flag")
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 28) {
                    Color.clear.frame(width: 56, height: 56)
                    Button { suggested = nil; editing = TodoItem() } label: {
                        Image(systemName: "plus.circle.fill").font(.system(size: 68))
                            .background(Circle().fill(.white).padding(8))
                    }
                    Button { showVoice = true } label: {
                        Image(systemName: "mic.fill").font(.title2).foregroundStyle(.white)
                            .frame(width: 56, height: 56).background(Circle().fill(.pink))
                    }
                }
                .padding(.bottom, 8)
                .frame(maxWidth: .infinity)
            }
            .sheet(isPresented: $showVoice, onDismiss: {
                editing = pending
                pending = nil
                showConfirm = drafts.count > 1
            }) {
                VoiceView { result in
                    drafts = result
                    guard drafts.count == 1, let draft = drafts.first else { return }
                    let item = TodoItem()
                    item.title = draft.title; item.due = draft.start; item.end = draft.end
                    item.remind = draft.remind; item.priority = draft.priority
                    suggested = categories.first { draft.source.contains($0.name) }
                    pending = item
                }
            }
            .sheet(isPresented: $showConfirm, onDismiss: { drafts = [] }) { ConfirmView(drafts: drafts) }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .onChange(of: phase) { _, now in
                if now == .active { items.forEach(Reminder.update) }
            }
            .modifier(CalendarSync(items: items, deleting: $deleting))
            .task {
                for item in items where item.due == nil {
                    item.due = item.order > 1_000_000_000 ? Date(timeIntervalSince1970: item.order) : Date()
                }
            }
            .sheet(item: $editing) { EditView(item: $0, suggested: suggested) }
            .sheet(isPresented: $showCategories, onDismiss: { filter = nil }) { CategoryView() }
        }
    }

    private func section(_ title: String, _ list: [TodoItem], movable: Bool) -> some View {
        Section(title) {
            ForEach(list) { item in row(item) }
                .onDelete { offsets in
                    for i in offsets {
                        if list[i].sync && list[i].eventID != nil {
                            deleting = list[i]
                        } else {
                            Reminder.cancel(list[i])
                            context.delete(list[i])
                        }
                    }
                }
                .onMove(perform: movable ? { from, to in
                    var moved = list
                    moved.move(fromOffsets: from, toOffset: to)
                    for (i, item) in moved.enumerated() { item.order = Double(i) }
                } : nil)
        }
    }

    private func row(_ item: TodoItem) -> some View {
        let checked = item.done || checking.contains(item.uid)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                if let start = item.due {
                    Text(stamp(start) + (item.end.map { " ～ " + stamp($0) } ?? ""))
                        .font(.caption.bold())
                        .foregroundStyle(!item.done && (item.end ?? start) < Date() ? Color.red : Color.pink)
                }
                Text(item.title).strikethrough(item.done)
                HStack {
                    Text(["🟢 低", "🟡 中", "🔴 高"][item.priority])
                    if let c = item.category { Text("\(c.emoji) \(c.name)") }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button { toggle(item) } label: {
                Image(systemName: checked ? "checkmark.circle.fill" : "circle").font(.title)
            }
            .buttonStyle(.borderless)
        }
        .contentShape(Rectangle())
        .onTapGesture { editing = item }
    }

    private func stamp(_ date: Date) -> String {
        date.formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour().minute())
    }

    private func toggle(_ item: TodoItem) {
        if item.done {
            withAnimation { item.done = false }
            Reminder.update(item)
        } else if !checking.contains(item.uid) {
            checking.insert(item.uid)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                withAnimation { item.done = true }
                checking.remove(item.uid)
                Reminder.update(item)
            }
        }
    }
}

struct EditView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Category.name) private var categories: [Category]
    let item: TodoItem
    var suggested: Category?
    @State private var title = ""
    @State private var note = ""
    @State private var priority = 1
    @State private var category: Category?
    @State private var isPeriod = false
    @State private var due = Date()
    @State private var end = Date().addingTimeInterval(3600)
    @State private var remind = true
    @State private var sync = true

    var body: some View {
        NavigationStack {
            Form {
                TextField("要做什麼呢？", text: $title)
                TextField("備註", text: $note, axis: .vertical)
                Picker("優先級", selection: $priority) {
                    Text("低").tag(0)
                    Text("中").tag(1)
                    Text("高").tag(2)
                }
                Picker("分類", selection: $category) {
                    Text("無").tag(Category?.none)
                    ForEach(categories) { Text("\($0.emoji) \($0.name)").tag(Optional($0)) }
                }
                Toggle("同步到行事曆", isOn: $sync)
                Section("執行時間") {
                    Picker("類型", selection: $isPeriod) {
                        Text("時間點").tag(false)
                        Text("期間").tag(true)
                    }
                    .pickerStyle(.segmented)
                    DatePicker(isPeriod ? "開始" : "時間", selection: $due)
                    if isPeriod {
                        DatePicker("結束", selection: $end, in: due...)
                    }
                    Toggle("時間到提醒我", isOn: $remind)
                }
            }
            .navigationTitle("待辦內容")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("儲存", action: save)
                        .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                guard !item.title.isEmpty else { return }
                title = item.title; note = item.note; priority = item.priority
                category = item.modelContext == nil ? suggested : item.category; isPeriod = item.end != nil
                due = item.due ?? due; remind = item.remind; sync = item.sync
                end = item.end ?? due.addingTimeInterval(3600)
            }
        }
    }

    private func save() {
        let isNew = item.modelContext == nil
        if isNew { context.insert(item) }
        item.title = title; item.note = note; item.priority = priority
        item.category = category
        item.due = due
        item.end = isPeriod ? max(end, due) : nil
        item.remind = remind
        item.sync = sync
        Reminder.update(item)
        dismiss()
    }
}

struct CategoryView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Category.name) private var categories: [Category]
    @State private var name = ""
    @State private var emoji = "⭐️"

    var body: some View {
        NavigationStack {
            List {
                Section("新增分類") {
                    Picker("圖示", selection: $emoji) {
                        ForEach(["⭐️", "💼", "🏠", "🛒", "📚", "💪", "🐱"], id: \.self) { Text($0) }
                    }
                    TextField("分類名稱", text: $name)
                    Button("加入") {
                        context.insert(Category(name: name, emoji: emoji))
                        name = ""
                    }
                    .disabled(name.isEmpty)
                }
                Section("我的分類（左滑刪除）") {
                    ForEach(categories) { Text("\($0.emoji) \($0.name)") }
                        .onDelete { for i in $0 { context.delete(categories[i]) } }
                }
            }
            .navigationTitle("分類")
        }
    }
}
