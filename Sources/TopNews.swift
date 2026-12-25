import Foundation

// 要闻 (2.17): the order that decides what the first few rows are, what changed since the user last looked, the user's
// own corrections, one row per run of 新浪 flashes, and whether the topic searches still work.
// Pure functions shared by the app, the widgets and Tests/TopNewsCheck.swift. Measurements: docs/acceptance/升级验收记录-2.17.md.

// MARK: - Sensitivity

/// How much of one topic the 关注 list and the widgets show. Topic pages always show everything.
enum TopicSensitivity: String, Codable, CaseIterable, Sendable {
    case auto, key, major
    var title: String { self == .auto ? "自动" : self == .key ? "要点" : "只看大事" }
    var detail: String {
        switch self {
        case .auto: return "都显示，由要闻排序决定先后"
        case .key: return "只显示 3 家以上报道的事和大事"
        case .major: return "只显示大事"
        }
    }
}

/// A row stays when it is a big event or any of its topics lets it through.
func sensitivityAllows(_ row: WorldEvent, _ sensitivity: [String: TopicSensitivity]) -> Bool {
    guard row.major != true, let ids = row.followTopics, !ids.isEmpty else { return true }
    return ids.contains { id in
        switch sensitivity[id] ?? .auto {
        case .auto: return true
        case .key: return (row.storyOutlets?.count ?? 1) >= 3
        case .major: return false
        }
    }
}

func topicSensitivities(_ topics: [FollowTopic]) -> [String: TopicSensitivity] {
    Dictionary(topics.map { ($0.id, $0.sensitivity) }, uniquingKeysWith: { first, _ in first })
}

// MARK: - Ranking

/// Every parameter of the 要闻 order. Chosen by replaying 40 hours of the index and two weeks of topic history
/// (2026-12-25); alternatives and numbers: docs/acceptance/升级验收记录-2.17.md.
enum TopNewsRule {
    static let halving: TimeInterval = 8 * 3600      // a row loses as much in eight hours as from halving its outlets
    static let outletCap = 32.0                      // yesterday's 200-outlet story must not sit on top all day
    static let primaryWeight = 0.5                   // per doubling of primary outlets, up to seven
    static let majorBonus = 1.0
    static let disasterOutlets = 16.0                // an M7 earthquake or red alert has no outlet count
    static let spreadWindow = 8                      // about one large widget
    static let spreadPenalty = 0.5                   // per earlier row of the same topic within the window
    static let freshEvery = 5                        // rows 5, 10, 15…: a development of the last three hours
    static let freshAge: TimeInterval = 3 * 3600
    static let freshOutlets = 3                      // or a primary outlet reporting an action (2.17.3)
    static let thinPenalty = 2.0                     // two outlets, none primary, no action in the headline (2.17.3)
    static let quietRow = 7                          // rows 7, 17, 27…: a topic that is rarely in the news
    static let quietEvery = 10
    static let quietPerDay = 6.0
    static let quietAge: TimeInterval = 12 * 3600
    static let arranged = 120                        // rows placed one by one; the rest follow by score
}

/// Events per day of the topics that average fewer than `quietPerDay` over the days their history covers. The usual
/// two or three outlets of 周杰伦 or 邓紫棋 can never outrank the busy topics, so they get a place of their own.
func quietTopics(_ topics: [FollowTopic], history: [TopicHistoryItem], now: Date = Date()) -> [String: Double] {
    var counts: [String: Int] = [:], first: [String: Date] = [:]
    for item in history {
        for id in item.topics { counts[id, default: 0] += 1; first[id] = min(first[id] ?? item.firstDate, item.firstDate) }
    }
    var quiet: [String: Double] = [:]
    for topic in topics {
        let days = max(1, now.timeIntervalSince(first[topic.id] ?? now) / 86400), rate = Double(counts[topic.id] ?? 0) / days
        if rate < TopNewsRule.quietPerDay { quiet[topic.id] = rate }
    }
    return quiet
}

private let actionTitles = StoryMemo<Bool>()

/// The headline on show reports an action or carries unconfirmed wording.
private func reportsAction(_ row: WorldEvent) -> Bool {
    actionTitles.value(row.title + "\n" + (row.translatedTitle ?? "")) { isEventHeadline(row) || isRumorHeadline(row) }
}

/// A row that only two outlets carry, neither of them primary, under a headline without an action: 15% of the two-outlet
/// rows were worth seeing, fewer than of the one-outlet rows. It moves down and is never hidden.
func isThinRow(_ row: WorldEvent) -> Bool {
    row.major != true && !row.disaster && row.storyOutlets?.count == 2 && (row.primaryOutlets ?? 0) == 0 && !reportsAction(row)
}

/// Whether a recent row may take a place kept for developments: without this, one of eight such rows was worth seeing.
func earnsFreshPlace(_ row: WorldEvent) -> Bool {
    (row.storyOutlets?.count ?? 1) >= TopNewsRule.freshOutlets || ((row.primaryOutlets ?? 0) >= 1 && reportsAction(row))
}

/// Importance in units of "twice as many outlets". Every score falls at the same rate, so time alone never makes two
/// rows change places.
func topNewsScore(_ row: WorldEvent, now: Date) -> Double {
    let outlets = row.disaster ? TopNewsRule.disasterOutlets : Double(max(1, row.storyOutlets?.count ?? 1))
    let age = max(0, now.timeIntervalSince(attentionDate(row)))
    return log2(min(outlets, TopNewsRule.outletCap)) + TopNewsRule.primaryWeight * log2(1 + Double(min(row.primaryOutlets ?? 0, 7)))
        + (row.major == true ? TopNewsRule.majorBonus : 0) - (isThinRow(row) ? TopNewsRule.thinPenalty : 0) - age / TopNewsRule.halving
}

/// 要闻: rows by importance, spread over topics (big events outside the list count as one topic), with rows kept for a
/// recent development and for a quiet topic. Nothing is dropped; the result has the same rows in another order.
func topNews(_ rows: [WorldEvent], quiet: [String: Double] = [:], now: Date = Date()) -> [WorldEvent] {
    var pool = rows.map { (row: $0, score: topNewsScore($0, now: now)) }
        .sorted { $0.score != $1.score ? $0.score > $1.score : $0.row.id < $1.row.id }
    func groups(_ row: WorldEvent) -> [String] { row.followTopics?.isEmpty == false ? row.followTopics! : [""] }
    func age(_ row: WorldEvent) -> TimeInterval { now.timeIntervalSince(attentionDate(row)) }
    var output: [WorldEvent] = [], above = Set<String>()
    while output.count < TopNewsRule.arranged, !pool.isEmpty {
        var recent: [String: Int] = [:]
        for row in output.suffix(TopNewsRule.spreadWindow) { for id in groups(row) { recent[id, default: 0] += 1 } }
        func best(_ eligible: (WorldEvent) -> Bool) -> Int? {
            var found: Int?, top = -Double.infinity
            for (i, item) in pool.enumerated() {
                if item.score <= top { break }   // sorted, and the penalty only lowers a score
                guard eligible(item.row) else { continue }
                let ids = groups(item.row)
                let repeats = Double(ids.reduce(0) { $0 + (recent[$1] ?? 0) }) / Double(ids.count)
                let score = item.score - TopNewsRule.spreadPenalty * repeats
                if score > top { top = score; found = i }
            }
            return found
        }
        /// The rate of the row's quietest topic that no row above belongs to.
        func quietRate(_ row: WorldEvent) -> Double? {
            age(row) <= TopNewsRule.quietAge ? (row.followTopics ?? []).filter { !above.contains($0) }.compactMap { quiet[$0] }.min() : nil
        }
        var pick: Int?
        if output.count % TopNewsRule.quietEvery == TopNewsRule.quietRow - 1 {
            if let least = pool.compactMap({ quietRate($0.row) }).min() { pick = best { quietRate($0) == least } }
        } else if output.count % TopNewsRule.freshEvery == TopNewsRule.freshEvery - 1 {
            pick = best { $0.major != true && age($0) <= TopNewsRule.freshAge && earnsFreshPlace($0) }
        }
        let row = pool.remove(at: pick ?? best { _ in true } ?? 0).row
        output.append(row); above.formUnion(row.followTopics ?? [])
    }
    return output + pool.map(\.row)
}

/// While the user is reading, rows already on screen keep their order and new rows are put in where the ranking has
/// them: after the nearest row ranked above them. `shown` are the keys (`storyKey`) in the order on screen.
func steadyOrder(_ ranked: [WorldEvent], shown: [String]) -> [WorldEvent] {
    let byKey = Dictionary(ranked.map { (storyKey($0), $0) }, uniquingKeysWith: { first, _ in first })
    var keys = shown.filter { byKey[$0] != nil }
    var placed = Set(keys), previous: String?
    for row in ranked {
        let key = storyKey(row)
        if placed.insert(key).inserted { keys.insert(key, at: previous.flatMap(keys.firstIndex(of:)).map { $0 + 1 } ?? 0) }
        previous = key
    }
    return keys.compactMap { byKey[$0] }
}

// MARK: - Runs of 新浪 flashes

let flashRunWindow: TimeInterval = 20 * 60

/// 新浪 sends one speech as a string of flashes. Flash-only rows sharing a topic within 20 minutes of the run's first
/// flash become one row: the newest flash is shown, and the key stays the first one's so the row keeps its identity.
func flashRuns(_ rows: [WorldEvent], topics: [FollowTopic]) -> [WorldEvent] {
    func time(_ row: WorldEvent) -> Date { row.storyFirstDate ?? row.date ?? .distantPast }
    func single(_ row: WorldEvent) -> Bool {
        row.sourceID == NewsSource.sina.id && (row.storyOutlets?.count ?? 1) == 1 && row.major != true && !row.disaster && row.followTopics?.isEmpty == false
    }
    let flashes = rows.filter(single).sorted { (time($0), $0.id) < (time($1), $1.id) }
    guard flashes.count > 1 else { return rows }
    var runs: [(rows: [WorldEvent], shared: Set<String>)] = []
    for row in flashes {
        let ids = Set(row.followTopics ?? [])
        if let i = runs.indices.last(where: { time(row).timeIntervalSince(time(runs[$0].rows[0])) <= flashRunWindow && !runs[$0].shared.isDisjoint(with: ids) }) {
            runs[i].rows.append(row); runs[i].shared.formIntersection(ids)
        } else { runs.append(([row], ids)) }
    }
    let order = topics.map(\.id)
    return rows.filter { !single($0) } + runs.map { run in
        guard run.rows.count > 1, var row = run.rows.last else { return run.rows[0] }
        let first = run.rows[0], union = Set(run.rows.flatMap { $0.followTopics ?? [] })
        row.storyID = storyKey(first)
        row.threadStoryIDs = run.rows.dropFirst().map(storyKey) + run.rows.flatMap { $0.threadStoryIDs ?? [] }
        row.followTopics = order.filter(union.contains)
        row.flashCount = run.rows.count
        return row
    }
}

// MARK: - Since you last looked

/// One look at the window. Going to the browser or the settings and coming back is the same look; after thirty minutes
/// away the next look begins, and what is new is measured from when the last one ended.
struct LookClock: Equatable, Sendable {
    static let gap: TimeInterval = 30 * 60
    static let glance: TimeInterval = 10
    var baseline: Date?     // nil until there has been an earlier look
    var left: Date?
    private(set) var entered: Date?     // nil while the window is not in use
    private var begins = false          // the visit going on began a look

    init(baseline: Date? = nil, left: Date? = nil) { self.baseline = baseline; self.left = left }

    /// Returns true when a new look begins.
    mutating func enter(_ now: Date) -> Bool {
        guard entered == nil else { return false }
        entered = now
        begins = left.map { now.timeIntervalSince($0) >= Self.gap } ?? true
        guard begins, let left else { return false }
        baseline = left
        return true
    }
    /// Two departures do not count: the focus lost after waking, when going to sleep already ended the visit, and the
    /// end of a glance, a visit of a few seconds that would have begun a look. Short visits within a look do count, or
    /// someone opening one article after another would seem to be away.
    mutating func leave(_ now: Date) {
        guard let start = entered else { return }
        entered = nil
        if !(begins && now.timeIntervalSince(start) < Self.glance) { left = now }
    }
    /// The user is reading, or stepped away for a moment.
    func isOpen(inUse: Bool, now: Date) -> Bool { inUse || left.map { now.timeIntervalSince($0) < Self.gap } ?? false }
}

enum RowChange: Equatable, Sendable {
    case new
    case grown(from: Int)
    case becameMajor(from: Int)
    var isGrowth: Bool { self != .new }
}

/// What happened to an event since `baseline`, from when each of its headlines was first fetched: new, at least twice
/// the outlets and three more, or a big event since. Stories joined into one row count together, before and now.
func rowChange(_ row: WorldEvent, members: [(outlet: String, observed: Date)], since baseline: Date) -> RowChange? {
    let promoted = row.major == true && (row.promotedAt ?? .distantPast) > baseline
    if row.disaster { return promoted ? .new : nil }
    guard !members.isEmpty else { return nil }
    let before = Set(members.filter { $0.observed <= baseline }.map(\.outlet)).count, now = Set(members.map(\.outlet)).count
    if before == 0 { return .new }
    if promoted { return .becameMajor(from: before) }
    return now >= before * 2 && now >= before + 3 ? .grown(from: before) : nil
}

// MARK: - Feedback on a row

enum FeedbackKind: String, Codable, Sendable {
    case notTopic, unwanted
    var title: String { self == .notTopic ? "不是这个对象的事" : "这类不想看" }
}

/// One correction, saved with what the row showed at the time, for tuning rules later. It hides this event only.
struct RowFeedback: Codable, Identifiable, Sendable {
    var id = UUID().uuidString
    var date: Date
    var kind: FeedbackKind
    var topicID: String?          // for notTopic: the topic the event does not belong to
    var topicName: String?
    var title: String
    var original: String
    var source: String
    var url: URL
    var rowTopics: [String]
    var outlets: Int
    var primaryOutlets: Int
    var major: Bool
    var firstDate: Date?
    /// Headlines of the event, to find it again when clustering gives it another id.
    var eventIDs: [String]

    init(_ row: WorldEvent, kind: FeedbackKind, topic: FollowTopic? = nil, members: [String], date: Date = Date()) {
        self.date = date; self.kind = kind
        topicID = topic?.id; topicName = topic?.name
        title = row.displayTitle; original = row.title; source = row.sourceName; url = row.url
        rowTopics = row.followTopics ?? []
        outlets = row.storyOutlets?.count ?? row.historyOutlets ?? 1
        primaryOutlets = row.primaryOutlets ?? 0
        major = row.major == true
        firstDate = row.storyFirstDate ?? row.date
        // Forty are enough to recognise the event; a flash run needs all of its flashes.
        let own = [row.id, storyKey(row)] + (row.threadStoryIDs ?? [])
        eventIDs = Array(Set(own + members.sorted().prefix(40))).sorted()
    }
}

/// Applies corrections: 「不是这个对象的事」 takes the topic off the event, and the row goes when nothing else keeps it;
/// 「这类不想看」 takes the event out. `members` gives the headline ids of a row's event, `indexed` whether a headline is
/// still in the index. An event is recognised by more than half of the headlines that can still match, so one stray
/// headline that moves into another story does not take that story along.
func applyFeedback(_ rows: [WorldEvent], _ feedback: [RowFeedback], members: (WorldEvent) -> [String] = { _ in [] },
                   indexed: (String) -> Bool = { _ in true }) -> [WorldEvent] {
    guard !feedback.isEmpty else { return rows }
    var byID: [String: [Int]] = [:]
    var living: [Int] = []
    for (i, item) in feedback.enumerated() {
        for id in item.eventIDs { byID[id, default: []].append(i) }
        living.append(item.eventIDs.filter(indexed).count)
    }
    return rows.compactMap { row in
        let ids = Set(members(row) + [row.id])
        var hits: [Int: Int] = [:]
        for id in ids { for i in byID[id] ?? [] { hits[i, default: 0] += 1 } }
        guard !hits.isEmpty else { return row }
        let matched = hits.filter { i, count in
            // A run that gained a flash is no longer what the user judged.
            row.flashCount != nil ? count == ids.count : count * 2 > min(ids.count, max(1, living[i]))
        }.keys.map { feedback[$0] }
        guard !matched.isEmpty else { return row }
        if matched.contains(where: { $0.kind == .unwanted }) { return nil }
        let removed = Set(matched.compactMap(\.topicID))
        guard let topics = row.followTopics, !removed.isDisjoint(with: topics) else { return row }
        let kept = topics.filter { !removed.contains($0) }
        guard !kept.isEmpty || row.major == true else { return nil }
        var row = row
        row.followTopics = kept.isEmpty ? nil : kept
        return row
    }
}

// MARK: - Are the topic searches working

struct ExtraFeedStatus: Equatable, Sendable {
    var fetched: Date?      // last success
    var error: String?
    var count: Int
}

/// How often each topic search runs: more topics, longer rounds.
func topicPollInterval(_ topics: Int) -> TimeInterval { topics > 20 ? 1800 : topics > 10 ? 1200 : 720 }

struct ExtraFeedWarning: Equatable, Sendable {
    var text: String      // for the status line
    var reason: String    // on hover
}

/// Whether the topic searches, which bring in three quarters of the index, have stopped working. One topic without
/// results is normal. Nothing is said until every search has been tried once. `watchingSince` is when the app started,
/// the Mac woke or the switch was turned on.
func extraFeedWarning(_ status: [String: ExtraFeedStatus], searches: [String], interval: TimeInterval, sina: Bool, watchingSince: Date, now: Date = Date()) -> ExtraFeedWarning? {
    let known = searches.compactMap { status[$0] }
    if !searches.isEmpty && known.count == searches.count {
        let failing = known.filter { $0.error != nil }
        if failing.count * 2 > known.count {
            return ExtraFeedWarning(text: "补全搜索 \(failing.count)/\(known.count) 失败", reason: "多数关注对象的搜索最近一次没有成功（\(failing[0].error ?? "")），关注列表可能漏报")
        }
        let latest = max(known.compactMap(\.fetched).max() ?? .distantPast, watchingSince), silent = now.timeIntervalSince(latest)
        if silent > interval * 2 {
            return ExtraFeedWarning(text: "补全搜索 \(Int(silent / 60)) 分钟没有成功", reason: "超过两个轮询周期没有一次成功的搜索，关注列表可能漏报")
        }
        let empty = known.filter { $0.error == nil && $0.count == 0 }.count
        if known.count >= 4 && empty * 10 >= known.count * 9 {
            return ExtraFeedWarning(text: "补全搜索几乎没有结果", reason: "\(empty)/\(known.count) 个搜索连接成功但返回 0 条，可能是 Google 新闻改了格式或转到了同意页，关注列表可能漏报")
        }
    }
    if sina, let flash = status[NewsSource.sina.id], let error = flash.error, now.timeIntervalSince(max(flash.fetched ?? .distantPast, watchingSince)) > 3600 {
        return ExtraFeedWarning(text: "新浪快讯中断", reason: "新浪 7×24 超过 1 小时没有成功（\(error)）")
    }
    return nil
}
