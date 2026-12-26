import Foundation

// 只收重大新闻 (2.18): for topics with `majorOnly` (周杰伦、邓紫棋、陈泽), a headline counts only when it reports a major
// event of the star's own. Outlet counts cannot tell major from minor: in the two weeks to 2026-12-25 an item about a
// house guest reached 15 outlets and holiday photos 5. So the kind of event decides, then whether the star is the
// subject, and only then the coverage. Title rules, not understanding: docs/acceptance/升级验收记录-2.18.md.

/// Whether a headline reports a major event of one star's own. Built once per topic.
struct StarNewsRule: @unchecked Sendable {
    // Life and health.
    private static let life = #"去世|离世|逝世|病逝|过世|辞世|猝死|身亡|遇难|病危|抢救|icu|加护病房|昏迷|重病|患癌|癌症|确诊(?!.{0,4}(?:流感|新冠|感冒))|住院|入院|送医(?!护)|手术(?!刀|室)|骨折|重伤|坠台|跌落舞台|摔下舞台|晕倒|昏倒|晕厥|车祸|失联|失踪|遇袭|遭袭|绑架|轻生|自杀"#
    // Marriage and children.
    private static let family = #"结婚|领证|婚讯|成婚|大婚|完婚|秘婚|隐婚|闪婚|再婚|订婚|离婚|婚变|分居|怀孕|有孕|产子|产女|生子|生女|诞子|诞女|诞下|(?:生|怀|迎|诞|官宣)[^，。\s]{0,3}[一二三四头首]胎|当爸|当妈|私生子|私生女|非婚生|出轨|婚外情|(?:官宣|公开|公布|承认)恋情"#
    // Courts, police and punishment, by the authorities or a platform.
    private static let law = #"被捕|逮捕|批捕|被抓(?!拍|包|到|现)|刑拘|行拘|拘留|被拘|带走调查|被带走|立案|被查(?!封|出|看|阅)|涉案|起诉(?!.{0,2}(?:黑粉|网友|粉丝))|提告|控告|状告|被诉|被告(?!知|诫)|告上法庭|诉讼|开庭|宣判|判决|判赔|获赔|获刑|判刑|被判(?!定|断)|败诉|胜诉|索赔|罚款|被罚(?!唱|跳|喝|站|做|抄|表)|[被遭受][^，。\s]{0,4}处罚|处罚(?:决定|结果)|重罚|罚没|偷税|逃税|漏税|吸毒|涉毒|嫖娼|家暴|性侵|猥亵|赌博|赌债|封禁|被封(?!麦|为|神|王|后|称)|封号|封杀|禁播|禁言(?!.{0,3}(?:分钟|小时))|停播(?!休息|[一二两三四五六七\d]+[天晚周])|停业整顿|(?:(?:重制版|重录版|全部|多首)?(?:歌曲|音乐|作品))?(?:被|遭|要求|全网|从平台)*下架(?!商品|产品|链接)|(?:(?:重制版|重录版)?歌曲)?被指侵权|解约|违约"#
    // Leaving, coming back, changing platform, the highest awards.
    private static let career = #"退圈|退网|退出(?:直播(?!间)|娱乐圈|歌坛|乐坛|演艺|网络)[^，。]{0,3}|离开直播行业|隐退|引退|封麦(?!.{0,3}分钟)|息影|无限期[停暂延推休]|暂停(?:全部|所有|一切|演艺|直播)?(?:工作|活动|演艺活动|直播)|复出|复播|跳槽|[获夺摘拿][^，。]{0,8}(?:格莱美|金曲歌王|金曲歌后|最佳[男女]歌手)(?!.{0,6}(?:提名|入围))"#
    // A new album, not its videos, cover or merchandise.
    private static let album = #"(?:发布|发行|推出|官宣|宣布|公布|带来|发)[^，。]{0,10}(?:新专辑|新专(?!业|属|场|栏))(?!.{0,4}(?:mv|主打|封面|海报|预告|歌单))|(?:发行|推出)[^，。]{0,10}(?:专辑|大碟)(?!.{0,4}周年)|[全最]?(?:新专辑|新专(?!业|属|场|栏))(?!(?:[^，。！？\s]){0,8}(?:mv|主打|单曲|封面|海报|预告|歌单|周边|销量|联名|礼盒))[^，。]{0,14}(?:发布|发行|上线|来了|诞生|问世|定档|官宣|首发|开售)"#
    // A new world tour, not another stop of it; shows called off, or an accident at one.
    private static let show = #"(?:宣布|官宣|启动|开启|公布)[^，。]{0,10}(?:世界|全球)巡(?:回|演)(?!(?:[^，。]){0,10}(?:站|加场|门票|开票|开售|抢票|售罄))|(?:世界|全球)巡(?:回)?演(?:唱会)?[^，。]{0,4}(?:官宣|启动|定档)|(?:[\u4e00-\u9fff]{2,4})?(?:演唱会|巡演|个唱|演出|音乐会|[\u4e00-\u9fff]{2,3}站)(?:(?!门票|订单|地铁|公交|末班|高铁|航班)[^，。]){0,12}(?:取消(?!强?实名|限购|部分|内场|看台|抽签|预约)|延期|推迟(?!.{0,3}(?:分钟|开始|开场|入场))|中断|叫停|终止|踩踏|坍塌|伤亡|坠落|坠物|坠台|起火)|(?:取消|延期|推迟|终止|叫停)[^，。]{0,8}(?:演唱会|巡演|个唱)"#
    private static let event = "\(life)|\(family)|\(law)|\(career)|\(album)|\(show)"

    // What may stand between the name and the event and leave the star the subject. Anything else may be somebody else.
    private static let filler = #"[\s，,、：:！!？?“”"'‘’《》「」—\-·…。；;]|\d+[年月日场次万亿元岁]*|本人|方面|方|经纪公司|经纪人|公司|工作室|团队|主播|直播(?:间|中|时|途中)?|账号|帐号|微博|抖音|快手|斗鱼|虎牙|(?:妻子|老婆|太太|丈夫|老公)[\u4e00-\u9fff]{0,3}?|夫妇|夫妻|宣布|官宣|正式|突然|突发|突遭|突|惨遭|疑似|疑|涉嫌|涉|遭到|遭|遇|被曝光?|被传|被爆|被指|被造谣|被控|被迫|被|曝光?|传出?|传闻|爆|自曝|承认|坦承|证实|确认|否认|辟谣|回应|随后|称|表示[^，。\s]{1,8}|发声明?|声明|最新|刚刚|今日|今天|今晨|昨日|昨晚|凌晨|深夜|当场|紧急|低调|秘密|悄悄|因病|疾病|受伤|身体不适|意外|拒绝|坚拒|拒|再次|再度|再|首度|首次|首|已经|已|将于|将在|即将|将|或|要|会|拟|近日|阶段性|永久|全网|全平台|一审|二审|终审|法院|平台|诉[^，。\s]{1,6}|向[^，。\s]{1,6}|[^，。\s]{1,4}侵权|不正当竞争|因[^，。\s]{1,8}|由于[^，。\s]{1,8}|受[^，。\s]{1,6}影响|第[一二三四五六七八九十\d]+次|[与和同][^，。\s]{1,7}|、[^，。\s]{2,4}|就|有|了|的|在[^，。\s]{1,6}|(?:演唱会|演出)(?:上|中|现场|途中)"#
    // The spouse named without a link word: 周杰伦昆凌离婚, 王力宏李靓蕾离婚. Not 周杰伦好友离婚.
    private static let couple = #"(?!好友|师[弟妹兄姐]|同学|兄弟|闺蜜|前[女男任]|绯闻|偶像|歌迷|粉丝|助理|搭档|老友|旧爱|[也看挺劝助谈唱])[\u4e00-\u9fff]{2,3}(?:官宣|宣布|正式|被曝|被传|疑似|疑|已|将|低调|秘密)*(?:离婚|结婚|婚变|分居|完婚|领证|怀孕|产子|产女)"#

    // The name comes after a word that makes the star someone in the audience, or the one imitated or mourned with.
    private static let audience = #"(?:看|听|追|赴|冒充|假冒|模仿|翻唱|致敬|酷似|撞脸|神似|偶遇|悼念|祝贺|盼|期待|希望|呼吁|催)[^，。！？\s]{0,2}$"#
    // Straight after a marriage or a birth: an anniversary, the photos, or life after it.
    private static let aftermath = #"^[”"」]?(?:后|风波|传闻困扰|[一二两三四五六七八九十\d]+(?:周?年|个?月|天)|.{0,3}(?:纪念|周年)|照|戒|礼服)"#
    private static let lookingBack = #"当年|回忆|往事|旧照"#
    private static let rumor = #"网传|据传|传闻|传言|谣言|造谣|被传|(?:^|[^质怀无])疑(?!问|惑|点|虑|难)|被曝(?!光)|被爆|曝(?!光)|爆料|知情人|(?:^|[^宣流相遗])传(?=[秘离结婚出怀分病死豪将已或要])"#
    private static let response = #"回应|发声|声明|否认|辟谣|证实|承认|确认|官宣|宣布|通报|公告|律师|坦承"#

    private static let englishEvent = #"dies|dead|death|died|hospitali[sz]ed|in hospital|icu|surgery|cancer|marries|married|weds|t(?:ies|ying) the knot|divorc\w+|pregnant|expecting|gives birth|illegitimate|love child|sues|sued|lawsuit|arrested|detained|charged|convicted|jailed|sentenced|fined|tax evasion|gambling|banned|blacklisted|retires?|retirement|new album|concerts? (?:is |are |was |were )?(?:cancel|postpone|call)\w*|(?:cancel|postpone)s?\w*|announces .{0,20}world tour"#
    private static let englishRumor = #"\b(?:rumou?rs?|reportedly|allegedly|alleged|reports?)\b"#
    private static let englishResponse = #"\b(?:denies|denied|deny|confirms|confirmed|responds|statement|announces|announced)\b"#

    private let after: NSRegularExpression
    private let before: NSRegularExpression
    private let english: NSRegularExpression?

    /// `names`: the topic's name and aliases.
    init?(names: [String]) {
        func either(_ words: [String]) -> String { "(?:" + words.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|") + ")" }
        let folded = Array(Set(names.map { topicMatchText($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })).sorted { ($0.count, $0) > ($1.count, $1) }
        guard !folded.isEmpty else { return nil }
        let name = either(folded), answers = "(?:方面|方|公司|经纪公司|工作室|本人)?(?:回应|发声|否认|辟谣|声明)"
        // 周杰伦…离婚 | 周杰伦昆凌离婚
        guard let after = Self.regex("\(name)(?:(?:\(Self.filler)){0,8}?(\(Self.event))|\(Self.couple))"),
              // “私生子传言”，周杰伦公司发声 | 起诉周杰伦、封禁陈泽 | 取消周杰伦演唱会
              let before = Self.regex(#"(?:^|[，。！？：:\s“"「])(?:被传|疑似|疑|曝)?"# + "(?:\(Self.event))" + #"[^，。！？]{0,6}[，,：:！!\s”"」]+"# + name + answers
                  + "|" + #"(?:起诉|状告|提告|控告|封禁|封杀|处罚)[^，。！？\s]{0,4}"# + name + "|(?:取消|叫停|终止|延期)" + name + #"[^，。]{0,6}(?:演唱会|巡演|个唱|演出)"#) else { return nil }
        self.after = after; self.before = before
        let ascii = folded.filter { $0.allSatisfy(\.isASCII) }
        english = ascii.isEmpty ? nil : Self.regex("(?:^|[^a-z0-9])\(either(ascii))(?!\\w)" + #"(?!(?:'|’)s (?:friend|ex|fans?)|\s+fans?)[^.;:?]{0,60}?\b(?:"# + Self.englishEvent + #")\b"#)
    }

    private static func regex(_ pattern: String) -> NSRegularExpression? { try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) }
    private static let checks = (audience: regex(audience)!, aftermath: regex(aftermath)!, familyEnd: regex("(?:\(family))$")!, lookingBack: regex(lookingBack)!,
                                 rumor: regex(rumor)!, response: regex(response)!, englishRumor: regex(englishRumor)!, englishResponse: regex(englishResponse)!, asked: regex(#"^.{0,3}[？?]"#)!)

    /// `major`: a major event of the star's own. `rumor`: one that is only alleged, without an answer from the star, the
    /// company or the authorities. `title`: folded by `topicMatchText`.
    enum Verdict: Sendable { case major, rumor, minor }
    func verdict(_ title: String) -> Verdict {
        let text = Self.withoutTags(title), checks = Self.checks, all = NSRange(text.startIndex..., in: text)
        func hit(_ regex: NSRegularExpression, _ part: String) -> Bool { regex.firstMatch(in: part, range: NSRange(part.startIndex..., in: part)) != nil }
        guard containsHan(text) else {
            guard let english, english.firstMatch(in: text, range: all) != nil else { return .minor }
            return !hit(checks.englishRumor, text) || hit(checks.englishResponse, text) ? .major : .rumor
        }
        guard !hit(checks.lookingBack, text) else { return .minor }
        var found = Verdict.minor
        for regex in [after, before] {
            for match in regex.matches(in: text, range: all) {
                guard let range = Range(match.range, in: text) else { continue }
                let said = String(text[range]), rest = String(text[range.upperBound...])
                if hit(checks.audience, String(text.prefix(upTo: range.lowerBound))) { continue }
                if hit(checks.familyEnd, said), hit(checks.aftermath, rest) { continue }
                if hit(checks.rumor, text) || hit(checks.asked, rest), !hit(checks.response, text) { found = .rumor; continue }
                return .major
            }
        }
        return found
    }

    /// Portals append keyword tags after "|", which name events without saying what happened.
    private static func withoutTags(_ title: String) -> String {
        let parts = title.split(whereSeparator: { "|｜丨".contains($0) }).map(String.init)
        guard parts.count > 1 else { return title }
        let long = parts.filter { $0.count >= 8 }
        return long.isEmpty ? parts[0] : long.joined(separator: " ")
    }
}
