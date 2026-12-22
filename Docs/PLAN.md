# Facet — 主计划 v0.3

> 2026-12-15 初稿，同日按用户反馈和[三应用联动调研](ECOSYSTEM_RESEARCH.md)更新为 v0.2；再按第二轮反馈改为：Clewline 做枢纽，渲染可用轻量非原生组件，编辑器不再推到最后；第三轮：速记应用并入 Clewline，收件箱改为知识库里的记录库。v0.3 按联合评审调整记录消化与学习工作台的交付顺序。本文件是产品范围、需求和里程碑的唯一主入口。依赖候选与实测记录见[开源参考](OPEN_SOURCE_REFERENCES.md)。命令行和 MCP 接入见 [MCP.md](MCP.md)，Agent 和学习调度见 [专项设计](AGENT_LEARNING.md)。
>
> 需求来源标注：**用户** = 用户明确提出；**现状** = 由现有知识库和工作流推出；**补充** = 为让需求成立而补充，用户可调整或删除。

## 1. 产品目标与范围

Facet 是完全本地运行的 macOS 原生个人知识系统，面向本机单用户。它读取本机上一个或多个结构相近的 Markdown 知识库，提供三种用法：

1. **管理与编辑**：浏览、整理、双链跳转；最终目标是作为主力编辑器，体验对标 Typora / Obsidian。
2. **主动学习**：按知识点、论文、求职三种模式切换，配合专注区、今日计划、间隔重复和学习记录。
3. **对外供给**：通过 MCP 和 `facet` 命令行，把知识库按库、模式和专题分范围交给外部 Agent 检索，并逐步演进为 Agent Memory（长期记忆、分层检索、回写）。

核心原则：

- **文件是唯一真相**：知识只存在于 Markdown 文件里，学习状态和 Agent 记忆也写成文本文件。SQLite 只是可以删掉重建的索引。Obsidian、git、同步插件和本机 Agent 照常读写同一批文件。
- **复用现有 Harness**：内置 AI 通过统一入口手动调用本机 CLI，在工作区根运行，按预设读取目标库规则和 skills。
- **结构靠约定和清单**：符合 raw / notes / wiki 约定的库直接可读；有差异的，在库根的清单文件里声明。以后重组目录只改清单。

技术栈：Swift 6、AppKit + SwiftUI、SwiftPM；Markdown 渲染优先原生，也接受轻量的非原生组件（系统 WKWebView），不用 Electron；不常驻后台服务器，MCP 由调用方按需拉起 `facet mcp` 进程。与 micod、Clewline 一致。外观与交互按 `~/.agents/guides/app-design.md`：尽可能原生、少占内存、像苹果官方应用。这部分必须做好，但不是本计划的重点，计划里不展开。

### 1.1 与 Clewline 的分工

原先规划的速记应用已并入 Clewline，现在是两个应用（调研见 [ECOSYSTEM_RESEARCH](ECOSYSTEM_RESEARCH.md)）：

| 应用 | 职责 | 接口 |
|---|---|---|
| Clewline（`~/Projects/Clewline`） | 菜单栏小工具：速记、中转槽、Skills 管理、调用链路 | 每条速记或拖进来的内容写成知识库 `records/` 里的一个 Markdown 文件；投递就是给它加 `slot` 和 `process_at`（见 §3.4 和 Clewline PLAN §5） |
| Facet | 知识库、学习、AI、对外检索与记忆 | 索引记录库、消化到期投递、`facet` CLI、`facet mcp` |

### 1.2 现有资产

| 资产 | 位置与规模（2026-12-17） | Facet 怎么用 |
|---|---|---|
| 领域库 | `~/Documents/Knowledge/` 下的 `agent/`（129 篇 md）、`llm/`（185）、`backend/`（38）、`career/`（46） | 2026-12-17 由原 AI 领域库拆成，各自独立成库 |
| 原始资料库 | `sources/`，720 篇 md，其中 raw 692 | 各库共用的原始资料和附件，不写笔记 |
| CV 领域库 | `computer-vision/`，198 篇 md：notes 80、wiki 76，全部是裂缝方向 | 裂缝论文库 |
| 题库与项目题库 | `career/qbank.md` 191 个行尾块（块 ID `^q-…`），`pbank.md` 123 个行尾块（`^p-…`） | 现成的复习卡片，求职模式的主体 |
| 复习排期与记录 | `career/复习排期.md`（生成规则），`career/review.md`（每日清单） | 今日计划的格式与规则来源 |
| 求职素材 | `~/CareerHub/prepare/` 42 篇、`resumes/` 74 篇 md | 只读接入，供模拟面试取材 |
| 本机 Harness | `~/.claude/skills`（cabbage-reader、understand 等）、各库 `AGENTS.md`、委派 worker | 内置 AI 原样复用 |

领域库篇数按 2026-12-17 的 Git 跟踪文件统计，题库块数按 2026-12-16 的当前文件统计。

整个 `~/Documents/Knowledge` 是一个 Git 私有仓库，在多台电脑间同步；Facet 做好之前，学习照常用 Obsidian。

### 1.3 已确认的决定

| 决定 | 来源 |
|---|---|
| 项目代码在 `~/Projects/Facet`；知识库在本机任意位置，可以有多个，结构相近即可读取 | 用户 |
| 学习状态存在 `.facet/` 目录 | 用户 |
| 渲染优先原生，也可以用轻量的非原生组件；体验对标 Typora / Obsidian | 用户 |
| 速记应用并入 Clewline；内容拖进 Clewline 的槽并选处理时间，Facet 列出到期记录，由用户触发处理 | 用户 |
| 速记记录放在知识库下可见的 `records/`，独立成库，Obsidian 里也能看；投递状态写在记录的 frontmatter 里，文件不移动 | 用户（与 Gemini 讨论后） |
| CV 库就是裂缝论文库，以后再调整 | 用户 |
| 不考虑许可证问题（自用） | 用户 |
| 内置 AI 带专家身份预设；界面是卡片式拼装（§5） | 用户 |
| 独立实现，不依赖 micod 运行；与 Clewline 协同 | 用户 |
| 内置 AI 在工作区根调用 Claude Code（默认）、Codex、Antigravity 或 OpenCode，可指定模型 | 用户（复用 Harness） |

### 1.4 按推荐执行的决定

2026-12-16 用户同意按计划推进。D1 已在 M0 选定。2026-12-17 用户决定把领域库拆成多个独立的小库，跨库链接由 Facet 负责，不再迁就 Obsidian 的单库解析。Facet 先在 M2a 补齐跨库链接（K07）和移动改名（K06），再用它迁移。拆库已于同日在 `~/Documents/Knowledge` 完成，它就是正式知识库，原来的 `~/Documents/Vault` 停用。

| # | 决定 | 推荐 | 理由 |
|---|---|---|---|
| D1 | 阅读与编辑组件 | M2 共用原生 FloKit（FloCore + FloKit）。补 Obsidian callout、PDFKit 页码嵌入和表格内公式，实测长文异步布局和输入法 | 真实笔记上已能渲染 PNG、块公式、表格、双链别名，原文往返通过。CodeMirror 6 打开快，候选扩展尚缺双链和附件。数据见 [M0 实测](OPEN_SOURCE_REFERENCES.md#4-m0-实测记录) |
| D4 | 知识库结构 | 按领域拆成工作区下的一级目录库（§3.1），专题在库内分目录，仍共用一个 Git。迁移用 `facet mv`，只更新 raw 和记录 result 中的链接路径。记录正文或附件需要改动时拒绝迁移。作为库的维护任务单独执行 | 新增领域只需新建目录，不维护文件清单。约一半链接会跨库，所以跨库阅读、检查和移动都由 Facet 承担，Obsidian 只用来单库查看 |

明确不做：账号、云同步、多用户、移动端；自建模型调用层或 API Key 管理；软件间中转服务；与滴答清单同步（第一版）；改写 `raw/` 中已有的证据（迁移时更新链接路径不算）。

## 2. 需求清单

阶段按 D1 的推荐排列。

### 2.1 知识库管理与编辑

| ID | 需求 | 来源 | 阶段 |
|---|---|---|---|
| K01 | 一个工作区里打开多个知识库，可切换或同时显示；只读来源（如 CareerHub）也能接入 | 用户 | M2a |
| K02 | 阅读：标题、表格、callout、代码高亮、公式、图片与 PDF 嵌入，wikilink 可点击跳转 | 用户 | M2a / M2c |
| K03 | 反向链接、大纲、快速打开（文件名、title、aliases）、全文搜索 | 补充 | M2a |
| K04 | 外部改动后界面自动刷新；「在 Obsidian 中打开」 | 补充 | M2a |
| K05 | 编辑：实时预览、双链补全、嵌入，对标 Typora / Obsidian；与阅读共用 D1 选定的组件 | 用户 | M2a / M2c（D1 已选定） |
| K06 | 改名或移动文件、目录时同步更新整个工作区里指向它们的链接；先做命令行 `facet mv`，也用于拆库迁移 | 补充 | M2a |
| K07 | 跨库链接：`[[@库ID/路径]]` 解析、点击跳转与返回、图片嵌入、反链、断链与歧义检查；MCP 仍按目标库的范围判定 | 用户（拆库） | M2a |

### 2.2 学习工作台

| ID | 需求 | 来源 | 阶段 |
|---|---|---|---|
| L01 | 模式切换：知识点 / 论文 / 求职，每种模式有自己的列表和卡片视图 | 用户 | M2b / M2c |
| L02 | 模式和子专题由库清单里的规则决定，没有清单时用默认约定 | 用户（不强绑定结构） | M1 |
| L03 | wiki 页与题库块（`^q-`、`^p-`）作为知识点，先闭卷回忆再查看重点，可打开对应笔记和块 | 用户 | M2b |
| L04 | 论文按库和类别列出。悬停论文标签，在同一标签内切换笔记、原文、个人理解和 PDF，支持创建缺失文档与分屏对照 | 用户 | M2c |
| L05 | 求职：题库、项目题库、各公司面经与 JD，按公司或 JD 筛题 | 用户 | M2b |
| L06 | 专注区：选中的文档或卡片置顶；开启后目录只显示专注区和今日计划 | 用户 | M2b |
| L07 | 控制台分开显示候选区、今日待办和 EventKit 日程与提醒。学习待办按「新」「复习」「继续」分组，文章和知识点共用「进入学习」入口与关联操作。候选和待办共用领域标签，论文优先用简称。可全部、勾选或逐条加入待办。每天最多安排一篇课题论文、五份大文档。论文按本次阅读预留时间，可以跨多天读。未完成项次日回候选区 | 用户 | M2a / M2b |
| L08 | 首次学习次日回忆，用户四档自评后用 FSRS 安排复习。直接链接中确实要学的知识点或论文作为同级关联任务，独立加入候选和待办。参考资料在知识点下折叠展示，不额外排期 | 用户 | M2b |
| L09 | 区分今天没读、读了一部分和读完。未读完无需填时长，读完时可选填本次用时，用于估算后续同类任务。按日显示阅读用时、学过和复习过的知识点，点击跳转。读完只默认勾选当前知识点，其他待办独立完成。同篇论文从不同入口记录一次，后续回访独立保留 | 用户 | M2b |

### 2.3 内置 AI

| ID | 需求 | 来源 | 阶段 |
|---|---|---|---|
| A01 | 主窗口右侧的 Agent 侧栏提供自由指令、笔记或选区上下文，引用可跳转，按 CLI 会话 ID 续接 | 用户 | M3 |
| A02 | Claude Code、Codex、Antigravity（agy）、OpenCode 共用进程通道。工作区根运行，可指定模型。用户主动触发，记录消化沿用 §3.5 | 用户 | M1.5（记录消化）/ M3（交互） |
| A03 | 工作区 `.facet/presets/*.md` 定义角色、指导、skills、工具、范围、权限、默认 Agent 和模型、快速操作与输出类型 | 用户 | M3 |
| A04 | 代码计算复习、遗留、预算、备选文章和直接链接。Agent 返回结构化选文与关联理由。程序复核范围、日期、进度与名额后渲染候选。自测题与系统提醒仍需确认，刷新不调用 Agent | 用户 | M2a / M3 |
| A05 | 面试预设按 JD 和简历逐题追问并点评。用户在控制台自行评分，Agent 不判断掌握程度 | 用户 | M3 |
| A06 | 后续按 CLI 能力临时挂接 Facet MCP，不改全局配置。首版通过提示词、笔记上下文与结构化候选传递资料 | 补充 | M3 |

### 2.4 记录库、对外检索与 Agent Memory

| ID | 需求 | 来源 | 阶段 |
|---|---|---|---|
| M01 | `facet` 命令行：`index`、`search`、`read`、`outline`、`links`、`list`、`today`、`mcp` | 用户 | M1 |
| M02 | `facet mcp --scope <名称>`：stdio MCP 服务，只暴露该范围；范围可以是一个库、库里的一个模式或专题 | 用户 | M1 |
| M03 | 检索返回片段（标题路径、小节起始行、片段、块 ID）；读取可按标题、起始行或块只取一节 | 补充：避免上下文污染 | M1 |
| M04 | 全文检索：FTS5 BM25，中文先切词再入索引 | 补充 | M1 |
| M05 | 学习状态对外：`today`、`learning_state` 工具 | 补充：Facet 独有的用户记忆 | M1 / M2b |
| M06 | 逐条消化到期的 Clewline 投递，默认手动，可开启自动处理，按槽回写结果或错误（§3.4）。Facet.app 和 `facet process` 共用 FacetCore | 用户（软件间联动） | M1.5 |
| M07 | 决策记录：`type: decision` 的记录带候选、结论、理由、复查日期（`review_at`），到期提醒复查 | 用户（防遗忘） | M1.5 |
| M08 | `facet recall` 与 MCP `recall` 先用全文检索召回旧决策，返回结论、理由和日期。随后扩展到记忆与混合检索 | 用户（防遗忘）+ 调研 | M1.5 / M4 |
| M09 | 语义检索：本地 embedding，与 BM25 用 RRF 融合；分块带「文档标题 › 小节路径」前缀 | 用户（RAG 分层） | M4 |
| M10 | 记忆回写：MCP 记忆工具写入工作区 `.facet/memory/`，命令对齐 Claude memory tool（view / create / str_replace / insert / delete / rename），默认 `status: draft` | 用户（Agent Memory） | M4 |
| M11 | 记忆审阅：Agent 写入的记忆在应用里采纳（折回 notes / wiki）、修改或丢弃 | 补充 | M4 |
| M12 | 对话提炼：导出四家 Agent 会话（复用 micod 的解析器）到 raw，提炼用户自己的判断和思路，写进 `.facet/memory/` 待审 | 用户 | M4 |
| M13 | 记忆带时间：被取代的旧结论标记失效而不删除 | 补充 | 以后 |

## 3. 数据设计

### 3.1 工作区与库

```
~/Documents/Knowledge/             工作区（可以换成任意目录）
├── .facet/                         工作区数据，随 git
│   ├── workspace.json              有哪些库、只读来源、跨库范围
│   ├── presets/*.md                专家预设
│   ├── plans/YYYY-MM-DD.md         手写计划，一天一个文件
│   ├── plans/<设备>/YYYY-MM-DD.md  控制台生成的阅读清单快照
│   ├── focus.json                  专注区
│   ├── reading.md                  稍后读清单
│   ├── processing.json             每次投递的处理进度
│   ├── log/YYYY-MM/<设备>.jsonl    只追加的决策复查、阅读安排、知识点学习、划线、评分和暂存事件
│   └── memory/                     待审记忆（M1.5），记忆工具与审阅（M4）
├── records/YYYY/MM/*.md            记录库：Clewline 写入的速记与投递，Facet 只回写处理字段
├── AGENTS.md                       各库共用的规则：收纳边界、链接写法、移动走 Facet
├── agent/                          一个库：一级目录名就是库 ID（D4 拆库后）
│   ├── facet.yaml                  库清单（可选）
│   ├── AGENTS.md  README.md
│   └── wiki/{core,memory,context,harness,…}/  notes/  assets/
├── llm/  backend/  career/  computer-vision/
└── sources/                        各库共用的原始资料（原 AI 库的 raw 和附件）

~/Library/Application Support/Facet/index.sqlite   索引（GRDB，WAL），可以删掉重建
```

- 链接写法：同库写库根路径 `[[wiki/memory/用户记忆系统]]`，也兼容 `./`、`../` 相对路径和库内唯一的文件名；跨库写 `[[@llm/wiki/training/LoRA#核心理解|LoRA]]`。`@` 链接只在指定库里找，找不到就报断链，不回退到同名文件。frontmatter 里的链接（如 `source`）同样解析。
- 卡片 ID 是「库 ID : 相对路径 # 锚点」；页面有 frontmatter `id` 时用 `id` 代替路径，改名后学习记录不断。
- 学习日志只追加，按月份和设备分文件（`.facet/log/YYYY-MM/<设备>.jsonl`）。读取时合并各设备的事件，按时间顺序重放复习日志得到 FSRS 状态，设备用本机持久 UUID，旧设备名日志继续读取。按日展示知识点、部分阅读和读完记录。关联任务的两端按整页路径或独立题块 ID 保存。
- 控制台按 §3.5 的公共字段追加 `reading.plan` 事件，按时间合并各设备日志，安排以最近操作为准，阅读用时按阅读日和主笔记路径去重。`day` 为计划日期，`action` 记录安排、未读、部分阅读、读完、移除、改期或回访，另存推荐理由和可选愿望。候选的日期只控制何时可以推荐，加入待办时才更新对应设备的阅读快照。手写计划与 `review.md` 保留原样。
- 随机回访在标记时抽取 3–7 天后的日期。同类回访记录当时同库同目录的其他笔记路径，控制台发现新路径时将新旧两篇一起列为候选。选择「下次学这个库时读」会等到对应知识库再次出现学习内容时推荐。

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

工作区配置、模式和专题的实际语法见 [MCP 与命令行](MCP.md)。没有清单的库按默认约定读取：`raw/` 只读，`notes/**/note.md` 为论文，`wiki/` 为概念页，带 `^q-` / `^p-` 的块为题目卡片。默认题库位于 `career/`，库 ID 或目录名为 `career` 时直接在库根读取 `qbank.md` 和 `pbank.md`，career 模式覆盖全库。两种布局都跳过对应的 `qbank-practice.md` 和 `pbank-practice.md` 重复卡片，练习文件照常索引。

### 3.3 卡片

| 来源 | 识别规则 | 正面 / 背面 |
|---|---|---|
| 题库 | 带 `^q-…` 块 ID 的条目 | 问句 / 条目链接到的答案小节 |
| 项目题库 | 带 `^p-…` 块 ID 的条目 | 三级标题为问题。「查看结论」读块，「展开完整答案」读所属 `###` 小节 |
| wiki 概念页 | 清单或默认规则命中的整页 | 标题 / `## 核心理解` |
| 其他文档 | 用户手动关联知识点 | 调度时在候选区召回，确认后可展开材料 |

### 3.4 记录库与投递（Clewline PLAN §5）

Clewline 将速记和投递写入 `records/YYYY/MM/*.md`，原记录留在原处。Facet 只回写 `processed_at`、`result`、`error`。

- 决策记录用 `type: decision`，包含 `options`、`conclusion`、`reason`。`review_at` 只写日期 `YYYY-MM-DD`，读取兼容旧的带时间格式。
- `slot` 和 `process_at` 表示投递。只有未处理记录可以改期或撤回，撤回由 Clewline 同时删除这两个字段。
- 成功写 `processed_at` 和 `result`。`result` 是产出笔记的 wikilink，使用相对工作区根的真实目录名（不用 `@库ID`），可带 `#标题`，如 `"[[llm/wiki/training/某概念]]"`。成功后不能再改投递。
- 失败写 `processed_at` 和 `error`，Facet 从不自动重试。只有用户在 Clewline 手动选择「重新投递」时，Clewline 才重新读取并确认仍为失败状态，删除 `processed_at`、`error`、`result`，再写入新的 `slot`、`process_at`。

### 3.5 M1.5 消化流程

应用默认打开 `~/Documents/Knowledge`，可用环境变量 `FACET_WORKSPACE` 指定其他工作区。默认手动处理。「处理投递」（⌘R）和 `facet process` 共用 FacetCore。在设置中开启「自动处理到期投递」后，Facet 运行时每分钟检查一次，建议仅在一台 Mac 开启。

扫描工作区根的 `records/**/*.md`，按 `process_at` 升序逐条处理已到期、有 `slot` 且没有 `processed_at` 的记录。跳过 Clewline 的 `YYYY/MM/YYYYMMDD-HHMMSS-名称/` 附件目录。目录里的 Markdown 仍可全文检索，主记录删除后也不参与投递、决策复查或决策召回。

| 情况 | 实际行为 |
|---|---|
| Agent 与设置 | 本机保存 Agent 与各后端模型选择，可跟随预设。CLI 用 `--agent` 和 `--model`。找不到可执行文件时整轮跳过，含稍后读。 |
| 融入知识库（`knowledge`） | 在工作区根运行 Agent，提供根内的领域库 ID、实际目录和描述。要求先读目标库 AGENTS.md，按规则写 notes 或 wiki，链回原记录。库规则要求归档网页时，可在 raw 新建文件并更新目录 README（Claude Code 只放行 `defuddle` 命令，Codex 开放沙箱网络），不改已有 raw、records 和 .facet。调用前后比对可写库 raw 下已有文件的大小和修改时间，有改动或删除即记为失败并列出文件。解析最终 JSON 的 `path` 或 `reason`，核对 Markdown 文件存在、属于根内可写库、不在记录库或 raw 中且不经过符号链接。 |
| 存入全局记忆（`memory`） | Agent 只读提炼，返回 `title` 和 `body`。Facet 写入 `.facet/memory/YYYY-MM-DD-<slug>.md`，同名加序号。头部含 `status: draft`、`created`、链回原记录的 `source`。 |
| 稍后读（`later`） | 不调用 Agent。向 `.facet/reading.md` 追加未勾选的原记录链接及可选网址，结果指向清单。勾选只改对应项。 |
| 自定义队列与库 | `.facet/workspace.json` 的 `slots` 按队列 ID 映射到上述方式。未映射时提示配置并保留待处理状态。省略 `libraries` 时自动发现一级目录，显式列出但缺少记录库时提示补充，保持原有范围。 |
| 互斥与进度 | 应用和命令行对 `.facet/` 目录加非阻塞文件锁，不另建锁文件。按原记录相对路径、`slot` 和 `process_at` 在 `.facet/processing.json` 保存进度。先记开始，再记产出链接或错误，最后回写并标记完成。再次遇到同次投递只补回写。只有开始标记时写入中断错误，提醒核对部分产出。 |
| 回写与失败 | 重新读取原记录，确认仍未处理、队列和时间一致，才在头部末尾追加处理字段并原子替换。删除、撤回或改期后保留已有产出，列入「需要核对」，用户核对后标记移出。单次 Agent 限时 20 分钟，超时或取消结束整个进程组。失败不自动重试，在 Clewline 中重新投递并改变时间才算新的一次。 |

**决策复查事件**　仅追加到 `.facet/log/YYYY-MM/<设备名>.jsonl`，每行一个 JSON 对象。公共字段 `type` 标识事件种类，`at` 是 Unix 毫秒，`path` 是相对工作区根的记录路径。M2b 阅读和复习事件可用其他 `type`，决策重放只读取 `decision.review`。

```json
{"type":"decision.review","at":1797465600000,"path":"records/2026/12/20261216-090000-editor.md","conclusion":"继续用原生编辑器","reason":"保留双链","next":"2027-01-16"}
```

合并所有月份和设备的文件，按时间重放。更新决定时写 `conclusion`、`reason`，可带下次复查日期 `next`。推迟只写 `next`，保留最近一次更新的决定和理由。「仍然有效」只写公共字段。没有 `next` 表示结束复查。原记录的 `review_at` 按日期判断，兼容旧时间戳。原日期已到且未复查，或推迟的日期也已到，才在「今天」显示。复查不修改原记录。

## 4. 架构

| 模块 | 内容 |
|---|---|
| `FacetCore`（库） | 工作区与库清单、扫描与解析（frontmatter、标题树、块 ID、wikilink、嵌入）、索引（GRDB + FTS5，M4 加向量）、范围、卡片、FSRS、学习日志、今日计划、记录库与消化逻辑、记忆文件 |
| `facet`（命令行） | 只读检索与 MCP 共用查询逻辑，索引与手动消化由 CLI 提供；`facet mcp --scope` 是 stdio MCP 服务 |
| `FacetApp`（应用） | SwiftUI + AppKit 卡片式主窗口、Markdown 阅读与编辑组件（D1）、FSEvents 监听、定时触发 FacetCore 消化、本机 Agent 交互 |

- 应用和命令行共用一个 SQLite（WAL + busy timeout）。`facet mcp` 启动时增量更新索引，工具调用前若距上次检查已满 3 秒则再次增量更新，不依赖应用在运行。
- 中文全文检索：中英文先分段，用 NaturalLanguage 的 `NLTokenizer` 切分中文，保留连续英文和数字。用空格连接后写入 FTS5（`unicode61`），查询同样切词。M0 用 20 条真实库查询验证。

**M2 前提**　FacetCore 集中判定可写路径和操作，记录消化与编辑器共用。`raw/` 只允许记录消化新建文件，只读来源禁止写入，`records/` 仅允许回写 §3.4 的处理字段，记忆操作限于工作区 `.facet/memory/`。

### 4.1 MCP 工具

| 工具 | 作用 | 阶段 |
|---|---|---|
| `search(query, limit?, library?, mode?, path?)` | 检索，返回库、标题路径、小节起始行、片段、块 ID、相对路径 | M1 |
| `read(path, heading?, line? \| block?, offset?)` | 读整篇或一节，超长时分页 | M1 |
| `outline(path)` | 标题树与块 ID | M1 |
| `links(path)` | 出链与反链 | M1 |
| `list(library?, mode?, filter?)` | 列出库、论文、卡片、wiki 页 | M1 |
| `today()` | 今日计划与完成情况 | M1 |
| `learning_state(path? \| card?)` | 掌握度、上次复习、下次到期、近期评分 | M2b |
| `ingest(markdown, type?, source?, slot?)` | 在记录库新建一条记录 | M3 |
| `recall(query, limit?)` | 仅包含记录库的范围提供。只检索范围内决策原文，先 AND 后 OR，每条决策只返回一次。含路径、决定、理由、备选方案、记录日期、当前复查日期及最近一次更新的决定、理由和时间。M4 扩展到记忆与混合检索 | M1.5 / M4 |
| `memory` | view / create / str_replace / insert / delete / rename，只作用于 `.facet/memory/` | M4 |

范围在服务启动时固定，路径参数规范化后不能越出范围。MCP `instructions` 说明库的分层和推荐用法：先 `search`，再按节 `read`。

### 4.2 Agent Memory 的分层

| 层 | 内容 | 写入者 |
|---|---|---|
| 证据层 `raw/` | 原文、抓取、录音转写、导出的 Agent 会话 | 人与 Agent，只增不改 |
| 记录层 `records/` | 速记的决策、灵感、总结、金句、链接 | Clewline 写入；Facet 只回写处理字段 |
| 编译层 `notes/` | 单篇论文、面经 | Agent 按 AGENTS.md 编译 |
| 概念层 `wiki/` | 跨材料复用的概念 | Agent 抽取，人把关 |
| 学习状态 `.facet/log` | 学过的知识点和用户自评 | Facet 自动记录 |
| 记忆与决策 `.facet/memory` | Agent 的观察与结论、用户偏好 | 记录消化或 Agent 经 MCP 写入，人审 |

全部基于文件 + git（Letta Context Repositories 的做法），不引入图数据库或托管记忆服务。

## 5. 界面概要

M1.5 在 Facet.app 提供单栏「今天」窗口，按到期复查、待处理、处理失败、需要核对、稍后读、提示分组。决策可查看备选方案、决定、理由和正文，复查时可确认仍有效、更新决定或推迟复查。复查状态保存在 `.facet/`，不改原记录的决策字段。失败项由 Clewline 手动重新投递。

M2a 将「今天」并入主窗口控制台，保留决策复查、投递状态、稍后读与最近打开，顶部切换库，左侧为目录，中间阅读与编辑，可在 Obsidian 中打开。M2b 增加模式切换、专注区、求职题卡、今日计划与学习记录。本地显示完整计划，受限 MCP 只返回归属明确且全部链接在范围内的条目。工作台支持多标签与左右分屏，笔记可独立选择源码、实时或阅读模式。侧栏移动与改名走同一套跨库校验，冲突草稿可另存副本。工具栏左侧四格打开完整控制台。阅读时可在右侧打开控制台或 Agent，切换预设和查看回复时保留当前文档。

侧栏可切换文件、知识点、论文、求职和划线，专注区只显示置顶项与今日待办。题卡操作和调度规则见[主动学习](AGENT_LEARNING.md)。悬停或点击顶部论文标签，可在同一个标签内切换笔记、原文、个人理解和 PDF。标签保留论文标题，正文上方显示当前文件路径，各份文档分别保留草稿和阅读位置。需要同时查看时，在路径旁选「分屏对照」。

缺失的原文和个人理解先在同一标签显示占位页。可写目录中点击「新建原文」或「新建个人理解」才会在论文笔记旁创建 `paper.md` 或 `understanding.md`。点缺失的 PDF 可选取本地文件，导入为同目录的 `paper.pdf`。已有的同目录 PDF 和显式链接的 PDF 均可直接切换。PDF 页码从 1 开始，可以直接输入，按工作区记住上次阅读页。共用 PDF 时保留来源论文。支持 `![[paper.pdf#page=3|300]]`。

笔记和 PDF 支持应用内划线（⌃⇧H），只读资料也可使用。⌃⇧5 打开划线侧栏，跨库检索、按领域筛选、跳回原文或复制引用。划线只写学习日志。控制台每天安排最多 10 条到期划线，侧栏可按筛选结果复习。学习概览按天合并划线评分。操作见[笔记与 PDF 划线](AGENT_LEARNING.md#笔记与-pdf-划线)。

⌘F 在活动窗格中查找，⌘G 和 ⇧⌘G 逐个跳转。⌘+、⌘− 对笔记调整字号，对 PDF 调整缩放。⌘0 恢复默认字号或让 PDF 适合宽度。

笔记顶部的阅读进度可在「阅读排版」中关闭。恢复到 10% 以后的位置时，可以从提示条回到开头。右侧留白足够时显示一至三级标题的大纲，悬停展开，⇧⌘O 仍可搜索完整大纲。最近打开和续读条目优先显示阅读百分比，旧位置继续显示行号。

⌘O 快速打开优先匹配标题，再按别名、路径和模糊结果排列。同类结果中原始资料靠后，最近打开的优先。浮层内按 Tab 切换搜索方式。知识点和求职侧栏显示掌握度与分组已学数量。Agent 侧栏可从示例填写问题、附上当前笔记，确认发送后可查看 Markdown 回复和复制原文。

## 6. 里程碑与验收

| 阶段 | 内容 | 验收 |
|---|---|---|
| **M0 可行性实测** | ① 只有 Command Line Tools 时构建 SwiftUI 应用（沿用 micod 的 26.5 SDK 做法）；② D1 的两条路线在真实笔记上比较（公式、callout、表格、图片与 PDF 嵌入、wikilink、40 KB 长页的打开与滚动、内存）；③ 中文 FTS5 切词；④ MCP swift-sdk 版本与部署目标；⑤ FSRS 库与参考实现一致；⑥ Claude Code 无头模式在库目录下运行时加载库内 AGENTS.md 与 skills | 每项有结论，写进 OPEN_SOURCE_REFERENCES「M0 实测」；D1 选定组件 |
| **M1 索引与对外接入**（无界面） | FacetCore、工作区与库清单、增量索引、范围、`facet` 命令行、`facet mcp --scope` 只读工具 | `computer-vision` 范围内问 clDice，按节读取且拒绝跨库访问。OpenCode 2.5.1 已通过（见[实测记录](OPEN_SOURCE_REFERENCES.md)），Claude Code 待单独验收 |
| **M1.5 今天与记录消化** | 最小「今天」窗口、到期投递的手动消化与 `facet process`（M06）、决策复查（M07）、`facet recall` 和 MCP `recall` 全文召回（M08 第一版） | 从 Clewline 定时投递网址，处理后能从记录跳到笔记，失败项可见且不自动重试。假 Agent 验证撤回、改期、回写失败不重复产出。到期决策可复查，CLI 与 MCP 能按理由、候选项召回 |
| **M2a 基础工作台** | 多库浏览、搜索、FloKit 阅读与基本编辑、外部刷新、在 Obsidian 中打开；跨库链接（K07）、快速打开、`facet check` 与 `facet mv`（K06） | 开工先在真实主窗口测 FloKit 长文懒布局耗时、峰值内存、中文输入法连续输入（已通过）。验收普通笔记编辑、保存、重开和 Obsidian 跳转；在 `~/Documents/Knowledge` 副本上用 `facet mv` 完成拆库，迁移前能解析的链接迁移后仍指向同一文件，主窗口能跨库跳转和显示图片 |
| **M2a 控制台** | 提前交付 L07、L09 和 A04 的文档阅读部分，接入系统日历和提醒事项 | 未授权时仍能阅读。能完成待办、按主题选文、继续读、处理积压和回访，跨设备合并日志 |
| **M2b 学习工作台** | 知识点、FSRS、预算、主题均衡、历史与暂存、专注区、模式切换和求职材料筛选 | 样本覆盖多设备日志重放、七天模拟自评、跨天确认和超额顺延。连续一周实际使用及真机跨设备同步待验收 |
| **M2c 论文与复杂编辑** | 论文阅读、callout、PDF 页码嵌入、表格内公式、复杂编辑补完 | 样本窗口已验证分屏、公式、callout、PDF 指定页与个人理解保存。真实 Obsidian 双向编辑待验收 |
| **M3 内置 AI** | 本轮接入四家 CLI、自由对话、专家预设、面试陪练、学习和待办建议。临时 MCP 与 `ingest` 后续完成 | 验证会话续接、选文直接入候选、确认自测与待办建议和失败取消。四家 CLI 的端到端联调待做 |
| **M4 Agent Memory** | 本地 embedding 与混合检索、记忆工具与审阅、情境召回、对话提炼 | 在 Claude Code 里开始调研一个比较过的产品时，Agent 先调出上次的结论 |
| **M5 编辑器补完** | 仅当 D1 两条路线都没达标时才有：自建或深度改造编辑器 | 同 M2c 的编辑验收 |
