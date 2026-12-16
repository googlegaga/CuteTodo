import SwiftUI
import SwiftData
import Speech
import AVFoundation

struct Draft: Identifiable {
    let id = UUID()
    var day: Date? = nil
    var source: String = ""
    var title: String
    var start: Date
    var end: Date?
    var remind: Bool
    var priority: Int
}

enum Parser {
    static func take(_ pattern: String, _ text: inout String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let whole = Range(m.range, in: text) else { return nil }
        let groups = (0..<m.numberOfRanges).map { i in
            Range(m.range(at: i), in: text).map { String(text[$0]) } ?? ""
        }
        text.removeSubrange(whole)
        return groups
    }

    // 只轉換時間單位前面的中文數字
    static func digits(_ input: String) -> String {
        var text = input
        let map: [Character: Int] = ["零": 0, "一": 1, "二": 2, "兩": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9]
        let regex = try! NSRegularExpression(pattern: "[零一二兩三四五六七八九十]+(?=點|分|月|日|號|天|小時|個小時)|(?<=點|月)[零一二兩三四五六七八九十]+")
        for m in regex.matches(in: input, range: NSRange(input.startIndex..., in: input)).reversed() {
            guard let r = Range(m.range, in: text) else { continue }
            var value = 0, digit = 0
            for c in text[r] {
                if c == "十" { value += max(digit, 1) * 10; digit = 0 }
                else { digit = map[c] ?? 0 }
            }
            text.replaceSubrange(r, with: String(value + digit))
        }
        return text
    }

    static func parseAll(_ input: String) -> [Draft] {
        var text = digits(input)
        for (a, b) in [("今晚", "今天晚上"), ("明晚", "明天晚上"), ("今早", "今天早上"), ("明早", "明天早上")] {
            text = text.replacingOccurrences(of: a, with: b)
        }
        let day = "(?:大後天|後天|明天|今天|\\d{1,2}\\s*月\\s*\\d{1,2}\\s*[日號]?|下?個?(?:週|周|星期|禮拜)[一二三四五六日天1-6])"
        let clock = "(?:(?:凌晨|清晨|早上|上午|中午|下午|傍晚|晚上)?\\s*\\d{1,2}\\s*(?:點|:|：)\\s*(?:半|\\d{1,2}分?)?)"
        let relative = "(?:(?:半|\\d+)\\s*(?:分鐘|個半小時|個小時|小時|天)(?:之後|以後|後))"
        let part = "(?:\(day)|\(relative)|\(clock))"
        let group = "(\(part)(?:\\s*的?\\s*(?:到|至|～|~|-)?\\s*\(part))*)"
        text = text.replacingOccurrences(of: group, with: "\n$1", options: .regularExpression)
        text = text.replacingOccurrences(of: "然後|接著|再來|還有|另外|。|；", with: "\n", options: .regularExpression)

        var drafts: [Draft] = []
        var lastDay: Date?
        for line in text.components(separatedBy: "\n") {
            let segment = line.trimmingCharacters(in: CharacterSet(charactersIn: " ，,、"))
            if segment.isEmpty || ["我", "那", "請", "跟"].contains(segment) { continue }
            var draft = parse(segment, baseDay: lastDay)
            if draft.title == "未命名事項" && draft.day == nil && !draft.remind { continue }
            draft.source = segment
            lastDay = draft.day ?? lastDay
            drafts.append(draft)
        }
        return drafts
    }

    static func parse(_ input: String, baseDay: Date? = nil, now: Date = Date()) -> Draft {
        let cal = Calendar.current
        var text = digits(input)
        for (a, b) in [("今晚", "今天晚上"), ("明晚", "明天晚上"), ("今早", "今天早上"), ("明早", "明天早上")] {
            text = text.replacingOccurrences(of: a, with: b)
        }
        var priority = 1
        if text.contains("重要") || text.contains("緊急") { priority = 2 }

        if let g = take("(半|\\d+)\\s*(分鐘|個半小時|個小時|小時|天)(?:之後|以後|後)", &text) {
            var n = Double(g[1]) ?? 0.5
            if g[2] == "個半小時" { n += 0.5 }
            let unit: Double = g[2] == "分鐘" ? 60 : (g[2] == "天" ? 86400 : 3600)
            return Draft(title: clean(text), start: now.addingTimeInterval(n * unit), end: nil, remind: true, priority: priority)
        }

        let today = cal.startOfDay(for: now)
        var day: Date?
        if let g = take("(\\d{1,2})\\s*月\\s*(\\d{1,2})\\s*[日號]?", &text) {
            var c = cal.dateComponents([.year], from: now)
            c.month = Int(g[1]); c.day = Int(g[2])
            day = cal.date(from: c)
            if let d = day, d < today { day = cal.date(byAdding: .year, value: 1, to: d) }
        } else if let g = take("(下)?(?:個)?(?:週|周|星期|禮拜)([一二三四五六日天1-6])", &text) {
            let names = ["一": 0, "二": 1, "三": 2, "四": 3, "五": 4, "六": 5, "日": 6, "天": 6]
            let target = names[g[2]] ?? ((Int(g[2]) ?? 1) - 1)
            let current = (cal.component(.weekday, from: now) + 5) % 7
            let offset = g[1].isEmpty ? (target - current + 7) % 7 : 7 - current + target
            day = cal.date(byAdding: .day, value: offset, to: today)
        } else if let g = take("大後天|後天|明天|今天", &text) {
            let offset = ["今天": 0, "明天": 1, "後天": 2, "大後天": 3][g[0]] ?? 0
            day = cal.date(byAdding: .day, value: offset, to: today)
        }
        day = day ?? baseDay

        let t = "(凌晨|清晨|早上|上午|中午|下午|傍晚|晚上)?\\s*(\\d{1,2})\\s*(?:點|:|：)\\s*(半|\\d{1,2})?\\s*分?"
        guard let g = take(t + "(?:\\s*(?:到|至|～|~|-)\\s*" + t + ")?", &text) else {
            let start = day.flatMap { cal.date(bySettingHour: 9, minute: 0, second: 0, of: $0) } ?? now
            return Draft(day: day, title: clean(text), start: start, end: nil, remind: day != nil, priority: priority)
        }

        func time(_ period: String, _ hour: String, _ minute: String, on base: Date) -> Date {
            var h = Int(hour) ?? 9
            if ["下午", "傍晚", "晚上"].contains(period) && h < 12 { h += 12 }
            else if period == "中午" && h < 3 { h += 12 }
            else if period.isEmpty && (1...6).contains(h) { h += 12 }
            let m = minute == "半" ? 30 : (Int(minute) ?? 0)
            return base.addingTimeInterval(Double(h * 3600 + m * 60))
        }

        var start = time(g[1], g[2], g[3], on: day ?? today)
        if day == nil && start < now {
            let later = start.addingTimeInterval(43200)
            start = g[1].isEmpty && later > now && cal.isDate(later, inSameDayAs: now) ? later : start.addingTimeInterval(86400)
        }
        var end: Date?
        if !g[5].isEmpty {
            var e = time(g[4].isEmpty ? g[1] : g[4], g[5], g[6], on: cal.startOfDay(for: start))
            while e <= start { e = e.addingTimeInterval(43200) }
            end = e
        }
        return Draft(day: cal.startOfDay(for: start), title: clean(text), start: start, end: end, remind: true, priority: priority)
    }

    static func clean(_ input: String) -> String {
        var text = input.trimmingCharacters(in: CharacterSet(charactersIn: " ，。,.、的"))
        _ = take("^(?:請)?(?:提醒我|幫我記得|幫我|記得|我要|要)(?:要)?", &text)
        return text.isEmpty ? "未命名事項" : text
    }
}

final class Recorder: ObservableObject {
    @Published var text = ""
    @Published var message = "請開始說話…"
    private let engine = AVAudioEngine()
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-TW"))
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var active = false

    func start() {
        active = true
        SFSpeechRecognizer.requestAuthorization { status in
            AVAudioApplication.requestRecordPermission { mic in
                DispatchQueue.main.async {
                    guard self.active else { return }
                    guard status == .authorized, mic else {
                        self.message = "請到「設定」開啟麥克風和語音辨識權限"
                        return
                    }
                    do { try self.record() } catch { self.message = "無法錄音，請再試一次" }
                }
            }
        }
    }

    private func record() throws {
        guard let recognizer, recognizer.isAvailable else {
            message = "語音辨識目前無法使用，請檢查網路"
            return
        }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement)
        try session.setActive(true)
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        self.request = request
        let node = engine.inputNode
        node.installTap(onBus: 0, bufferSize: 1024, format: node.outputFormat(forBus: 0)) { buffer, _ in
            request.append(buffer)
        }
        engine.prepare()
        try engine.start()
        task = recognizer.recognitionTask(with: request) { result, _ in
            guard let result else { return }
            DispatchQueue.main.async { self.text = result.bestTranscription.formattedString }
        }
    }

    func stop() {
        active = false
        guard request != nil else { return }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.cancel()
        request = nil
        try? AVAudioSession.sharedInstance().setActive(false)
    }
}

struct VoiceView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var recorder = Recorder()
    @Query private var categories: [Category]
    @AppStorage("geminiKey") private var key = ""
    @AppStorage("geminiModel") private var model = Gemini.defaultModel
    @State private var work: Task<Void, Never>?
    @State private var busy = false
    @State private var error = ""
    let onDone: ([Draft]) -> Void

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "waveform").font(.system(size: 50)).foregroundStyle(.pink)
            Text(recorder.text.isEmpty ? recorder.message : recorder.text).font(.title3)
            if busy {
                ProgressView("AI 整理中…")
            } else {
                Text(key.isEmpty ? "尚未設定 AI 金鑰，使用關鍵字判斷" : "想到什麼就直接說")
                    .font(.caption).foregroundStyle(.secondary)
                if !error.isEmpty {
                    Text(error).foregroundStyle(.red)
                    Button("改用關鍵字判斷") { finish(Parser.parseAll(recorder.text)) }
                }
                Button(error.isEmpty ? "說完了" : "重試 AI", action: submit)
                    .buttonStyle(.borderedProminent)
                    .disabled(recorder.text.isEmpty)
            }
            Button("取消") { dismiss() }
        }
        .padding()
        .presentationDetents([.medium, .large])
        .onAppear { recorder.start() }
        .onDisappear { recorder.stop(); work?.cancel() }
    }

    private func submit() {
        recorder.stop()
        guard !key.isEmpty else { return finish(Parser.parseAll(recorder.text)) }
        busy = true
        error = ""
        work = Task { @MainActor in
            do {
                let drafts = try await Gemini.parse(recorder.text, key: key, model: model, categories: categories.map(\.name))
                if !Task.isCancelled { finish(drafts) }
            } catch let failure as Gemini.Failure {
                self.error = failure.message
            } catch {
                self.error = "無法取得 AI 結果，請檢查網路"
            }
            busy = false
        }
    }

    private func finish(_ drafts: [Draft]) {
        onDone(drafts)
        dismiss()
    }
}

struct ConfirmView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var categories: [Category]
    @State var drafts: [Draft]

    var body: some View {
        NavigationStack {
            List {
                ForEach($drafts) { $draft in
                    VStack(alignment: .leading) {
                        DatePicker("開始", selection: $draft.start)
                        if let end = draft.end {
                            Text("結束：" + end.formatted(.dateTime.month().day().hour().minute()))
                                .font(.caption)
                        }
                        TextField("事項", text: $draft.title).font(.headline)
                    }
                }
                .onDelete { drafts.remove(atOffsets: $0) }
            }
            .navigationTitle("確認行程（左滑刪除）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("全部儲存", action: save).disabled(drafts.isEmpty)
                }
            }
        }
    }

    private func save() {
        for draft in drafts {
            let item = TodoItem()
            context.insert(item)
            item.title = draft.title
            item.due = draft.start
            item.end = draft.end.map { max($0, draft.start) }
            item.remind = draft.remind
            item.priority = draft.priority
            item.category = categories.first { draft.source.contains($0.name) }
            Reminder.update(item)
        }
        dismiss()
    }
}
