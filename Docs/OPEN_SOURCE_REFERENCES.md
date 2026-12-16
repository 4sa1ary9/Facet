# Facet 开源参考与依赖 v0.2

> 2026-12-15 调研，同日随 PLAN v0.2 更新。版本号在 M0 实测后定版。三应用联动与产品形态的调研见 [ECOSYSTEM_RESEARCH](ECOSYSTEM_RESEARCH.md)。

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

## 2. 依赖候选

| 依赖 | 用途 | M0 要确认的 |
|---|---|---|
| [GRDB.swift](https://github.com/groue/GRDB.swift) 7.12.1 | SQLite、迁移、WAL、FTS5 | 与 micod 同版本，无需再验 |
| [swift-argument-parser](https://github.com/apple/swift-argument-parser) 1.8.2 | `facet` 子命令 | 同上 |
| [Yams](https://github.com/jpsim/Yams) | 解析 frontmatter 与 `facet.yaml` | 能否编译 |
| [MCP swift-sdk](https://github.com/modelcontextprotocol/swift-sdk) | `facet mcp` 的 stdio 服务端 | 0.12.1（macOS 14，需 micod 的 Codex 兼容处理）还是 1.x（macOS 15）；本机 macOS 27.2，倾向 1.x |
| [swift-markdown-ui](https://github.com/gonzalezreal/swift-markdown-ui) 2.4.1 + [Highlightr](https://github.com/raspu/Highlightr) 2.3.0 | AI 回复、卡片背面等短内容的渲染 | Caby 已验证。MarkdownUI 已进入维护期，后继是 [Textual](https://github.com/gonzalezreal/textual)；长文档的阅读与编辑用 §2.1 选定的组件 |
| FSRS：[bitbemol/swift-fsrs](https://awesome.ecosyste.ms/projects/github.com%2Fbitbemol%2Fswift-fsrs)（FSRS-6，与 ts-fsrs 对齐）/ [4rays/swift-fsrs](https://swiftpackageregistry.com/4rays/swift-fsrs) / 自己移植 | 复习排期 | 选能编译且与 ts-fsrs 结果一致的 |

### 2.1 阅读与编辑组件（PLAN D1，M0 比较）

原则：优先原生，也接受轻量的非原生组件（系统 WKWebView，不用 Electron）。阅读和编辑共用一个组件。

| 路线 | 候选 | 要点 |
|---|---|---|
| ① 原生 | [Flo State Native](https://github.com/Altimor/flo-state/wiki) 的 FloKit | AppKit + TextKit 2，编辑路径里没有 WebView；表格、KaTeX 公式、Mermaid、图片以小部件形式内联显示，带 wikilink 补全。首选，可直接拆出来复用 |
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

（待 M0 填写。）
