#!/usr/bin/env python3
"""试算候选规则：各去掉多少行、误伤多少值得看的行。不改 App。用法：python3 -I candidates.py verdicts.json labels.tsv

这些词表是看着同一批标注里的错误写的，数字偏乐观；采用之前要在另一天的快照上再验证。
"""
import json, re, sys

v = json.load(open(sys.argv[1])); H = {h["id"]: h for h in v["headlines"]}
L = {p[0]: p for p in (l.rstrip("\n").split("\t") for l in open(sys.argv[2]) if l[0] != "#")}
R = [r for r in v["rows"] if r["id"] in L]
text = lambda r: H[r["id"]]["title"] + "\n" + H[r["id"]]["zh"]
want = lambda r: L[r["id"]][4] == "n" and L[r["id"]][5] != "1"
fact = lambda r: L[r["id"]][4] == "n"
has = lambda p: (lambda r, c=re.compile(p, re.I): bool(c.search(text(r))))

STOCK = has(r"\b(?:nvidia|spacex|apple|tesla|tsmc|anthropic|nike|ai chip|shipping) stocks?\b|\bstock (?:investors|target|price|hits|\$)|\bstocks (?:to buy|that could|investors)|52-week|record inflows|\bcathie wood\b|\bburry\b|\bunderweight\b|\bseasonal returns\b|\bshare price\b"
            r"|\binvestment in \w+ now\b|wall street|概念股|受惠股|板块|涨停|地天板|目标价|大空头|女股神|增持|减持|做多|做空|油价|天然气(?:期货|价格|连续)|市值.{0,6}(?:突破|破|超过)|创.{0,8}新高|A股|美股|港股")
PRODUCT = has(r"机模|盖板|横评|\bleak(?:s|ed)?\b|\brumou?red\b|screen protector|\bdeals?:|last-minute deal|giving away|won[’']t turn on|\brolls? out fsd|\bfsd v?\d+\.\d|afternoon tea|\bjersey\b|\bremake\b|申领指引|动画能力|教大家|\bnow offers\b|race$|car(?:go)? box")
GOSSIP = has(r"流言板|婚礼|\bwedding\b|秀恩爱|放闪|昆凌|biopic|\bplaying elon\b|\bkitten\b|santa|\bmusic video\b|球鞋|炮轰|豪饮|喊话.*(?:复合|耐克)|\bbacks kevin\b|napa valley")
LOCAL = has(r"两岸青年|书画|童谣|曲艺|艺术展|艺术周|嘉年华|宣介会|授牌|颁奖|表彰|启动仪式|启幕|典型案例|好人|营商环境|开馆|科普|实践团|大会在|会员大会|专题培训|文化交流|\bfilm night\b|船政|暖心")
OPINION = has(r"[?？]\s*$|^(?:inside|why|how|could|will|is|can|what)\b|\binsights? from\b|\bat the heart of\b|\bhighlights?\b|\bin pictures\b|图集|壹视界|新闻会客厅|新漫评|[丨｜|].{0,10}(?:观|评|漫)|值得关注|读懂|内幕|时间线|十年|第.章|must prepare|have never been|has never been|christmas (?:around|celebrations|markets?)")


def named(r):   # 不超过 3 家的小行，标题要点到至少一个对象的名
    return r["outlets"] > 3 or not r["topics"] or bool(set(r["topics"]) & set(H[r["id"]]["topics"]))


pair = lambda r: r["outlets"] == 2 and r["primary"] == 0 and not H[r["id"]]["action"]
rules = [("行情和荐股词", STOCK), ("产品与推广词", PRODUCT), ("八卦人情词", GOSSIP), ("地方活动词", LOCAL), ("评论专题词", OPINION),
         ("只有 2 家、没有一档媒体、标题没有动作词", pair), ("小行的标题没点对象的名", lambda r: not named(r))]
rules = [(n, (lambda r, f=f: not r["major"] and f(r))) for n, f in rules]
total = sum(map(want, R))
print(f"现在：{len(R)} 行，值得看 {total}（{100 * total / len(R):.0f}%），是事实报道 {100 * sum(map(fact, R)) / len(R):.0f}%\n")
print("| 改法 | 去掉 | 其中不是事实报道 | 误伤值得看的 | 剩下的行 | 值得看的占比 |\n| --- | --- | --- | --- | --- | --- |")
def report(name, drop):
    gone = [r for r in R if drop(r)]; left = [r for r in R if not drop(r)]
    print(f"| {name} | {len(gone)} | {sum(not fact(r) for r in gone)} | {sum(map(want, gone))} | {len(left)} | {100 * sum(map(want, left)) / len(left):.0f}% |")
    return gone
for n, f in rules: report(n, f)
report("前五项词表合用", lambda r: any(f(r) for _, f in rules[:5]))
gone = report("全部合用", lambda r: any(f(r) for _, f in rules))
day = [r for r in R if r["age"] <= 24]
print(f"\n最近 24 小时：{len(day)} 行 → 全部合用后 {sum(r not in gone for r in day)} 行")
if "--lost" in sys.argv:
    for n, f in rules:
        for r in R:
            if f(r) and want(r): print(f"误伤（{n}）{r['outlets']} 家 {r['title'][:60]}")
