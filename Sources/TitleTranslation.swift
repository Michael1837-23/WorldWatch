import Foundation
import Translation

enum HeadlineTranslationError: LocalizedError {
    case invalidResponse
    var errorDescription: String? { "在线翻译暂不可用，请稍后重试" }
}

struct OnlineHeadlineResult: Sendable {
    let original: String
    let translated: String?
}

func translatePublicHeadline(_ title: String) async throws -> String {
    var components = URLComponents(string: "https://translate.googleapis.com/translate_a/single")!
    components.queryItems = ["client": "gtx", "sl": "en", "tl": "zh-CN", "dt": "t", "q": title].map { URLQueryItem(name: $0.key, value: $0.value) }
    var request = URLRequest(url: components.url!)
    request.timeoutInterval = 10
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 10
    configuration.timeoutIntervalForResource = 12
    let session = URLSession(configuration: configuration)
    defer { session.finishTasksAndInvalidate() }
    let (data, response) = try await session.data(for: request)
    guard let http = response as? HTTPURLResponse, http.statusCode == 200,
          let object = try JSONSerialization.jsonObject(with: data) as? [Any],
          let segments = object.first as? [[Any]] else { throw HeadlineTranslationError.invalidResponse }
    let text = segments.compactMap { $0.first as? String }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { throw HeadlineTranslationError.invalidResponse }
    return text
}

/// One saved translation. `text` is nil when every wording failed its check: the headline is then shown as published
/// and not tried again until the rules change (`TitleTranslator.engine`). `match` is the unedited translation of the
/// unedited headline, kept for grouping, and only for headlines that need one.
struct SavedTranslation: Codable, Sendable {
    var text: String?
    var match: String? = nil
    var engine: String
    /// From the AI model on this Mac (2.20), shown before `text`. `model` with no `modelText`: its answer failed the check.
    var modelText: String? = nil
    var model: String? = nil
}

actor TitleTranslator {
    static let shared = TitleTranslator()
    /// Name of the translator and of the wording rules around it; change it to have every headline translated again.
    static let engine = "apple-local-2.19.4", onlineEngine = "online-2.19"
    private var saved: [String: SavedTranslation] = [:]
    /// Translations from before 2.19: shown until the new ones arrive, and still used for grouping. The file is read, never written.
    private var earlier: [String: String] = [:]
    /// The model whose translations are shown; nil when the switch is off, and always in the widget.
    private var model: String?
    private var dirty = false, savedAt = Date.distantPast
    private let file: URL
    private let source = Locale.Language(identifier: "en")
    private let target = Locale.Language(identifier: "zh-Hans")
    init() {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("WorldWatch")
        file = folder.appendingPathComponent("title-translations.json")
        if let data = try? Data(contentsOf: file), let cached = try? JSONDecoder().decode([String: SavedTranslation].self, from: data) { saved = cached }
        if let data = try? Data(contentsOf: folder.appendingPathComponent("translations.json")), let cached = try? JSONDecoder().decode([String: String].self, from: data) {
            earlier = cached
        }
    }
    func available() async -> Bool {
        await LanguageAvailability().status(from: source, to: target) == .installed
    }
    /// What to show; the headline itself when its translation failed the check; nil when it was never translated.
    private func shown(_ title: String) -> String? {
        if let known = saved[title] { return (known.model != nil && known.model == model ? known.modelText : nil) ?? known.text ?? title }
        return earlier[title].map { checkedTitle(title, $0) ?? title }
    }
    func translations() -> TitleTranslations {
        var known = TitleTranslations(shown: [:], matching: earlier.merging(saved.compactMapValues(\.match)) { $1 })
        for title in Set(saved.keys).union(earlier.keys) { known.shown[title] = shown(title) }
        return known
    }
    /// Headlines that need no more work: translated by the present engine, or known to fail.
    func finished() -> Set<String> { Set(saved.filter { $0.value.engine == Self.engine }.keys) }
    /// Headlines whose translation for grouping is known.
    func matched() -> Set<String> { Set(earlier.keys).union(saved.filter { $0.value.match != nil }.keys) }
    /// Fills in what is known; never clears, because the widget also gets translations with the app's list.
    func applyCache(to events: [WorldEvent]) -> [WorldEvent] {
        events.map { event in
            guard isEnglishTitle(event.title) else { return event }
            var result = event
            if result.shownTitle == nil { result.shownTitle = shown(event.title) }
            if result.translatedTitle == nil, takesMatchingTitle(event) { result.translatedTitle = saved[event.title]?.match ?? earlier[event.title] }
            return result
        }
    }
    /// Translates and checks headlines with the Mac's own translator. A headline that fails is tried once more in plainer words.
    /// `matching`: headlines that also need the plain translation for grouping.
    func translateLocally(_ titles: [String], matching: Set<String>) async throws {
        func session() -> TranslationSession { TranslationSession(installedSource: source, target: target) }
        var current = session(), refused = Set<String>()
        var plain: [String: String] = [:]      // the engine's own words for the headline as published
        func run(_ wording: (String) -> String, _ list: [String]) async throws -> [String: String] {
            guard !list.isEmpty else { return [:] }
            let answer = try await inParts(list, working: {
                current = session()
                return (try? await current.translate("Hello world")) != nil
            }) { part in
                let requests = part.enumerated().map { TranslationSession.Request(sourceText: wording($1), clientIdentifier: String($0)) }
                return try await current.translations(from: requests).compactMap { response -> (String, String, String)? in
                    guard let index = response.clientIdentifier.flatMap(Int.init), part.indices.contains(index) else { return nil }
                    return (part[index], response.sourceText, response.targetText)
                }
            }
            if !answer.bad.isEmpty { refused.formUnion(answer.bad); NSLog("翻译接口拒绝 %d 条标题，已跳过", answer.bad.count) }
            var found: [String: String] = [:]
            for (title, asked, translated) in answer.results {
                if asked == title { plain[title] = translated.trimmingCharacters(in: .whitespacesAndNewlines) }
                if let good = checkedTitle(title, translated) { found[title] = good }
            }
            return found
        }
        var found = try await run(titleForTranslation, titles)
        found.merge(try await run(plainerTitle, titles.filter { found[$0] == nil })) { first, _ in first }
        _ = try await run({ $0 }, titles.filter { matching.contains($0) && plain[$0] == nil })
        for title in titles {
            saved[title] = SavedTranslation(text: found[title], match: matching.contains(title) ? plain[title] ?? (refused.contains(title) ? title : nil) : saved[title]?.match, engine: Self.engine,
                                            modelText: saved[title]?.modelText, model: saved[title]?.model)
        }
        dirty = true
        save()
    }
    func useModel(_ name: String?) { model = name }
    /// Headlines the model need not see (again): answered, or without an Apple translation yet, which always comes first.
    func finishedByModel(_ titles: [String]) -> Set<String> { Set(titles.filter { saved[$0] == nil || (model != nil && saved[$0]?.model == model) }) }
    /// The model's checked answers; nil where the answer must not be shown.
    func keepModel(_ answers: [String: String?], from name: String) {
        for (title, text) in answers where saved[title] != nil { saved[title]?.modelText = text; saved[title]?.model = name; dirty = true }
        save()
    }
    /// Without the Apple language pack: a few headlines through the online service, four at a time. Public headlines only.
    func translateOnline(_ titles: [String]) async throws {
        var failed = false
        for start in stride(from: 0, to: titles.count, by: 4) where !failed {
            await withTaskGroup(of: OnlineHeadlineResult.self) { group in
                for title in titles[start..<min(start + 4, titles.count)] {
                    group.addTask { OnlineHeadlineResult(original: title, translated: try? await translatePublicHeadline(title)) }
                }
                for await result in group {
                    if let text = result.translated { saved[result.original] = SavedTranslation(text: checkedTitle(result.original, text), match: text, engine: Self.onlineEngine); dirty = true }
                    else { failed = true }
                }
            }
        }
        save()
        if failed { throw HeadlineTranslationError.invalidResponse }
    }
    /// For the widget: the few headlines of its page.
    func translate(_ events: [WorldEvent]) async throws -> [WorldEvent] {
        let pending = translationQueue([applyCache(to: events).filter { $0.shownTitle == nil }.map(\.title)], done: Set(saved.keys))
        if !pending.isEmpty {
            if await available() { try await translateLocally(pending, matching: Set(pending)) } else { try await translateOnline(Array(pending.prefix(24))) }
            save(now: true)
        }
        return applyCache(to: events)
    }
    /// Drops translations for headlines nothing shows any more, so the file stays bounded.
    func prune(keeping titles: Set<String>, threshold: Int = retainedNewsLimit) {
        if saved.count > threshold {
            let kept = saved.filter { titles.contains($0.key) }
            if kept.count != saved.count { saved = kept; dirty = true }
        }
        earlier = earlier.filter { titles.contains($0.key) }
        save()
    }
    /// Writes at most every 30 seconds while a long queue runs; `now` at its end.
    func save(now: Bool = false) {
        guard dirty, now || Date().timeIntervalSince(savedAt) >= 30 else { return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(saved).write(to: file, options: .atomic)
            dirty = false; savedAt = Date()
        } catch { NSLog("译文缓存保存失败：%@", error.localizedDescription) }
    }
}
