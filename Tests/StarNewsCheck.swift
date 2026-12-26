import Foundation

// 只收重大新闻 checks (2.18): the title rules, attribution, the switch, the migration, saved history and the widget fallback.
// Titles about real people are real headlines (one private name is masked); every invented one is about 林小满, who does not exist.

private func require(_ condition: Bool, _ message: String) {
    if !condition { fflush(stdout); fatalError("FAIL: " + message) }
}

func starNewsChecks() throws {
    let now = Date(timeIntervalSince1970: 1_794_000_000)
    let jay = ["周杰伦", "周董", "Jay Chou"], gem = ["邓紫棋", "G.E.M.", "Gloria Tang"], chen = ["陈泽", "主播陈泽"], lin = ["林小满"]
    let cases: [([String], StarNewsRule.Verdict, [String])] = [
        (jay, .major, ["“周杰伦 私生子”，热搜爆了！刚刚回应！",
            "“私生子传言”，周杰伦公司发声",
            "周杰伦推出新专辑《太阳之子》耗巨资打造MV",
            "周杰伦官宣3月24日发新专!苦等四年,出道25周年专辑不止12首歌",
            "周杰伦新专辑终于诞生了",
            "周杰伦，终审败诉！",
            "周杰伦诉网易终审败诉！律师：公众人物应对网络话题有一定容忍度",
            "Taiwan Mandopop star Jay Chou returns with ambitious new album"]),
        (gem, .major, ["受台风影响,邓紫棋杭州演唱会确认3场取消:全额退票",
            "邓紫棋演唱会确认3场取消:全额退票,并承担歌迷交通和住宿费用",
            "邓紫棋结婚传闻：经纪公司回应模糊，舆论呼吁理性吃瓜",
            "邓紫棋重制版歌曲被指侵权,蜂鸟音乐要求全网下架"]),
        (chen, .major, ["主播陈泽跳槽抖音一天涨粉1000万 遭快手索赔1亿",
            "官方发公告“大哥远”永久封禁！陈泽表示无能为力，随后宣布停播"]),
        (["温岚"], .major, ["歌手温岚紧急送医 入住ICU接受治疗 演唱会延期举办"]),
        (["余文乐"], .major, ["余文乐宣布离婚"]),
        (["李佳琦"], .major, ["李佳琦宣布阶段性“停播”,美妆直播从超头依赖走向品牌自播新纪元"]),
        (["薇娅"], .major, ["薇娅全网被封,直播带货重伤"]),
        (["韦神"], .major, ["国内直播违约第一案判决:韦神被判赔斗鱼8522万元,月薪曾达246万元"]),
        (["陈奕迅"], .major, ["遗憾!陈奕迅刚刚发声:杭州演唱会周一周二场取消"]),
        (["李荣浩"], .major, ["李荣浩天津站因台风延期:15万张门票全额退票方案公布,生日场新歌搁置后如何补唱?"]),
        (["大S", "徐熙媛"], .major, ["大S逝世丨徐熙媛身亡消息震撼兩岸 佔據過半微博熱搜頭十榜"]),
        (gem, .rumor, ["邓紫棋疑与×××低调秘婚",
            "邓紫棋，结婚了？2026年十一最大娱乐圈八卦"]),
        (jay, .minor, ["王子婚外情传踩周杰伦地雷，昆凌以“卖房”为由请他搬离豪宅",
            "曝周杰伦不能容忍王子出轨 豪宅收回",
            "夫妻俩得知好友有周杰伦演唱会内部票，购票132张，花费46.77万元，对方“人间消失”",
            "圣诞灯饰不及他们闪 周杰伦昆凌依偎晒恩爱",
            "科技大佬也追星！周杰伦现身宇树科技",
            "再获澳网邀请雪耻再战？周杰伦自嘲：装备必是冠军",
            "周杰伦二十首歌进QQ音乐2026年度top50",
            "关于2026周杰伦三亚演唱会举办期间加强安全管理的通告",
            "周杰伦回应《太阳之子》MV耗资2000万：这就是艺术",
            "周杰伦昆凌结婚11年了",
            "周杰伦广州演唱会主办方发表严正声明",
            "Jay Chou reportedly buys a mansion for HK700 million"]),
        (gem, .minor, ["邓紫棋捐赠100万港币驰援会宁灾区",
            "邓紫棋传秘婚后首同框“老公” 删Po重发",
            "7月31日开售！邓紫棋演唱会嘉兴站定档：8月14-16日，连开三场！",
            "刚刚，邓紫棋发文宣布！"]),
        (chen, .minor, ["陈泽直播被“夺舍”！办比赛远程码泄露遭\"黑客\"强控",
            "陈泽直播观看606万|陈泽|英雄联盟"]),
        // Later than the scandal, not the scandal itself (found in the year of saved titles).
        (jay, .minor, ["周杰伦\"私生子\"风波后现身在街头录综艺谈笑风生心情好"]),
        // Invented, for the edges of the rules.
        (lin, .major, ["林小满许一舟离婚",
            "林小满否认离婚传闻",
            "林小满演唱会现场突然晕倒",
            "林小满官宣2027世界巡回演唱会",
            "某公司起诉林小满",
            "平台永久封禁林小满账号",
            "林小滿發行新專輯"]),
        (lin, .minor, ["看林小满演唱会被抓",
            "王子出轨人妻 林小满收回豪宅",
            "林小满回应某某去世",
            "林小满发文悼念某某去世",
            "林小满获金曲歌王提名",
            "林小满宣布世界巡演新站",
            "林小满宣布世界巡演南京站",
            "林小满演唱会取消强实名制",
            "林小满新专辑MV上线",
            "林小满停播休息",
            "林小满确诊流感"]),
        (jay, .minor, ["周董事长出席签约仪式"])
    ]
    for (names, verdict, titles) in cases {
        let rule = StarNewsRule(names: names)!
        for title in titles { require(rule.verdict(topicMatchText(title)) == verdict, "应为 \(verdict)：\(title)") }
    }
    require(StarNewsRule(names: ["", " "]) == nil, "没有名字就没有规则")

    // The whole path, about an invented star.
    var star = FollowTopic(id: "lin", name: "林小满", aliases: ["林小满"], majorOnly: true)
    let trump = FollowTopic.presets.first { $0.id == "trump" }!
    let ordinary = (0..<30).map { "Outlet \($0)" }
    func event(_ id: String, _ title: String, _ publisher: String, minutesAgo: Double = 60) -> WorldEvent {
        WorldEvent(id: id, sourceID: "topic-lin-zh", title: title, url: URL(string: "https://example.com/\(id)")!, date: now.addingTimeInterval(-minutesAgo * 60), timeKind: "发布",
                   disaster: false, severity: nil, translatedTitle: title, publisher: publisher)
    }
    func result(_ stories: [[(String, String)]]) -> StoryResult {
        var r = StoryResult()
        for (s, list) in stories.enumerated() {
            let members = list.enumerated().map { event("s\(s)m\($0.offset + 10)", $0.element.0, $0.element.1, minutesAgo: 60 + Double($0.offset)) }
            for m in members { r.events[m.id] = m }
            r.stories.append(NewsStory(id: members[0].id, memberIDs: members.map(\.id), outlets: Array(Set(members.map { $0.publisher! })).sorted(), heat: 1, leadID: members[0].id, latestID: members[0].id,
                                       firstDate: members.compactMap(\.date).min(), lastDate: now, firstObserved: now, breakingUntil: nil))
        }
        return r
    }
    func rows(_ stories: [[(String, String)]], _ topics: [FollowTopic]? = nil) -> [WorldEvent] { followAnalysis(result(stories), topics: topics ?? [star, trump], now: now).rows }
    let sued = "林小满终审败诉", rumor = "网传林小满离婚", answer = "林小满工作室回应离婚传闻", small = "林小满新歌MV造价曝光"
    require(rows([ordinary.prefix(3).map { (sued, $0) }]).first?.followTopics == ["lin"], "3 家报道的重大新闻出现")
    require(rows([ordinary.prefix(2).map { (sued, $0) }]).isEmpty && rows([[(sued, ordinary[0])]]).isEmpty, "只有 1–2 家二档不出现")
    require(rows([[(sued, "新华社")]]).first?.followTopics == ["lin"], "1 家一档出现，不要求动作词")
    let mixed = rows([ordinary.prefix(5).map { (rumor, $0) } + [(answer, ordinary[6])]])
    require(mixed.first?.followTopics == ["lin"] && mixed.first?.title == answer, "传闻有回应后出现，显示回应的标题")
    require(rows([ordinary.prefix(12).map { (rumor, $0) } + [(rumor, "新华社")]]).allSatisfy { $0.followTopics == nil }, "全是传闻不归到对象")
    let wide = [ordinary.prefix(27).map { (small, $0) } + [(small, "新华社")]]
    require(rows(wide).isEmpty, "28 家报道的小事不出现，也不是大事")
    var plain = star; plain.majorOnly = false
    require(rows(wide, [plain, trump]).first.map { $0.followTopics == ["lin"] && $0.major == true } == true && rows([ordinary.prefix(2).map { (small, $0) }], [plain]).first?.followTopics == ["lin"], "关掉开关后和以前一样")
    let background = (0..<40).map { [("特朗普第\($0)次讲话谈贸易与能源", ordinary[$0 % 30])] }   // joining weighs words by how rare they are
    require(rows([ordinary.prefix(2).map { (sued, $0) }, ordinary[3..<5].map { (sued, $0) }] + background).first { $0.followTopics == ["lin"] }?.storyOutlets?.count == 4, "同一件事被拆成两个 2 家时，合并后再数家数")
    require(rows([ordinary.prefix(2).map { ("特朗普起诉林小满", $0) }]).first?.followTopics == ["trump"], "家数不够时只去掉明星，别的对象照留")
    // Facts are kept across recomputes, but not past a change of the switch.
    let facts = HeadlineFactCache(), index = result([ordinary.prefix(3).map { (small, $0) }])
    require(followAnalysis(index, topics: [star], now: now, facts: facts).rows.isEmpty && followAnalysis(index, topics: [plain], now: now, facts: facts).rows.count == 1
            && followAnalysis(index, topics: [star], now: now, facts: facts).rows.isEmpty, "判定缓存随开关更新")

    // Migration: only the three stars and 托福 change; a deleted star stays deleted; changed rules of 陈泽 stay.
    let old = #"[{"id":"toefl","name":"托福","aliases":["TOEFL"]},{"id":"nike","name":"耐克","aliases":["耐克","Nike"],"sensitivity":"key"},{"id":"jaychou","name":"杰伦","aliases":["周杰伦"]},{"id":"chenze","name":"陈泽","aliases":["陈泽"]},{"id":"t-1","name":"林小满","aliases":["林小满"]}]"#
    let saved = try JSONDecoder().decode([FollowTopic].self, from: Data(old.utf8))
    require(saved.allSatisfy { !$0.majorOnly }, "旧清单没有这个开关时为关")
    let moved = withMajorOnlyStars(saved), preset = FollowTopic.presets.first { $0.id == "chenze" }!
    require(moved.map(\.id) == ["nike", "jaychou", "chenze", "t-1"] && moved.map(\.majorOnly) == [false, true, true, false], "去掉托福，明星只收重大，不补回删掉的邓紫棋")
    require(moved[0] == saved[1] && moved[3] == saved[4] && moved[1].name == "杰伦" && moved[1].aliases == ["周杰伦"] && moved[2] == preset, "其他对象不动，陈泽换成新预置")
    var own = saved[3]; own.aliases = ["陈泽", "泽哥"]
    require(withMajorOnlyStars([own])[0].aliases == own.aliases && withMajorOnlyStars([own])[0].pairs.isEmpty && withMajorOnlyStars(moved) == moved, "改过的陈泽保留自己的别名；重复执行不变")
    require(try JSONDecoder().decode([FollowTopic].self, from: JSONEncoder().encode(moved)) == moved, "开关能存能读")
    require(TopicMatcher([preset]).topicIDs(event("c", "陈泽账号被永久封禁", "Outlet 0")) == ["chenze"], "共现规则里的名字也用于重大规则")

    // Saved history: small items leave the page and stay in the file.
    func past(_ id: String, _ title: String, outlets: Int, primary: Int = 0, _ topics: [String] = ["lin"]) -> TopicHistoryItem {
        var e = event(id, title, "Outlet 0", minutesAgo: 5 * 1440); e.storyID = id; e.followTopics = topics; e.primaryOutlets = primary
        return TopicHistoryItem(event: e, topics: topics, firstDate: e.date!, outlets: outlets)
    }
    let history = [past("h1", small, outlets: 15), past("h2", sued, outlets: 4), past("h3", sued + "，赔偿金额公布", outlets: 1), past("h4", sued + "，将上诉", outlets: 1, primary: 1), past("h5", small, outlets: 9, ["lin", "trump"])]
    let shown = visibleHistory(history, matcher: TopicMatcher([star, trump]))
    require(shown.map(\.event.id) == ["h2", "h4", "h5"] && shown[2].topics == ["trump"], "历史里的小事不显示，别的对象照留")
    require(visibleHistory(history, matcher: TopicMatcher([plain, trump])).count == 5 && topicTimeline("lin", live: [], history: shown).map(\.id) == ["h2", "h4"], "关掉开关后旧条目还在")

    // Widget fallback: no outlet counts, so a primary outlet is needed, and no action verb.
    let retained = [(sued, "新华社"), ("林小满官宣2027世界巡回演唱会", "Outlet 1"), (small, "新华社"), (rumor, "新华社")].enumerated().map { event("w\($0.offset + 1)", $0.element.0, $0.element.1, minutesAgo: 10) }
    star.sensitivity = .key
    require(followedFallback(retained, topics: [star], now: now).map(\.id) == ["w1"], "组件后备只收一档媒体的重大新闻")

    print("PASS: 2.18 只收重大新闻（真实标题与边界标题、传闻与回应、家数、小事不算大事、开关、缓存、清单迁移、对象历史、组件后备）")
}
