#!/usr/bin/env python3
"""把当前规则的判定和标注对比。用法：python3 -I score.py verdicts.json labels.tsv [--errors 条数]

labels.tsv 每行：标题编号、抽样来源、权重（这一层的总数除以抽样数）、对象、类型、分量、媒体、标题。
"""
import collections, json, os, sys

verdicts = json.load(open(sys.argv[1]))
show = int(sys.argv[sys.argv.index("--errors") + 1]) if "--errors" in sys.argv else 0
CODE = dict(mu="musk", tr="trump", nv="nvidia", sx="spacex", uc="us-china", ua="ukraine", tw="taiwan", me="mideast", oa="openai", an="anthropic", ap="apple",
            te="tesla", ts="tsmc", sz="shenzhen", cq="chongqing", nk="nike", ad="adidas", gm="gem", jc="jaychou", cz="chenze", tf="toefl", sa="saudi", eu="europe")
heads = {h["id"]: h for h in verdicts["headlines"]}
rows = verdicts["rows"]
labels = {}
# 标注的意思是「标题点了名」。2.18 起只收重大新闻的对象（明星）点了名也可以不标，删掉的对象（托福）不会再标，都不算漏标。
STARS = set(verdicts.get("majorOnly", []))
ASIDE = STARS | (set(CODE.values()) - set(verdicts.get("topics", CODE.values())))
setaside = 0
for line in open(sys.argv[2]):
    if line.startswith("#") or not line.strip():
        continue
    i, stratum, weight, topics, kind, size, publisher, title = line.rstrip("\n").split("\t")
    names = [] if topics == "-" else topics.split(",")
    codes = {CODE[t.rstrip("?")] for t in names}
    setaside += bool(ASIDE & {CODE[t] for t in names if not t.endswith("?")})
    labels[i] = dict(stratum=stratum, weight=float(weight), must={CODE[t] for t in names if not t.endswith("?")} - ASIDE,
                     may=codes, kind=kind, size=int(size), publisher=publisher, title=title)
# 复核过的例外：标题没点名，但行内多家报道点了名，算标对。
accept = os.path.join(os.path.dirname(sys.argv[2]), "accept.tsv")
for line in open(accept) if os.path.exists(accept) else []:
    if not line.startswith("#"):
        i, topic, _ = line.split("\t", 2)
        labels[i]["may"].add(CODE[topic])
pct = lambda a, b: f"{100 * a / b:.0f}%（{a:.0f}/{b:.0f}）" if b else "—"
errors = collections.defaultdict(list)


def table(title, header, body):
    print(f"\n## {title}\n\n| " + " | ".join(header) + " |\n|" + " --- |" * len(header))
    for line in body:
        print("| " + " | ".join(map(str, line)) + " |")


# 1. 用户看到的行。行首的标题换了、没有标注的行不计。
labelled = [(r, labels[r["id"]]) for r in rows if r["id"] in labels]
print(f"关注行 {len(rows)}，其中有标注 {len(labelled)}")
if ASIDE:
    print(f"只收重大新闻或已删除的对象：{'、'.join(sorted(ASIDE))}。标注记的是「标题点了名」，和这个标准不同，"
          f"所以它们的 {setaside} 条标注不计入「该标的标上了」和漏掉的标题；标上了的行仍查标得对不对。")
wanted = lambda l: l["kind"] == "n" and l["size"] >= 2
def quality(group):
    n = len(group)
    return [n, pct(sum(wanted(l) for _, l in group), n), pct(sum(l["kind"] == "n" and l["size"] == 1 for _, l in group), n), pct(sum(l["kind"] != "n" for _, l in group), n)]
body = [["要闻前 8"] + quality([x for x in labelled if x[0]["rank"] < 8]), ["要闻前 20"] + quality([x for x in labelled if x[0]["rank"] < 20]),
        ["要闻前 40"] + quality([x for x in labelled if x[0]["rank"] < 40]), ["要闻前 120"] + quality([x for x in labelled if x[0]["rank"] < 120]),
        ["全部"] + quality(labelled), ["只有 1 家"] + quality([x for x in labelled if x[0]["outlets"] == 1]),
        ["2 家"] + quality([x for x in labelled if x[0]["outlets"] == 2]), ["3–5 家"] + quality([x for x in labelled if 3 <= x[0]["outlets"] <= 5]),
        ["6 家以上"] + quality([x for x in labelled if x[0]["outlets"] >= 6]), ["标为大事"] + quality([x for x in labelled if x[0]["major"]])]
table("看到的行值不值得看", ["范围", "行数", "值得看的事实", "小事", "不是事实报道"], body)
kinds = collections.Counter(l["kind"] for _, l in labelled if l["kind"] != "n")
print("\n不是事实报道的行，按类型：", dict(kinds))
for r, l in labelled:
    if l["kind"] != "n":
        errors["看到了不是事实报道的行：" + l["kind"]].append((r["outlets"], l))

# 2. 对象标对没有：行上的对象和标题的标注比。
stat = collections.defaultdict(lambda: [0, 0, 0, 0])
for r, l in labelled:
    for t in r["topics"]:
        stat[t][0] += 1; stat[t][1] += t in l["may"]
        if t not in l["may"]:
            errors["行标错对象：" + t].append((r["outlets"], l))
    for t in l["must"]:
        stat[t][2] += 1; stat[t][3] += t in r["topics"]
        if t not in r["topics"]:
            errors["行漏标对象：" + t].append((r["outlets"], l))
total = [sum(v[k] for v in stat.values()) for k in range(4)]
table("对象标得准不准", ["对象", "标对", "该标的标上了"], [["合计", pct(total[1], total[0]), pct(total[3], total[2])]] +
      [[t, pct(v[1], v[0]), pct(v[3], v[2])] for t, v in sorted(stat.items(), key=lambda x: -x[1][0])])

# 试算：不超过 3 家的行，去掉标题没点名的对象（一个都没点名的行不动）。
cut = [0, 0]
for r, l in labelled:
    named = set(heads[r["id"]]["topics"])
    if r["outlets"] <= 3 and named & set(r["topics"]):
        for t in set(r["topics"]) - named:
            cut[t in l["may"]] += 1
print(f"\n试算「3 家以下的行只留标题点名的对象」：去掉标错的 {cut[0]} 处，误删标对的 {cut[1]} 处；标对率 → {pct(total[1] - cut[1], total[0] - sum(cut))}")

# 3. 没显示的标题里漏掉了什么：按抽样权重推算到全部。
hidden = [(heads[i], l) for i, l in labels.items() if i in heads and heads[i]["row"] < 0]
def reason(h):
    if h["tier"] == 3: return "媒体被丢弃"
    if not h["topics"]: return "没提到关注对象，又不够大事"
    if h["tick"]: return "判为行情"
    if h["soft"]: return "判为软新闻"
    if h["nonEvent"]: return "判为非事件"
    if h["outlets"] < 2 and not h["action"]: return "只有 1 家，没有动作词"
    if h["outlets"] < 2 and h["tier"] == 2: return "只有 1 家，又不是一档媒体"
    return "其他"
why = collections.defaultdict(lambda: [0, 0, 0, 0.0])
for h, l in hidden:
    w = why[reason(h)]
    miss = l["kind"] == "n" and l["size"] >= 2 and (bool(l["must"]) or l["size"] == 3)
    w[0] += 1; w[1] += miss; w[2] += l["kind"] == "n" and l["size"] == 3; w[3] += miss * l["weight"]
    if miss:
        errors["没显示，但值得看：" + reason(h)].append((h["outlets"], l))
table("没显示的标题，按原因", ["原因", "抽样", "其中值得看的", "其中重磅", "推算全部值得看的标题"], [[k, v[0], v[1], v[2], f"约 {v[3]:.0f}"] for k, v in sorted(why.items(), key=lambda x: -x[1][3])])

# 4. 标题判定本身：不管最后显示没有。
known = [(heads[i], l) for i, l in labels.items() if i in heads]
def rule(name, says, truth):
    tp = sum(says(h) and truth(l) for h, l in known); said = sum(bool(says(h)) for h, _ in known); real = sum(truth(l) for _, l in known)
    for h, l in known:
        if says(h) and not truth(l): errors[name + "：误判"].append((h["outlets"], l))
        if not says(h) and truth(l): errors[name + "：漏判"].append((h["outlets"], l))
    return [name, pct(tp, said), pct(tp, real)]
table("单条标题的判定", ["规则", "判了且判对", "该判的判到了"], [
    rule("行情", lambda h: h["tick"], lambda l: l["kind"] == "m"),
    rule("软新闻或非事件", lambda h: not h["factual"], lambda l: l["kind"] in "opag"),
    rule("足球", lambda h: h["football"], lambda l: l["kind"] == "s")])
if show:
    for name, items in sorted(errors.items(), key=lambda x: -len(x[1])):
        print(f"\n### {name}（{len(items)}）")
        for outlets, l in sorted(items, key=lambda x: -x[0])[:show]:
            print(f"- {outlets} 家 [{l['kind']}{l['size']} {','.join(sorted(l['may']))}] {l['publisher']}｜{l['title'][:90]}")
