import Foundation

// 2.19: what happens to a headline before and after the machine translates it. Pure functions, covered by test.command.

private func titleRegex(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern, options: .caseInsensitive) }

private extension String {
    var whole: NSRange { NSRange(startIndex..., in: self) }
    func has(_ regex: NSRegularExpression) -> Bool { regex.firstMatch(in: self, range: whole) != nil }
}

/// A figure that starts a word of its own: not "H-1B", "B2B", "Qwen4-35B" or an earthquake's "Magnitude 5.1M".
private let ownFigure = #"(?<![\p{L}\p{N}.,])(?<!\p{L}[\p{L}\p{N}.]{0,12}-)(?<!\b(?i:magnitude) )"#
/// Money and count abbreviations the translator misreads ("$10.25bn" came back ten times too large).
private let amountAbbreviations: [(NSRegularExpression, String)] = [
    (titleRegex(#"(\d)\s?(?:bn|bln|bil)\b"#), "$1 billion"),
    (titleRegex(#"([$£€¥]\s?\d[\d,.]*)\s?b\b"#), "$1 billion"),
    // A single letter is often part of a name; when in doubt it stays.
    (try! NSRegularExpression(pattern: ownFigure + #"(?<!-)(?<!\b(?:Phase|Type|Group|Class|Stage|Section|Flight|Gate|Terminal|Unit) )(\d[\d,.]*)B\b"#), "$1 billion"),
    (titleRegex(#"(\d)\s?(?:tn|trn|trln)\b"#), "$1 trillion"),
    (titleRegex(#"([$£€¥]\s?\d[\d,.]*)\s?t\b"#), "$1 trillion"),
    (titleRegex(#"([$£€¥]\s?\d[\d,.]*)\s?(?:mn|m)\b"#), "$1 million"),
    (titleRegex(#"(\d)\s?(?:mn|mln)\b"#), "$1 million"),
    (titleRegex(#"(\d)m(?= (?:teu|people|homes|users|barrels|tonnes|jobs|children)\b)"#), "$1 million"),
    (try! NSRegularExpression(pattern: ownFigure + #"(?!3M\b)(\d[\d,.]*)M\b"#), "$1 million"),
    (titleRegex(#"([$£€¥]\s?\d[\d,.]*)\s?k\b"#), "$1 thousand"),
]
/// Headline wording the translator gets wrong or drops, put in plain words first. Each entry has a real example in
/// `docs/evaluation/标题翻译评测.md`; keep it short.
private let plainWording: [(NSRegularExpression, String)] = [
    (titleRegex(#"\b(?:a )?crush at\b"#), "a stampede at"),
    (titleRegex(#"^(?=.*\b(?:storms?|hurricanes?|typhoons?|cyclones?|tornado(?:e?s)?|blizzards?|snow\w*|ice|winds?|outages?|blackouts?|grid)\b)(.*\b(?:homes|households|customers|residents|people|city|cities|towns?|houses|families|businesses|thousands|millions)\b[^,:;]{0,40}?)\bpowerless\b(?! (?:to|against|over|in)\b)"#), "$1without electricity"),
    (titleRegex(#"\b(goes|went|going|falls|fell|enters|entered) into administration\b"#), "$1 into bankruptcy administration"),
    (titleRegex(#"\bknockout loss\b"#), "defeat by knockout"),
    (titleRegex(#"\brarely hold\b"#), "rarely last"),
    (titleRegex(#"\bceasefire holding\b"#), "ceasefire is still in effect"),
    (titleRegex(#"\btankers? struck off\b"#), "tankers attacked off"),
    (titleRegex(#"^moment (?=\w+ (?:collapses|explodes|crashes|hits|falls)\b)"#), "The moment a "),
    (titleRegex(#"\bmark a muted\b"#), "mark a low-key"),
    (titleRegex(#"\bcapex\b"#), "capital spending"),
    (titleRegex(#"\bAutopilot crash\b"#), "Autopilot car crash"),
    (titleRegex(#"[‘'“"]lying[’'”"]"#), "lying"),
    (titleRegex(#"\bpre-?training\b"#), "model training"),
    (titleRegex(#"\bin succession move\b"#), "as his successor"),
    (titleRegex(#"\bA Christmas of grief\b"#), "A sorrowful Christmas"),
]

func titleForTranslation(_ title: String) -> String {
    var text = title
    for (regex, replacement) in amountAbbreviations + plainWording {
        text = regex.stringByReplacingMatches(in: text, range: text.whole, withTemplate: replacement)
    }
    return text
}

/// Traditional to simplified, without the system's mistakes on words that are already simplified (俱乐部 → 具乐部, 显著 → 显着, 摔跤 → 摔交).
func simplifiedTitle(_ text: String) -> String {
    let kept = titleRegex(#"俱|跤|(?<=[显名原编专土卓昭])著|著(?=[名作称])"#).matches(in: text, range: text.whole).compactMap { Range($0.range, in: text) }
    var result = "", start = text.startIndex
    func plain(_ part: Substring) -> String { String(part).applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? String(part) }
    for range in kept { result += plain(text[start..<range.lowerBound]) + text[range]; start = range.upperBound }
    return result + plain(text[start...])
}

/// Letters the system's conversion misses, and words it would spoil in a headline that is already simplified.
private let missedSimplified: [Character: Character] = Dictionary(uniqueKeysWithValues: zip(
    "拚峯嶽幷廕彫捱擡旣枴柺査棊榘殭殻泝淩滙濛矇牴犛琱畵硃箚糉舘菴蓴蔘譭遡遶鈅鉆鍼鎌鎭閤鞦韆麪麫敎卽寀冑俥醣鰛鵰緼嫺",
    "拼峰岳并荫雕挨抬既拐拐查棋矩僵壳溯凌汇蒙蒙抵牦雕画朱札粽馆庵莼参毁溯绕钥钻针镰镇合秋千面面教即采胄车糖鳁雕缊娴"))
private let keptSimplified = titleRegex("俱|跤|姊|濬|菓|(?<=[显名原编专土卓昭])著|著(?=[名作称])|瞭(?=望)|昇(?=[腾騰])|乾(?=[隆坤陵])|(?<=[慰蕴])藉|藉(?=藉)|(?<=宫商角)徵|徵(?=羽)")
private let readingTitles = StoryMemo<String>()

/// A headline as people read it: traditional Chinese becomes simplified, Japanese is left alone. Remembered, because lists draw often.
func readingTitle(_ text: String) -> String {
    readingTitles.value(text) {
        guard containsHan(text), text.unicodeScalars.filter({ (0x3041...0x30FA).contains($0.value) }).count < 2 else { return text }
        var result = "", start = text.startIndex
        func plain(_ part: Substring) -> String { String(part).applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? String(part) }
        for range in keptSimplified.matches(in: text, range: text.whole).compactMap({ Range($0.range, in: text) }) {
            result += plain(text[start..<range.lowerBound]) + text[range]
            start = range.upperBound
        }
        result += plain(text[start...])
        return String(result.map { missedSimplified[$0] ?? $0 })
    }
}

/// Japanese papers write their names with letters that look like traditional Chinese. Their Chinese editions are converted.
private let japaneseOutlet = titleRegex("[ぁ-ゟァ-ヺ]|[読売毎経済産県縄辺]|(?:朝日|東京|中日|西日本|北海道|京都|神戸|北國|信濃|東奥|日刊工業|日本農業|電波)新聞|(?:共同|時事)通信|河北新報|琉球新報|日本(?:放送|語|電視)")
private let readingOutlets = StoryMemo<String>()

/// A publisher's name as people read it; only for display.
func readingOutlet(_ name: String) -> String {
    readingOutlets.value(name) { name.has(japaneseOutlet) && !name.contains("中文") ? name : readingTitle(name) }
}

// MARK: - Checking a translation

/// A number in a headline: its value, and whether it was written with digits (words such as "two" only explain a number
/// on the other side, they are never required there).
struct TitleNumber: Equatable, Sendable {
    var value: Double
    var digits: Bool
    var bare: Double? = nil     // "6K" may be a name and "100m" a distance: the figure without its letter is accepted too
}

private let englishNumberWords: [String: Double] = {
    let small = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve", "thirteen", "fourteen",
                 "fifteen", "sixteen", "seventeen", "eighteen", "nineteen", "twenty"]
    var words = Dictionary(uniqueKeysWithValues: small.enumerated().map { ($1, Double($0)) })
    for (i, word) in ["thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"].enumerated() { words[word] = Double((i + 3) * 10) }
    for (i, word) in ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth"].enumerated() { words[word] = Double(i + 1) }
    for (word, value) in ["a": 1, "an": 1, "dozen": 12, "half": 0.5, "once": 1, "twice": 2, "double": 2, "both": 2, "single": 1, "triple": 3, "quarter": 4,
                          "couple": 2, "pair": 2, "decade": 10, "century": 100, "hundred": 100, "thousand": 1000, "million": 1e6, "billion": 1e9, "trillion": 1e12] as [String: Double] { words[word] = value }
    let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    let full = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
    for i in 0..<12 { words[months[i]] = Double(i + 1); words[full[i]] = Double(i + 1) }
    words["sept"] = 9
    return words
}()
private let englishScales: [String: Double] = ["hundred": 100, "thousand": 1000, "million": 1e6, "billion": 1e9, "trillion": 1e12, "k": 1000, "m": 1e6, "mn": 1e6, "mln": 1e6, "bn": 1e9, "bln": 1e9, "bil": 1e9, "b": 1e9, "t": 1e12, "tn": 1e12, "trn": 1e12, "trln": 1e12, "lakh": 1e5, "crore": 1e7]
private let englishToken = titleRegex(#"(\d[\d,]*(?:\.\d+)?|(?<![a-z])[a-z]+)(?:[\s-]?(hundred|thousand|million|billion|trillion|lakh|crore|bln|bil|bn|tn|trln|trn|mln|mn|[bmkt])(?:th)?(?![a-z]))?"#)

private let compoundNumber = titleRegex(#"\b(twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety)[- ](one|two|three|four|five|six|seven|eight|nine)\b"#)
private let pastDay = titleRegex(#"\b(?:past|last) day\b"#)
private let nameBefore = titleRegex(#"(?:(?<!\p{L})(?!(?:Rs|RM|USD|CAD|AUD|EUR|GBP|INR|AED|SAR)\.?$)\p{L}[\p{L}\p{N}.]{0,12}-?|\bmagnitude )$"#)
private let countedAfter = titleRegex(#"^ (?:teu|people|users|homes|barrels|tonnes|jobs|children|cars|vehicles|units|customers)\b"#)
private func partOfName(_ title: String, _ figure: Range<String.Index>, end: String.Index) -> Bool {
    let before = String(title[..<figure.lowerBound])
    if before.has(nameBefore) { return true }
    return title[figure.lowerBound..<end] == "3M" && !before.hasSuffix("$") && !before.hasSuffix("£") && !before.hasSuffix("€") && !before.hasSuffix("¥") && !String(title[end...]).has(countedAfter)
}

func englishTitleNumbers(_ headline: String) -> [TitleNumber] {
    let title = headline.replacingOccurrences(of: #"covid-19|\b24/7\b|\bh[12] (?=20\d\d)"#, with: "", options: [.regularExpression, .caseInsensitive]).replacingOccurrences(of: #"\bhalf an? (?=(?:m|b|tr)illion)"#, with: "0.5 ", options: [.regularExpression, .caseInsensitive])
    // "Forty-four years" may be written 44年, "over the past day" 过去24小时: these explain a number, they are never required.
    var spelled = compoundNumber.matches(in: title, range: title.whole).compactMap { match -> TitleNumber? in
        guard let tens = Range(match.range(at: 1), in: title).flatMap({ englishNumberWords[title[$0].lowercased()] }), let ones = Range(match.range(at: 2), in: title).flatMap({ englishNumberWords[title[$0].lowercased()] }) else { return nil }
        return TitleNumber(value: tens + ones, digits: false)
    }
    if title.has(pastDay) { spelled.append(TitleNumber(value: 24, digits: false)) }
    return spelled + englishToken.matches(in: title, range: title.whole).flatMap { match -> [TitleNumber] in
        guard let range = Range(match.range(at: 1), in: title) else { return [] }
        let token = title[range].lowercased(), scale = Range(match.range(at: 2), in: title).flatMap { englishScales[title[$0].lowercased()] }
        if let number = Double(token.replacingOccurrences(of: ",", with: "")) {
            let letter = Range(match.range(at: 2), in: title).map { title[$0].count == 1 } ?? false
            // The letter of a name ("H-1B", "3M") is no scale, so 10亿 or 300万 is wrong there.
            if letter, partOfName(title, range, end: Range(match.range, in: title)!.upperBound) { return [TitleNumber(value: number, digits: true)] }
            // "the 1990s" is written 90年代.
            let decade = number >= 1900 && number < 2100 && token.count == 4 ? number.truncatingRemainder(dividingBy: 100) : nil
            return [TitleNumber(value: number * (scale ?? 1), digits: true, bare: letter ? number : decade)]
        }
        guard let word = englishNumberWords[token] else {
            return []
        }
        return [TitleNumber(value: word * (scale ?? 1), digits: false)] + (scale == nil ? [] : [TitleNumber(value: scale!, digits: false)])
    }
}

private let chineseDigits: [Character: Double] = ["零": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9]
private let chineseUnits: [Character: Double] = ["十": 10, "百": 100, "千": 1000]
private let chineseToken = titleRegex(#"(\d[\d,]*(?:\.\d+)?|[零一二两三四五六七八九十百千]+)[多余]?\s?([十百千]?万亿|[十百千]?[万亿]|百|千(?![兆克米瓦]))?"#)

private func chineseNumeral(_ text: String) -> Double {
    var total = 0.0, digit = 0.0
    for c in text {
        if let value = chineseDigits[c] { digit = value }
        else if let unit = chineseUnits[c] { total += (digit == 0 ? 1 : digit) * unit; digit = 0 }
    }
    return total + digit
}

func chineseTitleNumbers(_ text: String) -> [TitleNumber] {
    let title = text.replacingOccurrences(of: #"\d+\s?世纪(?=\d+年代)"#, with: "世纪", options: .regularExpression)   // "the 1990s" → 20世纪90年代
    return chineseToken.matches(in: title, range: title.whole).compactMap { match in
        guard let range = Range(match.range(at: 1), in: title) else { return nil }
        let token = String(title[range]), number = Double(token.replacingOccurrences(of: ",", with: ""))
        var scale = 1.0
        if let unit = Range(match.range(at: 2), in: title) {
            for c in title[unit] { scale *= c == "万" ? 1e4 : c == "亿" ? 1e8 : chineseUnits[c] ?? 1 }
        }
        return TitleNumber(value: (number ?? chineseNumeral(token)) * scale, digits: number != nil)
    }
}

enum TitleProblem: String, Sendable { case notChinese = "没有汉字", numbers = "数字不符", short = "明显过短", format = "格式不对" }

/// Why a translation must not be shown, or nil. `original` is the publisher's headline, not the reworded one.
func titleProblem(_ original: String, _ translated: String) -> TitleProblem? {
    let han = translated.unicodeScalars.filter { $0.properties.isIdeographic }.count
    guard han >= 2 else { return .notChinese }
    if translated.contains(where: \.isNewline) || translated.hasPrefix("抱歉") || translated.hasPrefix("对不起") { return .format }
    let kept = translated.split(whereSeparator: { !($0.isASCII && ($0.isLetter || $0.isNumber)) }).count
    let words = original.split(whereSeparator: { !($0.isLetter || $0.isNumber || "'’".contains($0)) }).count
    if words >= 6, Double(han + kept * 2) < Double(words) * 0.75 { return .short }
    let english = englishTitleNumbers(original), chinese = chineseTitleNumbers(translated)
    func found(_ number: TitleNumber, in list: [TitleNumber]) -> Bool { list.contains { sameNumber($0, number) } }
    if english.contains(where: { $0.digits && !found($0, in: chinese) }) || chinese.contains(where: { $0.digits && $0.value != 1 && !found($0, in: english) }) { return .numbers }
    return nil
}

private func sameNumber(_ a: TitleNumber, _ b: TitleNumber) -> Bool {
    [a.value, a.bare].compactMap { $0 }.contains { x in [b.value, b.bare].compactMap { $0 }.contains { abs(x - $0) <= max(abs(x), abs($0)) * 0.001 } }
}

/// Puts right a number that is off by a power of ten ("$10.25 billion" → 1025亿), using the publisher's figure.
/// Only when exactly one number is wrong on each side; anything else stays a problem.
func repairedAmount(_ original: String, _ translated: String) -> String {
    let english = englishTitleNumbers(original).filter(\.digits), chinese = chineseTitleNumbers(translated)
    let missing = english.filter { number in !chinese.contains { sameNumber($0, number) } }
    let all = englishTitleNumbers(original)
    let matches = chineseToken.matches(in: translated, range: translated.whole)
    let wrong = matches.filter { match in
        guard let range = Range(match.range, in: translated), let number = chineseTitleNumbers(String(translated[range])).first else { return false }
        return number.digits && !all.contains { sameNumber($0, number) }
    }
    guard missing.count == 1, wrong.count == 1, let range = Range(wrong[0].range, in: translated),
          let value = chineseTitleNumbers(String(translated[range])).first?.value, value > 0, missing[0].value >= 1e6 else { return translated }
    let power = log10(value / missing[0].value)
    guard abs(power - power.rounded()) < 0.001, abs(power) <= 4 else { return translated }
    return translated.replacingCharacters(in: range, with: chineseAmount(missing[0].value))
}

func chineseAmount(_ value: Double) -> String {
    let (scaled, unit) = value >= 1e12 ? (value / 1e12, "万亿") : value >= 1e8 ? (value / 1e8, "亿") : value >= 1e4 ? (value / 1e4, "万") : (value, "")
    var text = String(format: "%.4f", scaled)
    while text.hasSuffix("0") { text.removeLast() }
    if text.hasSuffix(".") { text.removeLast() }
    return text + unit
}

/// Names the translator gets wrong or leaves in English. `source` must be in the publisher's headline (case matters);
/// `wrong` is what the translator writes. Only entries seen in real headlines, with one usual Chinese name.
private let titleNames: [(source: NSRegularExpression, wrong: NSRegularExpression, right: String)] = [
    (#"(?=.*\bRSF\b)(?=.*\b(?:Sudan|Sudanese|Darfur|Khartoum|El Fasher|paramilitary)\b)"#, "无国界记者(?:组织)?|(?<![A-Za-z])RSF(?![A-Za-z])", "快速支援部队"),
    (#"(?i)\bfront compan(?:y|ies)\b"#, "前线公司|前台公司", "空壳公司"),
    (#"\bState Street\b"#, "国家街|州街|(?<![A-Za-z])State Street(?![A-Za-z])", "道富"),
    (#"\bAnglo American (?!(?:relations?|alliance|ties)\b)"#, "英美资源集团|英美资源|英美(?:公司|集团)?|(?<![A-Za-z])Anglo American(?![A-Za-z])", "英美资源集团"),
    (#"\bJensen Huang\b"#, "(?:詹森|简森|延森)[·・ ]?黄|黄(?:森|延森|詹森)|(?<![A-Za-z])Jensen Huang(?![A-Za-z])", "黄仁勋"),
    (#"\bN(?:vidia|VIDIA)\b"#, "(?<![A-Za-z])N(?:vidia|VIDIA)(?![A-Za-z])", "英伟达"),
    (#"\bElon Musk\b"#, "(?<![A-Za-z])Elon Musk(?![A-Za-z])", "埃隆·马斯克"),
    (#"\bMusk\b"#, "(?<![A-Za-z])Musk(?![A-Za-z])", "马斯克"),
    (#"\bSam Altman\b"#, "(?<![A-Za-z])Sam Altman(?![A-Za-z])|[山萨]姆[·・ ]?(?:阿尔特曼|奥特曼)", "萨姆·奥尔特曼"),
    (#"\bAltman\b"#, "(?<![A-Za-z])Altman(?![A-Za-z])|阿尔特曼", "奥尔特曼"),
    (#"\bStarlink\b"#, "(?<![A-Za-z])Starlink(?![A-Za-z])", "星链"),
    (#"\bEisenkot\b"#, "(?<![A-Za-z])Eisenkot(?![A-Za-z])", "艾森科特"),
    (#"\bHasina\b"#, "(?<![A-Za-z])Hasina(?![A-Za-z])", "哈西娜"),
    (#"\bCathie Wood\b"#, "(?<![A-Za-z])Cathie Wood(?![A-Za-z])", "凯茜·伍德"),
    (#"\bShin Bet\b"#, "(?<![A-Za-z])Shin Bet(?![A-Za-z])", "辛贝特"),
    (#"\bZelenskyy?\b"#, "泽伦斯基|(?<![A-Za-z])Zelenskyy?(?![A-Za-z])", "泽连斯基"),
    (#"\bHegseth\b"#, "(?<![A-Za-z])Hegseth(?![A-Za-z])", "赫格塞思"),
    (#"\bAraghchi\b"#, "(?<![A-Za-z])Araghchi(?![A-Za-z])", "阿拉格齐"),
    (#"\bMilei\b"#, "(?<![A-Za-z])Milei(?![A-Za-z])", "米莱"),
    (#"\bBroadcom\b"#, "(?<![A-Za-z])Broadcom(?![A-Za-z])", "博通"),
    (#"\bNetflix\b"#, "(?<![A-Za-z])Netflix(?![A-Za-z])", "奈飞"),
    (#"\bAl[ -]Nassr\b"#, "(?<![A-Za-z])Al[ -]Nassr(?![A-Za-z])", "利雅得胜利"),
    (#"\bAl[ -]Hilal\b"#, "(?<![A-Za-z])Al[ -]Hilal(?![A-Za-z])", "利雅得新月"),
    // The followed companies' own words, taken for common ones: "Anthropic" came back as 人类 in 60 of 242 headlines.
    (#"^(?!.*(?i:human|people|mankind|person)).*\bAnthropic\b"#, "人类学|人类|人择|人为", "Anthropic"),
    (#"^(?=.*\bClaude\b)(?=.*(?:\bAnthropic\b|\bAI\b|\bA\.I\.|\bClaude (?:\d|Opus|Sonnet|Haiku|Code)))"#, "克劳德", "Claude"),
    (#"\bStarship\b(?! Entertainment)"#, "星际飞船|(?<![A-Za-z])Starship(?![A-Za-z])", "星舰"),
    (#"^(?i)(?=.*\b(?:SpaceX|Starship|Falcon 9|Blue Origin|New Glenn)\b)(?=.*\b(?:rockets?|boosters?|(?:both|two|first|second|upper)[ -]stages?|Starship|Falcon 9|New Glenn)\b)(?=.*\brecover(?:y|s|ed|ing)?\b)(?!.*\b(?:stocks?|shares?|prices?|econom(?:y|ic)|markets?|valuation|IPO|investors?|selloff|sell-off|slump)\b)"#, "恢复", "回收"),
    (#"(?:\bAI|\bA\.I\.|\bOpenAI)(?:['’]s)?(?: [a-z]+)? [Aa]gents?\b"#, "(?:人工智能|AI|A\\.I\\. ?)(?:特工|代理人?)", "AI智能体"),
    (#"(?:\bAI|\bA\.I\.|\bOpenAI)(?:['’]s)?(?: [a-z]+)? [Aa]gents?\b"#, "特工|代理人?(?!商|权)", "智能体"),
].map { (try! NSRegularExpression(pattern: $0.0), try! NSRegularExpression(pattern: $0.1), $0.2) }

func withTitleNames(_ original: String, _ translated: String) -> String {
    var text = translated
    for entry in titleNames where original.has(entry.source) {
        text = entry.wrong.stringByReplacingMatches(in: text, range: text.whole, withTemplate: entry.right)
    }
    return text.replacingOccurrences(of: #"(OpenAI|Anthropic)(?=AI|Claude|[A-Z]{3})"#, with: "$1 ", options: .regularExpression)
}

/// The translation to show for a headline: names and amounts put right, then checked. nil when it must not be shown.
func checkedTitle(_ original: String, _ raw: String) -> String? {
    let text = repairedAmount(original, withTitleNames(original, simplifiedTitle(raw).trimmingCharacters(in: .whitespacesAndNewlines)))
    return titleProblem(original, text) == nil ? text : nil
}

/// Second wording tried when the first translation fails its check: without quotation marks, which often derail the translator.
func plainerTitle(_ title: String) -> String {
    titleForTranslation(title).replacingOccurrences(of: #"[“”"]|(?<![\p{L}\p{N}])[‘'’]|[’'](?![\p{L}\p{N}])"#, with: "", options: .regularExpression)
}

// MARK: - Which headlines, in which order

private let englishWord = titleRegex(#"[a-z]{4}"#), hanCharacter = titleRegex(#"\p{Han}"#)

/// A headline is translated when it is written in English, whatever feed brought it: the Chinese searches also return English headlines.
/// USGS rows are "显著地震 M5.8 · 34 km ESE of Erciş, Turkey": our own prefix, then an English place.
func isEnglishTitle(_ title: String) -> Bool { title.has(englishWord) && (title.hasPrefix("显著地震") || !title.has(hanCharacter)) }

/// Translations by headline: `shown` is what people read, `matching` what grouping and rules read.
struct TitleTranslations: Sendable {
    var shown: [String: String] = [:]
    var matching: [String: String] = [:]
}

/// Headlines of Chinese sources are never given a translation for grouping, even when they are in English.
func takesMatchingTitle(_ event: WorldEvent) -> Bool { isEnglishTitle(event.title) && !isChineseSource(event.sourceID) }

/// The event with the translations that belong to its present headline (none when there are none); nil when nothing changes.
func retranslated(_ event: WorldEvent, _ known: TitleTranslations) -> WorldEvent? {
    guard isEnglishTitle(event.title) else { return nil }
    var copy = event
    copy.shownTitle = known.shown[event.title]
    if takesMatchingTitle(event) { copy.translatedTitle = known.matching[event.title] }
    return copy.shownTitle == event.shownTitle && copy.translatedTitle == event.translatedTitle ? nil : copy
}

/// Runs a batch call and, when it fails, splits the batch until the headlines that make it fail stand alone, so that one of
/// them never holds up the others. `working` tells a bad headline from a translator that is down: then the error is thrown.
func inParts<T: Sendable>(_ titles: [String], isolation: isolated (any Actor)? = #isolation, working: () async -> Bool,
                          _ call: ([String]) async throws -> [T]) async throws -> (results: [T], bad: [String]) {
    var results: [T] = [], bad: [String] = [], parts = titles.isEmpty ? [] : [titles]
    while let part = parts.popLast() {
        do { results += try await call(part) } catch {
            guard !Task.isCancelled, await working() else { throw error }
            if part.count == 1 { bad += part } else { parts += [Array(part[(part.count / 2)...]), Array(part[..<(part.count / 2)])] }
        }
    }
    return (results, bad)
}

/// Headlines still to translate, each once, in the order of the groups.
func translationQueue(_ groups: [[String]], done: Set<String>) -> [String] {
    var seen = done
    return groups.flatMap { $0 }.filter { seen.insert($0).inserted && isEnglishTitle($0) }
}
