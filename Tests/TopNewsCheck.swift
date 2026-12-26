import Foundation

// 要闻 checks (2.17): ranking, sensitivity, growth since the last look, row feedback, flash runs and the search warning.

private func require(_ condition: Bool, _ message: String) {
    if !condition { fflush(stdout); fatalError("FAIL: " + message) }
}

func topNewsChecks() throws {
    let now = Date(timeIntervalSince1970: 1_794_000_000)
    func row(_ id: String, _ topics: [String] = ["trump"], outlets: Int = 1, primary: Int = 0, major: Bool = false, hours: Double = 1, source: String = "gn-world", threads: [String]? = nil) -> WorldEvent {
        var e = WorldEvent(id: id, sourceID: source, title: "标题 \(id)", url: URL(string: "https://example.com/\(id)")!, date: now.addingTimeInterval(-hours * 3600),
                           timeKind: "发布", disaster: false, severity: nil, publisher: "某报")
        e.storyID = id; e.storyFirstDate = e.date
        e.storyOutlets = outlets >= 2 ? (0..<outlets).map { "媒体\($0)" } : nil
        e.followTopics = topics.isEmpty ? nil : topics
        e.primaryOutlets = primary; e.major = major ? true : nil; e.threadStoryIDs = threads
        return e
    }
    func past(_ topic: String, _ outlets: Int, _ count: Int, hours: Double = 48) -> [TopicHistoryItem] {
        (0..<count).map { i in
            let e = row("h-\(topic)-\(outlets)-\(i)", [topic], hours: hours)
            return TopicHistoryItem(event: e, topics: [topic], firstDate: e.date!, outlets: outlets)
        }
    }

    // Quiet topics: under six events a day over the days the history covers.
    let quiet = quietTopics(FollowTopic.presets, history: past("trump", 9, 60) + past("gem", 3, 2), now: now)
    require(quiet["trump"] == nil && quiet["gem"] == 1 && quiet["chenze"] == 0, "安静对象按每天件数算，没有历史的也算安静")

    // Ranking.
    func order(_ rows: [WorldEvent], _ quiet: [String: Double] = [:]) -> [String] { topNews(rows, quiet: quiet, now: now).map(\.id) }
    require(order([row("small", ["gem"], hours: 0.1), row("big", outlets: 20, primary: 5, hours: 6)], quiet) == ["big", "small"], "小对象的 1 家小事不排在大事件前")
    require(order([row("plain", outlets: 8), row("major", ["ukraine"], outlets: 8, major: true)]).first == "major", "同样家数，大事在前")
    require(order([row("a", outlets: 6), row("b", ["ukraine"], outlets: 6, primary: 5)]).first == "b", "同样家数，一档多的在前")
    require(order([row("old", outlets: 12, hours: 30), row("fresh", ["ukraine"], outlets: 6)]) == ["fresh", "old"], "时间衰减")
    require(order([row("huge", outlets: 230, primary: 7, hours: 30), row("today", ["ukraine"], outlets: 20, primary: 7, hours: 3)]).first == "today", "超大旧事件封顶")
    require(order([row("huge", outlets: 200, hours: 6), row("cap", ["ukraine"], outlets: 32, hours: 5)]).first == "cap", "32 家以上不再加分")
    var quake = row("quake", [], hours: 1); quake = WorldEvent(id: "quake", sourceID: "usgs", title: "M7.8", url: quake.url, date: quake.date, timeKind: "发生", disaster: true, severity: nil)
    quake.major = true
    require(order([row("x", outlets: 5), quake]).first == "quake", "强震没有家数也排在前")
    let crowd = (0..<8).map { row("t\($0)", outlets: 12, hours: 4) } + [row("other", ["nike"], outlets: 9, hours: 4)]
    require(order(crowd).firstIndex(of: "other")! <= 2, "一个对象不占满前几行")
    let mixed = (0..<12).map { row("w\($0)", ["o\($0)"], outlets: 30, hours: 5) } + [row("news", ["shenzhen"], outlets: 3, hours: 0.5)]
    require(order(mixed)[4] == "news", "第 5 行留给最新进展")
    // 2.17.3: what may take that place, and the two-outlet rows that move down.
    func titled(_ id: String, _ title: String, outlets: Int, primary: Int, hours: Double = 0.5, major: Bool = false) -> WorldEvent {
        let base = row(id, ["shenzhen"], outlets: outlets, primary: primary, major: major, hours: hours)
        var e = WorldEvent(id: id, sourceID: base.sourceID, title: title, url: base.url, date: base.date, timeKind: "发布", disaster: false, severity: nil, publisher: "某报")
        e.storyID = id; e.storyFirstDate = e.date; e.storyOutlets = base.storyOutlets; e.followTopics = base.followTopics; e.primaryOutlets = primary; e.major = base.major
        return e
    }
    let wide = Array(mixed.dropLast()), plain = "深圳冬日街景", action = "OpenAI announces a new model"
    require(order(wide + [titled("one", action, outlets: 1, primary: 1)])[4] == "one", "一档媒体加动作词可以占最新进展的位置")
    for (title, outlets, primary) in [(plain, 1, 1), (action, 1, 0), (action, 2, 0), (plain, 2, 0)] {
        require(order(wide + [titled("no", title, outlets: outlets, primary: primary)]).last == "no", "不够条件的新行按正常排序：\(outlets) 家 \(title)")
    }
    require(isThinRow(titled("a", plain, outlets: 2, primary: 0)) && !isThinRow(titled("b", action, outlets: 2, primary: 0)) && !isThinRow(titled("c", plain, outlets: 2, primary: 1))
            && !isThinRow(titled("d", plain, outlets: 3, primary: 0)) && !isThinRow(titled("e", plain, outlets: 2, primary: 0, major: true)), "只有 2 家、没有一档、标题没有动作词才降权")
    require(order([titled("thin", plain, outlets: 2, primary: 0, hours: 1), titled("solid", action, outlets: 2, primary: 0, hours: 10)]) == ["solid", "thin"], "降权的行排在后面，不隐藏")
    require(Set(order(mixed)) == Set(mixed.map(\.id)) && order(mixed) == order(mixed.reversed()) && order(mixed).count == mixed.count, "只改顺序，不丢行，结果与输入顺序无关")
    let busy = (0..<12).map { row("w\($0)", ["o\($0)"], outlets: 30, hours: 5) }
    require(order(busy + [row("jay", ["jaychou"], outlets: 2, hours: 9), row("gem", ["gem"], outlets: 2, hours: 10)], ["jaychou": 3.5, "gem": 0.6])[6] == "gem", "第 7 行留给最安静的对象")
    require(order(busy + [row("gem", ["gem"], outlets: 2, hours: 13)], ["gem": 0.6]).last == "gem", "安静对象超过 12 小时不再占位")
    let outside = (0..<6).map { row("m\($0)", [], outlets: 20, major: true, hours: 2) } + [row("own", ["nike"], outlets: 14, hours: 2)]
    require(order(outside).firstIndex(of: "own")! <= 4, "清单外的大事当作一组限制")
    require(topNews([], now: now).isEmpty, "空列表")
    func steady(_ ranked: [String], _ shown: [String]) -> [String] { steadyOrder(ranked.map { row($0) }, shown: shown).map(\.id) }
    require(steady(["c", "a", "new", "b"], ["a", "b", "c"]) == ["a", "new", "b", "c"], "正在看时不跳行，新行插入")
    require(steady(["n", "a"], ["a", "gone"]) == ["n", "a"] && steady(["b", "a"], []) == ["b", "a"], "新行可在最前，消失的行去掉，没有旧顺序时按排名")

    // Sensitivity, and lists saved before it existed.
    let key: [String: TopicSensitivity] = ["trump": .key, "nike": .major]
    require(!sensitivityAllows(row("a", outlets: 2), key) && sensitivityAllows(row("a", outlets: 3), key) && sensitivityAllows(row("a", major: true), key), "要点：3 家以上或大事")
    require(!sensitivityAllows(row("a", ["nike"], outlets: 9), key) && sensitivityAllows(row("a", ["nike", "ukraine"]), key) && sensitivityAllows(row("a", []), key), "只看大事；另一个对象放行时保留")
    let saved = Data(#"[{"id":"t-1","name":"旧对象","aliases":["旧"]},{"id":"t-2","name":"新值","aliases":["新"],"sensitivity":"later"},{"id":"t-3","name":"要点","aliases":["要"],"sensitivity":"key"}]"#.utf8)
    let decoded = try JSONDecoder().decode([FollowTopic].self, from: saved)
    require(decoded.map(\.sensitivity) == [.auto, .auto, .key], "旧清单与未知取值都能解码")
    require(try JSONDecoder().decode([FollowTopic].self, from: JSONEncoder().encode(decoded)) == decoded, "灵敏度存取一致")

    // Since the last look.
    var clock = LookClock(baseline: now, left: now)
    require(!clock.enter(now.addingTimeInterval(60)) && clock.baseline == now, "离开不满 30 分钟是同一次查看")
    clock.leave(now.addingTimeInterval(600))
    require(clock.isOpen(inUse: false, now: now.addingTimeInterval(900)) && !clock.isOpen(inUse: false, now: now.addingTimeInterval(2500)), "短暂离开仍算在看")
    require(clock.enter(now.addingTimeInterval(600 + 1800)) && clock.baseline == now.addingTimeInterval(600), "满 30 分钟是新的一次，基准取上次离开")
    var first = LookClock()
    require(!first.enter(now) && first.baseline == nil, "第一次使用没有基准")
    // 2.17.2: sleep, and glances of a few seconds. Times are minutes after the evening look began.
    func at(_ minutes: Double, _ seconds: Double = 0) -> Date { now.addingTimeInterval(minutes * 60 + seconds) }
    func evening() -> LookClock {   // looked for ten minutes; the screen went dark on the open window
        var c = LookClock(baseline: at(-600), left: at(-300))
        _ = c.enter(now); c.leave(at(10)); return c
    }
    var night = evening()
    night.leave(at(490))
    require(night.left == at(10) && night.enter(at(490, 20)) && night.baseline == at(10), "醒来后迟到的失焦不算离开，解锁后从睡前算")
    night = evening()
    require(night.enter(at(490)) && night.baseline == at(10), "不锁屏：亮屏时窗口仍在最前，从睡前算")
    night = evening()
    _ = night.enter(at(490)); night.leave(at(490, 1))
    require(night.left == at(10) && night.enter(at(490, 21)) && night.baseline == at(10), "亮屏 1 秒后锁屏，解锁后仍从睡前算")
    require(!night.enter(at(491)), "已在看时重复通知不算新的一次")
    var glance = evening()
    require(glance.enter(at(60)), "离开 50 分钟后瞥一眼")
    glance.leave(at(60, 3))
    require(glance.left == at(10) && glance.enter(at(100)) && glance.baseline == at(10), "只瞥 3 秒不算看过")
    glance.leave(at(100, 10))
    require(glance.left == at(100, 10), "停满 10 秒算看过")
    var reading = evening()
    for minute in stride(from: 15.0, through: 60, by: 5) {
        require(!reading.enter(at(minute)), "边看边点文章是同一次查看")
        reading.leave(at(minute, 1))
    }
    require(reading.baseline == at(-300) && reading.left == at(60, 1), "同一次查看里的短暂停留照常更新离开时间")
    var newcomer = LookClock()
    _ = newcomer.enter(now); newcomer.leave(at(0, 3))
    require(newcomer.left == nil && !newcomer.enter(at(60)) && newcomer.baseline == nil, "第一次使用只停 3 秒，不产生基准")
    func change(_ before: Int, _ after: Int, major: Bool = false, promoted: Double? = nil) -> RowChange? {
        var e = row("c", outlets: after, major: major); e.promotedAt = promoted.map { now.addingTimeInterval($0) }
        return rowChange(e, members: (0..<after).map { ("媒体\($0)", now.addingTimeInterval($0 < before ? -60 : 60)) }, since: now)
    }
    require(change(0, 2) == .new && change(2, 2) == nil, "新事件")
    require(change(3, 6) == .grown(from: 3) && change(2, 4) == nil && change(10, 19) == nil && change(10, 20) == .grown(from: 10), "至少 2 倍且多 3 家才算变大")
    require(change(5, 6, major: true, promoted: 30) == .becameMajor(from: 5) && change(5, 6, major: true, promoted: -30) == nil, "基准之后成为大事")
    require(rowChange(row("d", outlets: 2), members: [("甲", now.addingTimeInterval(-60)), ("甲", now.addingTimeInterval(60))], since: now) == nil, "同一家的后续报道不算")
    var copyA = WorldEvent(id: "topic-a-zh:1", sourceID: "topic-a-zh", title: "同一篇报道", url: URL(string: "https://example.com/1")!, date: now, timeKind: "发布", disaster: false, severity: nil, publisher: "某报")
    let copyB = WorldEvent(id: "topic-b-zh:1", sourceID: "topic-b-zh", title: "同一篇报道", url: URL(string: "https://example.com/2")!, date: now, timeKind: "发布", disaster: false, severity: nil, publisher: "某报")
    copyA.translatedTitle = "同一篇报道"
    let early = [copyB.id: StoryEntry(event: copyB, observedAt: now.addingTimeInterval(-3600))]
    let kept = updatedStoryIndex(early, with: [copyA], now: now)
    require(kept.count == 1 && kept[copyA.id]?.observedAt == now.addingTimeInterval(-3600), "去重换用另一份时保留较早的抓到时间")

    // Feedback.
    let two = row("f", ["nike", "trump"], outlets: 4)
    let nike = FollowTopic.presets.first { $0.id == "nike" }!
    let notNike = RowFeedback(two, kind: .notTopic, topic: nike, members: ["f", "g", "h"], date: now)
    func members(_ e: WorldEvent) -> [String] { e.id == "f" ? ["f", "g", "h"] : [e.id] }
    require(applyFeedback([two], [notNike], members: members).first?.followTopics == ["trump"], "只去掉那个对象")
    require(applyFeedback([row("f", ["nike"], outlets: 4)], [notNike], members: members).isEmpty, "没有别的对象时隐藏")
    require(applyFeedback([row("f", ["nike"], outlets: 9, major: true)], [notNike], members: members).first?.followTopics == nil, "仍是大事时保留，不带对象")
    require(applyFeedback([row("n", ["nike"])], [notNike], members: members).count == 1, "不影响这个对象的其他事")
    let unwanted = RowFeedback(two, kind: .unwanted, members: ["f", "g", "h"], date: now)
    require(applyFeedback([two, row("n", ["nike"])], [unwanted], members: members).map(\.id) == ["n"], "这类不想看只隐藏这一件")
    require(applyFeedback([row("new", ["nike"], outlets: 30)], [unwanted], members: { _ in ["new", "f", "g", "h"] + (0..<30).map { "x\($0)" } }).isEmpty, "事件换了编号、长大后仍认得")
    require(applyFeedback([row("big", ["nike"], outlets: 30)], [unwanted], members: { _ in ["big", "h"] + (0..<30).map { "x\($0)" } }).count == 1, "只混入一条旧标题的别的事件不受影响")
    require(applyFeedback([row("g", ["nike"])], [unwanted], members: { _ in ["g"] }, indexed: { $0 == "g" }).isEmpty, "部分标题过期后仍认得")
    require(applyFeedback([two], []).count == 1 && unwanted.outlets == 4 && unwanted.rowTopics == ["nike", "trump"] && notNike.topicName == "耐克", "记下当时的家数与对象")
    let restored = try JSONDecoder().decode([RowFeedback].self, from: JSONEncoder().encode([notNike, unwanted]))
    require(restored.map(\.kind) == [.notTopic, .unwanted] && restored[0].eventIDs == notNike.eventIDs, "反馈存取一致")

    // Flash runs.
    func flash(_ id: String, _ minutes: Double, _ topics: [String] = ["trump"]) -> WorldEvent { row(id, topics, hours: minutes / 60, source: "sina-7x24") }
    let run = flashRuns([flash("c", 41), flash("b", 50, ["trump", "mideast"]), flash("a", 60), flash("late", 35), flash("o", 55, ["nike"]), row("multi", outlets: 3), row("m", hours: 0.9)], topics: FollowTopic.presets)
    let joined = run.first { $0.flashCount != nil }
    require(run.count == 5 && joined?.id == "c" && joined?.flashCount == 3, "20 分钟内同一对象的快讯并为一行，显示最新一条")
    require(joined?.storyID == "a" && Set(joined?.threadStoryIDs ?? []) == ["b", "c"] && joined?.followTopics == ["trump", "mideast"], "编号沿用第一条")
    require(run.contains { $0.id == "late" && $0.flashCount == nil } && run.contains { $0.id == "o" }, "超过 20 分钟或别的对象不并")
    let flashFeedback = RowFeedback(joined!, kind: .unwanted, members: ["a", "b", "c"], date: now)
    require(applyFeedback([joined!], [flashFeedback], members: { _ in ["a", "b", "c"] }).isEmpty
            && applyFeedback([joined!], [flashFeedback], members: { _ in ["a", "b", "c", "d"] }).count == 1, "隐藏的快讯串来了新快讯会再出现")

    // Search warning.
    let searches = (0..<10).map { "topic-t\($0)-zh" }
    func status(failed: Int = 0, empty: Int = 0, minutesAgo: Double = 5) -> [String: ExtraFeedStatus] {
        Dictionary(uniqueKeysWithValues: searches.enumerated().map { ($1, ExtraFeedStatus(fetched: now.addingTimeInterval(-minutesAgo * 60), error: $0 < failed ? "超时" : nil, count: $0 < empty ? 0 : 3)) })
    }
    func warning(_ s: [String: ExtraFeedStatus], since: Date = now.addingTimeInterval(-86400), searches list: [String]? = nil) -> String? {
        extraFeedWarning(s, searches: list ?? searches, interval: 1800, sina: true, watchingSince: since, now: now)?.text
    }
    require(warning(status()) == nil && warning(status(failed: 5)) == nil && warning(status(failed: 6)) == "补全搜索 6/10 失败", "多数失败才提示")
    require(warning(status(minutesAgo: 59)) == nil && warning(status(minutesAgo: 61)) == "补全搜索 61 分钟没有成功", "超过两个轮询周期")
    require(warning(status(empty: 8)) == nil && warning(status(empty: 9)) == "补全搜索几乎没有结果", "几乎全部返回 0 条；个别对象 0 条正常")
    var partial = status(failed: 10); partial[searches[9]] = nil
    require(warning(partial) == nil && warning([:]) == nil && warning([:], searches: []) == nil, "没轮完一遍或已关闭时不提示")
    require(warning(status(minutesAgo: 500), since: now.addingTimeInterval(-60)) == nil, "刚唤醒不提示")
    var sina = status(); sina["sina-7x24"] = ExtraFeedStatus(fetched: now.addingTimeInterval(-7200), error: "超时", count: 0)
    require(warning(sina) == "新浪快讯中断", "新浪中断")
    print("PASS: 2.17 要闻排序（安静对象、大事、一档、衰减、封顶、对象分散、最新进展）、灵敏度与旧清单解码、按一次查看计算的新与变大、正在看时不跳行、行内反馈与撤销、快讯串合并、补全搜索失败提示")
}
