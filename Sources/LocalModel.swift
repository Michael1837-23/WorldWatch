import Foundation

// 2.20: better headline translations from an AI model that already runs on this Mac (Ollama). Pure functions first, covered by
// test.command; then the client. The App only: the widget reads what the App has translated and never calls a model.

/// The model this was tried with, imported from Tencent's file or pulled by its own name (docs/evaluation/标题翻译评测.md; the 1.8B one was worse than Apple). The App never downloads one and never starts Ollama.
let localModelNames = ["hy-mt2-7b:q4_K_M", "hf.co/tencent/Hy-MT2-7B-GGUF:Q4_K_M"]

private func pattern(_ text: String) -> NSRegularExpression { try! NSRegularExpression(pattern: text) }
private func matches(_ regex: NSRegularExpression, _ text: String) -> Bool { regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil }

/// Usual Chinese names given to the model with the headline, when the headline has them (see `titleNames` in TitleCheck.swift).
private let modelTerms: [(source: NSRegularExpression, english: String, chinese: String)] = [
    (#"(?=.*\bRSF\b)(?=.*\b(?:Sudan|Sudanese|Darfur|Khartoum|El Fasher|paramilitary)\b)"#, "RSF", "快速支援部队"),
    (#"(?i)\bfront compan(?:y|ies)\b"#, "front companies", "空壳公司"), (#"\bState Street\b"#, "State Street", "道富"),
    (#"\bAnglo American (?!(?:relations?|alliance|ties)\b)"#, "Anglo American", "英美资源集团"), (#"\bJensen Huang\b"#, "Jensen Huang", "黄仁勋"),
    (#"\bN(?:vidia|VIDIA)\b"#, "Nvidia", "英伟达"), (#"\bElon Musk\b"#, "Elon Musk", "埃隆·马斯克"), (#"(?<!Elon )\bMusk\b"#, "Musk", "马斯克"),
    (#"\bSam Altman\b"#, "Sam Altman", "萨姆·奥尔特曼"), (#"(?<!Sam )\bAltman\b"#, "Altman", "奥尔特曼"), (#"\bStarlink\b"#, "Starlink", "星链"),
    (#"\bEisenkot\b"#, "Eisenkot", "艾森科特"), (#"\bHasina\b"#, "Hasina", "哈西娜"), (#"\bCathie Wood\b"#, "Cathie Wood", "凯茜·伍德"),
    (#"\bShin Bet\b"#, "Shin Bet", "辛贝特"), (#"\bZelenskyy?\b"#, "Zelensky", "泽连斯基"), (#"\bHegseth\b"#, "Hegseth", "赫格塞思"),
    (#"\bAraghchi\b"#, "Araghchi", "阿拉格齐"), (#"\bMilei\b"#, "Milei", "米莱"), (#"\bBroadcom\b"#, "Broadcom", "博通"), (#"\bNetflix\b"#, "Netflix", "奈飞"),
    (#"\bAl[ -]Nassr\b"#, "Al Nassr", "利雅得胜利"), (#"\bAl[ -]Hilal\b"#, "Al Hilal", "利雅得新月"), (#"\bAnthropic\b"#, "Anthropic", "Anthropic"),
    (#"^(?=.*\bClaude\b)(?=.*(?:\bAnthropic\b|\bAI\b|\bClaude (?:\d|Opus|Sonnet|Haiku|Code)))"#, "Claude", "Claude"),
    (#"\bStarship\b(?! Entertainment)"#, "Starship", "星舰"), (#"(?:\bAI|\bOpenAI)(?:['’]s)?(?: [a-z]+)? [Aa]gents?\b"#, "AI agents", "AI智能体"),
    (#"\bUKMTO\b"#, "UKMTO", "英国海上贸易行动办公室"),
].map { (pattern($0.0), $0.1, $0.2) }

/// The request in the form Tencent gives for Hy-MT2: no system prompt, terms first.
func modelPrompt(_ headline: String) -> String {
    let title = String(headline.split(whereSeparator: \.isNewline).joined(separator: " ").prefix(400))
    let terms = modelTerms.filter { matches($0.source, title) }.map { "\($0.english) 翻译成 \($0.chinese)" }
    return (terms.isEmpty ? "" : "参考下面的翻译：\n" + terms.joined(separator: "\n") + "\n\n") + "将以下英文新闻标题翻译为简体中文，注意只需要输出翻译后的结果，不要额外解释：\n\n" + title
}

private let modelTalk = pattern(#"^(?:翻译|译文|标题|以下是|这是|好的|当然|注[：:]|简体中文)[^，。]{0,12}[：:]|[（(](?:注|译注|译者注)[：: ]"#)
private let repeated = pattern(#"(.{2,}?)\1{2,}"#)

/// The model's answer when it may be shown, else nil. On top of the checks every translation gets: one line, no remarks, no loops, not padded out.
func checkedModelTitle(_ original: String, _ raw: String) -> String? {
    var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if !original.hasPrefix("\""), !original.hasPrefix("“"), !original.hasPrefix("'"), !original.hasPrefix("‘"), let first = text.first, let last = text.last, text.count > 2,
       (first == "“" && last == "”") || (first == "\"" && last == "\"") || (first == "《" && last == "》") {
        let inner = text.dropFirst().dropLast()
        if !inner.contains(where: { "“”\"《》".contains($0) }) { text = String(inner) }
    }
    if text.contains(where: \.isNewline) || text.contains("\u{FFFD}") || text.contains("<|") || text.contains("｜>") || matches(modelTalk, text) || matches(repeated, text) { return nil }
    let words = original.split(whereSeparator: { !($0.isLetter || $0.isNumber || "'’".contains($0)) }).count
    guard text.unicodeScalars.filter({ $0.properties.isIdeographic }).count <= words * 3 + 10 else { return nil }
    return checkedTitle(original, text)
}

/// Why the model is not working now; nil when it may.
enum ModelPause: String, Sendable {
    case off = "已关闭", stopped = "Ollama 没有运行，用苹果翻译", missing = "没找到支持的模型，用苹果翻译", memory = "内存紧张，暂停", busy = "Ollama 正在运行别的模型，稍后再翻", failed = "模型没有正常回应，稍后重试"
}

/// `pressure`: 1 normal, 2 warning, 4 critical. `free`: per cent of memory the system can still give out. Loading needs more room than going on.
func modelMemoryTight(pressure: Int, free: Int, loaded: Bool) -> Bool { pressure > 1 || free < (loaded ? 20 : 40) }

private let cutEnding = pattern(#"(?:…|\.\.\.)$|\b(?:a|an|the|of|and|or|with)$"#), sentenceEnd = pattern(#"[.!?。"'”’)\]]$"#)

/// The publisher's feed cut the headline short: the model makes up an ending then, so Apple's translation stays. One outlet cuts at exactly
/// 105 characters and long posts are cut past 240; about half of those are whole, and only lose the better wording.
func isCutHeadline(_ title: String) -> Bool {
    matches(cutEnding, title) || ((title.count == 105 || title.count >= 240) && !matches(sentenceEnd, title))
}

/// `translationQueue` for the model.
func modelQueue(_ groups: [[String]], done: Set<String>) -> [String] { translationQueue(groups, done: done).filter { !isCutHeadline($0) } }

/// The headlines of one round, most wanted first; empty when the model should stay out of memory. Only what people can see is asked for (2.20.2).
/// An opened event page (`urgent`) and a window just opened (`opened`) start at once. While the window is used, a round waits for five rows or ten
/// minutes; otherwise for half an hour. `saving`: Low Power Mode or a hot Mac, only the first rows.
func modelRound(urgent: [String], shown: [String], done: Set<String>, saving: Bool, inUse: Bool, opened: Bool, sinceLast: TimeInterval) -> [String] {
    let first = modelQueue([urgent], done: done), rows = modelQueue([saving ? Array(shown.prefix(40)) : shown], done: done.union(first))
    guard !first.isEmpty || (!rows.isEmpty && (opened || (inUse && rows.count >= 5) || sinceLast >= (inUse ? 600 : 1800))) else { return [] }
    return Array((first + rows).prefix(200))
}

/// The model to use among those Ollama has. One that Ollama would send to its cloud is never used.
func usableModel(_ tags: Data) -> String? {
    struct Tags: Decodable { struct Model: Decodable { var name: String; var remote_host: String?; var remote_model: String? }; var models: [Model] }
    guard let list = try? JSONDecoder().decode(Tags.self, from: tags) else { return nil }
    let local = Set(list.models.filter { ($0.remote_host ?? "").isEmpty && ($0.remote_model ?? "").isEmpty }.map { $0.name.lowercased() })
    return localModelNames.first { local.contains($0.lowercased()) }
}

/// Ollama on this Mac, and only there: the address is fixed, no proxy, no redirect, OLLAMA_HOST is not read.
final class LocalModelClient: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared = LocalModelClient()
    struct Unavailable: Error {}
    private struct Answer: Decodable { struct Message: Decodable { var content: String }; var message: Message; var done_reason: String? }
    private struct Running: Decodable { struct Model: Decodable { var name: String }; var models: [Model] }
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }()
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? { nil }

    private func send(_ path: String, _ body: [String: Any]? = nil, timeout: TimeInterval = 5) async throws -> Data {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:11434/api/" + path)!)
        request.timeoutInterval = timeout
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await session.data(for: request, delegate: self)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Unavailable() }
        return data
    }
    /// nil: Ollama does not answer. An empty name: it has none of the models.
    func model() async -> String? { (try? await send("tags")).map { usableModel($0) ?? "" } }
    /// Models in memory now, lower case.
    func running() async throws -> [String] { try JSONDecoder().decode(Running.self, from: try await send("ps")).models.map { $0.name.lowercased() } }
    /// One headline, one request. Kept in memory for a moment only, in case the App goes away before `unload`.
    func translate(_ title: String, with model: String) async throws -> String {
        let data = try await send("chat", ["model": model, "stream": false, "keep_alive": "45s", "messages": [["role": "user", "content": modelPrompt(title)]],
                                           "options": ["temperature": 0, "num_ctx": 1024, "num_predict": 200]], timeout: 60)
        let answer = try JSONDecoder().decode(Answer.self, from: data)
        return answer.done_reason == "length" ? "" : answer.message.content
    }
    /// In a task of its own: a cancelled round must still take the model out of memory.
    func unload(_ model: String) async { await Task.detached { _ = try? await self.send("generate", ["model": model, "keep_alive": 0]) }.value }
    /// Quitting or going to sleep: waits for Ollama, two seconds at most.
    func unloadNow(_ model: String) {
        let done = DispatchSemaphore(value: 0)
        Task.detached { await self.unload(model); done.signal() }
        _ = done.wait(timeout: .now() + 2)
    }

    static func memoryTight(loaded: Bool) -> Bool {
        func read(_ name: String) -> Int? { var value: Int32 = 0, size = MemoryLayout<Int32>.size; return sysctlbyname(name, &value, &size, nil, 0) == 0 ? Int(value) : nil }
        guard let pressure = read("kern.memorystatus_vm_pressure_level"), let free = read("kern.memorystatus_level") else { return true }
        return modelMemoryTight(pressure: pressure, free: free, loaded: loaded)
    }
}
