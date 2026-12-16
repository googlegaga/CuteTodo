import SwiftUI

enum Gemini {
    static let defaultModel = "gemini-3.5-flash-lite"

    private struct Response: Decodable {
        struct Candidate: Decodable { let content: Content }
        struct Content: Decodable { let parts: [Part] }
        struct Part: Decodable { let text: String? }
        let candidates: [Candidate]
    }
    private struct Item: Decodable {
        let title: String
        let start: String
        let end: String?
        let remind: Bool?
        let priority: Int?
        let category: String?
    }
    struct Failure: Error { let message: String }

    static func parse(_ speech: String, key: String, model: String, categories: [String]) async throws -> [Draft] {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH:mm"
        let weekday = DateFormatter()
        weekday.locale = Locale(identifier: "zh-TW")
        weekday.dateFormat = "EEEE"
        let now = Date()
        let rules = """
        你是行程整理助手。現在是 \(format.string(from: now)) \(weekday.string(from: now))。
        把使用者的口語內容整理成待辦清單，只回傳 JSON 陣列。每筆格式：
        {"title":"事項","start":"yyyy-MM-dd HH:mm","end":null,"remind":true,"priority":1,"category":null}
        一段話可能有多件事，請分開。理解口語時間，例如月底、下週、晚一點、吃完午飯後。
        沒說日期就沿用前一件事的日期；只有日期沒有時刻用 09:00；完全沒提時間用現在並將 remind 設為 false。
        有時間範圍才填 end。priority：0 低、1 中、2 高。
        category 只能從這些選：\(categories.joined(separator: "、"))；不適合就填 null。不要編造沒說的事。
        """
        let name = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(name):generateContent") else {
            throw Failure(message: "模型名稱有誤")
        }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(key.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "x-goog-api-key")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "systemInstruction": ["parts": [["text": rules]]],
            "contents": [["role": "user", "parts": [["text": speech]]]],
            "generationConfig": ["responseMimeType": "application/json"]
        ])
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw Failure(message: "AI 連線失敗（代碼 \(code)）") }
        let reply = try JSONDecoder().decode(Response.self, from: data)
        let json = reply.candidates.first?.content.parts.compactMap(\.text).joined() ?? ""
        let items = try JSONDecoder().decode([Item].self, from: Data(json.utf8))
        let drafts = items.compactMap { item -> Draft? in
            guard let start = format.date(from: item.start) else { return nil }
            return Draft(source: item.category ?? "", title: item.title, start: start,
                         end: item.end.flatMap { format.date(from: $0) },
                         remind: item.remind ?? true, priority: min(max(item.priority ?? 1, 0), 2))
        }
        if drafts.isEmpty { throw Failure(message: "AI 沒有找到行程") }
        return drafts
    }
}

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("geminiKey") private var key = ""
    @AppStorage("geminiModel") private var model = Gemini.defaultModel

    var body: some View {
        NavigationStack {
            Form {
                CalendarSettings()
                Section("Gemini API 金鑰") {
                    SecureField("在這裡貼上金鑰", text: $key)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Section("模型名稱（一般不用改）") {
                    TextField("模型", text: $model)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Text("使用 AI 時，你說的文字和分類名稱會傳給 Google。請勿說出敏感資料。")
                    .font(.caption)
            }
            .navigationTitle("設定")
            .toolbar { Button("完成") { dismiss() } }
        }
    }
}
