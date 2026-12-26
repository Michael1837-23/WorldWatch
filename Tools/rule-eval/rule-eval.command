#!/bin/zsh
# 规则评测（研究工具，不是 App 的一部分）。见 docs/evaluation/规则评测.md。
#   zsh Tools/rule-eval/rule-eval.command score                 # 用当前规则重跑快照，和标注对比
#   zsh Tools/rule-eval/rule-eval.command score --errors 20     # 另外列出每类错误的前 20 条
#   zsh Tools/rule-eval/rule-eval.command candidates            # 试算候选规则的收益和误伤（先跑过 score）
#   zsh Tools/rule-eval/rule-eval.command trim <索引> <历史> <大事时间> <输出>   # 从 App 数据制作新快照
set -eu
cd "${0:A:h}/../.."
work=.build/rule-eval fixture=Tests/Fixtures/rule-eval
mkdir -p .build/module-cache $work
sources=(Sources/{Feed,Stories,Topics,TopNews,StarNews,TitleCheck,WorldMapData,WorldMap,MapLayers,CameraSources,CameraSnapshots}.swift Tools/rule-eval/main.swift)
# 源码没变就不重新编译。
if [[ ! -x $work/rule-eval || -n $(find $sources -newer $work/rule-eval) ]]; then
  swiftc -O -swift-version 5 -parse-as-library -module-cache-path "$PWD/.build/module-cache" $sources -o $work/rule-eval
fi
case ${1:-score} in
  score)
    xz -dkc $fixture/snapshot.json.xz > $work/snapshot.json
    $work/rule-eval dump $work/snapshot.json $work/verdicts.json
    shift $(( $# > 0 ? 1 : 0 ))
    python3 -I Tools/rule-eval/score.py $work/verdicts.json $fixture/labels.tsv "$@" ;;
  candidates)
    [[ -f $work/verdicts.json ]] || { print -u2 "先跑一次 score"; exit 1 }
    python3 -I Tools/rule-eval/candidates.py $work/verdicts.json $fixture/labels.tsv ;;
  *) exec $work/rule-eval "$@" ;;
esac
