# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## 项目

世界动态（WorldWatch）：macOS 菜单栏 App 加 WidgetKit 桌面组件，Swift / AppKit / SwiftUI，要求 macOS 26+、Apple Silicon、用户自己的 Apple Development 团队签名。没有 Swift Package，工程是 `WorldWatch.xcodeproj`。文档、提交信息和界面文字都用中文。

定位（2026-11-13 用户确定）：盯住用户点名的人、公司和议题，事实报道不漏；重磅大事及时出现；其余小事默认不出现。计划与实测依据在 `docs/路线图.md`，动手前先读它；产品行为说明在 `世界动态-产品与交互设计说明.md`（第 14 节是关注追踪）。

## 命令

```bash
zsh test.command                      # 全部回归测试（不联网），输出 23 组 PASS
zsh build.command                     # Xcode Release 构建 + 严格签名校验，产物 dist/世界动态.app
zsh test.command --follow --local     # 用本机 ~/Library/Application Support/WorldWatch/story-index.json 重算关注列表与大事
zsh test.command --follow             # 同上，但先联网抓全部关注搜索和新浪 7×24
dist/FeedCheck --live                 # 实测全部公开来源（test.command 编译出 dist/FeedCheck）
dist/FeedCheck --cameras [城市ID]      # 实测城市实景来源
zsh Tools/cluster-eval/cluster-eval.command centroid   # 聚类评测工具（独立的参考实现，不用 App 的 Stories.swift）
zsh Tools/rule-eval/rule-eval.command score            # 规则评测：用当前规则重跑 2026-12-25 的快照，和 1835 条标注对比
```

- 测试不是 XCTest：`test.command` 用 `swiftc` 把 `Sources/` 里除 `Main.swift`、`TitleTranslation.swift`、`WorldComponents.swift` 以外的文件和 `Tests/*.swift` 编成一个可执行文件，按组顺序运行，第一个 `require` 失败就 `fatalError`。没有单独跑一条测试的开关；要单测就临时注释 `Tests/FeedCheck.swift` 末尾的组调用，或写一个小的 `@main` 程序和这些源文件一起编译。
- `test.command` 编出的是未优化版本，计时要用 `swiftc -O` 另编。
- `--follow` 的其他参数（`--index`、`--save`、`--dump`、`--topic`、`--only`、`--history`、`--candidates`、`--search`、`--support`）见 `Tests/TopicCheck.swift` 的 `followProbe`。
- `Main.swift` 只有 `build.command` 会编译，改了它必须跑一次构建才知道能不能编过。

## 架构

两个 target：App 编译 `Sources/` 全部文件；组件编译 `Sources/` 里除 `Main.swift` 以外的文件加 `Widget/WorldWatchWidget.swift`。所以 `Feed.swift`、`Stories.swift`、`Topics.swift`、`TopNews.swift`、`StarNews.swift`、`TitleCheck.swift` 里的逻辑要保持纯函数、能在组件进程里运行，App 专有的状态都在 `Main.swift` 的 `EventStore`。

数据流：

1. **抓取**（`Feed.swift`）：约 31 个固定 RSS／JSON 来源每分钟抓一次，各来源合计只留最新 100 条给列表和组件（灾害另计）。
2. **补全来源**（`Topics.swift`）：每个关注对象一个中文、一个英文 Google 新闻搜索，加新浪 7×24。它们只进事件索引，不进 100 条列表。
3. **事件索引**（`Stories.swift`）：72 小时，一般报道 2000 条、关注报道另有 8000 条名额。索引存在 `~/Library/Application Support/WorldWatch/story-index.json`。
4. **聚类** `buildStories`：中文二元组加英文词（中文标题另用 Apple 本机回译）的 IDF 加权，单遍事件质心，门槛 0.28。参数和取舍来自 `docs/evaluation/热点聚类评测.md`，不要凭感觉改；已试过无效的做法记在各版验收记录里。
5. **关注视图** `followAnalysis`：对象归属、媒体分档（一档／二档／三档）、事实与软新闻判定、大事门槛，然后 `threadedRows` 把同一事件的多行合并，`promotedRows` 按「成为大事的时间」排序。
6. **要闻**（`TopNews.swift`，2.17）：先应用行内反馈和灵敏度，再由 `topNews` 按重要度排序；「上次看过之后」、漏抓提示和新浪快讯合并也在这里。排序参数都在 `TopNewsRule`，来自回放实测，不要凭感觉改。
   明星类对象（`majorOnly`，2.18）先由 `StarNews.swift` 按标题判断是不是本人的重大事件，再看家数；改这里的词表要重跑 `Tests/StarNewsCheck.swift` 的真实标题。
7. **共享给组件**：App 把要闻前 40 行写进 App Group 的 `widget-snapshot.json`。组件只读这份摘要，不自己聚类；摘要超过 2 小时就改用关键词匹配。

标题翻译（2.19）：`shownTitle` 给人看，`translatedTitle` 供聚类和规则用，两者不要合并。改译文核对、改写或专名（`TitleCheck.swift`）后，把 `TitleTranslator.engine` 换个名字，旧译文才会重翻。对照表在 `Tests/Fixtures/translation-eval/`。界面一律用 `displayTitle`，它经 `readingTitle` 转成简体（2.20.2），来源名用 `shownSource`（2.20.3）；聚类和规则仍读原来的字段。
本机模型（2.20，`Sources/LocalModel.swift`，只进 App）：只连 127.0.0.1:11434，只写 `shownTitle`，苹果译文先出。只翻看得到的行（`modelTitles`），何时载入由 `modelRound` 定；每条退出路径都要卸载。改提示词后要让旧的模型译文重翻，得换 `SavedTranslation.model` 记的名字。不要在 App 里下载模型或启动 Ollama。

性能约定（2.16）：

- 聚类、特征和标题判定都有跨重算的缓存：`StoryFeatureCache`、`HeadlineFactCache`、`StoryMemo`。
- 不用 App 时最多每 3 分钟重算一次，索引最多每 5 分钟写一次盘。
- 改性能相关代码时，用同一份存下来的索引，对比改前和改后导出的事件与关注行，要求逐字节一致；有意改变结果的规则要单独说明影响。

## 工作约定（用户要求）

- **不加系统通知**：2.14 已按用户要求移除。不要把通知、横幅或权限请求当成功能或修法提出来。
- **每次改动都要提交推送**：`zsh test.command` 通过（加上改了 `Main.swift` 或组件时 `zsh build.command` 通过）后，用中文写提交信息，`git commit` 并 `git push`，不用每次问。失败的构建不要推。不提交 `.build/`、`dist/`。
- **不加 AI 署名**：提交信息、标签和发布说明里都不要写 `Co-Authored-By: Claude` 或「Generated with Claude Code」。
- **大功能可以交给 Codex**：用户觉得 Codex 的额度更便宜。大的多文件功能可以提议写一份任务说明（放仓库根目录 `CODEX_TASK.md`，归档到 `docs/codex-tasks/`），由 Codex 实现并本地提交，Claude 负责验收（看 diff、跑测试和构建、核对界面）后推送。
- **发版**：
  - 版本号在 `Config/AppInfo.plist` 和 `Widget/Info.plist`（`CFBundleShortVersionString`、`CFBundleVersion`）两处同时改。
  - 每版写 `CHANGELOG.md`，以及 `docs/acceptance/升级验收记录-<版本>.md`。验收记录要写起因、实现、测试、实测、构建安装，以及「未验证与已知限制」。
  - 版本状态更新到 `docs/路线图.md`。
- **安装**：
  1. 退出 App：`osascript -e 'quit app "世界动态"'`。
  2. 备份当前版本到 `.build/installed-before-build<N>.app`。
  3. `ditto dist/世界动态.app ~/Applications/世界动态.app`，然后 `codesign --verify --deep --strict`。
  4. 用 `lsregister -f` 注册，结束 `WorldWatchWidget.appex` 进程让组件重启。
  5. `open -g` 在后台启动。

## 环境限制

- 命令行读不了 App Group 容器（`Operation not permitted`），要看关注列表请用 `--follow --local`。
- 命令行没有屏幕录制权限，`screencapture` 截不到窗口；电脑操控工具也找不到这个只在菜单栏运行的 App。目测界面的办法：把生产视图（`EventRow`、`StoryMembersView`、`WidgetRow` 等）拷一份、去掉 `@main` 编进预览程序，用 NSHostingView 离屏渲染。不要在预览里创建 `EventStore`，它会读写用户数据。
- 这台 Mac 上 Python 的 urllib 会 TLS 证书校验失败，抓网页用 `curl`。
- FoundationModels 在这台 Mac 上是 `deviceNotEligible`，本机 AI 不可用。
