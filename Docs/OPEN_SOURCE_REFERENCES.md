# Facet 开源参考与依赖 v0.2

> 2026-12-15 调研，同日随 PLAN v0.2 更新。M0 结果与 M1 定版见 §2、§4。三应用联动与产品形态的调研见 [ECOSYSTEM_RESEARCH](ECOSYSTEM_RESEARCH.md)。

## 1. 产品与架构参考

| 项目 | 借鉴什么 | 不借鉴什么 |
|---|---|---|
| [tobi/qmd](https://github.com/tobi/qmd) | 本地 Markdown 混合检索：BM25（SQLite FTS5）+ 向量 + RRF 融合 + 重排，单个 SQLite 文件，stdio MCP 服务，按 collection 划范围 | node-llama-cpp 运行时；查询扩展交给调用方 Agent |
| [Basic Memory](https://github.com/basicmachines-co/basic-memory) | Markdown 文件即记忆、SQLite 只做索引、MCP 读写工具的划分、`import claude` 导入会话 | 往用户文件里写 `permalink`；它自己的观察 / 关系语法 |
| [Letta Context Repositories](https://www.letta.com/blog/context-repositories) | 记忆是 Markdown 目录，每次改动一次 git 提交；常驻文件与按需文件分开；每个文件 frontmatter 写 description | Agent 运行时、云端同步 |
| [Claude memory tool](https://platform.claude.com/docs/en/agents-and-tools/tool-use/memory-tool) | 记忆命令集（view / create / str_replace / insert / delete / rename） | — |
| [Zep Graphiti](https://github.com/getzep/graphiti) | 事实带有效期，被取代时关闭而不删除（PLAN M13） | 图数据库与实体抽取流水线 |
| [Karpathy LLM Wiki](https://gist.github.com/karpathy/442a6bf555914893e9891c11519de94f) | raw / wiki / schema 分层，ingest、query、lint 三个操作；用户的库已按此组织 | — |
| [Open Knowledge Format](https://github.com/open-knowledge-format/open-knowledge-format/blob/main/SPEC.md) | 库根 `description` 供多库选择；`type`、`status`、`sources`、`verified` 等字段命名 | 不把 wikilink 当链接的规定 |
| [Claude Skills 写作指南](https://platform.claude.com/docs/en/agents-and-tools/agent-skills/best-practices) | 渐进式披露：正文 500 行以内，超过 100 行开头放目录，引用只往下一层。用于拆分超长 wiki 页 | — |
| Anthropic Contextual Retrieval | 分块前加上下文再做 embedding；先用「文档标题 › 小节路径」做低成本版本 | — |
| [FSRS](https://github.com/open-spaced-repetition) | 复习排期；状态由复习日志重放得出 | 参数优化器（先用默认权重） |
| [Obsidian Spaced Repetition](https://community.obsidian.md/plugins/obsidian-spaced-repetition)、[Claudian](https://github.com/YishenTu/claudian) | 卡片识别方式、在库目录里调用 Claude Code / Codex 的做法 | 插件形态 |
| [Obsidian CLI](https://obsidian.md/help/cli)、[Web Clipper](https://obsidian.md/clipper)、Raycast script commands | 采集入口（PLAN D2）：网页按模板存 Markdown，命令行写入文件 | — |
| micod（本机 `~/Projects/micod`） | 技术栈与 SwiftPM 三层结构、`bundle.sh`、Claude Code / Codex 无头调用与输出解析、MCP 服务实测（Codex `experimental` 字段兼容）、GRDB 用法、四家会话解析器（PLAN M12） | 调用树、方案审核 |
| Caby（本机 `~/Projects/Caby`） | MarkdownUI + Highlightr 原生渲染（本机已编译验证）、AGENTS.md 开发约定 | 划词、OCR |

## 2. 依赖与选型

| 依赖 | 用途 | 采用情况 |
|---|---|---|
| [GRDB.swift](https://github.com/groue/GRDB.swift) 7.12.1 | SQLite、迁移、WAL、FTS5 | M1，已编译并实测 |
| [swift-argument-parser](https://github.com/apple/swift-argument-parser) 1.8.2 | `facet` 子命令 | M1，已编译并实测 |
| [Yams](https://github.com/jpsim/Yams) 6.3.0 | 解析 frontmatter 与 `facet.yaml` | M1，清单与笔记 fixture 通过 |
| [MCP swift-sdk](https://github.com/modelcontextprotocol/swift-sdk/tree/1.0.0-rc.2) 1.0.0-rc.2 | stdio 服务端 | M1，macOS 15 起，原生接受嵌套 experimental |
| [swift-markdown-ui](https://github.com/gonzalezreal/swift-markdown-ui) 2.4.1 + [Highlightr](https://github.com/raspu/Highlightr) 2.3.0 | 短内容渲染候选 | Caby 已验证。Facet 未引入这两项依赖，Agent 回复和复习预览由 `StudyPreview` 复用 FloKit。MarkdownUI 的后继项目为 [Textual](https://github.com/gonzalezreal/textual) |
| [bitbemol/swift-fsrs](https://github.com/bitbemol/swift-fsrs/tree/cfcec4ea380c77c44f654743cc979bcd6b24ed83) | FSRS-6 重放 | 上游无版本标签，按完整 revision 固定。Hard 差异见 §4 |
| [FloKit](https://github.com/Altimor/flo-state/tree/5e36d50) | 阅读与编辑 | M2a 以两个本地 SwiftPM target 接入 FacetApp，主窗口验收见 §4 |

FloKit 源码固定在 [Altimor/flo-state 5e36d503395c4e58b3ebe4d3d9e740d45fa4b4b0](https://github.com/Altimor/flo-state/tree/5e36d503395c4e58b3ebe4d3d9e740d45fa4b4b0)。`App/Vendor/flo-state/` 仅保留 LICENSE、Sources/FloCore 和 Sources/FloKit。沿用上游 Swift 5 语言模式和 FloCore 的 Resources 复制规则，打包带上 `Facet_FloCore.bundle`。不包含 FloStateNative、Sparkle 和上游测试。以下列出主要本地补丁，完整历史见 `git log -- App/Vendor`。

- Facet 只用上游编辑器。不要随版本更新重新引入独立应用的工作区启动和树、标签与会话、文件索引与内容检索、文件监听、保存与调度、文本合并，以及上游专用的按键回放和离屏快照工具。保留渲染、链接、粘贴与主题实际引用的 `FloCore/App` 源码。笔记和图片路径由 FacetCore 解析，`LinkPaths` 只做 Markdown 目标文本的格式化和反转义。`Editor/Images.swift` 按宿主解析出的文件与 PDF 页码缓存图片。两个目标都没有作为独立库产品对外发布。
- FloCore 的 `App/Localization.swift` 指定简体中文包，FloKit 编辑菜单沿用这套翻译，其中「拷贝」统一为「复制」。
- FloCore 的 `Render/RenderPlanner.swift` 让 `Mode` 带字符串原始值，用于保存默认文档模式。
- `Render/RenderPlanner.swift` 在代码块首行只显示语言名，末行和没有语言的首行收成留白。光标进入代码块时仍显示完整标记。
- FloKit 的 `Editor/FindOverlay.swift` 按文字段绘制高亮和下划线并检测点击。`Editor/EditorTheme.swift` 不再定义固定划线颜色，配色由 FacetApp 提供。`Editor/EditorController.swift` 将单击、选区和只读菜单交给 Facet，`Editor/TableOverlay.swift` 的闭包菜单项供正文和 PDF 共用。
- `Editor/EditorController.swift` 让自定义按键、输入、命令、复选框、粘贴和右键菜单遵守 `isEditable`。这些操作可以绕过 NSTextView 的原生编辑流程，图片粘贴保留 5 MiB 限制。Finder 图片按系统文件类型保留扩展名和字节，剪贴板 TIFF 仍转 PNG。`Editor/Paste.swift` 通过 `savePastedImage` 让宿主核对当前工作区并保存，失败不改编辑器，不引入上游 WorkspaceFS、忽略规则或独立配置存储。
- `Editor/Folding.swift` 和 `Editor/EditorController.swift` 在折叠或展开时保持标题的屏幕位置，批量操作保持视口顶部的内容。光标移出被折叠的正文时不滚动，先排好并显示可见段落，再按全文排版结果校正滚动条和视口。正文样式改变并重排后总会重排视口，避免页面停在空白。
- `Editor/TableOverlay.swift` 在只读时让表格点击穿透到正文，避免独立的单元格编辑框接管输入。`Editor/EditorController.swift` 只从本编辑器的活动单元格提取组字状态。`draftText` 用与实际提交相同的 `editedGrid` 预演整篇正文，供宿主检查链接，保留表格、行内代码与注释上下文。
- `Editor/Images.swift` 按正文栏 2 倍宽（最宽 1600 像素）解码位图，原样解码论文大图时 Topograph 峰值约 500 MiB。

### 2.1 阅读与编辑组件（PLAN D1，M0 比较）

原则：优先原生，也接受轻量的非原生组件（系统 WKWebView，不用 Electron）。阅读和编辑共用一个组件。

| 路线 | 候选 | 要点 |
|---|---|---|
| ① 原生 | [Flo State Native](https://github.com/Altimor/flo-state/wiki) 的 FloKit | AppKit + TextKit 2，编辑路径里没有 WebView；表格、KaTeX 公式、Mermaid、图片以小部件形式内联显示，带 wikilink 补全。已验证可单独构建 FloCore + FloKit，详见 §4 |
| ① 原生 | [Edmund](https://awesome.ecosyste.ms/projects/github.com%2FI7T5%2FEdmund) | AppKit + TextKit 2，行内实时预览，可选开启公式和 Obsidian 语法（含 wikilink） |
| ① 原生 | [swift-markdown-engine](https://github.com/nodes-app/swift-markdown-engine) | TextKit 2 编辑器包，实时样式、wikilink、公式、嵌入，pre-1.0；源自闭源应用 Nodes |
| ① 原生 | [Clearly](https://github.com/joshdpowell/clearly)、[Writ](https://ceesaxp.github.io/writ/)、[FSNotes](https://github.com/glushchenko/fsnotes) | 原生 Markdown 编辑器，可参考实现；FSNotes 的公式与 wikilink 支持未确认 |
| ② 轻量非原生 | CodeMirror 6 + 实时预览扩展：[codemirror-markdown-hybrid](https://cdn.jsdelivr.net/npm/codemirror-markdown-hybrid@1.2.2/README.md)、Silkdown、[codemirror-rich-markdoc](https://github.com/segphault/codemirror-rich-markdoc) | Obsidian 的编辑器就是 CodeMirror 6；光标所在行显示源码，其他行渲染，与 Obsidian 实时预览同一思路。保底路线 |
| ② 轻量非原生 | [MarkEdit](https://github.com/MarkEdit-app/MarkEdit) | 原生 Mac 外壳 + WKWebView 里的 CodeMirror 6，作者专门写过为什么不用 TextKit（[Why MarkEdit](https://github.com/MarkEdit-app/MarkEdit/wiki/Why-MarkEdit)）。路线 ② 的外壳与打包做法照它 |
| ② 轻量非原生 | [Vditor](https://gitee.com/pine/Vditor) 的即时渲染模式、[Milkdown](https://milkdown.dev) | 最接近 Typora 的编辑方式；Vditor 的代码块不能所见即所得编辑 |
| 只读辅助 | [LaTeXSwiftUI](https://docsearch.algolia.com/mcp/docs/repo/colinc86/latexswiftui) | 在 SwiftUI 里渲染公式，用于卡片等短内容 |

体验标杆（闭源）：Bear、iA Writer、Nodes 是原生实现；Typora（macOS 上用系统 WebKit）和 Obsidian（Electron + CodeMirror 6）是网页实现。

M0 比较方法：同一批真实笔记（含大量公式的论文笔记、callout 多的 wiki 页、40 KB 的最长页、带 `![[x.pdf#page=3]]` 的页面），看渲染是否正确、打开与滚动是否流畅、编辑时光标和布局是否跳动、内存占用。

M4 再定：

- **向量存储**：编译层与概念层约 12 MB 文本，切块后一万块左右。先用 Accelerate 暴力计算余弦（512 维 Float16 约 10 MB 内存），不引依赖；超过十万块再上 sqlite-vec。
- **Embedding 模型**：首选 Qwen3-Embedding-0.6B（多语言、可截断维度、32K 上下文），运行方式实测后三选一：Core ML / Core AI 导出版；MLX Swift（需要 Metal 编译器，本机 `xcrun -f metal` 找不到，进程内编译大概率不行）；`uv` 拉起 mlx-embeddings 子进程。系统自带的 `NLContextualEmbedding` 作基线。用 20 条真实中文查询比较召回。

## 3. 构建环境

- 本机 macOS 27.2、Apple M5、16 GB 内存，Swift 6.4.2，**只有 Command Line Tools，没有 Xcode**。
- micod 的记录：默认的 27.2 SDK 加载不了 SwiftUI 宏，构建和测试指定 `/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk`；依赖里带 `.metal` 着色器的包编译不了。
- Obsidian 1.15.0；两个库启用的社区插件只有 linter、custom-attachment-location、webdav-sync。

## 4. M0 实测记录

2026-12-16，Apple Silicon，只有 Command Line Tools。真实笔记本地只读，索引、比较用组件和模拟库均放在库外的临时目录。

### ① 构建与打包通过

Swift 6.4.2、SwiftPM 工具版本 6.3、macOS 26.5 SDK。按 [AGENTS.md §6](../AGENTS.md) 执行 build、test 和 `Scripts/bundle.sh`。SwiftUI 应用壳、FacetCore、CLI、Yams 都能编译，Swift Testing 6 项通过，包内 helper 可直接运行。CLT 会报缺少部分 Developer 搜索目录的 ld 警告，未影响链接。未用 Xcode 或 Metal 编译器。

首次解析依赖时网络慢，复用了 micod 的本机 SwiftPM Git 缓存和 GRDB 的 SQLiteLib 子模块，并从上游按标签浅取 Yams、swift-crypto。项目清单和 Package.resolved 仍指向上游，无本地路径依赖。未单独验证空缓存整套下载。

### ② D1 选择 FloKit

在临时 SwiftPM 工程里单独构建 FloCore 和 FloKit（flo-state 5e36d50，去掉应用和 Sparkle 更新依赖），对照系统 WKWebView 中的 CodeMirror 6 + codemirror-markdown-hybrid 1.2.2 + 本地 KaTeX 样式。两边均载入同一份 Markdown，不访问远程附件。真实全文测打开、滚动和编辑，另用保留原格式的摘段和本地附件查渲染。

| 真实笔记 | 字节 | FloKit 首次显示 / 布局与组件就绪（毫秒） | CodeMirror 首次显示（毫秒） | 21 次滚动总耗时，原生 / 网页（毫秒） | 原生峰值 RSS（MiB） | 网页宿主 + WebContent 采样 RSS（MiB） |
|---|---:|---:|---:|---:|---:|---:|
| AI wiki，RLVR | 40,375 | 252 / 2,300 | 44 | 444 / 399 | 217 | 90 + 177 |
| CV 论文，Topograph | 43,921 | 158 / 4,696 | 62 | 660 / 401 | 437 | 90 + 228 |
| AI 论文，TimeLens | 16,581 | 99 / 373 | 46 | 400 / 350 | 165 | 90 + 120 |

单次本机观测。960 × 760，计时从已有编辑器或已加载脚本的 WebView 接收文本开始。原生用离屏 AppKit 绘制，再等异步组件和全文布局。网页等两次动画帧，未渲染 Obsidian 附件。滚动从顶到底取 21 个位置，原生每步给 RunLoop 约 1/60 秒，网页每步等待一帧。原生用 `/usr/bin/time -l`，网页用进程启动约 1 秒时的 `ps` 快照，未计 GPU。两者工作量和采样时点不同，不能据此推算实际帧率或整机内存差。

| 内容 | FloKit | CodeMirror 候选扩展 |
|---|---|---|
| 公式和表格 | 块公式、表格可显示，表格内行内公式显示源码，宽表需适配 | 块公式和表格内公式可显示 |
| callout | 显示为引用，标记被当作链接 | 显示为引用，保留标记 |
| wikilink、PNG | 显示别名及本地图片 | 双链和 Obsidian 图片嵌入显示源码 |
| PDF 嵌入 | 显示链接，未内联页面 | 显示源码 |
| 编辑 | 三篇载入文本一致，首位插入 x 后光标位置 1，按键处理约 5–13 毫秒 | 三篇同样通过文本与光标检查，使用编辑器事务插入 |

原生首屏较慢，公式和图片密集页的异步布局尤其耗时。优先采用原生的理由是现成的双链、附件和 AppKit 编辑能力，M2 可共用一套文本模型。M2 需补 PDFKit 页码嵌入、callout、表格内公式，避免在打开时等待全文组件。两种候选都不能直接满足全部 K02/K05。尚未验证中文输入法、连续编辑的光标与布局稳定性、点击跳转和 Obsidian 保存往返。

### M2a FloKit 实测

2026-12-16，在真实屏幕的主窗口实测（1160 × 760，优化编译，只读打开真实库）。首屏、组件和滚动未达门槛的只有大文档首次打开时的主线程间隔；图片按正文栏缩小解码后，Topograph 峰值降到约 300 MiB。

| 只读样本 | 字节 | 首屏（ms） | 全文和组件（ms） | 打开 / 滚动最长心跳间隔（ms） | 峰值 RSS（MiB） |
|---|---:|---:|---:|---:|---:|
| AI wiki · RLVR | 40,375 | 215 | 2,106 | 225 / 105 | 243 |
| CV 论文 · Topograph | 43,921 | 190 | 5,069 | 208 / 86 | 519，缩小解码后 300–305 |
| AI 论文 · TimeLens | 16,581 | 139 | 391 | 126 / 18 | 209 |
| AI wiki · RLHF 与偏好优化 | 36,187 | 171 | 899 | 179 / 23 | 237 |
| AI wiki · 文本向量化与向量检索 | 29,821 | 154 | 841 | 166 / 15 | 228 |
| AI wiki · 面经索引 | 27,095 | 118 | 134 | 131 / 15 | 199 |

- 打开间隔几乎都是同步的 `load`（解析加 `ensureFullLayout()`）。冷启动后首次打开 40 KB 文档为 166–235 ms，同一进程再打开其他文档为 55–115 ms。上游有意全文布局，避免 TextKit 2 估算高度导致滚动和点击跳动，因此未改。
- 公式在后台渲染，全文就绪的 2–5 秒内主线程没有超过上表的间隔。
- 连开 10 篇再回到 RLVR：RSS 在 270–290 MiB 之间波动，回访 280 MiB，没有持续上升。该组在缩小解码前测得，峰值 537 MiB 来自 Topograph 图片。
- 临时副本编辑测试中，Topograph 插入后保存，与原文件的 diff 只有插入的那一行。

RLVR 同时是 AI wiki 按字节排序的第一篇，另取第二至第四篇。临时测量包与产品共用 SwiftUI 主窗口、文件选择处理和 FloKit 编辑器，采用优化编译，默认窗口 1160 × 760。测量口径如下。

- 单篇各起一个进程。窗口可见后，从调用侧栏选择处理函数开始，含文件读取，到 FloTextView 首次完成可见文字绘制。此值近似首屏可读时间，不含鼠标事件分派和显示器扫描时间。
- 等 KaTeX、Mermaid 和 HTML 渲染队列及回调清空，再核实全文布局、可见区域绘制和公式、表格、图片对象数。超过 20 秒仍有排队项记作未就绪。图片按解析和布局完成计，屏外位图解码可延至滚动。上游 `load` 在主线程调用 `ensureFullLayout()`，异步公式返回后又会重排，不能把返回时间当作组件全部就绪时间。
- 主线程每 5 ms 记录一次单调时钟间隔。首次打开和滚动分别取最大值。滚动沿全文均匀取 21 个位置，每步至少等待 17 ms，核对最后一屏已到文末。单篇取 `getrusage` 报告的宿主进程峰值，未计 WebContent 和 GPU。
- 连开组使用同一进程，按上表顺序再开 Redis 缓存与分布式锁、LoRA、用户记忆系统、后训练决策，最后回到 RLVR。每篇滚到底并静置 400 ms 后用 Mach 读取当前 RSS，比较首篇、各中间点与回访值。
- 首屏须 ≤ 300 ms，打开和滚动的单次间隔均须 ≤ 150 ms，Topograph 峰值须 ≤ 300 MiB。回访首篇的 RSS 相对首次稳定值增量须 ≤ 50 MiB，且全程不能持续上升。全文就绪单独记录，不另设门槛。

**临时副本保存**。调用同一文件打开、FloTextView 插入和保存路径，在 Topograph 第 203 行「两个拓扑完全一致」前插入「临时副本保存验证。」后原子保存并重新载入。与原文件的 `diff -U0` 仅第 203 行变化，与只含该插入的预期文件 `diff -u` 无输出，重载文本与保存字节一致。另一次把程序光标设在「## 实验分析」行首时，插入点落在「## 」之后，手测时需复核标题边界。上述验证未覆盖窗口快捷键或拼音组合输入。

**中文输入法手测**。2026-12-17 用户在临时工作区副本里用系统简体拼音连续输入，未反馈候选框偏离、光标跳动、漏字或重复上屏。标题行首的插入位置未单独确认。

### ③ 中文检索可用

真实领域库 1,306 篇、39,612 个片段，AI 1,110 篇，CV 196 篇。排除 .zcode、.workbuddy 中的 3 篇隐藏文件。调试版首次索引 7.93 秒，峰值 RSS 约 139 MiB，WAL 生效。再次执行 `index` 更新 0 篇，热启动约 0.10 秒。两份题库的行尾块 ID 分别有 191 和 123 个，练习本复用了这些 ID。

直接把中英文混在一起传给 NLTokenizer，实测“桥梁巡检 20261215-…”漏了“巡检”，“检索增强生成 (Retrieval-Augmented Generation)”漏了“增强”和“生成”。改为中英文分段，中文按词切分，英文和数字保留连续串。索引、查询共用切词。FTS5 unicode61 + BM25，标题、章节、正文权重 3、2、1，正文连续命中加权，关联索引降权。

用包内 CLI 对全库逐条执行 `search --limit 3`，人工按标题和小节检查。20 条前三条内均见相关内容。这个结果只说明这些关键词能定位到材料，同页不同片段会重复出现，未做标注集召回率评估。

| 主题 | 实际查询 | 命中示例 |
|---|---|---|
| 裂缝与拓扑 | 裂缝分割、裂缝测宽、骨架化、距离变换、拓扑损失 | MixerCSeg 的裂缝特征、局部测宽估计、临界区域拓扑损失 |
| 视觉模型 | 高频与低频特征、跳跃连接、视觉 Mamba 扫描策略、快速傅里叶变换、形变不变性 | Skip Connection 核心理解、扫描路径、FFT 机制 |
| 检索与工具 | 检索增强生成、工具调用、渐进式披露、提示词注入、向量检索 | RAG 查询改写、工具调用流程、OWASP LLM01、向量检索与关键词检索的区别 |
| Agent 与工程 | 多 Agent 系统、偏好优化、上下文窗口、分布式锁、智能体循环 | 多 Agent 分工、DPO、Redis 实现分布式锁、Agent Loop |

### ④ MCP 采用 1.0.0-rc.2，部署目标 macOS 15

本次获取的 1.x 标签仍是候选版。该版客户端 capabilities 的 experimental 值是 Value，可以接收对象。直接给包内 `facet mcp` 发 stdio JSON-RPC，带嵌套 experimental 的 initialize 能协商 2025-11-25 和 2025-06-18，不需要 micod 的 0.12.1 字段清洗。部署目标来自 SDK 清单，实机系统是 27.2。

六个工具均收到响应。真实 computer-vision 范围检索“裂缝分割”首条为 MixerCSeg，按节读到 clDice 的核心理解。求职范围可读题库块，不能查 wiki。分割专题与记录库用 fixture 验证，范围外的库、目录、绝对路径和 .. 返回 isError，未知范围拒绝启动。2026-12-16 在 OpenCode 2.5.1 里挂 `facet mcp --scope computer-vision` 验收通过：问 clDice，回答只引用 computer-vision 的 wiki 与论文笔记并按节读取；对 artificial-intelligence 的 search、list、read 全部返回越界错误。OpenCode 的全局配置写在 `~/.config/opencode/opencode.json` 的 `mcp`，改完要 `opencode service restart`。

另用临时工作区组合两个真实领域库、记录库 fixture 1 条、CareerHub prepare 42 篇和 resumes 74 篇，共 1,423 篇。跨库范围 interview 只列出 career 44 篇与 prepare 42 篇。同一索引下，computer-vision 范围查询“裂缝”的前 100 条均来自 computer-vision。真实 Vault 当时尚无 records 目录。

### ⑤ FSRS 默认排期经修正后与参考序列一致

用 Node 调用 ts-fsrs 6.0.1 的 fsrs.next，关闭 fuzz，从 2026-01-01 00:00 UTC 开始，每次到期后按 Again、Hard、Good、Easy、Good、Again、Good、Hard 评分。Swift 移植版会将学习期 Hard 的 5.5 分钟取整为 6 分钟，第二次的累计到期从 390 秒变成 420 秒。FacetCore/Scheduling.swift 在默认学习期按秒求前两个学习步均值，未改第三方源码。SchedulingTests 逐次重放后，八步的到期时间、稳定性、难度都与参考值相等。未验证自定义权重、其他学习步或随机扰动。

### ⑥ Claude Code 无头模式能加载本机规则与 skills

仅调用一次 Claude Code 2.1.346。工作目录是临时 computer-vision 样本库，只有 AGENTS.md 写入虚构校准代号，另放一个项目 skill。未给提示词提供代号。调用使用 `claude -p --verbose --output-format stream-json --no-session-persistence --strict-mcp-config --max-turns 1 --tools Skill`，不加载外部 MCP。结果一轮成功，返回正确代号，初始化事件的 skills 同时列出项目 folio-marker 和全局 cabbage-reader、understand 等。只确认当前安装环境的发现与注入，未执行技能、未给真实库发请求，也未调用 Codex。其他环境的加载设置见 [Claude Code 项目记忆说明](https://code.claude.com/docs/en/memory)。
