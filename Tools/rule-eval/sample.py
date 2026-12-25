#!/usr/bin/env python3
"""从 dump 的结果里分层抽样，写出盲标清单：只有编号、媒体和标题，不带规则的判定。

用法：python3 -I sample.py verdicts.json 输出目录 [每批条数]
"""
import json, random, re, sys

verdicts, out = json.load(open(sys.argv[1])), sys.argv[2]
size = int(sys.argv[3]) if len(sys.argv) > 3 else 400
rng = random.Random(20261225)
heads = {h["id"]: h for h in verdicts["headlines"]}
shown = [r["id"] for r in verdicts["rows"] if r["id"] in heads]
rest = [h for h in verdicts["headlines"] if h["row"] < 0]
QUIET = {"gem", "jaychou", "chenze", "toefl", "nike", "adidas"}
strata = {
    "row": shown,                                                                              # 用户看得到的每一行
    "member": [h["id"] for h in verdicts["headlines"] if h["row"] >= 0 and h["id"] not in set(shown)],  # 行内其余报道
    "quiet": [h["id"] for h in rest if QUIET & set(h["topics"])],                              # 安静对象里没显示的
    "topic": [h["id"] for h in rest if h["topics"] and not QUIET & set(h["topics"])],          # 提到关注对象但没显示的
    "other": [h["id"] for h in rest if not h["topics"]],                                       # 没提到关注对象也没显示的
}
quota = {"row": 10**6, "member": 160, "quiet": 160, "topic": 480, "other": 320}
picked = []
for name, ids in strata.items():
    take = rng.sample(sorted(ids), min(quota[name], len(ids)))
    print(f"{name}: 共 {len(ids)}，抽 {len(take)}")
    picked += [(name, i, len(ids) / len(take)) for i in take]
rng.shuffle(picked)
again = [("again", i, 0) for _, i, _ in rng.sample(picked[: len(picked) // 2], 60)]               # 后半程重标 60 条，量一致性
tail = picked[len(picked) // 2:] + again
rng.shuffle(tail)
items = picked[: len(picked) // 2] + tail
with open(f"{out}/sample.tsv", "w") as f:
    for n, (name, i, weight) in enumerate(items, 1):
        f.write(f"{n}\t{i}\t{name}\t{weight:.3f}\n")
squash = lambda t: re.sub(r"\s+", " ", t).strip()
for b in range(0, len(items), size):
    with open(f"{out}/batch{b // size + 1}.txt", "w") as f:
        for n, (_, i, _) in enumerate(items[b:b + size], b + 1):
            h = heads[i]
            title = squash(h["title"])
            if not re.search(r"[\u3400-\u9fff]", title) and not title.isascii() and len(re.findall(r"[^\x00-\u024f\u2000-\u206f]", title)) > 5:
                title = squash(h["zh"]) or title          # 阿拉伯文、日文等：看译文
            f.write(f"{n}|{h['publisher'][:14]}|{title[:130]}\n")
print("合计", len(items))
