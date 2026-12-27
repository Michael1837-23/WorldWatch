import Cocoa
import Combine
import OSLog
import SwiftUI
import Translation
import WidgetKit

let storyLog = Logger(subsystem: "local.michael.worldwatch", category: "stories")

struct CachedFeed: Codable {
    var events: [WorldEvent]
    var fetched: Date
}

@MainActor final class EventStore: ObservableObject {
    @Published var feeds: [String: CachedFeed] = [:]
    @Published var errors: [String: String] = [:]
    @Published var refreshing = false
    @Published var filter = "最新" { didSet { if filter != oldValue, appInUse { openedForModel() } } }
    @Published var widgetDisplayMode = NewsDisplayMode.selected
    @Published var newsFilter = NewsFilter.selected
    @Published var rotationDate = Date()
    @Published var showSources = false
    @Published var cameraCities = CameraCity.selected.map(\.id)
    @Published var cameraInterval = CameraCity.interval
    @Published var cameraManifests: [String: CameraManifest] = [:]
    @Published var cameraRefreshing = false
    @Published var cameraSources: [String: [CameraSource]] = [:]
    @Published var cameraHealth: [String: CameraHealth] = [:]
    @Published var disabledCameras = CameraOptions.disabled
    @Published var skylineCameras = CameraOptions.skyline
    @Published var lastCheck: Date?
    @Published var translationConfiguration: TranslationSession.Configuration?
    @Published var translationStatus = "正在检查中英翻译语言…"
    @Published var translating = false
    @Published var translationsLeft = 0
    private var urgentTitles: [String] = []      // reports of an event page that was just opened
    // 本机 AI 模型 (2.20): replaces Apple's translation where a model on this Mac gives a better one.
    @Published var modelEnabled = UserDefaults.standard.object(forKey: "localModelTranslation") as? Bool ?? true
    @Published var modelStatus = "正在检查…"
    private var modelTask: Task<Void, Never>?
    private var modelUrgent: [String] = [], modelTroubled = Set<String>()     // headlines that made a request fail are left alone until the next launch
    private var modelOpened = false, modelLoaded: String?                    // the window was just opened; the model this App has put in memory
    private var openedMembers: [String] = []                                 // the event page opened last
    private var modelRan = Date.distantPast, modelWaitsUntil = Date.distantPast
    private var translationAgain = false         // headlines arrived while the queue was running
    private var regroupTask: Task<Void, Never>?
    @Published var disabled: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "disabledSources") ?? [])
    @Published var interval: Double = UserDefaults.standard.double(forKey: "refreshInterval") == 0 ? 60 : UserDefaults.standard.double(forKey: "refreshInterval")
    @Published var stories: StoryResult?
    // 关注追踪 (2.10): followed topics, the followed view and the extra sources that fill it in.
    @Published var topics = FollowTopic.selected
    @Published var majorLevel = MajorLevel.selected
    @Published var follow = FollowAnalysis()
    @Published var extraStatus: [String: ExtraFeedStatus] = [:]
    @Published var topicFeedsEnabled = UserDefaults.standard.object(forKey: "topicFeeds") as? Bool ?? true
    @Published var sinaEnabled = UserDefaults.standard.object(forKey: "sinaFlashes") as? Bool ?? true
    private var topicMatcher = TopicMatcher(FollowTopic.selected)
    private var followedIDs = Set<String>()
    private var extraAttempt: [String: Date] = [:]
    // 大事排序 (2.11): when each big event first passed the gate. Notifications were removed in 2.14.
    private var majorSince: [String: Date] = [:]
    private let majorSinceURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("WorldWatch/major-since.json")
    // 对象页 (2.12): followed stories kept for two weeks after they leave the 72-hour index.
    @Published var topicHistory: [TopicHistoryItem] = []
    private var historySaved = Date.distantPast
    private let topicHistoryURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("WorldWatch/topic-history.json")
    func topicRows(_ id: String) -> [WorldEvent] {
        let rows = topicTimeline(id, live: follow.rows, history: visibleHistory(topicHistory.filter { $0.topics.contains(id) }, matcher: topicMatcher))
        guard !feedback.isEmpty else { return rows }
        // Live rows already have the corrections; saved history is matched by its headline.
        return rows.compactMap { $0.historyOutlets == nil ? $0 : applyFeedback([$0], feedback).first }.filter { $0.followTopics?.contains(id) == true }
    }
    // 要闻 (2.17): the ranked order, what changed since the last look, and the user's corrections.
    /// 关注 rows the topics' sensitivity lets through, newest first (最新) and by importance (要闻).
    @Published var latestRows: [WorldEvent] = []
    @Published var topRows: [WorldEvent] = []                         // for the widgets: one list
    /// 要闻 in the window: what changed since the last look, then the rest. Before a first look all rows are in `earlier`.
    @Published private(set) var changedRows: [WorldEvent] = []
    @Published private(set) var earlierRows: [WorldEvent] = []
    @Published var showLatest = UserDefaults.standard.bool(forKey: "followLatest") { didSet { UserDefaults.standard.set(showLatest, forKey: "followLatest") } }
    @Published private(set) var changes: [String: RowChange] = [:]     // row id → what happened since the last look
    @Published private(set) var feedback: [RowFeedback] = []
    @Published var undoable: RowFeedback?
    private var undoTask: Task<Void, Never>?
    private var analysis = FollowAnalysis()                            // before corrections, so undoing needs no recompute
    /// 2.9–2.16 kept the time the window was last left under lastViewedNews: it is both the last departure and the baseline.
    private var look = LookClock(baseline: (UserDefaults.standard.object(forKey: "lookBaseline") ?? UserDefaults.standard.object(forKey: "lastViewedNews")) as? Date,
                                 left: UserDefaults.standard.object(forKey: "lastViewedNews") as? Date)
    private var reorder = true                                        // sort the window's list anew, not around what is on screen
    private var watchingSince = Date()
    private let supportURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("WorldWatch")
    private var feedbackURL: URL { supportURL.appendingPathComponent("feedback.json") }
    private func loadFeedback() {
        guard let data = try? Data(contentsOf: feedbackURL) else { return }
        if let saved = try? JSONDecoder().decode([RowFeedback].self, from: data) { feedback = saved; return }
        // Never overwrite corrections that cannot be read: keep the file under another name.
        try? FileManager.default.moveItem(at: feedbackURL, to: supportURL.appendingPathComponent("feedback-unreadable-\(Int(Date().timeIntervalSince1970)).json"))
        storyLog.error("行内反馈无法读取，已另存")
    }
    private func feedbackChanged() {
        do {
            try FileManager.default.createDirectory(at: supportURL, withIntermediateDirectories: true)
            try JSONEncoder().encode(feedback).write(to: feedbackURL, options: .atomic)
        } catch { storyLog.error("行内反馈保存失败：\(error.localizedDescription, privacy: .public)") }
        followUpdated()
        publishWidgetSnapshot(forceReload: true)
    }
    func addFeedback(_ row: WorldEvent, kind: FeedbackKind, topic: FollowTopic? = nil) {
        let item = RowFeedback(row, kind: kind, topic: topic, members: storyMembers(row).map(\.id))
        feedback.append(item)
        undoable = item
        undoTask?.cancel()
        undoTask = Task {
            do { try await Task.sleep(nanoseconds: 15 * 1_000_000_000) } catch { return }
            undoable = nil
        }
        feedbackChanged()
    }
    func undoFeedback(_ id: String) {
        feedback.removeAll { $0.id == id }
        if undoable?.id == id { undoable = nil }
        feedbackChanged()
    }
    /// Orders the 关注 rows and works out what changed; called when the rows, the corrections or the look change.
    private func arrangeRows() {
        let sensitivity = topicSensitivities(topics), now = Date()
        var changed: [String: RowChange] = [:]
        if let baseline = look.baseline {
            for row in follow.rows {
                let members = storyMembers(row).compactMap { event in storyIndex[event.id].map { (outlet: storyOutlet(event) ?? event.sourceID, observed: $0.observedAt) } }
                changed[row.id] = rowChange(row, members: members, since: baseline)
            }
        }
        changes = changed
        latestRows = follow.rows.filter { sensitivityAllows($0, sensitivity) }
        topRows = topNews(latestRows, quiet: quietTopics(topics, history: visibleHistory(topicHistory, matcher: topicMatcher), now: now), now: now)
        // While the user reads, a row stays in its section and in its place; new rows are put in between.
        let steady = !reorder && look.isOpen(inUse: appInUse, now: now)
        reorder = false
        let shownChanged = steady ? changedRows.map(storyKey) : [], shownEarlier = steady ? earlierRows.map(storyKey) : []
        let inChanged = Set(shownChanged), inEarlier = Set(shownEarlier)
        let split = Dictionary(grouping: topRows) { row in
            let key = storyKey(row)
            return inChanged.contains(key) || (!inEarlier.contains(key) && changes[row.id] != nil)
        }
        changedRows = steadyOrder(split[true] ?? [], shown: shownChanged)
        earlierRows = steadyOrder(split[false] ?? [], shown: shownEarlier)
    }
    /// The window became the one in use. A new look is measured from the end of the last one and sorted anew.
    func enterLook() {
        guard look.enter(Date()) else { return }
        let from = look.baseline?.formatted(.iso8601) ?? "无"
        storyLog.notice("新的一次查看：从 \(from, privacy: .public) 算起")
        UserDefaults.standard.set(look.baseline, forKey: "lookBaseline")
        reorder = true
        arrangeRows()
    }
    /// The window stopped being the one in use: only the time is noted, so opening an article clears no marks.
    func leaveLook() {
        guard let start = look.entered else { return }
        let now = Date(), before = look.left
        look.leave(now)
        let note = look.left == before ? "，太短，不算看过" : "", left = look.left?.formatted(.iso8601) ?? "无"
        storyLog.notice("离开窗口：停留 \(now.timeIntervalSince(start), format: .fixed(precision: 1), privacy: .public) 秒\(note, privacy: .public)；离开时间 \(left, privacy: .public)")
        UserDefaults.standard.set(look.left, forKey: "lastViewedNews")
        if look.baseline != nil { UserDefaults.standard.set(look.baseline, forKey: "lookBaseline") }
    }
    var hasBaseline: Bool { look.baseline != nil }
    /// 立即检查更新: fetch, then sort the list anew.
    func checkNow() { reorder = true; Task { await refresh(reloadWidget: true); reorder = true } }
    var extraWarning: ExtraFeedWarning? { extraFeedWarning(extraStatus, searches: topicSources.map(\.id), interval: topicPollInterval(topics.count), sina: sinaEnabled, watchingSince: watchingSince) }
    /// After sleep the last success is hours old without anything being wrong.
    func woke() { watchingSince = Date(); Task { await refresh(reloadWidget: true) } }
    var enabledSources: [NewsSource] { NewsSource.all.filter { !disabled.contains($0.id) } }
    /// Retained headlines with story facts copied in (collapse keys, outlet counts, breaking).
    var rawEvents: [WorldEvent] { decoratedEvents(enabledSources.flatMap { feeds[$0.id]?.events ?? [] }, with: stories) }
    /// Lead headlines of hot stories that already fell out of the 100-item cache.
    var leadEvents: [WorldEvent] {
        let retained = Set(feeds.values.flatMap { $0.events.map(\.id) })
        return storyLeadEvents(stories, enabledIDs: Set(enabledSources.map(\.id))).filter { !retained.contains($0.id) }
    }
    var events: [WorldEvent] { mergedEvents(rawEvents) }
    var topicSources: [NewsSource] { topicFeedsEnabled ? NewsSource.topicSources(topics) : [] }
    /// Index entries from the topic searches and 新浪, and any headline mentioning a followed topic, have their own allowance.
    private func isFollowedEntry(_ event: WorldEvent) -> Bool { event.sourceID.hasPrefix("topic-") || event.sourceID == NewsSource.sina.id || followedIDs.contains(event.id) }
    private func noteFollowed(_ events: [WorldEvent]) {
        for event in events where !event.disaster && topicMatcher.matches(event).isFollowed { followedIDs.insert(event.id) }
    }
    /// Every report of the row's event: its own story, and for a joined row the stories folded into it.
    func storyMembers(_ event: WorldEvent) -> [WorldEvent] {
        guard let stories else { return [] }
        var seen = Set<String>()
        let ids = [stories.story(for: event.id)?.id, event.storyID].compactMap { $0 } + (event.threadStoryIDs ?? [])
        return ids.compactMap { stories.story(for: $0) }.filter { seen.insert($0.id).inserted }.flatMap(\.memberIDs)
            .compactMap { id in
                guard var event = stories.events[id] else { return nil }
                if let now = storyIndex[id]?.event, now.title == event.title { event.shownTitle = now.shownTitle }
                return event
            }.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }
    /// For lists outside 关注, whose rows are single headlines.
    func change(_ event: WorldEvent) -> RowChange? {
        if let known = changes[event.id] { return known }
        guard let baseline = look.baseline, event.followTopics == nil else { return nil }
        let first = stories?.story(for: event.id)?.firstObserved ?? storyIndex[event.id]?.observedAt
        return (first ?? .distantPast) > baseline ? .new : nil
    }
    private var storyIndex: [String: StoryEntry] = [:]
    private let storyCache = StoryFeatureCache()
    private let headlineFacts = HeadlineFactCache()
    private var storyTask: Task<Void, Never>?
    // 2.16: recompute and save less often. While the app is not in use a recompute waits until three minutes after the
    // previous one; the index is written at most every five minutes and when the app quits or the Mac sleeps.
    /// True while one of the app's windows is in use (the app is active).
    var appInUse = false {
        didSet {
            guard appInUse, !oldValue else { return }
            if Date().timeIntervalSince(storyBuiltAt) > 30 { scheduleStories(delay: 0, force: true) }
            openedForModel()
        }
    }
    private let storyBackgroundInterval: TimeInterval = 180
    private var storyBuiltAt = Date.distantPast
    private var storyComputing = false
    private var storyPending: Bool? = nil        // a change arrived during a recompute; true when it asked to run at once
    private var indexSavedAt = Date.distantPast
    private var majorSinceSaved: [String: Date]? = nil
    private var backTranslating = false
    private let storyIndexURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("WorldWatch/story-index.json")
    var healthyCount: Int { enabledSources.filter { errors[$0.id] == nil && feeds[$0.id] != nil }.count }
    private var loop: Task<Void, Never>?
    private var cameraLoop: Task<Void, Never>?
    private var mapLoop: Task<Void, Never>?
    private var widgetReloadTask: Task<Void, Never>?
    private var widgetReloadAt: Date?
    private var incrementalSnapshotTask: Task<Void, Never>?
    private var lastWidgetReload = Date.distantPast
    private var requestedWidgetSnapshot: NewsSnapshot?
    private var observedConflicts: [ConflictSignal] = []
    private let cacheURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("WorldWatch/feeds.json")
    init() {
        migrateToFollowedView()
        migrateNewPresets()
        filter = Self.scope(for: widgetDisplayMode)
        loadMajorSince()
        loadFeedback()
        if let data = try? Data(contentsOf: topicHistoryURL), let history = try? JSONDecoder().decode([TopicHistoryItem].self, from: data) { topicHistory = mergedTopicHistory(history, rows: []) }
        if let data = try? Data(contentsOf: storyIndexURL), let index = try? JSONDecoder().decode([String: StoryEntry].self, from: data) {
            noteFollowed(index.values.map(\.event))
            storyIndex = updatedStoryIndex(index, with: [], followed: isFollowedEntry)
        }
        if newsFilter.eventOnly == nil {
            newsFilter.eventOnly = true
            NewsFilter.selected = newsFilter
        }
        if !UserDefaults.standard.bool(forKey: "expandedNewsV22") {
            interval = 60
            UserDefaults.standard.set(60.0, forKey: "refreshInterval")
            UserDefaults.standard.set(true, forKey: "expandedNewsV22")
        }
        if let data = try? Data(contentsOf: cacheURL), let cache = try? JSONDecoder().decode([String: CachedFeed].self, from: data) {
            feeds = limitedCachedFeeds(cache)
            persistFeeds()
        }
        readCameras()
        // Translations saved under an old headline are put right before the first grouping.
        Task { await prepareModel(); await showTranslations(of: nil, visible: false); scheduleStories(delay: 0) }
    }
    static func scope(for mode: NewsDisplayMode) -> String { mode == .followed ? "关注" : mode == .latest ? "最新" : mode == .rotation ? "综合" : "热点" }
    /// 2.10: the followed view becomes the default; earlier 关注关键词 become followed topics.
    private func migrateToFollowedView() {
        guard !UserDefaults.standard.bool(forKey: "followedViewV210") else { return }
        var list = FollowTopic.selected
        let known = Set(list.flatMap { ([$0.name] + $0.aliases).map(topicMatchText) })
        for word in newsFilter.followed where !known.contains(topicMatchText(word)) && list.count < FollowTopic.limit {
            list.append(FollowTopic(id: "kw-" + UUID().uuidString.prefix(8).lowercased(), name: word, aliases: [word]))
        }
        FollowTopic.selected = list
        topics = list
        topicMatcher = TopicMatcher(list)
        widgetDisplayMode = .followed
        NewsDisplayMode.selected = .followed
        UserDefaults.standard.set(true, forKey: "followedViewV210")
    }
    /// Presets added after a list was saved join it once: OpenAI and 苹果 in 2.13; 中东局势, Anthropic, 特斯拉 and 台积电 in 2.14.
    /// A preset the user deletes afterwards stays deleted.
    private func migrateNewPresets() {
        let saved = FollowTopic.selected
        var list = saved
        for (flag, ids) in newPresetBatches where !UserDefaults.standard.bool(forKey: flag) {
            list = FollowTopic.adding(ids, to: list)
            UserDefaults.standard.set(true, forKey: flag)
        }
        if !UserDefaults.standard.bool(forKey: "footballFilterV2151") {
            list = withPresetFootballFilter(list)
            UserDefaults.standard.set(true, forKey: "footballFilterV2151")
        }
        if !UserDefaults.standard.bool(forKey: "presetExcludesV216") {
            list = withPresetExcludes(list)
            UserDefaults.standard.set(true, forKey: "presetExcludesV216")
        }
        // 2.18: the stars keep only major news and 托福 goes. The list as it was stays in this app's own settings.
        if !UserDefaults.standard.bool(forKey: "topicsV218") {
            if let old = WorldPreferences.shared.data(forKey: "followTopics") { UserDefaults.standard.set(old, forKey: "followTopicsBeforeV218") }
            list = withMajorOnlyStars(list)
            UserDefaults.standard.set(true, forKey: "topicsV218")
        }
        if list != saved { FollowTopic.selected = list }
        topics = list
        topicMatcher = TopicMatcher(list)
    }
    /// 2.14: no more notifications. The big-event stamps move out of the old notification ledger, which is deleted
    /// together with the notification settings.
    private func loadMajorSince() {
        if let data = try? Data(contentsOf: majorSinceURL), let since = try? JSONDecoder().decode([String: Date].self, from: data) { majorSince = since; majorSinceSaved = since; return }
        let legacy = majorSinceURL.deletingLastPathComponent().appendingPathComponent("alert-ledger.json")
        if let data = try? Data(contentsOf: legacy), let ledger = try? JSONDecoder().decode(LegacyAlertLedger.self, from: data) { majorSince = ledger.majorSince ?? [:] }
        try? FileManager.default.removeItem(at: legacy)
        WorldPreferences.shared.removeObject(forKey: "alertSettings")
    }
    /// The followed view from the current stories, off the main thread; used when topics or the gate change.
    func refollow() {
        guard let stories else { return }
        let topics = self.topics, level = majorLevel, filter = newsFilter, disasters = rawEvents.filter(\.disaster), facts = headlineFacts
        Task {
            analysis = await Task.detached(priority: .userInitiated) { followAnalysis(stories, topics: topics, level: level, disasters: disasters, filter: filter, facts: facts) }.value
            followUpdated()
            publishWidgetSnapshot(forceReload: true)
        }
    }
    /// Work that follows a new followed view: big-event ordering, the user's corrections, the two-week topic history
    /// (saved at most every five minutes) and the 要闻 order.
    private func followUpdated() {
        let promoted = promotedRows(analysis.rows, since: majorSince)
        majorSince = promoted.since
        let events = stories?.events
        let rows = applyFeedback(promoted.rows, feedback, members: { [self] in storyMembers($0).map(\.id) }, indexed: { events?[$0] != nil })
        var byTopic: [String: [WorldEvent]] = [:]
        for row in rows { for id in row.followTopics ?? [] { byTopic[id, default: []].append(row) } }
        follow = FollowAnalysis(rows: rows, byTopic: byTopic)
        defer { arrangeRows() }
        if majorSinceSaved.map({ promotionStampsDiffer($0, majorSince) }) ?? true {
            do {
                try FileManager.default.createDirectory(at: majorSinceURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(majorSince).write(to: majorSinceURL, options: .atomic)
                majorSinceSaved = majorSince
            } catch { storyLog.error("大事时间保存失败：\(error.localizedDescription, privacy: .public)") }
        }
        let indexed = stories?.events
        topicHistory = mergedTopicHistory(topicHistory, rows: follow.rows, indexed: { indexed?[$0] != nil })
        guard Date().timeIntervalSince(historySaved) >= 300 else { return }
        historySaved = Date()
        let history = topicHistory, url = topicHistoryURL
        Task.detached(priority: .utility) {
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(history).write(to: url, options: .atomic)
            } catch { storyLog.error("对象历史保存失败：\(error.localizedDescription, privacy: .public)") }
        }
    }
    func setTopics(_ list: [FollowTopic]) {
        let trimmed = Array(list.prefix(FollowTopic.limit))
        topics = trimmed
        FollowTopic.selected = trimmed
        topicMatcher = TopicMatcher(trimmed)
        followedIDs = []
        noteFollowed(storyIndex.values.map(\.event))
        refollow()
        Task { await refresh() }
    }
    func setMajorLevel(_ level: MajorLevel) { majorLevel = level; MajorLevel.selected = level; refollow() }
    func setTopicFeeds(_ on: Bool) { topicFeedsEnabled = on; watchingSince = Date(); UserDefaults.standard.set(on, forKey: "topicFeeds"); scheduleStories(delay: 0, force: true) }
    func setSina(_ on: Bool) { sinaEnabled = on; watchingSince = Date(); UserDefaults.standard.set(on, forKey: "sinaFlashes"); scheduleStories(delay: 0, force: true) }
    /// 新浪 every round; each topic search at most every 12 minutes (20 with more than ten topics, 30 with more than
    /// twenty), four per round.
    private func dueExtraSources(now: Date = Date()) -> [NewsSource] {
        var due: [NewsSource] = sinaEnabled ? [.sina] : []
        let interval = topicPollInterval(topics.count)
        let waiting = topicSources.filter { now.timeIntervalSince(extraAttempt[$0.id] ?? .distantPast) >= interval }
            .sorted { (extraAttempt[$0.id] ?? .distantPast) < (extraAttempt[$1.id] ?? .distantPast) }
        due += waiting.prefix(4)
        for source in due { extraAttempt[source.id] = now }
        return due
    }
    /// Extra-source headlines go to the story index only, never to the 100-item list: 新浪 keeps followed, non-tick flashes.
    private func acceptExtra(_ id: String, _ items: [WorldEvent]) -> [WorldEvent] {
        guard id == NewsSource.sina.id else { return items }
        return items.filter { item in
            let matches = topicMatcher.matches(item), ids = matches.ids
            return matches.isFollowed && (!isMarketTick(item) || topics.contains { ids.contains($0.id) && $0.showTicks })
        }
    }
    /// Re-clusters the 72-hour index off the main thread. While the app is not in use the next recompute waits until
    /// three minutes after the previous one (`force` skips the wait: a manual check, waking up, a settings change).
    /// A recompute that has started is never thrown away; changes that arrive meanwhile get one more after it.
    func scheduleStories(delay: Double = 1, force: Bool = false) {
        if storyComputing { storyPending = (storyPending ?? false) || force; return }
        storyTask?.cancel()
        let wait = force || appInUse ? delay : max(delay, storyBuiltAt.addingTimeInterval(storyBackgroundInterval).timeIntervalSinceNow)
        storyTask = Task {
            if wait > 0 { do { try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) } catch { return } }
            storyComputing = true
            storyBuiltAt = Date()
            let topicsOn = topicFeedsEnabled, sinaOn = sinaEnabled
            let entries = Array(storyIndex.values.filter { entry in
                let id = entry.event.sourceID
                if id.hasPrefix("topic-") { return topicsOn }
                if id == NewsSource.sina.id { return sinaOn }
                return !disabled.contains(id)
            })
            let cache = storyCache, facts = headlineFacts
            let started = Date()
            let topics = self.topics, level = majorLevel, filter = newsFilter, disasters = rawEvents.filter(\.disaster)
            let (result, computed) = await Task.detached(priority: .utility) {
                let result = buildStories(entries, now: Date(), cache: cache)
                return (result, followAnalysis(result, topics: topics, level: level, disasters: disasters, filter: filter, facts: facts))
            }.value
            storyComputing = false
            let multi = result.stories.filter { $0.outlets.count >= 2 }
            storyLog.notice("热点重算：\(entries.count, privacy: .public) 条 → \(result.stories.count, privacy: .public) 个事件，≥2 家 \(multi.count, privacy: .public)，≥3 家 \(multi.filter { $0.outlets.count >= 3 }.count, privacy: .public)；关注 \(computed.rows.count - computed.majors.count, privacy: .public) 条，大事 \(computed.majors.count, privacy: .public) 条，耗时 \(Date().timeIntervalSince(started), format: .fixed(precision: 2), privacy: .public) 秒")
            stories = result
            analysis = computed
            followUpdated()
            let indexed = Set(storyIndex.keys)
            cache.retain(indexed)
            facts.retain(indexed)
            followedIDs.formIntersection(storyIndex.keys)
            persistStoryIndex()
            publishWidgetSnapshot()
            // Settings changed while it ran: the followed view follows the current ones.
            if topics != self.topics || level != majorLevel || filter != newsFilter { refollow() }
            if let pending = storyPending { storyPending = nil; scheduleStories(force: pending) }
        }
    }
    /// Writes the index at most every five minutes (`now` for quitting and sleep); encoding and writing run off the main thread.
    func persistStoryIndex(now: Bool = false) {
        guard now || Date().timeIntervalSince(indexSavedAt) >= 300 else { return }
        indexSavedAt = Date()
        let index = storyIndex, url = storyIndexURL
        let save: @Sendable () -> Void = {
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(index).write(to: url, options: .atomic)
            } catch { storyLog.error("事件索引保存失败：\(error.localizedDescription, privacy: .public)") }
        }
        if now { save() } else { Task.detached(priority: .utility) { save() } }
    }
    /// Quitting or going to sleep: save what would otherwise wait for the next five-minute save.
    func saveNow() {
        persistStoryIndex(now: true)
        historySaved = Date()
        let history = topicHistory
        do { try JSONEncoder().encode(history).write(to: topicHistoryURL, options: .atomic) }
        catch { storyLog.error("对象历史保存失败：\(error.localizedDescription, privacy: .public)") }
    }
    /// Apple on-device zh→en back-translation of Chinese-language headlines; skipped when the pack is missing.
    func backTranslate() async {
        guard !backTranslating else { return }
        backTranslating = true
        defer { backTranslating = false }
        let zh = Locale.Language(identifier: "zh-Hans"), en = Locale.Language(identifier: "en")
        guard await LanguageAvailability().status(from: zh, to: en) == .installed else { return }
        let pending = storyIndex.values.filter { isChineseSource($0.event.sourceID) && $0.english == nil }
            .sorted { ($0.event.date ?? $0.observedAt) > ($1.event.date ?? $1.observedAt) }.prefix(20)
        guard !pending.isEmpty else { return }
        let session = TranslationSession(installedSource: zh, target: en)
        let requests = pending.map { entry in
            TranslationSession.Request(sourceText: entry.event.title.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? entry.event.title, clientIdentifier: entry.event.id)
        }
        guard let responses = try? await session.translations(from: Array(requests)) else { return }
        for response in responses {
            if let id = response.clientIdentifier, storyIndex[id] != nil { storyIndex[id]?.english = response.targetText }
        }
        scheduleStories()
        if pending.count == 20 { Task { await backTranslate() } }
    }
    private func limitedCachedFeeds(_ cached: [String: CachedFeed]) -> [String: CachedFeed] {
        let snapshots = cached.filter { !disabled.contains($0.key) }.mapValues { SourceSnapshot(events: $0.events, fetchedAt: $0.fetched) }
        return limitedSourceFeeds(snapshots).mapValues { CachedFeed(events: $0.events, fetched: $0.fetchedAt) }
    }
    func start() {
        loop?.cancel()
        loop = Task {
            while !Task.isCancelled {
                let began = Date()
                // Run detached from the loop so restarting it (interval change) cannot cancel in-flight fetches.
                await Task { await self.refresh() }.value
                let remaining = max(1, interval - Date().timeIntervalSince(began))
                do { try await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000)) } catch { return }
            }
        }
    }
    func startMapLayers() {
        mapLoop?.cancel()
        mapLoop = Task {
            while !Task.isCancelled {
                if await MapLayerService.shared.refresh(cities: selectedCities) { objectWillChange.send(); requestWidgetReload() }
                do { try await Task.sleep(nanoseconds: 300 * 1_000_000_000) } catch { return }
            }
        }
    }
    func prepareChinese() {
        translationConfiguration = .init(source: Locale.Language(identifier: "en"), target: Locale.Language(identifier: "zh-Hans"))
        translationConfiguration?.invalidate()
    }
    func prepareChinese(using session: TranslationSession) async {
        do {
            translationStatus = "正在准备中英翻译语言…"
            try await session.prepareTranslation()
            await translateTitles()
            requestWidgetReload(force: true)
        } catch { translationStatus = "中文翻译未就绪：\(error.localizedDescription)" }
    }

    // MARK: Headline translation (2.19): a queue that runs until nothing is left

    /// What is on screen or goes to the widget, then the rest of the followed rows.
    private func shownTitles() -> [String] {
        let balanced = displayPool(events, mode: widgetDisplayMode)
        let current = widgetDisplayMode == .rotation ? rotationEvents(balanced, at: Date(), limit: 6).events : Array(balanced.prefix(9))
        return (Array(topRows.prefix(60)) + current + topRows + follow.rows + balanced + events).map(\.title)     // disasters (GDACS) included
    }
    /// Headlines whose translation also takes part in grouping: the same ones as before 2.19.
    private func matchingTitles() -> [String] {
        let balanced = displayPool(events, mode: widgetDisplayMode)
        return (Array(topRows.prefix(60)) + Array(follow.rows.prefix(80)) + balanced + events).filter(takesMatchingTitle).map(\.title)
    }
    /// What the model translates (2.20.2): only rows people can see. The rest of the index, unopened events and saved history keep Apple's.
    private func modelTitles() -> [String] {
        let balanced = displayPool(events, mode: widgetDisplayMode)
        let widget = widgetDisplayMode == .rotation ? rotationEvents(balanced, at: Date(), limit: 6).events : Array(balanced.prefix(9))
        var open: [WorldEvent] = []
        if appInUse, filter.hasPrefix("topic:") { open = topicRows(String(filter.dropFirst(6))) }
        else if appInUse, !WorldView.followScopes.contains(filter) { open = balanced }
        return openedMembers + (open + Array(topRows.prefix(60)) + widget + topRows + follow.majors + latestRows).map(\.title)
    }
    /// Members of the rows' events, the rest of the index, then the topics' history, newest first.
    private func backgroundTitles() -> [String] {
        let members = topRows.flatMap { storyMembers($0) }
        let rest = storyIndex.values.map(\.event).sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
        let history = topicHistory.sorted { $0.firstDate > $1.firstDate }.map(\.event)
        return (members + rest + history).filter { !$0.disaster }.map(\.title)
    }
    /// The event page was opened: its reports go first.
    func translateMembers(_ members: [WorldEvent]) {
        urgentTitles = members.map(\.title)
        modelUrgent = urgentTitles
        openedMembers = urgentTitles
        Task { await translateTitles(); translateWithModel() }
    }
    func translateTitles() async {
        guard !translating else { translationAgain = true; return }
        translating = true
        defer { translating = false }
        guard await TitleTranslator.shared.available() else { await translateShownOnline(); return }
        repeat {
            translationAgain = false
            var done = await TitleTranslator.shared.finished()
            let matching = Set(translationQueue([matchingTitles()], done: await TitleTranslator.shared.matched()))
            done.subtract(matching)      // translated for reading only so far
            let shown = translationQueue([shownTitles()], done: done), rest = translationQueue([backgroundTitles()], done: done.union(shown))
            var queue = shown + rest, next = 0
            translationsLeft = queue.count
            while next < queue.count || !urgentTitles.isEmpty {
                var batch = translationQueue([urgentTitles], done: done)
                let urgent = !batch.isEmpty
                urgentTitles = []
                if batch.isEmpty {
                    // On low power or when the Mac is hot, only what is on screen is translated.
                    if next >= shown.count, translationPaused { break }
                    let end = min(next + 40, next < shown.count ? shown.count : queue.count)
                    batch = queue[next..<end].filter { !done.contains($0) }
                    next = end
                }
                guard !batch.isEmpty else { continue }
                do { try await TitleTranslator.shared.translateLocally(batch, matching: matching) }
                catch {
                    translationStatus = "部分标题待翻译，将自动重试"
                    storyLog.error("标题翻译失败：\(error.localizedDescription, privacy: .public)")
                    await TitleTranslator.shared.save(now: true)
                    return
                }
                done.formUnion(batch)
                await showTranslations(of: Set(batch), visible: urgent || next <= shown.count)
                translationsLeft = max(0, queue.count - next)
                // New headlines arrived: put them in their place instead of behind the backlog.
                if translationAgain { queue = []; next = 0 }
            }
        } while translationAgain
        await TitleTranslator.shared.save(now: true)
        translationStatus = "中文自动翻译已开启 · Apple 本机翻译"
        if translationsLeft == 0 { storyLog.notice("标题翻译队列已清空") }
    }
    func setModelEnabled(_ on: Bool) {
        modelEnabled = on
        UserDefaults.standard.set(on, forKey: "localModelTranslation")
        if !on { modelTask?.cancel() }
        modelWaitsUntil = .distantPast
        modelOpened = true
        Task {
            await prepareModel()
            await showTranslations(of: nil, visible: true)
            translateWithModel()
        }
    }
    /// Which model there is; also decides whose translations are shown. While Ollama is away the ones it made earlier stay.
    @discardableResult private func prepareModel() async -> String? {
        guard modelEnabled else { await TitleTranslator.shared.useModel(nil); modelStatus = ModelPause.off.rawValue; return nil }
        let found = await LocalModelClient.shared.model()
        guard modelEnabled else { return nil }
        if let found, !found.isEmpty {
            UserDefaults.standard.set(found, forKey: "localModelName")
            await TitleTranslator.shared.useModel(found)
            return found
        }
        await TitleTranslator.shared.useModel(UserDefaults.standard.string(forKey: "localModelName"))
        modelStatus = (found == nil ? ModelPause.stopped : .missing).rawValue
        return nil
    }
    /// The window came into use or shows another page: its rows are translated at once.
    private func openedForModel() {
        modelOpened = true
        translateWithModel()
    }
    /// Quitting or going to sleep: the model leaves memory now.
    func releaseModel() {
        modelTask?.cancel()
        guard let model = modelLoaded else { return }
        LocalModelClient.shared.unloadNow(model)
        modelLoaded = nil
        storyLog.notice("退出或睡眠：模型已请求卸载")
    }
    /// One round after Apple's translations: a batch is translated one headline at a time, then the model leaves memory.
    func translateWithModel() {
        guard modelTask == nil else { return }
        modelTask = Task {
            await runModel()
            modelTask = nil
            if !modelUrgent.isEmpty || modelOpened && !topRows.isEmpty, modelEnabled, Date() > modelWaitsUntil { translateWithModel() }
        }
    }
    private func runModel() async {
        let client = LocalModelClient.shared, urgent = modelUrgent
        modelUrgent = []
        guard modelEnabled, Date() > modelWaitsUntil, let model = await prepareModel() else { return }
        // Right after launch the rows are not worked out yet, and the round would go to headlines nobody sees.
        guard !topRows.isEmpty || !urgent.isEmpty else { return }
        let shown = modelTitles(), opened = modelOpened, idle = "空闲，没占内存 · \(model)"
        modelOpened = false
        let done = await TitleTranslator.shared.finishedByModel(urgent + shown).union(modelTroubled)
        var queue = modelRound(urgent: urgent, shown: shown, done: done, saving: translationPaused, inUse: appInUse, opened: opened, sinceLast: Date().timeIntervalSince(modelRan))
        guard !queue.isEmpty else { modelStatus = idle; return }
        guard let before = try? await client.running() else { modelStatus = ModelPause.stopped.rawValue; return }
        guard before.allSatisfy({ $0 == model.lowercased() }) else { modelStatus = ModelPause.busy.rawValue; return }
        guard !LocalModelClient.memoryTight(loaded: !before.isEmpty) else { modelStatus = ModelPause.memory.rawValue; return }
        guard !Task.isCancelled else { return }
        modelStatus = "正在翻译 · \(model)"
        if before.isEmpty { modelLoaded = model }
        let began = Date()
        var answers: [String: String?] = [:], pause: ModelPause?, count = 0
        func show() async {
            guard !answers.isEmpty else { return }
            let titles = Set(answers.keys)
            await TitleTranslator.shared.keepModel(answers, from: model)
            answers = [:]
            await showTranslations(of: titles, visible: true)
        }
        while !queue.isEmpty, !Task.isCancelled {
            if LocalModelClient.memoryTight(loaded: true) { pause = .memory; break }
            if !modelUrgent.isEmpty {      // an event page was opened meanwhile
                let first = modelQueue([modelUrgent], done: await TitleTranslator.shared.finishedByModel(modelUrgent).union(modelTroubled).union(answers.keys))
                modelUrgent = []
                queue = first + queue.filter { !first.contains($0) }
                continue
            }
            let title = queue.removeFirst()
            do { answers[title] = .some(checkedModelTitle(title, try await client.translate(title, with: model))); count += 1 }
            catch {
                guard !Task.isCancelled else { break }
                modelTroubled.insert(title)
                modelWaitsUntil = Date().addingTimeInterval(600)
                pause = .failed
                storyLog.error("本机模型翻译失败：\(error.localizedDescription, privacy: .public)")
                break
            }
            if answers.count >= (urgent.isEmpty ? 10 : 4) { await show() }
            if count % 40 == 0, count < 200 {      // the lists have moved on: put what is on screen now first
                await show()
                let shown = modelTitles()
                queue = Array(modelRound(urgent: [], shown: shown, done: await TitleTranslator.shared.finishedByModel(shown).union(modelTroubled), saving: translationPaused, inUse: appInUse, opened: true, sinceLast: .infinity).prefix(200 - count))
            }
            // The user's own model goes first.
            if count % 10 == 0, let now = try? await client.running(), now.contains(where: { $0 != model.lowercased() }) { pause = .busy; break }
        }
        if before.isEmpty { await client.unload(model); modelLoaded = nil }
        let seconds = Date().timeIntervalSince(began)
        if modelEnabled { await show() }
        await TitleTranslator.shared.save(now: true)
        modelRan = Date()
        if modelEnabled { modelStatus = pause?.rawValue ?? idle }
        storyLog.notice("本机模型翻译 \(count, privacy: .public) 条，载入到卸载 \(seconds, format: .fixed(precision: 1), privacy: .public) 秒，\(self.appInUse ? "窗口在用" : "窗口没在用", privacy: .public)\(pause.map { "，" + $0.rawValue } ?? "", privacy: .public)")
    }
    /// Low Power Mode or a hot Mac pauses the backlog; what is on screen is still translated.
    var translationPaused: Bool {
        let info = ProcessInfo.processInfo
        return info.isLowPowerModeEnabled || info.thermalState == .serious || info.thermalState == .critical
    }
    private func translateShownOnline() async {
        let done = Set(await TitleTranslator.shared.translations().shown.keys)
        let pending = translationQueue([urgentTitles, Array(shownTitles().prefix(60))], done: done)
        urgentTitles = []
        translationsLeft = pending.count
        if !pending.isEmpty {
            let batch = Array(pending.prefix(24))
            do { try await TitleTranslator.shared.translateOnline(batch) }
            catch { await showTranslations(of: Set(batch), visible: true); translationStatus = "部分标题待翻译，将自动重试"; return }
            await showTranslations(of: Set(batch), visible: true)
            translationsLeft -= batch.count
        }
        translationStatus = "中文自动翻译已开启 · 在线备用翻译"
    }
    /// Writes translations wherever the headline is kept. A translation belongs to the headline's words, never to an id:
    /// publishers rewrite headlines under the same address. `titles` nil checks everything (once, at launch).
    private func showTranslations(of titles: Set<String>?, visible: Bool) async {
        let known = await TitleTranslator.shared.translations()
        func updated(_ event: WorldEvent) -> WorldEvent? { titles?.contains(event.title) == false ? nil : retranslated(event, known) }
        var changed = 0, regroup = false
        for (id, entry) in storyIndex {
            guard let event = updated(entry.event) else { continue }
            regroup = regroup || event.translatedTitle != entry.event.translatedTitle
            storyIndex[id]?.event = event
            changed += 1
        }
        for (id, feed) in feeds where feed.events.contains(where: { updated($0) != nil }) {
            feeds[id]?.events = feed.events.map { updated($0) ?? $0 }
        }
        if topicHistory.contains(where: { updated($0.event) != nil }) {
            topicHistory = topicHistory.map { item in var item = item; item.event = updated(item.event) ?? item.event; return item }
        }
        if visible {
            follow.rows = follow.rows.map { updated($0) ?? $0 }
            latestRows = latestRows.map { updated($0) ?? $0 }
            topRows = topRows.map { updated($0) ?? $0 }
            changedRows = changedRows.map { updated($0) ?? $0 }
            earlierRows = earlierRows.map { updated($0) ?? $0 }
            persistFeeds()
            publishWidgetSnapshot()
        }
        if titles == nil { storyLog.notice("核对译文：更新 \(changed, privacy: .public) 条") }
        if regroup, titles != nil { translationsChanged() }
    }
    /// Some translations take part in grouping, so the rows are worked out again, at most about once a minute for them.
    private func translationsChanged() {
        guard regroupTask == nil else { return }
        regroupTask = Task {
            let wait = max(2, storyBuiltAt.addingTimeInterval(60).timeIntervalSinceNow)
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            regroupTask = nil
            scheduleStories()
        }
    }
    func toggle(_ source: NewsSource) {
        if disabled.contains(source.id) { disabled.remove(source.id) } else { disabled.insert(source.id) }
        UserDefaults.standard.set(Array(disabled), forKey: "disabledSources")
        // Apply the toggle to the widget now; refresh() is skipped while another check is running.
        publishWidgetSnapshot(forceReload: true)
        Task { await refresh() }
    }
    func setDomesticShare(_ share: DomesticShare) {
        DomesticShare.selected = share
        objectWillChange.send()
        publishWidgetSnapshot(forceReload: true)
    }
    func setNewsFilter(_ value: NewsFilter) {
        newsFilter = value.cleaned
        NewsFilter.selected = newsFilter
        publishWidgetSnapshot(forceReload: true)
        refollow()
    }
    func setWidgetDisplayMode(_ mode: NewsDisplayMode) {
        widgetDisplayMode = mode
        NewsDisplayMode.selected = mode
        filter = Self.scope(for: mode)
        publishWidgetSnapshot(forceReload: true)
        Task { await translateTitles() }
    }
    func setInterval(_ seconds: Double) {
        interval = seconds; UserDefaults.standard.set(seconds, forKey: "refreshInterval"); start()
    }
    var selectedCities: [CameraCity] { cameraCities.compactMap { id in CameraCity.all.first { $0.id == id } } }
    func readCameras() {
        let snapshots = CameraSnapshotStore.shared
        cameraSources = Dictionary(uniqueKeysWithValues: CameraCity.all.map { ($0.id, snapshots.pool($0)) })
        cameraHealth = snapshots.health()
        cameraManifests = Dictionary(uniqueKeysWithValues: CameraCity.all.compactMap { city in
            CameraSnapshotStore.shared.read(city.id).map { manifest in
                var visible = manifest; visible.frames = manifest.frames.filter(CameraOptions.allows)
                return (city.id, visible)
            }
        })
    }
    func startCameras() {
        cameraLoop?.cancel()
        cameraLoop = Task {
            while !Task.isCancelled {
                await Task { await self.refreshCameras() }.value
                // Sleep until the earliest city falls due rather than a full interval: a round that found
                // nothing due would otherwise push the next capture out to almost twice the interval.
                let nextDue = selectedCities.compactMap { CameraSnapshotStore.shared.read($0.id)?.checkedAt }
                    .map { $0.addingTimeInterval(cameraInterval) }.min()
                let delay = min(cameraInterval, max(30, nextDue.map { $0.timeIntervalSinceNow } ?? cameraInterval))
                do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
                catch { return }
            }
        }
    }
    func refreshCameras(force: Bool = false) async {
        guard !cameraRefreshing else { return }
        cameraRefreshing = true
        defer { cameraRefreshing = false }
        let changed = await CameraService.shared.refresh(cities: selectedCities, force: force, resetCooldown: force)
        CameraCity.appHeartbeat = Date()
        readCameras()
        if changed { requestWidgetReload() }
    }
    func setCameraSource(_ source: CameraSource, enabled: Bool) {
        if enabled { disabledCameras.remove(source.id) } else { disabledCameras.insert(source.id) }
        CameraOptions.disabled = disabledCameras
        readCameras(); requestWidgetReload(force: true)
        Task { await refreshCameras() }
    }
    func setSkylineCameras(_ enabled: Bool) {
        skylineCameras = enabled; CameraOptions.skyline = enabled
        readCameras(); requestWidgetReload(force: true)
        Task { await refreshCameras() }
    }
    func setCameraInterval(_ value: Double) {
        cameraInterval = value; CameraCity.interval = value; startCameras()
        requestWidgetReload(force: true)
    }
    func toggleCity(_ city: CameraCity) {
        if cameraCities.contains(city.id) { cameraCities.removeAll { $0 == city.id } }
        else if cameraCities.count < 4 { cameraCities.append(city.id) }
        WorldPreferences.shared.set(cameraCities, forKey: "cameraCities")
        requestWidgetReload(force: true)
        startMapLayers()
        Task { await refreshCameras() }
    }
    func moveCity(_ id: String, direction: Int) {
        guard let index = cameraCities.firstIndex(of: id), cameraCities.indices.contains(index + direction) else { return }
        cameraCities.swapAt(index, index + direction)
        WorldPreferences.shared.set(cameraCities, forKey: "cameraCities")
        requestWidgetReload(force: true)
    }
    func setMapRegion(_ value: MapRegion) { MapRegion.selected = value; objectWillChange.send(); requestWidgetReload(force: true) }
    func setMapLayer(_ key: String, enabled: Bool) { WorldPreferences.shared.set(enabled, forKey: key); objectWillChange.send(); requestWidgetReload(force: true); startMapLayers() }
    func requestWidgetReload(force: Bool = false, newsChanged: Bool = false) {
        let now = Date()
        let delay = widgetReloadDelay(last: lastWidgetReload, now: now, newsChanged: newsChanged)
        if force || delay == 0 {
            widgetReloadTask?.cancel(); widgetReloadTask = nil; widgetReloadAt = nil
            lastWidgetReload = now
            requestedWidgetSnapshot = NewsSnapshotStore.shared.read()
            for kind in ["WorldWatchNews", "WorldWatchDashboard", "WorldWatchMap", "WorldWatchLive"] { WidgetCenter.shared.reloadTimelines(ofKind: kind) }
        } else {
            let deadline = now.addingTimeInterval(delay)
            if let existing = widgetReloadAt, existing <= deadline { return }
            widgetReloadTask?.cancel(); widgetReloadAt = deadline
            widgetReloadTask = Task {
                do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) } catch { return }
                widgetReloadTask = nil; widgetReloadAt = nil
                requestWidgetReload(force: true)
            }
        }
    }
    private func scheduleIncrementalSnapshot() {
        guard incrementalSnapshotTask == nil else { return }
        incrementalSnapshotTask = Task {
            do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
            incrementalSnapshotTask = nil
            publishWidgetSnapshot()
        }
    }
    func refresh(reloadWidget: Bool = false) async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        let sources = enabledSources
        let extras = dueExtraSources()
        let extraIDs = Set(extras.map(\.id))
        // 2.16: the index is updated once per round. Updating it after each of ~36 sources copied the whole
        // 10 000-entry index every time and was most of the app's CPU after the clustering fix.
        var indexEvents: [WorldEvent] = []
        await withTaskGroup(of: (String, [WorldEvent]?, String?).self) { group in
            for source in sources + extras {
                group.addTask {
                    do { return (source.id, try await fetchSource(source), nil) }
                    catch is CancellationError { return (source.id, nil, nil) }
                    catch let error as URLError where error.code == .cancelled { return (source.id, nil, nil) }
                    catch { return (source.id, nil, error.localizedDescription) }
                }
            }
            for await (id, items, error) in group {
                if extraIDs.contains(id) {
                    if let items {
                        let accepted = acceptExtra(id, await TitleTranslator.shared.applyCache(to: items))
                        followedIDs.formUnion(accepted.map(\.id))
                        indexEvents += accepted
                        extraStatus[id] = ExtraFeedStatus(fetched: Date(), error: nil, count: accepted.count)
                    } else if let error { extraStatus[id] = ExtraFeedStatus(fetched: extraStatus[id]?.fetched, error: error, count: extraStatus[id]?.count ?? 0) }
                    continue
                }
                if let items {
                    let cached = await TitleTranslator.shared.applyCache(to: items)
                    noteFollowed(cached.filter { storyIndex[$0.id] == nil })
                    indexEvents += cached
                    let previous = events
                    let previousConflicts = observedConflicts
                    observedConflicts = mergedConflictSignals(observedConflicts, conflictSignals(cached), enabledIDs: enabledSources.map(\.id))
                    var updated = feeds
                    updated[id] = CachedFeed(events: cached, fetched: Date())
                    feeds = limitedCachedFeeds(updated); errors.removeValue(forKey: id)
                    let changed = !sameRenderedNews(previous, events) || mapMarkers(previous) != mapMarkers(events) || previousConflicts != observedConflicts
                    if changed { scheduleIncrementalSnapshot() }
                }
                else if let error { errors[id] = error }
            }
        }
        storyIndex = updatedStoryIndex(storyIndex, with: indexEvents, followed: isFollowedEntry)
        await TitleTranslator.shared.prune(keeping: Set(feeds.values.flatMap { $0.events.map(\.title) }).union(storyIndex.values.map(\.event.title)).union(topicHistory.map(\.event.title)))
        lastCheck = Date()
        rotationDate = Date()
        NSLog("世界动态刷新完成：%ld/%ld 来源成功，%ld 条可显示", healthyCount, enabledSources.count, events.count)
        persistFeeds()
        incrementalSnapshotTask?.cancel(); incrementalSnapshotTask = nil
        publishWidgetSnapshot(forceReload: reloadWidget)
        scheduleStories(force: reloadWidget)
        Task { await translateTitles(); translateWithModel(); await backTranslate() }
    }
    private func persistFeeds() {
        do {
            try FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(feeds).write(to: cacheURL, options: .atomic)
        } catch { NSLog("缓存保存失败：%@", error.localizedDescription) }
    }
    func publishWidgetSnapshot(forceReload: Bool = false) {
        let publishedAt = Date()
        let store = NewsSnapshotStore.shared
        let previous = store.read()
        let leads = leadEvents
        let results = enabledSources.map { source in
            SourceFetchResult(id: source.id, events: errors[source.id] == nil ? feeds[source.id].map { decoratedEvents($0.events, with: stories) + leads.filter { $0.sourceID == source.id } } : nil, fetchedAt: feeds[source.id]?.fetched)
        }
        let checked = max(lastCheck ?? .distantPast, previous?.checkDate ?? .distantPast)
        var snapshot = refreshedSnapshot(previous: previous, results: results, now: checked == .distantPast ? publishedAt : checked, enabledIDs: enabledSources.map(\.id), mode: widgetDisplayMode, observedAt: publishedAt)
        snapshot.conflictSignals = mergedConflictSignals(snapshot.conflictSignals ?? [], observedConflicts, enabledIDs: enabledSources.map(\.id), now: publishedAt)
        snapshot.updatedAt = publishedAt
        // The widgets never open an event page, so the folded story ids stay out of the shared snapshot.
        // 2.17: ranked before it is cut to 40; by time those rows covered only the last six hours.
        snapshot.followedEvents = topRows.prefix(40).map { row in var compact = row; compact.threadStoryIDs = nil; return compact }
        if let previous, !sameDigest(previous.rotationEvents ?? previous.events, snapshot.rotationEvents ?? snapshot.events) {
            snapshot.changedAt = publishedAt
        }
        let changed = (requestedWidgetSnapshot ?? previous).map {
            !sameDigest($0.rotationEvents ?? $0.events, snapshot.rotationEvents ?? snapshot.events)
                || ($0.rotationEvents ?? $0.events).map(\.displayTitle) != (snapshot.rotationEvents ?? snapshot.events).map(\.displayTitle)
                || $0.mode != snapshot.mode || $0.availableSources != snapshot.availableSources || $0.enabledSourceIDs != snapshot.enabledSourceIDs
                || !sameDigest(mergedEvents($0.sourceFeeds?.values.flatMap(\.events) ?? []), mergedEvents(snapshot.sourceFeeds?.values.flatMap(\.events) ?? []))
                || mapMarkers($0.sourceFeeds?.values.flatMap(\.events) ?? []) != mapMarkers(snapshot.sourceFeeds?.values.flatMap(\.events) ?? [])
                || $0.conflictSignals != snapshot.conflictSignals
                || !sameRenderedNews($0.followedEvents ?? [], snapshot.followedEvents ?? [])
        } ?? true
        do {
            let saved = try store.write(snapshot)
            NSLog("组件摘要同步：shared=%@ checked=%.0f items=%ld", store.groupAvailable ? "YES" : "NO", snapshot.date.timeIntervalSince1970, snapshot.events.count)
            if forceReload { requestWidgetReload(force: true) }
            else if saved {
                let newsChanged = widgetNewsChanged(from: requestedWidgetSnapshot ?? previous, to: snapshot, filter: newsFilter, now: publishedAt)
                if changed || newsChanged { requestWidgetReload(newsChanged: newsChanged) }
            }
        } catch { NSLog("小组件共享摘要保存失败：%@", error.localizedDescription) }
    }
}

struct EventRow: View {
    let event: WorldEvent
    var members: [WorldEvent] = []
    var change: RowChange? = nil
    var topics: [FollowTopic] = []
    var feedback: ((FeedbackKind, FollowTopic?) -> Void)? = nil
    var translate: ([WorldEvent]) -> Void = { _ in }
    @State private var hovering = false
    @State private var showMembers = false
    private var becameMajor: Bool { if case .becameMajor = change { return true } else { return false } }
    private var growthLabel: (text: String, help: String)? {
        switch change {
        case .grown(let from): return ("↑ 变大了", "上次看过时 \(from) 家，现在 \(event.storyOutlets?.count ?? 1) 家")
        case .becameMajor(let from): return ("↑ 成为大事", "上次看过时还不是大事（\(from) 家）")
        default: return nil
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if change == .new { Circle().fill(Color.accentColor).frame(width: 6, height: 6).accessibilityLabel("新") }
                if let label = growthLabel {
                    Text(label.text).fontWeight(.semibold).foregroundStyle(becameMajor ? Color.orange : Color.green)
                        .help(label.help).accessibilityLabel(label.help)
                }
                if event.major == true && !becameMajor { Text("大事").fontWeight(.semibold).foregroundStyle(Color.orange) }
                if let label = topicLabel(event.followTopics, topics: topics) { Text(label).fontWeight(.semibold).foregroundStyle(Color.accentColor) }
                Text(event.shownSource).fontWeight(.semibold).foregroundStyle(.secondary)
                if let note = event.factNote {
                    Text(note).fontWeight(.medium).foregroundStyle(.secondary)
                        .padding(.horizontal, 4).overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.secondary.opacity(0.5), lineWidth: 0.5))
                        .help("措辞未经证实（据悉、消息人士、谈判中等），两家以上一档媒体报道前保留此标记")
                }
                if event.storyOutlets == nil, let count = event.historyOutlets, count >= 2 { Text("· \(count) 家").foregroundStyle(.secondary) }
                if let outlets = event.storyOutlets, outlets.count >= 2 {
                    Button { showMembers = true } label: {
                        Text("· \(outlets.count) 家").fontWeight(.medium).foregroundStyle(outlets.count >= 3 ? Color.orange : Color.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("查看报道这件事的 \(outlets.count) 家媒体")
                    .popover(isPresented: $showMembers, arrowEdge: .bottom) { StoryMembersView(event: event, members: members).onAppear { translate(members) } }
                }
                if let flashes = event.flashCount {
                    Button { showMembers = true } label: { Text("· 快讯 \(flashes) 条").fontWeight(.medium).foregroundStyle(.secondary) }
                        .buttonStyle(.plain)
                        .help("20 分钟内的 \(flashes) 条快讯并为一行，点按查看全部")
                        .popover(isPresented: $showMembers, arrowEdge: .bottom) { StoryMembersView(event: event, members: members).onAppear { translate(members) } }
                }
                if let date = event.date {
                    Text((event.timeKind == "发生" ? "发生 " : "") + (eventTimeLabel(event) ?? shortTimeLabel(date))).monospacedDigit().foregroundStyle(.tertiary)
                }
                if let severity = event.severity {
                    Text(severity).fontWeight(.medium).foregroundStyle(severity == "红色预警" ? Color.red : Color.orange)
                }
                Spacer(minLength: 8)
            }
            .font(.system(size: 11)).lineLimit(1)
            (isBreaking(event) ? Text("\(Text("突发 ").foregroundStyle(Color.red))\(event.displayTitle)") : Text(event.displayTitle))
                .font(.system(size: 14, weight: .medium))
                .lineSpacing(2)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10).padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(hovering ? 0.06 : 0)))
        .contentShape(Rectangle())
        .onTapGesture { NSWorkspace.shared.open(event.url) }
        .contextMenu {
            Button("打开原始报道") { NSWorkspace.shared.open(event.url) }
            if let feedback {
                Divider()
                ForEach(topics.filter { event.followTopics?.contains($0.id) == true }) { topic in
                    Button("不是「\(topic.name)」的事") { feedback(.notTopic, topic) }
                }
                Button("这类不想看") { feedback(.unwanted, nil) }
            }
        }
        .accessibilityAddTraits(.isButton)
        .onHover { hovering = $0 }
        .help(event.translatedTitle == nil || !isEnglishTitle(event.title) ? "打开原始报道 · \(event.url.host ?? "")" : "原文：\(event.title)\n打开原始报道 · \(event.url.host ?? "")")
    }
}

/// Event page: the story's headline, first report and outlet count, then each outlet's first headline,
/// Chinese-language and foreign media side by side so their framing can be compared.
struct StoryMembersView: View {
    let event: WorldEvent
    let members: [WorldEvent]
    /// A joined row shows its latest development; its event began with the earliest report among all its stories.
    private var firstReport: Date? {
        guard event.threadStoryIDs != nil else { return event.storyFirstDate }
        return members.filter { !(NewsSource.find($0.sourceID)?.dateOnly ?? false) }.compactMap(\.date).min() ?? event.storyFirstDate
    }
    var body: some View {
        // One outlet's flashes are all listed; an event lists each outlet once.
        let sides = event.flashCount != nil ? EventSides(chinese: members) : eventSides(members)
        let both = !sides.chinese.isEmpty && !sides.foreign.isEmpty
        VStack(alignment: .leading, spacing: 8) {
            Text(event.displayTitle).font(.system(size: 14, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Text([event.flashCount.map { "\($0) 条快讯" } ?? "\(event.storyOutlets?.count ?? members.count) 家媒体",
                      firstReport.map { "首报 \(shortTimeLabel($0))" },
                      sides.primaryOutlets > 0 ? "其中一档 \(sides.primaryOutlets) 家" : nil].compactMap { $0 }.joined(separator: " · "))
                if let note = event.factNote { Text("· " + note) }
            }
            .font(.system(size: 11)).foregroundStyle(.secondary)
            ScrollView {
                HStack(alignment: .top, spacing: 14) {
                    if !sides.chinese.isEmpty { column(both ? "中文媒体" : "报道", sides.chinese) }
                    if !sides.foreign.isEmpty { column(both ? "外媒" : "报道", sides.foreign) }
                }
            }
            .frame(maxHeight: 420)
            Text(event.flashCount != nil ? "20 分钟内同一对象的新浪快讯并为一行。" : "每家媒体只列最早一条；● 为通讯社、主流媒体或官方来源。点击标题打开原报道。").font(.system(size: 10)).foregroundStyle(.tertiary)
        }
        .padding(14).frame(width: both ? 620 : 400)
    }
    private func column(_ title: String, _ items: [WorldEvent]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(event.flashCount != nil ? "快讯（\(items.count) 条）" : "\(title)（\(items.count) 家）").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary).padding(.bottom, 2)
            ForEach(items) { member in
                Button { NSWorkspace.shared.open(member.url) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            if outletTier(member) == .primary { Circle().fill(Color.accentColor).frame(width: 5, height: 5) }
                            Text(member.shownSource).fontWeight(.semibold).lineLimit(1)
                            if let date = member.date { Text(eventTimeLabel(member) ?? shortTimeLabel(date)).monospacedDigit() }
                        }
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        Text(member.displayTitle).font(.system(size: 13)).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(member.translatedTitle == nil || !isEnglishTitle(member.title) ? member.url.host ?? "" : "原文：\(member.title)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Above the 关注 list: what happened since the last look, and 要闻／最新.
struct FollowBar: View {
    let new: Int
    let grown: Int
    var compared = true      // false before there has been a first look
    @Binding var showLatest: Bool
    var body: some View {
        HStack(spacing: 8) {
            Text(!compared ? "关注对象与大事" : new + grown == 0 ? "上次看过之后没有变化" : "上次看过之后：" + [new > 0 ? "新 \(new) 件" : nil, grown > 0 ? "变大 \(grown) 件" : nil].compactMap { $0 }.joined(separator: "，"))
                .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 8)
            Picker("排序", selection: $showLatest) {
                Text("要闻").tag(false)
                Text("最新").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
            .help("要闻按报道家数、一档媒体、大事和时间排，每 5 行留 1 行给最新进展，第 7 行留给平时报道少的对象；最新只按时间排")
        }
        .padding(.horizontal, 20).padding(.top, 8)
    }
}

/// Shown for a few seconds after a correction.
struct UndoBar: View {
    let item: RowFeedback
    let undo: () -> Void
    var body: some View {
        HStack(spacing: 10) {
            Text(item.kind == .notTopic ? "已记下：不是「\(item.topicName ?? "")」的事" : "已隐藏这件事").lineLimit(1)
            Button("撤销", action: undo).buttonStyle(.borderless)
        }
        .font(.system(size: 12))
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.primary.opacity(0.1), lineWidth: 0.5))
        .padding(.bottom, 12)
    }
}

struct WorldView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var store: EventStore
    @State private var showCameras = false
    static let followScopes = ["关注", "大事"]
    static let scopes = ["热点", "综合", "最新", "国内", "国际", "政治", "财经", "科技", "文娱", "体育", "灾害"]
    var scopeTitle: String {
        guard store.filter.hasPrefix("topic:") else { return store.filter }
        return scopeTopic?.name ?? "关注"
    }
    var scopeTopic: FollowTopic? { store.topics.first { "topic:" + $0.id == store.filter } }
    var isFollowScope: Bool { Self.followScopes.contains(store.filter) || store.filter.hasPrefix("topic:") }
    var rows: [WorldEvent] {
        if store.filter == "关注" { return store.showLatest ? store.latestRows : store.changedRows + store.earlierRows }
        if store.filter == "大事" { return store.follow.majors }
        if store.filter.hasPrefix("topic:") { return store.topicRows(String(store.filter.dropFirst(6))) }
        let raw = store.rawEvents
        if store.filter == "热点" { return hotEvents(raw + store.leadEvents, now: store.rotationDate, filter: store.newsFilter) }
        let personal = store.newsFilter.mode == .personal
        let events = collapsedStories(personal || store.newsFilter.eventsOnly ? uniqueNewsEvents(applyNewsFilter(raw, filter: store.newsFilter), mergeTopics: false, now: store.rotationDate) : mergedEvents(raw))
        if store.filter == "综合" {
            let pool = digestPool(raw, now: store.rotationDate, filter: store.newsFilter)
            let page = rotationEvents(pool, at: store.rotationDate).events
            let ids = Set(page.map(\.id))
            return page + pool.filter { !ids.contains($0.id) }
        }
        if store.filter == "最新" { return balancedByOrigin(events, ratio: DomesticShare.selected.ratio) }
        return events.filter { event in
            switch store.filter {
            case "国内": return event.isDomestic
            case "国际": return !event.isDomestic && !event.disaster
            default: return event.category.rawValue == store.filter
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if !store.translationStatus.hasPrefix("中文自动翻译已开启"), !store.translationStatus.hasPrefix("正在") { translationNotice }
            Divider()
            content
        }
        .frame(minWidth: 350, maxWidth: .infinity, minHeight: 350, maxHeight: .infinity)
        .environment(\.locale, Locale(identifier: "zh_CN"))
        .translationTask(store.translationConfiguration) { session in
            await store.prepareChinese(using: session)
        }
    }

    var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center) {
                Text("世界动态").font(.system(size: 22, weight: .bold))
                Spacer()
                Group {
                    Button { showCameras.toggle() } label: {
                        Image(systemName: showCameras ? "newspaper" : "video").frame(width: 28, height: 28)
                    }
                    .help(showCameras ? "返回新闻" : "城市实景").accessibilityLabel(showCameras ? "返回新闻" : "城市实景")
                    if store.refreshing {
                        ProgressView().controlSize(.small).frame(width: 28, height: 28)
                    } else {
                        Button { store.checkNow() } label: {
                            Image(systemName: "arrow.clockwise").frame(width: 28, height: 28)
                        }
                        .help("立即检查更新").accessibilityLabel("立即检查更新")
                    }
                    Button { store.showSources = true } label: {
                        Image(systemName: "gearshape").frame(width: 28, height: 28)
                    }
                    .help("设置").accessibilityLabel("设置")
                }
                .buttonStyle(.borderless).font(.system(size: 14)).foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    HStack(spacing: 5) {
                        if needsAttention(now: context.date) { Circle().fill(Color.orange).frame(width: 6, height: 6) }
                        Text(statusText(now: context.date) + (store.newsFilter.mode == .personal ? " · 个性新闻" : ""))
                    }
                }
                .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                .help(store.extraWarning.map { $0.reason + "。详情见设置 → 关注对象。" } ?? "")
                Spacer(minLength: 8)
                Menu {
                    Section("新闻过滤") {
                        Picker("新闻过滤", selection: Binding(get: { store.newsFilter.mode }, set: { mode in
                            var value = store.newsFilter; value.mode = mode; store.setNewsFilter(value)
                        })) {
                            ForEach(NewsFilterMode.allCases, id: \.self) { Text($0.title).tag($0) }
                        }.pickerStyle(.inline)
                        Toggle("只看事件类新闻", isOn: Binding(get: { store.newsFilter.eventsOnly }, set: { on in
                            var value = store.newsFilter; value.eventOnly = on; store.setNewsFilter(value)
                        }))
                    }
                    Section("关注") {
                        Picker("关注", selection: $store.filter) {
                            Text("关注对象与大事").tag("关注")
                            Text("只看大事").tag("大事")
                            ForEach(store.topics) { Text($0.name).tag("topic:" + $0.id) }
                        }
                        .pickerStyle(.inline).labelsHidden()
                    }
                    Section("全部新闻") {
                    Picker("范围", selection: $store.filter) {
                        ForEach(Self.scopes, id: \.self) { Text($0).tag($0) }
                    }
                    .pickerStyle(.inline).labelsHidden()
                    }
                } label: {
                    Text("\(scopeTitle) · \(rows.count) 条").font(.system(size: 12, weight: .medium))
                }
                .menuStyle(.button).buttonStyle(.borderless).fixedSize()
                .accessibilityLabel("新闻范围")
            }
        }
        .padding(.horizontal, 20).padding(.top, 2).padding(.bottom, 12)
    }

    var translationNotice: some View {
        HStack(spacing: 8) {
            Image(systemName: "character.bubble").foregroundStyle(.secondary)
            Text(store.translationStatus).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if !store.translating { Button("启用中文") { store.prepareChinese() }.controlSize(.small) }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.horizontal, 12).padding(.bottom, 10)
    }

    @ViewBuilder var content: some View {
        if showCameras {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                CameraGrid(cities: store.selectedCities, frames: store.cameraManifests.mapValues(\.frames), index: Int(context.date.timeIntervalSince1970 / 60))
                    .padding(12)
            }
        } else if rows.isEmpty, store.stories != nil, let topic = scopeTopic, topic.majorOnly {
            NoMajorNewsView(name: topic.name) { store.showSources = true }
        } else if rows.isEmpty && isFollowScope {
            ContentUnavailableView {
                Label(store.stories == nil ? "正在整理关注对象的报道" : store.filter == "大事" ? "过去 24 小时没有达到门槛的大事" : "暂无关注对象的报道", systemImage: "scope")
            } description: {
                Text(store.stories == nil ? "首次启动需要抓取按主题补全的来源并聚类，约需几分钟。" : "关注对象可在设置中增删；大事门槛可调为宽松。")
            } actions: {
                Button("调整关注对象") { store.showSources = true }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if rows.isEmpty {
            ContentUnavailableView {
                if store.newsFilter.mode == .personal || store.newsFilter.eventsOnly { Label("没有符合条件的新闻", systemImage: "line.3.horizontal.decrease.circle") }
                else if store.refreshing { Label("正在获取新闻", systemImage: "antenna.radiowaves.left.and.right") }
                else if store.enabledSources.isEmpty { Label("尚未选择来源", systemImage: "newspaper") }
                else if store.healthyCount == 0 { Label("暂时无法连接", systemImage: "wifi.exclamationmark") }
                else { Label("暂无报道", systemImage: "globe.asia.australia") }
            } description: {
                Text(store.newsFilter.mode == .personal || store.newsFilter.eventsOnly ? "请调整新闻过滤设置。" : store.enabledSources.isEmpty ? "在设置中启用至少一个来源。" : store.healthyCount == 0 && !store.refreshing ? "请检查网络后重试。" : "新闻最多保留最新 100 条（地震与灾害另计）；新闻最长三天，灾害最长七天。")
            } actions: {
                if store.newsFilter.mode == .personal || store.newsFilter.eventsOnly { Button("调整过滤") { store.showSources = true } }
                else if store.enabledSources.isEmpty { Button("打开设置") { store.showSources = true } }
                else if !store.refreshing { Button("重新连接") { Task { await store.refresh() } } }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            if store.filter == "热点", let surging = store.stories?.surging, !surging.isEmpty {
                Text("飙升：" + surging.joined(separator: " · "))
                    .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.top, 8)
            }
            let shown = Array(rows.prefix(isFollowScope ? 300 : retainedNewsLimit))
            if store.filter == "关注" {
                let changes = store.latestRows.compactMap { store.changes[$0.id] }, grown = changes.filter(\.isGrowth).count
                FollowBar(new: changes.count - grown, grown: grown, compared: store.hasBaseline, showLatest: $store.showLatest)
            }
            if store.filter.hasPrefix("topic:") {
                let live = shown.filter { $0.historyOutlets == nil }.count
                TopicSummary(name: scopeTitle, live: live, older: shown.count - live, majorOnly: scopeTopic?.majorOnly == true)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(daySections(shown), id: \.label) { section in
                        if let label = section.label.nilIfEmpty {
                            Text(label).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                                .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 2)
                        }
                        ForEach(section.rows) { event in
                            EventRow(event: event, members: event.storyOutlets == nil && event.flashCount == nil ? [] : store.storyMembers(event), change: store.change(event), topics: store.topics,
                                     feedback: isFollowScope && !event.disaster ? { store.addFeedback(event, kind: $0, topic: $1) } : nil,
                                     translate: { store.translateMembers($0) })
                                .transition(reduceMotion ? .opacity : .asymmetric(insertion: .move(edge: .top).combined(with: .opacity), removal: .opacity))
                        }
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 8)
                .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.48, dampingFraction: 0.92), value: shown.map(\.id))
            }
            .clipped()
            .overlay(alignment: .bottom) { if let item = store.undoable { UndoBar(item: item) { store.undoFeedback(item.id) } } }
        }
    }

    /// Topic pages group rows under 今天／昨天／date headings, 要闻 by whether they changed since the last look; other lists
    /// are one unlabeled section.
    func daySections(_ shown: [WorldEvent]) -> [(label: String, rows: [WorldEvent])] {
        if store.filter == "关注" && !store.showLatest && store.hasBaseline {
            let changed = min(store.changedRows.count, shown.count)
            return [("上次看过之后", Array(shown[..<changed])), ("之前看过的", Array(shown[changed...]))].filter { !$0.1.isEmpty }
        }
        guard store.filter.hasPrefix("topic:") else { return [("", shown)] }
        var sections: [(label: String, rows: [WorldEvent])] = []
        for row in shown {
            let label = dayLabel(row.storyFirstDate ?? row.date ?? Date())
            if sections.last?.label == label { sections[sections.count - 1].rows.append(row) } else { sections.append((label, [row])) }
        }
        return sections
    }

    func statusText(now: Date) -> String {
        if store.refreshing { return "正在检查更新…" }
        if store.enabledSources.isEmpty { return "未启用来源" }
        guard let date = store.lastCheck else { return store.feeds.isEmpty ? "等待连接" : "显示上次缓存" }
        // A failing topic search leaves holes in the list that the fixed sources' count does not show.
        if let warning = store.extraWarning { return "\(shortTimeLabel(date)) 已检查 · \(warning.text)" }
        return "\(shortTimeLabel(date)) 已检查 · \(store.healthyCount)/\(store.enabledSources.count) 个来源"
    }
    func needsAttention(now: Date) -> Bool {
        guard !store.refreshing, !store.enabledSources.isEmpty, let last = store.lastCheck else { return false }
        return store.healthyCount < store.enabledSources.count || store.extraWarning != nil || now.timeIntervalSince(last) > store.interval * 3
    }
}

struct KeywordFlow: Layout {
    var spacing: CGFloat = 6
    func positions(_ subviews: Subviews, width: CGFloat) -> (points: [CGPoint], height: CGFloat) {
        var points: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            points.append(CGPoint(x: x, y: y))
            x += size.width + spacing; rowHeight = max(rowHeight, size.height)
        }
        return (points, y + rowHeight)
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 300
        return CGSize(width: width, height: positions(subviews, width: width).height)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let points = positions(subviews, width: bounds.width).points
        for (index, subview) in subviews.enumerated() {
            subview.place(at: CGPoint(x: bounds.minX + points[index].x, y: bounds.minY + points[index].y), proposal: .unspecified)
        }
    }
}

struct NewsFilterSection: View {
    @ObservedObject var store: EventStore
    @State private var followedInput = ""
    @State private var blockedInput = ""
    private var enabledIDs: Set<String> { Set(NewsSource.all.map(\.id)).subtracting(store.disabled) }
    private var selectedCount: Int { enabledIDs.subtracting(store.newsFilter.excludedSources).count }
    private func update(_ change: (inout NewsFilter) -> Void) {
        var value = store.newsFilter
        change(&value)
        store.setNewsFilter(value)
    }
    private func addKeyword(_ followed: Bool) {
        let input = followed ? followedInput : blockedInput
        let word = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty else { return }
        let current = followed ? store.newsFilter.followed : store.newsFilter.blocked
        guard current.count < 50 else { return }
        update { filter in
            if followed { filter.followed.append(word) } else { filter.blocked.append(word) }
        }
        if followed { followedInput = "" } else { blockedInput = "" }
    }
    private func keywordEditor(_ title: String, followed: Bool) -> some View {
        let words = followed ? store.newsFilter.followed : store.newsFilter.blocked
        let input = followed ? $followedInput : $blockedInput
        return VStack(alignment: .leading, spacing: 7) {
            Text(title).fontWeight(.medium)
            HStack(spacing: 8) {
                TextField("输入关键词", text: input).textFieldStyle(.roundedBorder).onSubmit { addKeyword(followed) }
                    .accessibilityLabel(title)
                Button("添加") { addKeyword(followed) }
                    .disabled(words.count >= 50 || input.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("添加\(title)")
            }
            if !words.isEmpty {
                KeywordFlow {
                    ForEach(words, id: \.self) { word in
                        Button {
                            update { filter in
                                if followed { filter.followed.removeAll { $0 == word } } else { filter.blocked.removeAll { $0 == word } }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Text(word).lineLimit(1).truncationMode(.tail).frame(maxWidth: 270)
                                Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                            }
                            .font(.system(size: 11)).padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Color.primary.opacity(0.08), in: Capsule())
                        }
                        .buttonStyle(.plain).help("删除\(word)").accessibilityLabel("删除\(title)：\(word)")
                    }
                }
            }
            Text("最多 50 个").font(.caption).foregroundStyle(.secondary)
        }
    }
    var body: some View {
        Section {
            Picker("新闻过滤", selection: Binding(get: { store.newsFilter.mode }, set: { mode in update { $0.mode = mode } })) {
                ForEach(NewsFilterMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            Toggle(isOn: Binding(get: { store.newsFilter.eventsOnly }, set: { on in update { $0.eventOnly = on } })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("只看事件类新闻")
                    Text("只保留「某地发生了某事」式的报道，排除访谈、评论、解读、特写、预告与软文；按标题规则判断，可能有误差").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            if store.newsFilter.mode == .personal {
                VStack(alignment: .leading, spacing: 8) {
                    Text("领域").fontWeight(.medium)
                    LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], alignment: .leading, spacing: 8) {
                        ForEach(NewsCategory.allCases, id: \.rawValue) { category in
                            Toggle(category.rawValue, isOn: Binding(get: { !store.newsFilter.excludedCategories.contains(category.rawValue) }, set: { on in
                                update { filter in
                                    if on { filter.excludedCategories.remove(category.rawValue) } else { filter.excludedCategories.insert(category.rawValue) }
                                }
                            }))
                        }
                    }
                }
                DisclosureGroup("来源（已选 \(selectedCount)/\(NewsSource.all.count)）") {
                    HStack {
                        Button("全选") { update { $0.excludedSources.subtract(enabledIDs) } }
                        Button("全不选") { update { $0.excludedSources.formUnion(enabledIDs) } }
                    }.padding(.vertical, 4)
                    ForEach(NewsSource.all) { source in
                        Toggle(isOn: Binding(get: { !store.newsFilter.excludedSources.contains(source.id) && !store.disabled.contains(source.id) }, set: { on in
                            update { filter in
                                if on { filter.excludedSources.remove(source.id) } else { filter.excludedSources.insert(source.id) }
                            }
                        })) {
                            HStack {
                                Text(source.name)
                                if store.disabled.contains(source.id) { Text("已停止抓取").font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                        .disabled(store.disabled.contains(source.id))
                    }
                }
                keywordEditor("关注关键词", followed: true)
                Toggle("只看含关注关键词的新闻", isOn: Binding(get: { store.newsFilter.followOnly }, set: { on in update { $0.followOnly = on } }))
                keywordEditor("屏蔽关键词", followed: false)
            }
        } header: { Text("新闻过滤") } footer: {
            Text("事件过滤按标题识别访谈、评论和介绍，可能有误判；关注关键词可保留匹配报道，屏蔽关键词优先。过滤不影响地图。")
                .foregroundStyle(.secondary)
        }
    }
}

/// The line above a topic page.
struct TopicSummary: View {
    let name: String
    let live: Int
    let older: Int
    let majorOnly: Bool
    var body: some View {
        Text(name + (majorOnly ? "（只收重大新闻）" : "") + "：3 天内 \(live) 件" + (older > 0 ? "，更早 \(older) 件" + (majorOnly ? "" : "（保留两周）") : "") + (majorOnly ? "" : "，按首报时间倒序"))
            .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.top, 8)
    }
}

/// An empty page of a star that keeps only major news: that is the usual state, not a fault.
struct NoMajorNewsView: View {
    let name: String
    let adjust: () -> Void
    var body: some View {
        ContentUnavailableView {
            Label("近两周没有\(name)的重大新闻", systemImage: "scope")
        } description: {
            Text("代言、行程、晒照这类小事不收，可在设置里改。")
        } actions: {
            Button("调整关注对象", action: adjust)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 关注对象 settings: each topic's name and aliases, the big-event gate and the extra sources.
struct FollowTopicsSection: View {
    @ObservedObject var store: EventStore
    @State private var newName = ""
    @State private var newAliases = ""
    private var topicFeedStatus: String {
        let statuses = store.topicSources.compactMap { store.extraStatus[$0.id] }
        guard store.topicFeedsEnabled else { return "已关闭：只用固定来源里的报道" }
        guard !statuses.isEmpty else { return "每个对象一个中文、一个英文 Google 新闻搜索，约 12 分钟轮询一次" }
        let failing = statuses.filter { $0.error != nil }.count
        let latest = statuses.compactMap(\.fetched).max()
        return "\(store.topicSources.count) 个搜索，已抓取 \(statuses.count) 个" + (failing > 0 ? "，\(failing) 个失败" : "") + (latest.map { "，\(shortTimeLabel($0)) 更新" } ?? "")
    }
    private var sinaStatus: String {
        guard store.sinaEnabled else { return "已关闭" }
        guard let status = store.extraStatus[NewsSource.sina.id] else { return "只收提到关注对象、又不是行情跳动的快讯" }
        if let error = status.error { return "连接失败：\(error)" }
        return "最近一次收下 \(status.count) 条" + (status.fetched.map { " · \(shortTimeLabel($0)) 更新" } ?? "")
    }
    private func add() {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, store.topics.count < FollowTopic.limit else { return }
        let aliases = splitAliases(newAliases)
        store.setTopics(store.topics + [FollowTopic(id: "t-" + UUID().uuidString.prefix(8).lowercased(), name: name, aliases: aliases.isEmpty ? [name] : aliases)])
        newName = ""; newAliases = ""
    }
    var body: some View {
        Section {
            ForEach(store.topics) { topic in
                TopicEditor(topic: topic, count: store.follow.byTopic[topic.id]?.count ?? 0,
                            save: { updated in store.setTopics(store.topics.map { $0.id == updated.id ? updated : $0 }) },
                            delete: { store.setTopics(store.topics.filter { $0.id != topic.id }) })
                .id(topic)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("添加关注对象").fontWeight(.medium)
                TextField("名称，例如 特斯拉", text: $newName).textFieldStyle(.roundedBorder).onSubmit(add)
                TextField("别名，用逗号分隔，例如 特斯拉, Tesla, Cybertruck", text: $newAliases).textFieldStyle(.roundedBorder).onSubmit(add)
                HStack {
                    Button("添加", action: add).disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty || store.topics.count >= FollowTopic.limit)
                    Spacer()
                    Button("恢复预置的 \(FollowTopic.presets.count) 个") { store.setTopics(FollowTopic.presets) }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Picker("大事门槛", selection: Binding(get: { store.majorLevel }, set: { store.setMajorLevel($0) })) {
                    ForEach(MajorLevel.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                Text("不在关注清单里的事，达到门槛才显示：" + store.majorLevel.detail + "。同一事件按独立媒体计数。").font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Toggle(isOn: Binding(get: { store.topicFeedsEnabled }, set: { store.setTopicFeeds($0) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("按主题补全来源")
                    Text(topicFeedStatus).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: Binding(get: { store.sinaEnabled }, set: { store.setSina($0) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("新浪财经 7×24 快讯")
                    Text(sinaStatus).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
        } header: { Text("关注对象") } footer: {
            Text("关注列表只收事实报道：评论、访谈、周报和展会类软新闻不收；行情跳动默认不收。只有一家媒体报道时，须是通讯社、主流媒体或官方来源；措辞未经证实的标「据报道」。最多 \(FollowTopic.limit) 个对象。")
                .foregroundStyle(.secondary)
        }
    }
}

func splitAliases(_ text: String) -> [String] {
    var seen = Set<String>()
    return text.components(separatedBy: CharacterSet(charactersIn: ",，、;；\n")).map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
}

struct TopicEditor: View {
    let topic: FollowTopic
    let count: Int
    let save: (FollowTopic) -> Void
    let delete: () -> Void
    @State private var name: String
    @State private var aliases: String
    init(topic: FollowTopic, count: Int, save: @escaping (FollowTopic) -> Void, delete: @escaping () -> Void) {
        self.topic = topic; self.count = count; self.save = save; self.delete = delete
        _name = State(initialValue: topic.name)
        _aliases = State(initialValue: topic.aliases.joined(separator: ", "))
    }
    private var edited: FollowTopic {
        var updated = topic
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { updated.name = trimmed }
        let list = splitAliases(aliases)
        if !list.isEmpty, list != topic.aliases { updated.aliases = list; updated.fillQueries() }
        return updated
    }
    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 6) {
                TextField("名称", text: $name).textFieldStyle(.roundedBorder).onSubmit { save(edited) }
                TextField("别名，用逗号分隔", text: $aliases, axis: .vertical).textFieldStyle(.roundedBorder).lineLimit(1...4).onSubmit { save(edited) }
                if !topic.pairs.isEmpty {
                    Text("另含共现规则：" + topic.pairs.map { $0.prefix(3).joined(separator: "/") + "…" }.joined(separator: " 与 ") + " 同时出现也算").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Text("补全搜索：\(topic.queryZH) ｜ \(topic.queryEN)").font(.system(size: 11)).foregroundStyle(.secondary).textSelection(.enabled)
                Picker("灵敏度", selection: Binding(get: { topic.sensitivity }, set: { value in var updated = topic; updated.sensitivity = value; save(updated) })) {
                    ForEach(TopicSensitivity.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Text(topic.sensitivity.detail + (topic.majorOnly ? "。对象页显示全部重大新闻。" : "。对象页始终显示全部。")).font(.system(size: 11)).foregroundStyle(.secondary)
                Toggle("只收重大新闻", isOn: Binding(get: { topic.majorOnly }, set: { on in var updated = topic; updated.majorOnly = on; save(updated) }))
                Text("只收本人的生死伤病、结婚离婚、官司处罚、退出复出、新专辑、世界巡演、演出取消或事故；代言、行程、晒照、综艺不收，传闻等有回应才收。按标题判断，可能有误。适合明星和主播。")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Toggle("显示股价与指数涨跌", isOn: Binding(get: { topic.showTicks }, set: { on in var updated = topic; updated.showTicks = on; save(updated) }))
                Toggle("不看足球报道", isOn: Binding(get: { topic.hideFootball }, set: { on in var updated = topic; updated.hideFootball = on; save(updated) }))
                HStack {
                    Button("保存修改") { save(edited) }.disabled(edited == topic)
                    Spacer()
                    Button("删除", role: .destructive, action: delete)
                }
            }
            .padding(.vertical, 4)
        } label: {
            HStack {
                Text(topic.name)
                if topic.majorOnly { Text("只收重大").font(.system(size: 11)).foregroundStyle(Color.accentColor) }
                if topic.sensitivity != .auto { Text(topic.sensitivity.title).font(.system(size: 11)).foregroundStyle(Color.accentColor) }
                Spacer()
                Text("3 天内 \(count) 件").font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }
}

/// Corrections made from a row's context menu, newest first, each of which can be undone.
struct FeedbackSection: View {
    let feedback: [RowFeedback]
    let undo: (String) -> Void
    var body: some View {
        Section {
            DisclosureGroup("行内反馈（\(feedback.count) 条）") {
                ForEach(feedback.suffix(50).reversed()) { item in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(readingTitle(item.title)).lineLimit(2)
                            Text((item.kind == .notTopic ? "不是「\(item.topicName ?? "")」的事" : item.kind.title) + " · \(item.outlets) 家 · \(shortTimeLabel(item.date))")
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("撤销") { undo(item.id) }.accessibilityLabel("撤销：\(readingTitle(item.title))")
                    }
                }
            }
        } footer: {
            Text("右键关注列表里的一行可以反馈。只影响那一件事，不会推广成规则；记录只存在本机，供以后调整规则。").foregroundStyle(.secondary)
        }
    }
}

struct SettingsView: View {
    @ObservedObject var store: EventStore
    var body: some View {
        VStack(spacing: 0) {
            Form {
                FollowTopicsSection(store: store)
                if !store.feedback.isEmpty { FeedbackSection(feedback: store.feedback, undo: store.undoFeedback) }
                Section {
                    Picker("显示方式", selection: Binding(get: { store.widgetDisplayMode }, set: { store.setWidgetDisplayMode($0) })) {
                        ForEach(NewsDisplayMode.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Picker("国内新闻占比", selection: Binding(get: { DomesticShare.selected }, set: { store.setDomesticShare($0) })) {
                        ForEach(DomesticShare.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                } header: { Text("小组件") } footer: {
                    Text((store.widgetDisplayMode == .followed ? "只显示关注对象的报道和达到门槛的大事，按要闻排序，每 5 行留 1 行给最新进展，第 7 行留给平时报道少的对象；由 App 计算，App 两小时未运行时改用关键词匹配。" : store.widgetDisplayMode == .latest ? "按报道时间排列，新报道出现在最上方。" : store.widgetDisplayMode == .rotation ? "混合不同领域的近期报道并定时轮换，轮换不代表新发布。" : "热点按报道同一事件的媒体数排序，由 App 计算；App 未运行时组件按最新优先显示。")
                         + "北京时间白天国内发稿集中，「均衡」时国内新闻约占三分之一、「少」约占五分之一，超出的顺延到后面，不会丢弃；同时作用于应用里的「最新」列表。")
                        .foregroundStyle(.secondary)
                }
                NewsFilterSection(store: store)
                Section("更新") {
                    Picker("检查间隔", selection: Binding(get: { store.interval }, set: { store.setInterval($0) })) {
                        Text("1 分钟").tag(60.0); Text("3 分钟").tag(180.0); Text("5 分钟").tag(300.0)
                    }
                }
                Section("翻译") {
                    LabeledContent("中英翻译") {
                        Text(store.translationStatus).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                    }
                    if store.translationsLeft > 0 {
                        LabeledContent("还没翻译") {
                            Text("\(store.translationsLeft) 条" + (store.translationPaused ? " · 低电量或过热，只翻正在显示的" : "")).foregroundStyle(.secondary)
                        }
                    }
                    Toggle("用本机 AI 模型翻译", isOn: Binding(get: { store.modelEnabled }, set: { store.setModelEnabled($0) }))
                    Text("平时不占内存，只在翻译时用约 5 GB，翻完就释放。不需要一直开着任何窗口；窗口没在用时，最多约每 30 分钟翻一次。Ollama 没运行时自动用苹果翻译。")
                        .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    LabeledContent("模型状态") { Text(store.modelStatus).foregroundStyle(.secondary).multilineTextAlignment(.trailing) }
                    Button("准备本机翻译语言") { store.prepareChinese() }
                }
                Section {
                    Picker("地图范围", selection: Binding(get: { MapRegion.selected }, set: { store.setMapRegion($0) })) {
                        ForEach(MapRegion.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    ForEach([("mapEarthquakes", "地震", "USGS，24 小时内 M6.0 及以上"),
                             ("mapCyclones", "台风", "GDACS，仅显示仍活跃的气旋；虚线为约未来 12 小时路径"),
                             ("mapDisasters", "洪水与火山", "GDACS，进行中或 3 天内的红／橙预警"),
                             ("mapConflicts", "持续冲突地区", "UCDP 月度有组织暴力记录为底图，叠加近 48 小时新闻；最多显示 15 国"),
                             ("mapNight", "昼夜分界", "按条目时间在本地计算"),
                             ("mapISS", "国际空间站", "wheretheiss.at，按条目时间估算位置")], id: \.0) { key, label, detail in
                        Toggle(isOn: Binding(get: { WorldPreferences.enabled(key) }, set: { store.setMapLayer(key, enabled: $0) })) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(label)
                                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    let baseline = MapLayerStore.shared.ongoing()
                    LabeledContent("冲突数据月份", value: baseline.monthLabel + (baseline.isRecent(at: Date()) ? "（月度发布）" : "（已过期，暂停底图）"))
                    Link("UCDP Candidate Events Dataset · CC BY 4.0", destination: OngoingConflictSnapshot.source)
                        .font(.caption)
                    Text("Hegre 等（2020）。颜色表示所在国有冲突活动，不代表全国都是战区或实时战线。数据存在发布滞后；深浅综合月度记录与新闻评分，由本应用分级。")
                        .font(.caption).foregroundStyle(.secondary)
                } header: { Text("世界地图") }
                Section {
                    Picker("抓取间隔", selection: Binding(get: { store.cameraInterval }, set: { store.setCameraInterval($0) })) {
                        ForEach([5, 10, 15, 30], id: \.self) { Text("\($0) 分钟").tag(Double($0 * 60)) }
                    }
                    Toggle("SkylineWebcams 预览图", isOn: Binding(get: { store.skylineCameras }, set: { store.setSkylineCameras($0) }))
                    ForEach(store.selectedCities + CameraCity.all.filter { !store.cameraCities.contains($0.id) }) { city in
                        VStack(alignment: .leading, spacing: 8) {
                            cameraCityRow(city)
                            DisclosureGroup {
                                if let sources = store.cameraSources[city.id], !sources.isEmpty {
                                    ForEach(sources) { source in cameraSourceRow(source) }
                                } else {
                                    Text("暂无固定来源，选择城市后自动搜索镜头。")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            } label: {
                                Text("来源（\(store.cameraSources[city.id]?.count ?? 0)）")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            .accessibilityLabel("\(city.name)来源")
                        }
                    }
                    Button(store.cameraRefreshing ? "正在重新检测…" : "立即重新检测") {
                        Task { await store.refreshCameras(force: true) }
                    }
                    .disabled(store.cameraRefreshing || store.cameraCities.isEmpty)
                } header: { Text("城市实景") } footer: {
                    Text("已选 \(store.cameraCities.count)/4 座城市，最多选择 4 座，可上下调整显示顺序。画面为定时截图轮播；来源失效时自动尝试其他候选，全部失败则保留旧图。首次画面待验证，后续比较确认是否变化。SkylineWebcams 仅供个人查看，点击打开 SkylineWebcams 原页面。").foregroundStyle(.secondary)
                }
                Section {
                    ForEach(NewsSource.all) { source in
                        Toggle(isOn: Binding(get: { !store.disabled.contains(source.id) }, set: { _ in store.toggle(source) })) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(source.name)
                                sourceDetail(source).font(.system(size: 11))
                            }
                        }
                    }
                } header: { Text("来源") } footer: {
                    Text("新闻最多保留最新 100 条（地震与灾害另计）；新闻最长三天，灾害最长七天。小组件的实际刷新时刻由 macOS 决定。停止抓取会同时影响地图；只想不显示某个来源请用「新闻过滤」。").foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
        }
        .frame(width: 440).frame(minHeight: 420, idealHeight: 620)
    }
    private func cameraCityRow(_ city: CameraCity) -> some View {
        HStack {
            Toggle(isOn: Binding(get: { store.cameraCities.contains(city.id) }, set: { _ in store.toggleCity(city) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(city.name)
                    if let manifest = store.cameraManifests[city.id] {
                        if let error = manifest.error { Text(error).foregroundStyle(.orange).font(.caption) }
                        else if let date = manifest.fetchedAt { Text("\(shortTimeLabel(date)) 成功获取").foregroundStyle(.secondary).font(.caption) }
                    } else { Text("等待获取实景截图").foregroundStyle(.secondary).font(.caption) }
                }
            }
            .accessibilityLabel(city.name)
            .disabled(!store.cameraCities.contains(city.id) && store.cameraCities.count >= 4)
            if let index = store.cameraCities.firstIndex(of: city.id) {
                Button { store.moveCity(city.id, direction: -1) } label: { Image(systemName: "chevron.up") }
                    .disabled(index == 0).accessibilityLabel("上移\(city.name)")
                Button { store.moveCity(city.id, direction: 1) } label: { Image(systemName: "chevron.down") }
                    .disabled(index == store.cameraCities.count - 1).accessibilityLabel("下移\(city.name)")
            }
        }
    }
    private func cameraSourceRow(_ source: CameraSource) -> some View {
        let record = store.cameraHealth[source.id] ?? CameraHealth()
        return Toggle(isOn: Binding(get: { !store.disabledCameras.contains(source.id) }, set: { store.setCameraSource(source, enabled: $0) })) {
            VStack(alignment: .leading, spacing: 3) {
                Text("\(source.platform.title) · \(source.title)").fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 5) {
                    Text(record.state.title)
                    if let changed = record.lastChanged {
                        Text("最近变化 \(shortTimeLabel(changed))")
                    } else { Text("尚未检测到变化") }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            .help(record.reason ?? source.page.absoluteString)
        }
        .disabled(source.platform == .skyline && !store.skylineCameras)
        .accessibilityLabel("\(source.platform.title)，\(source.title)，\(record.state.title)，\(record.lastChanged.map { "最近变化 " + shortTimeLabel($0) } ?? "尚未检测到变化")")
    }
    @ViewBuilder func sourceDetail(_ source: NewsSource) -> some View {
        if let error = store.errors[source.id], !store.disabled.contains(source.id) {
            Text(error).foregroundStyle(.orange)
        } else if let fetched = store.feeds[source.id]?.fetched {
            Text("\(source.detail) · \(shortTimeLabel(fetched)) 更新").foregroundStyle(.secondary)
        } else {
            Text(source.detail).foregroundStyle(.secondary)
        }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let store = EventStore()
    var panel: NSWindow!
    var item: NSStatusItem!
    var settingsWindow: NSWindow?
    var settingsRequest: AnyCancellable?
    func applicationDidFinishLaunching(_ notification: Notification) {
        panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 610), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        panel.title = "世界动态"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.delegate = self
        panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width: 350, height: 350)
        panel.level = .normal
        panel.contentView = NSHostingView(rootView: WorldView(store: store))
        if !panel.setFrameUsingName("WorldWatchDesktop") { resetPosition() }
        ensureVisible()
        panel.setFrameAutosaveName("WorldWatchDesktop")
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "globe.asia.australia", accessibilityDescription: "世界动态")
        let menu = NSMenu()
        menu.addItem(withTitle: "打开世界动态", action: #selector(show), keyEquivalent: "")
        menu.addItem(withTitle: "设置…", action: #selector(openSettings), keyEquivalent: ",")
        menu.addItem(withTitle: "隐藏窗口", action: #selector(hide), keyEquivalent: "")
        menu.addItem(withTitle: "重置位置", action: #selector(resetPosition), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "立即检查更新", action: #selector(refresh), keyEquivalent: "r")
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出世界动态", action: #selector(quit), keyEquivalent: "q")
        for entry in menu.items { entry.target = self }
        item.menu = menu
        panel.orderFrontRegardless()
        // "Since you last looked": see LookClock. Popovers and the settings window also take the focus for a moment.
        NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.store.leaveLook() }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.store.enterLook() }
        }
        store.start()
        store.startCameras()
        store.startMapLayers()
        // In-app "设置" buttons set showSources; present the standalone settings window instead of a sheet.
        settingsRequest = store.$showSources.filter { $0 }.receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.store.showSources = false
            self?.presentSettings()
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(woke), name: NSWorkspace.didWakeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        // 2.16: recompute right away only while the app is in use; save before sleep and on quit.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.store.appInUse = true }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.store.appInUse = false }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.store.leaveLook(); self?.store.saveNow(); self?.store.releaseModel() }
        }
        // The window keeps the focus when the lid closes on it. The screen going dark ends the look; only a lit screen can
        // begin one (the Mac also wakes for background work with the screen off, so didWake would not do).
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.store.leaveLook() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self, self.panel.isKeyWindow { self.store.enterLook() } }
        }
    }
    func applicationWillTerminate(_ notification: Notification) {
        store.leaveLook()
        store.saveNow()
        store.releaseModel()
    }
    func ensureVisible() {
        if !NSScreen.screens.contains(where: { $0.visibleFrame.insetBy(dx: -20, dy: -20).contains(panel.frame) }) { resetPosition() }
    }
    @objc func screensChanged() { ensureVisible() }
    @objc func show() { ensureVisible(); panel.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true) }
    @objc func hide() { panel.orderOut(nil) }
    @objc func openSettings() { presentSettings() }
    func presentSettings() {
        if settingsWindow == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(store: store)))
            window.title = "设置"
            window.styleMask = [.titled, .closable, .resizable]
            window.isReleasedWhenClosed = false
            window.setContentSize(NSSize(width: 440, height: 620))
            window.center()
            settingsWindow = window
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    @objc func resetPosition() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let f = screen.visibleFrame
        panel.setFrame(NSRect(x: f.maxX - 444, y: max(f.minY + 20, f.maxY - 634), width: 420, height: min(610, f.height - 40)), display: true)
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { show(); return true }
    func application(_ application: NSApplication, open urls: [URL]) { show() }
    @objc func refresh() { store.checkNow() }
    @objc func woke() { store.woke() }
    @objc func quit() { NSApp.terminate(nil) }
}

@main struct WorldWatchMain {
    @MainActor static func main() {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }
}
