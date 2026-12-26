import Foundation

// 规则评测工具：用 App 的生产规则（Sources/）跑一份存下来的事件索引，导出每条标题和每一行的判定，供 score.py 和标注对比。
// 不是 App 的一部分。用法见 rule-eval.command，结果见 docs/evaluation/规则评测.md。

struct Snapshot: Codable {
    var now: Date
    var entries: [StoryEntry]
    var history: [TopicHistoryItem]
    var since: [String: Date]
}

func decode<T: Decodable>(_ type: T.Type, _ path: String) throws -> T {
    try JSONDecoder().decode(type, from: Data(contentsOf: URL(fileURLWithPath: path)))
}

/// Google 新闻的链接和 id 又长又没有信息量：换成短编号。编号按原 id 排序后分配，聚类依赖的先后次序不变；同一链接仍是同一链接。
func trim(index: String, history: String, since: String, out: String) throws {
    let raw = try decode([String: StoryEntry].self, index)
    let ids = raw.keys.sorted()
    let width = 5
    func short(_ n: Int) -> String { String(repeating: "0", count: max(0, width - String(n).count)) + String(n) }
    var newID: [String: String] = [:], urlOf: [String: String] = [:]
    for (n, id) in ids.enumerated() { newID[id] = "e" + short(n) }
    var entries: [StoryEntry] = []
    for id in ids {
        let entry = raw[id]!, e = entry.event
        var url = e.url
        if url.host == "news.google.com" {
            let key = canonicalNewsURL(url)
            if urlOf[key] == nil { urlOf[key] = "https://news.google.com/a/" + newID[id]! }
            url = URL(string: urlOf[key]!)!
        }
        var copy = WorldEvent(id: newID[id]!, sourceID: e.sourceID, title: e.title, url: url, date: e.date, timeKind: e.timeKind, disaster: e.disaster, severity: e.severity)
        copy.translatedTitle = e.translatedTitle; copy.publisher = e.publisher; copy.magnitude = e.magnitude; copy.eventType = e.eventType
        entries.append(StoryEntry(event: copy, observedAt: entry.observedAt, english: entry.english))
    }
    // 要闻排序只用到历史里每个对象的条数和最早日期。
    let items = try decode([TopicHistoryItem].self, history).map { item -> TopicHistoryItem in
        let blank = WorldEvent(id: newID[item.event.id] ?? "h", sourceID: item.event.sourceID, title: "", url: URL(string: "https://news.google.com/a/h")!, date: nil, timeKind: "", disaster: false, severity: nil)
        return TopicHistoryItem(event: blank, topics: item.topics, firstDate: item.firstDate, outlets: item.outlets)
    }
    let stamps = try decode([String: Date].self, since).reduce(into: [String: Date]()) { $0[newID[$1.key] ?? $1.key] = $1.value }
    let now = raw.values.map(\.observedAt).max()!
    try JSONEncoder().encode(Snapshot(now: now, entries: entries, history: items, since: stamps)).write(to: URL(fileURLWithPath: out))
    print("\(entries.count) 条，快照时间 \(now)")
}

/// 不缩短编号的快照，只用来核对 `trim` 没有改变结果。
func raw(index: String, history: String, since: String, out: String) throws {
    let index = try decode([String: StoryEntry].self, index)
    let snapshot = Snapshot(now: index.values.map(\.observedAt).max()!, entries: index.keys.sorted().map { index[$0]! },
                            history: try decode([TopicHistoryItem].self, history), since: try decode([String: Date].self, since))
    try JSONEncoder().encode(snapshot).write(to: URL(fileURLWithPath: out))
}

func dump(snapshot: String, out: String) throws {
    let s = try decode(Snapshot.self, snapshot)
    let topics = FollowTopic.presets, matcher = TopicMatcher(topics)
    let kept = s.entries.filter { outletTier($0.event) != .low }   // App 在解析时就丢掉了
    let result = buildStories(kept, now: s.now)
    let analysis = followAnalysis(result, topics: topics, now: s.now)
    let promoted = promotedRows(analysis.rows, since: s.since, now: s.now).rows
    let top = topNews(promoted, quiet: quietTopics(topics, history: s.history, now: s.now), now: s.now)
    var rowOf: [String: Int] = [:]
    var rows: [[String: Any]] = []
    for (rank, row) in top.enumerated() {
        let stories = ([row.storyID].compactMap { $0 } + (row.threadStoryIDs ?? [])).compactMap { result.story(for: $0) }
        let members = Set(stories.flatMap(\.memberIDs) + [row.id])
        for id in members { rowOf[id] = rank }
        rows.append(["rank": rank, "id": row.id, "title": row.displayTitle, "topics": row.followTopics ?? [], "major": row.major == true,
                     "outlets": row.storyOutlets?.count ?? 1, "primary": row.primaryOutlets ?? 0, "note": row.factNote ?? "",
                     "age": s.now.timeIntervalSince(attentionDate(row)) / 3600, "score": topNewsScore(row, now: s.now), "members": members.sorted()])
    }
    let headlines: [[String: Any]] = s.entries.filter { !$0.event.disaster }.map { entry in
        let e = entry.event, f = HeadlineFacts(e, matcher: matcher)
        let story = result.story(for: e.id)
        return ["id": e.id, "title": e.title, "zh": e.translatedTitle ?? "", "publisher": e.sourceName, "source": e.sourceID, "date": e.date?.timeIntervalSince1970 ?? 0,
                "observed": entry.observedAt.timeIntervalSince1970, "topics": f.topicIDs, "football": f.football, "factual": f.factual, "action": f.action, "tick": f.tick, "rumor": f.rumor,
                "nonEvent": isNonEventHeadline(e), "soft": isSoftNews(e), "human": f.humanInterest, "tier": f.tier.rawValue,
                "story": story?.id ?? "", "outlets": story?.outlets.count ?? 1, "row": rowOf[e.id] ?? -1]
    }
    try JSONSerialization.data(withJSONObject: ["now": s.now.timeIntervalSince1970, "topics": topics.map(\.id), "majorOnly": topics.filter(\.majorOnly).map(\.id), "rows": rows, "headlines": headlines], options: [.sortedKeys]).write(to: URL(fileURLWithPath: out))
    print("标题 \(headlines.count)，事件 \(result.stories.count)，关注行 \(rows.count)（大事 \(top.filter { $0.major == true }.count)）")
}

@main struct RuleEval {
    static func main() throws {
        let a = Array(CommandLine.arguments.dropFirst())
        switch a.first {
        case "trim" where a.count == 5: try trim(index: a[1], history: a[2], since: a[3], out: a[4])
        case "raw" where a.count == 5: try raw(index: a[1], history: a[2], since: a[3], out: a[4])
        case "dump" where a.count == 3: try dump(snapshot: a[1], out: a[2])
        default: print("rule-eval trim <story-index.json> <topic-history.json> <major-since.json> <out> | dump <snapshot.json> <out.json>")
        }
    }
}
