# 三应用联动调研

> 2026-12-15。四个 Claude 子代理分头调研（速记应用、软件间中转、Obsidian 插件与独立应用、知识库结构），Gemini（Antigravity）单独给出一份判断，最后由主会话核对。标 ✓ 的事实已在本机或官方页面核实，其余以来源为准。
>
> 三个应用：**应用一** 速记防遗忘（类 flomo）；**应用二** Clewline（`~/Projects/Clewline`，Agent 调用链路 + 软件间中转）；**应用三** Facet（知识库 + 学习 + Agent Memory）。
>
> **同日用户反馈后的调整**：① Clewline 定为三应用的枢纽小工具（中转槽、Skills 管理、调用链路），传输仍然是文件投递，见第 1 节末尾；② 渲染可以接受轻量的非原生组件，阅读与编辑的路线见 OPEN_SOURCE_REFERENCES §2.1；③ 第 6 节原来的风险判断不成立，已改写。
>
> **第三轮（同日）**：用户决定把应用一并进 Clewline，主要应对 ADHD 的注意力分散。与 Gemini 讨论后定下：三层入口（全局快捷键速记浮窗、菜单栏面板、低频管理窗）；速记和拖进来的内容都是 Vault `records/` 里的一条 Markdown 记录，投递只加 `slot` 和 `process_at`，Facet 处理后回写 `processed_at` 和 `result`，文件不移动；Clewline 只管记下、送出、看近期，检索与召回留在 Facet。下文的 `.facet/inbox/` 收件箱方案和第 2.2 节「暂不做应用一」由此作废，以 Clewline PLAN v0.3 为准。

## 结论速览

| 问题 | 结论 |
|---|---|
| 三应用联动是否合理 | 目标合理。传输用文件：投递件写进 Facet 收件箱，Facet 的 Agent 消化入库，不需要消息服务或常驻中转进程。用户随后决定由 Clewline 做拖放投递的枢纽，与此一致 |
| 会不会重复造轮子 | 应用一的记录部分基本是重复造轮子，真正的空白是「重新调研同一问题时主动调出旧决策」，适合做成 Facet 的 Agent 能力。应用二的链路可视化有窄的真实缺口（四家 Agent + worker 委派链 + Ghostty 精确跳转），软件间中转是重复造轮子 |
| 应用三要不要做、怎么做 | 要做：多模式学习工作台、带学习状态的分范围 MCP、面试模式，现有产品都没有。推荐做独立原生应用，但**第一阶段不自带编辑器**，编辑继续交给 Obsidian，Facet 只做工作台、AI 和 CLI/MCP；用一段时间后再决定自带编辑器 |
| 知识库结构要不要升级 | 小改。raw / notes / wiki 分层保留，加库清单、统一 frontmatter、拆长页、单独的收件箱与记忆层 |

五份调研在前三条上意见一致。分歧在「拆不拆库」和「插件还是原生」，见第 5 节。

## 1. 三应用联动

**中转应用没有必要。** 现在是一个来源（应用一）对一个目的地（Facet），两端都是自己写的，约定好收件箱的文件格式就够了：

```
应用一 / 浏览器 / 任意内容 ──拖进 Clewline 的槽，选处理时间──► <工作区>/.facet/inbox/（Markdown 投递件）
Web Clipper / Raycast ──直接写──► 同一个收件箱
Facet：打开时和运行期间逐条取到期条目 → 拉起本机 Claude Code → 写入 notes / wiki，或进记忆待审 → 移到 processed/
Agent 会话（四家）──用 micod 的解析器导出──► raw/sessions/ → Facet 提炼个人思想
对外：facet CLI / facet mcp（search、read、memory、ingest）
Clewline：读收件箱各目录显示处理状态；另有 Skills 管理与调用链路
```

文件即队列：Facet 没运行时记录积压，启动时补处理；把文件挪回 inbox 就是重放；全程进 git。

各种中转方式的评估：

| 方式 | 结论 |
|---|---|
| Google A2A | 2026-04 发布 v1.0，面向跨组织、跨云的 HTTP 服务互通，两端都要起服务。单机两个自用应用用它太重 |
| MCP | 客户端调服务端的模型，服务端之间不互连，适合给 Agent 加 `ingest` 工具，不适合做应用之间的触发 |
| App Intents / 快捷指令 | Facet 加一个 AppIntent 就能被快捷指令、Spotlight 调用，适合手动「发送到 Facet」 |
| 共享文件夹 + FSEvents | 代价最小，推荐作主通道 |
| n8n / Zapier / Make | n8n 要常驻服务，Zapier、Make 在云端碰不到本地文件。一对一用不上 |

**什么时候中转才值得做**：来源三个以上、目的地两个以上；或者需要转换规则、重试、投递记录和可视化重放；或者目的地是控制不了的第三方应用。到那时先试 n8n，不够再自建。

**中转放进 Clewline 不合适。** Clewline 自己的 PLAN §1 写着「它只看、不管」，§3 把派活、调度列为不做。链路是实时会话树，中转是带状态的消息队列，数据模型和使用频率都不同。Clewline 就是因为 micod 太重才拆出来的，再塞中转进去会重复 micod 的问题。

**用户的决定（2026-12-15）**：Clewline 做枢纽。这与上面的分析不冲突：Clewline 只负责拖放、选处理时间、往收件箱写文件，以及读收件箱各目录显示状态；队列就是文件夹，不需要消息服务，处理仍由 Facet 完成。上面担心的「数据模型不同」因此不成立：Clewline 不维护队列状态，只看文件在哪个目录。投递件格式写在 Clewline PLAN §2.2。

**整理 Agent 对话、提炼个人思想**归 Facet：这是「原料 → 编译」，正好对应 raw → notes → wiki。导出可以用现成工具（SpecStory、Basic Memory 的 `import claude`），也可以复用 micod 已有的四家会话解析器。

## 2. 会不会重复造轮子

### 2.1 应用一：flomo 能做到哪些

| 需求 | flomo（2026-12） |
|---|---|
| 灵光乍现、个人总结 | 能做，是强项 |
| 决策记录 | 只有正文和标签，没有候选、结论、复查日期这类结构 |
| AI 对话里的深度发言 | Claude / ChatGPT 能通过官方 MCP 写入；不能批量提取历史 Agent 会话 |
| 文章 + 链接 | 弱，没查到官方剪藏插件 |
| 被 Agent 读写 | 官方 MCP 可以搜索和写入（`search_notes`、`create_note`、`get_related_notes`）；API 只能写入 |
| 导出 | 只有 HTML，不是 Markdown |
| 存储 | 云端 |
| 防遗忘 | 每日回顾（按标签、时间段随机推送），需要 PRO |
| 价格 | PRO 99 元/年，MAX 299 元/年 |

同类产品里，Memos（开源、内置 MCP、正文 Markdown）、Readwise Reader（剪藏和高亮回顾最强、官方 MCP）、Obsidian 官方 Web Clipper（网页按模板存成 Markdown）都能覆盖一部分。Heptabase、Capacities、Mem、Reflect、Tana 都有官方 MCP，但数据在云端。

**真正没人做的**：所有产品的回顾都是定时或随机推送，没有一款会在「你又开始调研同一个问题」的那一刻，把上次的结论、理由和日期调出来。这正是你描述的痛点，而它本质上是 Agent Memory 的检索能力，适合做在 Facet：

1. **情境召回**：Facet MCP 提供决策检索；在 Claude Code / Codex 里开始对比、调研时，Agent 先查旧决策。
2. **决策模板**：收件箱里的决策记录带结构化字段（候选、结论、理由、复查日期），Facet 到期提醒复查。

**建议**：暂不做应用一。采集用现成入口写进 Facet 收件箱：Mac 上用 Raycast 脚本或 `facet ingest`，文章用 Web Clipper，手机上如果需要可以用 flomo，再由 Agent 通过 flomo MCP 定期拉取。等用上一段时间，觉得采集入口确实不顺手，再做一个极简的菜单栏速记窗，它只负责往收件箱写文件。

### 2.2 应用二：Clewline

| 部分 | 现状 |
|---|---|
| 链路可视化 | agents-tree、Agent Sessions、Claudoscope 等已经能展示单家或几家的会话与子代理。同时覆盖 Claude Code / Codex / OpenCode / Antigravity、你的 `*-worker` 跨 Agent 委派、Ghostty 精确到标签页跳转的，没有现成品。这个窄切口值得做，Clewline 现在的 PLAN 就是这个范围 |
| 软件间中转 | 重复造轮子，用文件收件箱即可（见第 1 节） |

## 3. 应用三：要不要做，做成什么

### 3.1 现成产品覆盖了什么

| 需求 | 已有方案 | 缺口 |
|---|---|---|
| 间隔重复 | Obsidian Spaced Repetition 插件（支持 FSRS） | 和专注区、今日计划没有联动 |
| 调用本机 Agent | Claudian 插件（Claude Agent SDK、Codex app-server，支持 skills） | 你两个库里都装了但没启用 ✓；有没有专家预设未确认 |
| 分范围检索 | qmd（BM25 + 向量 + 重排，按 collection 划范围） | 不监听文件变化；中文检索效果未知；没有学习状态 |
| Agent Memory | Basic Memory（Markdown + MCP） | 建索引时往文件里写 `permalink`，会改动你的库 |
| 官方 CLI | Obsidian CLI（1.12 起）✓ | 必须 Obsidian 在运行，没运行时第一条命令会把它拉起；没有 MCP |

**空白**：多模式工作台（专注区、今日计划、学习记录联动）、按子专题分层的论文精读、模拟面试、带学习状态和专题隔离的 MCP。这些是 Facet 的价值，其余可以复用。

### 3.2 三条路线

| | Obsidian 插件 | 独立原生应用，自带编辑器 | 独立原生应用，第一阶段由 Obsidian 编辑（推荐） |
|---|---|---|---|
| 卡片式多面板 | 用 ItemView 自己画，可行；卡片内编辑要用内部 API，升级后容易坏 | 完全自由 | 完全自由 |
| 公式、callout、嵌入的显示 | 现成 | 全部自己做 | 只读渲染要自己做，比编辑器简单得多 |
| 对外 MCP | 插件里起服务就要求 Obsidian 一直开着 | 独立进程 | 独立进程 |
| 与 micod / Clewline 共用代码 | 不能（TypeScript） | 能（Swift） | 能 |
| 工作量（子代理估计） | MVP 2–4 周 | 编辑器做到 Obsidian 实时预览水准要 3–6 个月以上 | 工作台与 CLI/MCP 先落地，编辑器另算 |

**关于「渲染原生、对标 Typora / Obsidian」**：这两个标杆本身都是网页渲染。Obsidian 是 Electron；Typora 在 macOS 上用系统 WebKit；原生 Mac 编辑器 MarkEdit 也选了在系统 WebView 里跑 CodeMirror。原生实现的好处是轻、快、风格统一，但要达到它们的编辑体验，实时预览、公式、表格编辑、块引用、PDF 嵌入都得自己做。

**用户反馈后的更新**：渲染优先原生，也接受轻量的非原生组件。补充调研发现原生路线已有可复用的开源实现（Flo State Native 的 FloKit、Edmund，都是 TextKit 2 实时预览，带公式和 wikilink），非原生路线可以用 Obsidian 同款的 CodeMirror 6 跑在系统 WKWebView 里（MarkEdit 的做法）。编辑器因此不必从零写，也不必推到最后：M0 比较两条路线，选定后阅读和编辑共用一个组件，放进 M2（PLAN D1）。

### 3.3 卡片式界面与专家预设

你设想的布局（上方模式卡片、右侧 Agent 卡片、中间知识点卡片、左侧目录卡片）在独立应用里可以直接实现，对应 Facet 的几个概念：

| 卡片 | 内容 |
|---|---|
| 模式（上） | 知识点 / 论文 / 求职，以及库切换 |
| 目录（左） | 当前模式和库下的列表，专注开启时只剩专注区和今日计划 |
| 知识点（中） | 卡片、论文笔记或文档 |
| Agent（右） | 专家预设 + 对话 |

专家预设 = 系统提示词 + 指定 skills + 默认 Agent（Claude Code / Codex）+ 默认检索范围，写成库里的 Markdown 文件，例如「面试官（Agent 方向）」「论文导读」「裂缝分割审稿人」。

## 4. 知识库结构：小改

现有分层和 Karpathy LLM Wiki、Google 2026-06 发布的 Open Knowledge Format（OKF）是同一路子，保留。要动的有五处：

1. **按领域拆库，每个库根放一个清单文件**，声明各层路径、论文文件夹的形状、卡片从哪来。Facet 靠它认库；没有清单时按 raw / notes / wiki 的默认约定读取。现在 AI 库 1111 篇、CV 库 198 篇，两个领域本来就各有一个 `.obsidian`。跨领域的 wikilink 只有 15 处 ✓，拆分代价小。按「哪些内容会一起读、维护规则是否相同」拆，例如：CV 裂缝、大模型、Agent、后端、求职。
2. **统一 frontmatter**：补 `type`（concept / paper-note / question / memory 等）和 `description`（一句话摘要，Agent 选文件、Facet 列表都用它）。会成为卡片的页面加一个永不改的 `id`，改名后学习记录不断。
3. **拆长页**：AI 库 137 个 wiki 页里有 90 个超过 15 KB ✓。参照 Claude Skills 的写法，正文控制在 500 行以内，超过 100 行的开头放目录。人读起来更轻，Agent 按节检索也更准。
4. **收件箱与记忆层单独放**：采集和 Agent 写入的内容先进收件箱，`status: draft`，人确认后再合进 notes / wiki。人写的知识和 Agent 写的记忆不混在一起。
5. **改正「OKF §7」的说法**：库里 log 用的 `## [YYYY-MM-DD] action | 标题` 格式出自 Karpathy 的 gist，不是 OKF；OKF v0.3 的 §7 已经是别的内容，而且它不把 `[[wikilink]]` 当链接。建议说法改成「沿用 Karpathy gist 的 log 格式」，不为符合 OKF 改链接写法。

拆库和改 frontmatter 是对库的结构性迁移，按库里 AGENTS.md 的规定单独作为维护任务做，不和 Facet 开发混在一起。

## 5. 分歧与取舍

| 分歧 | 各方意见 | 取舍 |
|---|---|---|
| 拆不拆库 | Gemini：不拆，单库加范围切片，避免双链和全局记忆断裂。知识库结构子代理：按领域拆，每个库一个清单 | 拆。你已经明确要多个库；跨领域链接只有 15 处；全局记忆放在工作区层（`.facet/`），不依赖库之间的双链。Facet 同时支持「多库」和「库内范围」，两者不冲突 |
| 插件还是原生 | 插件调研子代理：TypeScript 核心 + Obsidian 插件工作台。Gemini：Obsidian 编辑 + 自研核心 + 轻量原生学习窗口 | 原生独立应用，第一阶段由 Obsidian 编辑。理由：MCP / CLI 本来就要脱离 Obsidian 运行；卡片式工作台是你要的主界面；能和 micod、Clewline 共用 Swift 代码；编辑器风险推后 |
| 学习状态存哪 | 结构子代理：SQLite，避免频繁写入干扰 git 和同步。原计划：JSONL 进 git | 存 `.facet/`（你已确认）。复习日志按月追加 JSONL，Agent 可读；索引和缓存放库外，可重建 |

## 6. 风险

Gemini 和插件调研子代理原本都提出「造工具会挤掉学习本身」：担心应用没做好之前学习停滞。这个判断不成立：资料都在库里，Facet 做好之前照常用 Obsidian 学；库通过 Git 私有仓库同步，另一台电脑上也能看。开发与学习互不阻塞。

剩下的只是开发投入本身：

- **编辑器**：工作量最大的一块。应对见 PLAN D1：复用现成组件，M0 先比较再定。
- **本机只有 Command Line Tools**：带 Metal 着色器的依赖编译不了，SwiftUI 宏要指定 26.5 SDK。micod 已经踩过，照它的做法。
- **两端约定**：Clewline 和 Facet 分开开发，记录格式（Clewline PLAN §5）改动时两边一起改。
- **两台电脑同时消化**：会重复处理同一条记录。消化只在一台电脑上开。
- **Clewline 变臃肿**：速记并进来后容易想加搜索、标签、回顾页，变成第二个笔记软件。边界写在 Clewline PLAN §1。

## 来源

- 中转与协议：[A2A 一周年（Linux Foundation）](https://www.linuxfoundation.org/press/a2a-protocol-surpasses-150-organizations-lands-in-major-cloud-platforms-and-sees-enterprise-production-use-in-first-year) · [MCP changelog](https://modelcontextprotocol.io/specification/latest/changelog) · [Claude Code Channels](https://code.claude.com/docs/en/channels) · [macOS 快捷指令文件夹自动化](https://sixcolors.com/post/2025/08/get-started-with-folder-automation-in-macos-tahoe/) · [n8n Local File Trigger](https://docs.n8n.io/integrations/builtin/core-nodes/n8n-nodes-base.localfiletrigger/) · [Raycast script commands](https://manual.raycast.com/script-commands)
- 会话导出：[SpecStory](https://docs.specstory.com/integrations/terminal-coding-agents) · [Basic Memory](https://github.com/basicmachines-co/basic-memory)
- flomo：[MCP](https://help.flomoapp.com/advance/mcp) · [API](https://help.flomoapp.com/advance/api.html) · [导出](https://help.flomoapp.com/basic/storage.html) · [会员](https://help.flomoapp.com/membership/pro.html) · [每日回顾](https://help.flomoapp.com/advance/lucky.html)
- 速记同类：[Memos MCP](https://usememos.com/docs/integrations/mcp) · [Blinko](https://github.com/blinkospace/blinko/releases) · [Readwise MCP](https://docs.readwise.io/tools/mcp) · [Heptabase MCP](https://support.heptabase.com/en/articles/12679581-how-to-use-heptabase-mcp) · [Capacities MCP](https://docs.capacities.io/developer/model-context-protocol) · [Mem MCP](https://docs.mem.ai/mcp/overview) · [Reflect MCP](https://reflect.app/blog/mcp-support-for-coding-agents) · [Obsidian Web Clipper](https://obsidian.md/clipper)
- 链路可视化：[agents-tree](https://github.com/blavka/agents-tree) · [Agent Sessions](https://github.com/jazzyalex/agent-sessions) · [Claudoscope](https://github.com/cordwainersmith/Claudoscope)
- Obsidian 生态：[Obsidian CLI](https://obsidian.md/help/cli) · [Bases](https://help.obsidian.md/bases/syntax) · [Spaced Repetition](https://community.obsidian.md/plugins/obsidian-spaced-repetition) · [Claudian](https://github.com/YishenTu/claudian) · [Copilot](https://community.obsidian.md/plugins/copilot) · [Local REST API](https://github.com/coddingtonbear/obsidian-local-rest-api) · [MarkdownRenderer.render](https://docs.obsidian.md/Reference/TypeScript+API/MarkdownRenderer/render)
- 编辑器：[Why MarkEdit](https://github.com/MarkEdit-app/MarkEdit/wiki/Why-MarkEdit) · [swift-markdown-engine](https://github.com/nodes-app/swift-markdown-engine) · [TextKit 2 大文档性能讨论](https://developer.apple.com/forums/thread/761364) · [qmd](https://github.com/tobi/qmd)
- 知识库结构：[Karpathy LLM Wiki](https://gist.github.com/karpathy/442a6bf555914893e9891c11519de94f) · [OKF 发布](https://cloud.google.com/blog/products/data-analytics/how-the-open-knowledge-format-can-improve-data-sharing) · [OKF v0.3 SPEC](https://github.com/open-knowledge-format/open-knowledge-format/blob/main/SPEC.md) · [Basic Memory 知识格式](https://docs.basicmemory.com/concepts/knowledge-format) · [Letta Context Repositories](https://www.letta.com/blog/context-repositories) · [Claude Skills 写作指南](https://platform.claude.com/docs/en/agents-and-tools/agent-skills/best-practices) · [AGENTS.md](https://agents.md/)
