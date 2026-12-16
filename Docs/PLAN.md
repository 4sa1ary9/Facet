# Facet — 主计划 v0.2

> 2026-12-15 初稿，同日按用户反馈和[三应用联动调研](ECOSYSTEM_RESEARCH.md)更新为 v0.2；再按第二轮反馈改为：Clewline 做枢纽，渲染可用轻量非原生组件，编辑器不再推到最后；第三轮：速记应用并入 Clewline，收件箱改为 Vault 里的记录库。本文件是产品范围、需求和里程碑的唯一主入口。依赖候选与实测记录见[开源参考](OPEN_SOURCE_REFERENCES.md)。命令行和 MCP 接入见 [MCP.md](MCP.md)，界面专项文档在 M2 开始时再写。
>
> 需求来源标注：**用户** = 用户明确提出；**现状** = 由现有知识库和工作流推出；**补充** = 为让需求成立而补充，用户可调整或删除。

## 1. 产品目标与范围

Facet 是完全本地运行的 macOS 原生个人知识系统，面向本机单用户。它读取本机上一个或多个结构相近的 Markdown 知识库，提供三种用法：

1. **管理与编辑**：浏览、整理、双链跳转；最终目标是作为主力编辑器，体验对标 Typora / Obsidian。
2. **主动学习**：按知识点、论文、求职三种模式切换，配合专注区、今日计划、间隔重复和学习记录。
3. **对外供给**：通过 MCP 和 `facet` 命令行，把知识库按库、模式和专题分范围交给外部 Agent 检索，并逐步演进为 Agent Memory（长期记忆、分层检索、回写）。

核心原则：

- **文件是唯一真相**：知识只存在于 Markdown 文件里，学习状态和 Agent 记忆也写成文本文件。SQLite 只是可以删掉重建的索引。Obsidian、git、同步插件和本机 Agent 照常读写同一批文件。
- **复用现有 Harness**：内置 AI 调用本机的 Claude Code / Codex，在库目录下运行，自动加载库里的 `AGENTS.md`、全局 skills 和 MCP 配置。
- **结构靠约定和清单**：符合 raw / notes / wiki 约定的库直接可读；有差异的，在库根的清单文件里声明。以后重组目录只改清单。

技术栈：Swift 6、AppKit + SwiftUI、SwiftPM；Markdown 渲染优先原生，也接受轻量的非原生组件（系统 WKWebView），不用 Electron；不常驻后台服务器，MCP 由调用方按需拉起 `facet mcp` 进程。与 micod、Clewline 一致。外观与交互按 `~/.agents/guides/app-design.md`：尽可能原生、少占内存、像苹果官方应用。这部分必须做好，但不是本计划的重点，计划里不展开。

### 1.1 与 Clewline 的分工

原先规划的速记应用已并入 Clewline，现在是两个应用（调研见 [ECOSYSTEM_RESEARCH](ECOSYSTEM_RESEARCH.md)）：

| 应用 | 职责 | 接口 |
|---|---|---|
| Clewline（`~/Projects/Clewline`） | 菜单栏小工具：速记、中转槽、Skills 管理、调用链路 | 每条速记或拖进来的内容写成 Vault `records/` 里的一个 Markdown 文件；投递就是给它加 `slot` 和 `process_at`（格式见 Clewline PLAN §5） |
| Facet | 知识库、学习、AI、对外检索与记忆 | 索引记录库、按时消化投递的记录、`facet` CLI、`facet mcp` |

### 1.2 现有资产

| 资产 | 位置与规模（2026-12-15） | Facet 怎么用 |
|---|---|---|
| AI 领域库 | `~/Documents/Vault/artificial-intelligence/`，1111 篇 md：raw 823、notes 69、wiki 137（其中 90 页超过 15 KB）、career 44 | 计划拆成大模型、Agent、后端、求职等多个库 |
| CV 领域库 | `~/Documents/Vault/computer-vision/`，198 篇 md：notes 80、wiki 76，全部是裂缝方向 | 裂缝论文库 |
| 题库与项目题库 | `career/qbank.md` 191 个行尾块（块 ID `^q-…`），`pbank.md` 123 个行尾块（`^p-…`） | 现成的复习卡片，求职模式的主体 |
| 复习排期与记录 | `career/复习排期.md`（生成规则），`career/review.md`（每日清单） | 今日计划的格式与规则来源 |
| 求职素材 | `~/CareerHub/prepare/` 42 篇、`resumes/` 74 篇 md | 只读接入，供模拟面试取材 |
| 本机 Harness | `~/.claude/skills`（cabbage-reader、understand 等）、各库 `AGENTS.md`、委派 worker | 内置 AI 原样复用 |

上表的领域库总数包含 `.zcode` 和 `.workbuddy` 下的 3 篇隐藏文件，M1 索引跳过这 3 篇。题库块数按 2026-12-16 的当前文件统计。

两个领域各有自己的 `.obsidian`，本来就是两个 Obsidian 库；跨领域 wikilink 只有 15 处。Vault 整体是一个 Git 私有仓库，在多台电脑间同步；Facet 做好之前，学习照常用 Obsidian。

### 1.3 已确认的决定

| 决定 | 来源 |
|---|---|
| 项目代码在 `~/Projects/Facet`；知识库在本机任意位置，可以有多个，结构相近即可读取 | 用户 |
| 学习状态存在 `.facet/` 目录 | 用户 |
| 渲染优先原生，也可以用轻量的非原生组件；体验对标 Typora / Obsidian | 用户 |
| 速记应用并入 Clewline；内容拖进 Clewline 的槽并选处理时间，Facet 打开时按时逐条处理 | 用户 |
| 速记记录放在 Vault 下可见的 `records/`，独立成库，Obsidian 里也能看；投递状态写在记录的 frontmatter 里，文件不移动 | 用户（与 Gemini 讨论后） |
| CV 库就是裂缝论文库，以后再调整 | 用户 |
| 不考虑许可证问题（自用） | 用户 |
| 内置 AI 带专家身份预设；界面是卡片式拼装（§5） | 用户 |
| 独立实现，不依赖 micod 运行；与 Clewline 协同 | 用户 |
| 内置 AI 调用本机 Claude Code（默认）和 Codex，工作目录为对应的库 | 用户（复用 Harness） |

### 1.4 按推荐执行的决定

2026-12-16 用户同意按计划推进。D1 已在 M0 选定。D4 是库的维护任务，另外单独做，Facet 先按库的现有结构读取（两个领域库，见 §1.2），拆库以后只改清单。

| # | 决定 | 推荐 | 理由 |
|---|---|---|---|
| D1 | 阅读与编辑组件 | M2 共用原生 FloKit（FloCore + FloKit）。补 Obsidian callout、PDFKit 页码嵌入和表格内公式，实测长文异步布局和输入法 | 真实笔记上已能渲染 PNG、块公式、表格、双链别名，原文往返通过。CodeMirror 6 打开快，候选扩展尚缺双链和附件。数据见 [M0 实测](OPEN_SOURCE_REFERENCES.md#4-m0-实测记录) |
| D4 | 知识库结构 | 小改：按领域拆库、库根加清单、补 `type` / `description` / `id`、拆超长 wiki 页、记录库与记忆层单独放。作为库的维护任务单独执行 | 分层本身与 LLM Wiki、OKF 一致；改动点集中在让应用和 Agent 认得库 |

明确不做：账号、云同步、多用户、移动端；自建模型调用层或 API Key 管理；软件间中转服务；与滴答清单同步（第一版）；改写 `raw/` 证据层。

## 2. 需求清单

阶段按 D1 的推荐排列。

### 2.1 知识库管理与编辑

| ID | 需求 | 来源 | 阶段 |
|---|---|---|---|
| K01 | 一个工作区里打开多个知识库，可切换或同时显示；只读来源（如 CareerHub）也能接入 | 用户 | M2 |
| K02 | 阅读：标题、表格、callout、代码高亮、公式、图片与 PDF 嵌入，wikilink 可点击跳转 | 用户 | M2 |
| K03 | 反向链接、大纲、快速打开（文件名、title、aliases）、全文搜索 | 补充 | M2 |
| K04 | 外部改动后界面自动刷新；「在 Obsidian 中打开」 | 补充 | M2 |
| K05 | 编辑：实时预览、双链补全、嵌入，对标 Typora / Obsidian；与阅读共用 D1 选定的组件 | 用户 | M2（D1 已选定） |
| K06 | 改名或移动文件时同步更新指向它的 wikilink | 补充 | 以后 |

### 2.2 学习工作台

| ID | 需求 | 来源 | 阶段 |
|---|---|---|---|
| L01 | 模式切换：知识点 / 论文 / 求职，每种模式有自己的列表和卡片视图 | 用户 | M2 |
| L02 | 模式和子专题由库清单里的规则决定，没有清单时用默认约定 | 用户（不强绑定结构） | M1 |
| L03 | 知识点卡片：wiki 页与题库块（`^q-`、`^p-`）；先看问题闭卷回答，再展开答案 | 用户 | M2 |
| L04 | 论文：按库和类别列出论文文件夹，`note.md` / `paper.md` / `understanding.md` 切换，可打开 PDF | 用户 | M2 |
| L05 | 求职：题库、项目题库、各公司面经与 JD，按公司或 JD 筛题 | 用户 | M2 |
| L06 | 专注区：选中的文档或卡片置顶；开启后目录只显示专注区和今日计划 | 用户 | M2 |
| L07 | 今日计划：每天一个 Markdown 清单，链接直达小节并附「读完要能回答」的问题，勾选即记录 | 用户 + 现状（review.md） | M2 |
| L08 | 间隔重复：FSRS 排期，Again / Hard / Good / Easy 四档；整篇文档也可以设为卡片 | 用户 | M2 |
| L09 | 学习记录：阅读时长与是否读完、复习评分、计划勾选自动写入日志，按天和按文档查看 | 用户 | M2 |

### 2.3 内置 AI

| ID | 需求 | 来源 | 阶段 |
|---|---|---|---|
| A01 | 对当前文档、选中内容或卡片发起对话，多轮、可续接 | 用户 | M3 |
| A02 | 由本机 Claude Code / Codex 执行，工作目录为对应的库，自动加载 AGENTS.md 与 skills | 用户 | M3 |
| A03 | 专家预设：系统提示词 + 指定 skills + 默认 Agent + 默认检索范围，写成库里的 Markdown 文件，在 Agent 卡片上切换 | 用户 | M3 |
| A04 | 生成今日计划：按复习排期规则、到期卡片、未覆盖主题和近期学习记录生成，用户确认后写入 | 用户 + 现状 | M3 |
| A05 | 面试陪练：按 JD 和简历扮演面试官逐题追问；作答后给出点评和建议评分，用户确认后计入复习 | 用户 | M3 |
| A06 | Facet 拉起的 Agent 临时挂上 Facet MCP，不改全局配置 | 补充 | M3 |

### 2.4 记录库、对外检索与 Agent Memory

| ID | 需求 | 来源 | 阶段 |
|---|---|---|---|
| M01 | `facet` 命令行：`index`、`search`、`read`、`outline`、`links`、`list`、`today`、`mcp` | 用户 | M1 |
| M02 | `facet mcp --scope <名称>`：stdio MCP 服务，只暴露该范围；范围可以是一个库、库里的一个模式或专题 | 用户 | M1 |
| M03 | 检索返回片段（标题路径、片段、块 ID）；读取可按标题或块只取一节 | 补充：避免上下文污染 | M1 |
| M04 | 全文检索：FTS5 BM25，中文先切词再入索引 | 补充 | M1 |
| M05 | 学习状态对外：`today`、`learning_state` 工具 | 补充：Facet 独有的用户记忆 | M1 / M2 |
| M06 | 记录消化：记录库里带 `slot` 的记录（由 Clewline、Web Clipper 或 `facet ingest` 写入，格式见 Clewline PLAN §5）。Facet 打开时和运行期间每隔一段时间，取一条 `process_at` 已到、还没有 `processed_at` 的最早记录交给 Agent，按 `slot` 写进 notes / wiki 或记忆，产出链回原记录；然后在记录的 frontmatter 写回 `processed_at` 和 `result`（失败写 `error`），再取下一条。消化开关按电脑设置，只在一台电脑上开 | 用户（软件间联动） | M3 |
| M07 | 决策记录：`type: decision` 的记录带候选、结论、理由、复查日期（`review_at`），到期提醒复查 | 用户（防遗忘） | M3 |
| M08 | 情境召回：MCP 提供决策与记忆检索，外部 Agent 开始调研某个问题时先查旧结论 | 用户（防遗忘）+ 调研 | M4 |
| M09 | 语义检索：本地 embedding，与 BM25 用 RRF 融合；分块带「文档标题 › 小节路径」前缀 | 用户（RAG 分层） | M4 |
| M10 | 记忆回写：MCP 记忆工具写入工作区 `.facet/memory/`，命令对齐 Claude memory tool（view / create / str_replace / insert / delete / rename），默认 `status: draft` | 用户（Agent Memory） | M4 |
| M11 | 记忆审阅：Agent 写入的记忆在应用里采纳（折回 notes / wiki）、修改或丢弃 | 补充 | M4 |
| M12 | 对话提炼：导出四家 Agent 会话（复用 micod 的解析器）到 raw，提炼用户自己的判断和思路，写进 `.facet/memory/` 待审 | 用户 | M4 |
| M13 | 记忆带时间：被取代的旧结论标记失效而不删除 | 补充 | 以后 |

## 3. 数据设计

### 3.1 工作区与库

```
~/Documents/Vault/                 工作区（可以换成任意目录）
├── .facet/                         工作区数据，随 git
│   ├── workspace.json              有哪些库、只读来源、跨库范围
│   ├── presets/*.md                专家预设
│   ├── plans/YYYY-MM-DD.md         今日计划，一天一个文件
│   ├── focus.json                  专注区
│   ├── log/YYYY-MM.jsonl           学习日志：阅读、复习评分、计划勾选（只追加）
│   └── memory/                     Agent 记忆（M4）
├── records/YYYY/MM/*.md            记录库：Clewline 写入的速记与投递，Facet 只回写处理字段
├── cv-crack/                       一个库（拆库后，D4）
│   ├── facet.yaml                  库清单（可选）
│   ├── AGENTS.md  README.md  log.md
│   └── raw/  notes/  wiki/  outputs/  assets/
└── llm/  agent/  backend/  career/ …

~/Library/Application Support/Facet/index.sqlite   索引（GRDB，WAL），可以删掉重建
```

- 卡片 ID 是「库 ID : 相对路径 # 锚点」；页面有 frontmatter `id` 时用 `id` 代替路径，改名后学习记录不断。
- 日志只追加、按月分文件，git 合并不冲突。FSRS 状态由复习日志重放得出，索引里只缓存结果。
- 今日计划一天一个文件，避开多个会话共写一个文件的冲突。`review.md` 保留原样，作为历史。

### 3.2 库清单（`facet.yaml` 草案）

```yaml
facet: 1
id: cv-crack
description: 裂缝检测与分割论文、复现；问裂缝相关问题时用
layers:
  raw:   {path: raw, readonly: true}
  notes: {path: notes, unit: "{slug}/note.md"}
  wiki:  {path: wiki, sections: [核心理解, 机制, 常见误区, 关联索引]}
cards:
  - {from: wiki, back: 核心理解}
  - {from: career/qbank.md, block: "^q-*"}
scopes:
  segmentation: {include: ["notes/**", "wiki/segmentation/**"]}
```

工作区配置、模式和专题的实际语法见 [MCP 与命令行](MCP.md)。没有清单的库按默认约定读取：`raw/` 只读，`notes/**/note.md` 为论文，`wiki/` 为概念页，带 `^q-` / `^p-` 的块为题目卡片。默认跳过两份 `career/*bank-practice.md` 的重复卡片，练习文件照常索引。

### 3.3 卡片

| 来源 | 识别规则 | 正面 / 背面 |
|---|---|---|
| 题库、项目题库 | 带 `^q-…`、`^p-…` 块 ID 的条目 | 问句 / 条目链接到的答案小节 |
| wiki 概念页 | 清单或默认规则命中的整页 | 标题 / `## 核心理解` |
| 任意文档 | 用户手动「加入复习」 | 标题 / 全文 |

## 4. 架构

| 模块 | 内容 |
|---|---|
| `FacetCore`（库） | 工作区与库清单、扫描与解析（frontmatter、标题树、块 ID、wikilink、嵌入）、索引（GRDB + FTS5，M4 加向量）、范围、卡片、FSRS、学习日志、今日计划、记录库、记忆文件 |
| `facet`（命令行） | 子命令与 MCP 工具一一对应；`facet mcp --scope` 是 stdio MCP 服务 |
| `FacetApp`（应用） | SwiftUI + AppKit 卡片式主窗口、Markdown 阅读与编辑组件（D1）、FSEvents 监听、记录定时消化、本机 Agent 调用 |

- 应用和命令行共用一个 SQLite（WAL + busy timeout）。`facet mcp` 启动时按文件修改时间增量更新索引，不依赖应用在运行。
- 中文全文检索：中英文先分段，用 NaturalLanguage 的 `NLTokenizer` 切分中文，保留连续英文和数字。用空格连接后写入 FTS5（`unicode61`），查询同样切词。M0 用 20 条真实库查询验证。

### 4.1 MCP 工具

| 工具 | 作用 | 阶段 |
|---|---|---|
| `search(query, limit?, library?, mode?, path?)` | 检索，返回库、标题路径、片段、块 ID、相对路径 | M1 |
| `read(path, heading? \| block?, offset?)` | 读整篇或一节，超长时分页 | M1 |
| `outline(path)` | 标题树与块 ID | M1 |
| `links(path)` | 出链与反链 | M1 |
| `list(library?, mode?, filter?)` | 列出库、论文、卡片、wiki 页 | M1 |
| `today()` | 今日计划与完成情况 | M1 |
| `learning_state(path? \| card?)` | 掌握度、上次复习、下次到期、近期评分 | M2 |
| `ingest(markdown, type?, source?, slot?)` | 在记录库新建一条记录 | M3 |
| `recall(query)` | 检索决策与记忆，返回结论、理由、日期 | M4 |
| `memory` | view / create / str_replace / insert / delete / rename，只作用于 `.facet/memory/` | M4 |

范围在服务启动时固定，路径参数规范化后不能越出范围。MCP `instructions` 说明库的分层和推荐用法：先 `search`，再按节 `read`。

### 4.2 Agent Memory 的分层

| 层 | 内容 | 写入者 |
|---|---|---|
| 证据层 `raw/` | 原文、抓取、录音转写、导出的 Agent 会话 | 人与 Agent，只增不改 |
| 记录层 `records/` | 速记的决策、灵感、总结、金句、链接 | Clewline 写入；Facet 只回写处理字段 |
| 编译层 `notes/` | 单篇论文、面经 | Agent 按 AGENTS.md 编译 |
| 概念层 `wiki/` | 跨材料复用的概念 | Agent 抽取，人把关 |
| 学习状态 `.facet/log` | 读了什么、掌握到哪、薄弱点 | Facet 自动记录 |
| 记忆与决策 `.facet/memory` | Agent 的观察与结论、用户偏好 | 记录消化或 Agent 经 MCP 写入，人审 |

全部基于文件 + git（Letta Context Repositories 的做法），不引入图数据库或托管记忆服务。

## 5. 界面概要

卡片式拼装（用户设想）：上为模式与库切换，左为目录，中为知识点或文档，右为 Agent 与专家预设。具体样式到 M2 再定。

## 6. 里程碑与验收

| 阶段 | 内容 | 验收 |
|---|---|---|
| **M0 可行性实测** | ① 只有 Command Line Tools 时构建 SwiftUI 应用（沿用 micod 的 26.5 SDK 做法）；② D1 的两条路线在真实笔记上比较（公式、callout、表格、图片与 PDF 嵌入、wikilink、40 KB 长页的打开与滚动、内存）；③ 中文 FTS5 切词；④ MCP swift-sdk 版本与部署目标；⑤ FSRS 库与参考实现一致；⑥ Claude Code 无头模式在库目录下运行时加载库内 AGENTS.md 与 skills | 每项有结论，写进 OPEN_SOURCE_REFERENCES「M0 实测」；D1 选定组件 |
| **M1 索引与对外接入**（无界面） | FacetCore、工作区与库清单、增量索引、范围、`facet` 命令行、`facet mcp --scope` 只读工具 | 在 Claude Code 里挂 `facet mcp --scope computer-vision`（拆库后为 `cv-crack`），问一个裂缝问题，结果只来自该库 |
| **M2 学习工作台** | 卡片式主窗口、阅读与编辑组件、多库、三种模式、卡片与 FSRS、专注区、今日计划、学习日志 | 连续一周用 Facet 完成每日复习，替代 review.md 流程；在 Facet 里改一篇真实笔记，Obsidian 打开无差异 |
| **M3 内置 AI 与记录消化** | 本机 Agent 对话、专家预设、生成今日计划、面试陪练、记录定时消化、决策复查提醒、`ingest` | 一次完整模拟面试；从 Clewline 投递并约在今晚处理的网址，到点后被消化入库 |
| **M4 Agent Memory** | 本地 embedding 与混合检索、记忆工具与审阅、情境召回、对话提炼 | 在 Claude Code 里开始调研一个比较过的产品时，Agent 先调出上次的结论 |
| **M5 编辑器补完** | 仅当 D1 两条路线都没达标时才有：自建或深度改造编辑器 | 同 M2 的编辑验收 |
