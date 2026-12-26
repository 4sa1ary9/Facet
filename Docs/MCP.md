# Facet 命令行与 MCP

从仓库根执行 `Scripts/bundle.sh`，可执行文件在 `build/Facet.app/Contents/Helpers/facet`。加 `--install` 时安装到 `/Applications/Facet.app` 并注册 `facet://`，配置中的命令路径相应改为 `/Applications/Facet.app/Contents/Helpers/facet`。MCP 客户端直接启动这个文件，无需先打开「今天」窗口。调试时也可用 `App/.build/debug/facet`。

```zsh
facet="$PWD/build/Facet.app/Contents/Helpers/facet"
"$facet" index
"$facet" list
"$facet" search '裂缝分割' --scope computer-vision --limit 3
"$facet" read 'computer-vision/wiki/topology-metrics/clDice.md' --heading '核心理解'
"$facet" read 'artificial-intelligence/raw/web/articles/gemini-api-video-understanding.md' --heading Python --line 496
"$facet" outline 'artificial-intelligence/career/qbank.md'
"$facet" read 'artificial-intelligence/career/qbank.md' --block q-tool-search-eval
"$facet" links 'computer-vision/wiki/topology-metrics/clDice.md'
"$facet" list --scope artificial-intelligence:career --filter cards
"$facet" today --scope computer-vision
"$facet" mcp --scope computer-vision
"$facet" mcp --all
```

## 链接与检查

- 跨库写 `[[@llm/wiki/training/LoRA#核心理解|LoRA]]`。只按库 ID 和该库根下的路径查找，不匹配其他目录的同名文件或别名。嵌入可写 `![[@sources/assets/x.png|600]]` 或 `![[@sources/papers/a.pdf#page=3]]`。附件保留扩展名，页码等附件片段原样传递，不检查 PDF 内容。
- 同库推荐 `[[wiki/memory/用户记忆系统]]`。明确的 `./`、`../` 相对当前笔记，越出库根即断链。普通 wikilink 先查库根，再查当前目录。短名称还可匹配库内唯一的文件名、title 或 aliases，多项匹配报歧义。兼容老笔记中同库未命中时的 `[[库ID/路径]]`。新跨库链接统一加 `@`。
- Markdown 行内链接如 `[资料](../notes/模型%20A.md)` 先按当前目录解析，支持 URL 编码和跨库 `@`。外部 URL 跳过。正文、frontmatter、表格里的 wikilink 都参与检查，忽略围栏代码、行内代码和正文的 `%%` 注释。标题、`#^块ID`、同页锚点和 HTML 的 `<a id="…">` 可定位。
- `records/` 的产出链接沿用 Clewline 协议，用相对工作区根的真实路径，如 `[[llm/wiki/training/某概念#核心理解]]`。同一路径同时属于父库和子库时，按工作区清单顺序选取当前范围内第一个能解析该链接的库。`today` 也按清单顺序选取当前范围内能索引这份笔记的第一个库，按该库的规则识别卡片。笔记链回记录用 `[[@records/2026/12/文件名]]`。只存放原始资料的库可在 `facet.yaml` 的 `description` 写明“仅归档原始资料，不写知识笔记”，消化提示会传给 Agent。

```zsh
"$facet" check
"$facet" check --scope agent
```

每次索引刷新后重建范围内的双向链接表。`check` 返回 JSON，含总数 `total`、断链 `broken`、歧义 `ambiguous`、缺少锚点 `missingAnchor` 和逐条的 `issues`。按出现次数计，`line` 从 0 开始。缺少锚点时文件仍可定位。`links`、`today` 和 `check` 都遵守目标库的范围限制，越界链接不会返回目标或反链，也不计为断链。

## 移动与改名

```zsh
"$facet" mv artificial-intelligence/wiki/agent agent/wiki
"$facet" mv agent agent-systems
"$facet" mv --plan /path/to/moves.tsv
"$facet" mv --plan /path/to/moves.tsv --apply
```

路径相对工作区根，使用真实目录名。目标是完整新路径，不能已存在。已有父目录按磁盘上的大小写填写，不区分大小写的卷上同批新建的目录也要统一拼写。计划每行是源路径、一个制表符、目标路径。各行指向移动前的位置，不能有重复或相互包含的源、目标。支持文件、目录和整库改名，自动发现库时可创建新一级目录。改名不能使现有可用的命名范围失效。如果范围依赖当前目录名，可先在该库的 `facet.yaml` 中将 `id` 固定为原库 ID。显式清单下只能在已列出的一级库内或库之间移动。拒绝隐藏路径、符号链接、移入或移出 records、单独移动库清单和改变 Markdown 文件类型。目标路径不能包含 `#`、`|`、`[`、`]` 或换行。涉及重复卡片 ID、不同知识点合并或会改动记录原文和附件时，预演报错并停止。

默认只预演。JSON 的 `total` 和 `byLibrary` 按原库统计移动文件数、改写文件数、改写链接数，处理进度单列为 `.facet`。`existing` 列出现有问题，`verifiedLinks` 为逐条核对的原有可定位链接数。预演会重新解析改写后的文本，原目标变错、丢失或原本有效的锚点失效都会拒绝执行。

加 `--apply` 后重新预演，通过才执行。改写范围包括 raw、frontmatter、移入文件的出链、其他笔记的入链、记录的 `result` 及 `.facet/processing.json` 的 `delivery.path` 与 `result`。已有学习日志时追加 `point.move` 映射，重放时同步知识点、暂存材料和阅读安排。专注区同步改名，过去的事件、手写计划和既有设备快照保持原样。改写为同库库根路径或跨库 `@库ID/路径`，保留仍唯一的同库短名称、别名、锚点、嵌入标记和表格转义。仅更新链接路径，保留代码示例。预先检查写入位置和权限，改写时复核原内容，按文件原子替换。整批移动没有事务回滚，中途失败时会列出已完成和待处理步骤，执行时应暂停编辑和记录处理。迁移后重启已运行的 MCP，以重新发现库和范围。

侧栏的「重命名」和「移至」使用同一移动计划，范围限于工作区内可写库的笔记与文件夹。只需先保存移动范围内、含相关引用或需要更新链接的草稿。外部只读来源可参与链接校验，若移动需要改写其入链，预演会拒绝。

## 处理记录

```zsh
"$facet" process --workspace /path/to/Knowledge --list
"$facet" process --workspace /path/to/Knowledge --agent claude
"$facet" process --workspace /path/to/Knowledge --agent codex
"$facet" recall '原生双链 CodeMirror' --scope records --limit 5
```

`process --list` 只列出所有待处理投递（含未来投递），不启动 Agent 或写文件。去掉 `--list` 即执行一轮，默认 Claude Code。按预定时间从早到晚处理到期投递，每条向标准输出写一行 JSON，`status` 为 `pending`、`processed`、`failed` 或 `check`，附路径、适用的结果链接或错误。提示写到标准错误。应用和命令行共用 `.facet` 目录上的非阻塞处理锁。人工核对和在已有 `.facet` 目录的工作区执行 `mv --apply` 也会取锁，遇到冲突会在写入前退出。只读列表和预演不取锁。若另一进程持锁或清单遗漏记录库，则跳过本轮。缺少 Agent 时仍处理映射为稍后读的记录并补写已有结果，其余需要 Agent 的投递保留待处理。

内置队列 `knowledge` 让 Agent 写知识笔记，`memory` 由 Facet 保存只读 Agent 提炼的记忆草稿，`later` 只追加稍后读清单。未映射队列保留待处理。失败项可在 Facet 单条重新处理，或在 Clewline 重新投递。稍后读的结果 `[[.facet/reading]]` 指向清单，可在 Facet 整理为笔记。中断后只补回写或提示核对已有产出，详见 [PLAN §3.5](PLAN.md)。应用始终自动处理到期的稍后读，其他投递默认手动，可用 `FACET_WORKSPACE=/path/to/Knowledge build/Facet.app/Contents/MacOS/FacetApp` 指定工作区。

## 接入客户端

下面是 Claude Code 的 stdio 服务配置示例。Codex 使用同一组绝对路径和参数。每个进程只提供一个固定范围，换范围需重新启动。首次使用可以先执行 `index`，避免客户端在握手时等待全库切词。

```json
{
  "mcpServers": {
    "facet-cv": {
      "command": "/Users/michael.li/Projects/Facet/build/Facet.app/Contents/Helpers/facet",
      "args": ["mcp", "--scope", "computer-vision"]
    }
  }
}
```

所有子命令支持 `--workspace`，除 `process` 外均支持 `--database`。默认工作区是 `~/Documents/Knowledge`，默认缓存是 `~/Library/Application Support/Facet/index.sqlite`。缓存含原文片段和链接，按实际库根区分。退出客户端后可删除缓存重建。旧版缓存首次打开时会重建分块和全文索引。

索引和查询命令每次调用、MCP 启动时按修改时间和大小增量索引。MCP 每次工具调用前检查时间，距上次检查满 3 秒就刷新当前范围的新增、修改和删除，无需为笔记变动重启。间隔内搜索和大纲可能还没更新，读取原文和今日计划直接访问文件。服务启动时固定范围、库清单与规则，并在 `instructions` 中列出范围名、库 ID 和描述。更改工作区、库清单或范围后需重新启动服务。

## 库与范围

没有 `.facet/workspace.json` 或其中省略 `libraries` 时，每个可见的一级子目录就是一个库。库 ID 默认用目录名，有 `facet.yaml` 时用其 `id`。所以现在裂缝库的范围名是 `computer-vision`；拆库或在库根加 `facet.yaml` 写 `id: cv-crack` 后改用新 ID，也可以在工作区清单的 `scopes` 里起别名。记录库出现后可直接使用 `--scope records`。

`facet mcp --scope records` 提供决策召回。要同时查领域库与决策，可在 `.facet/workspace.json` 配置以下命名范围，启动 `facet mcp --scope research`。这里还把自定义队列 `bookmarks` 映射到稍后读。单独配置 `slots` 也可保留自动发现。

```json
{
  "slots": {"bookmarks": "later"},
  "scopes": {"research": ["records", "computer-vision"]}
}
```

显式指定 `libraries` 时只读列出的目录。要处理或召回决策，需在数组中加入 `{"path":"records"}`。若记录库另设 ID，范围也用该 ID，原记录和产出链接仍用真实目录名。相对路径从工作区根解析，路径也可用绝对路径或 `~/`。例如，以下配置接入两个领域库与 CareerHub 的准备材料，并把两个库的部分内容合成求职范围。

```json
{
  "libraries": [
    {"path": "computer-vision"},
    {"path": "artificial-intelligence"},
    {"id": "prepare", "path": "~/CareerHub/prepare"}
  ],
  "scopes": {"interview": ["artificial-intelligence:career", "prepare"]}
}
```

库清单参考 [PLAN §3.2](PLAN.md)。模式和专题的键在库内不能重名。可将以下规则合并到清单。

```yaml
facet: 1
id: cv-crack
modes:
  paper: {include: ["notes/**"]}
scopes:
  segmentation: {include: ["notes/**", "wiki/segmentation/**"]}
```

- `库ID` 选整个库，`库ID:模式` 或 `库ID:专题` 选库内子集，例如 `cv-crack:segmentation`。工作区命名范围取所列选择的并集。MCP 启动必须指定 `--scope <名称>` 或 `--all`，缺少或同时指定均报错。设置页默认选择「全部知识库」（`--all`），包括工作区接入的外部只读资料。普通查询命令省略范围时可查询全部库。
- 路径匹配相对于库根，`*` 匹配单个路径分量内的字符，独立的 `**` 匹配零层或多层目录，例如 `notes/**/note.md` 同时匹配 `notes/note.md` 和 `notes/a/b/note.md`。默认 `knowledge` 取 wiki 和两份正式题库，`paper` 取 notes，`career` 取 career 目录。独立 career 库直接从库根取题库，career 模式覆盖全库。清单可覆盖同名模式。声明 `cards` 后只按所列规则生成卡片。
- 清单里的 `study_area`、`tag` 和 `color` 决定应用的推荐分组与领域标签，不影响检索范围，取值和默认值见 [PLAN §3.2](PLAN.md)。取值无效时，命令行和 MCP 也会报错并停止加载。
- 全文索引只收录可见 Markdown 文件，跳过符号链接和包目录，链接表另收录可见附件路径。请求路径用返回的 `库ID/相对路径.md`，单库范围也接受库内相对路径。绝对路径、点目录、越界路径和未索引文档会被拒绝。正文里的链接保留原文，不能借此读取范围外的文件。范围只约束 Facet 工具，客户端自身的其他文件工具独立工作。

## 只读工具

CLI 输出 JSON，MCP 返回含 JSON 的文本，调用失败时标记 `isError`。MCP 只接受各工具声明的参数，额外字段会报错，调用时不能传入 `scope` 覆盖启动范围。首选 `search` 定位，再用命中的 `path` 和 `line`、`heading` 或 `block` 读取上下文。

| 工具 | 参数与结果 |
|---|---|
| `recall` | 必填 `query`，可传 `limit`（默认 10，1–100）。CLI 对应 `facet recall <query> [--scope records] [--limit 10]`。只在范围包含工作区根的记录库时注册，遵守库内子范围。对 `type: decision` 的原记录做全文检索，多词先 AND 再 OR，每条决策返回一次。返回 `path`、`title`、`conclusion`、`reason`、`options`、`created`、当前 `reviewAt` 和更新后的 `latestConclusion`、`latestReason`、`updatedAt`。缺失字段省略，结束复查后不再返回复查日期。日志内容仅补充结果，不参与匹配。 |
| `search` | 必填 `query`，可传 `library`、`mode`、`path` 和 `limit`（默认 10，1–100）。返回库、路径、标题、层级标题、所在小节起始行 `line`（如有）、块 ID 和片段。多词先匹配全部词，不足时补入匹配任一词的结果。每轮按 BM25 排序，每篇优先取前两条，再补足条数。指定单篇时仍按任一词匹配，不限制同页片段。 |
| `read` | 必填 `path`。按 `heading`、`line` 或两者一起定位小节，不能同时传 `block`。标题可用完整的 ` › ` 或 ` > ` 路径，同名时默认取第一处。`line` 须为标题起始行，从 0 开始。块 ID 可带 `^`。每页最多 8,000 个字符，保留原参数并把 `nextOffset` 作为下一次的 `offset`，字段消失即读完。 |
| `outline` | 必填 `path`。返回标题层级与块，行号从 0 开始，结束行不包含在区间内。 |
| `links` | 必填 `path`。返回范围内可解析的出链、反链及锚点。wikilink 忽略大小写。路径规则见上文。解析软链接后必须仍在所属库且符合范围规则。`read` 只读取 Markdown。 |
| `list` | 可传 `library`、`mode`，`filter` 默认 `libraries`，也支持 `papers`、`cards`、`wiki`、`documents`。项目题卡片用 `block` 读取结论，`answer` 给出所属三级标题和行号区间，将 `answer.line` 传给 `read` 可展开完整答案。 |
| `today` | 按本机日期从日志取范围内已加入待办的文章和知识点，仅返回链接与完成状态。题块链接带块 ID。重复 ID 的知识点暂停显示。候选、愿望、已转入后续阅读的未读或部分阅读、计划外直接读完及推荐理由均不返回。再读取 `.facet/plans/YYYY-MM-DD.md` 的手写清单，`text` 为勾选项，`notes` 为缩进子行。手写项至少含一个 wikilink，所有链接都须带库 ID 且在范围内，例如 `- [x] [[computer-vision/wiki/topology-metrics/clDice#核心理解]]`。没有计划时返回空列表。 |

实际库目录名为 `records` 时，`title`、`conclusion`、`reason`、`options`、`source`、`url` 参与全文检索，正文为空也能搜到。外部接入的同名库可以检索这些字段，决策召回和记录处理只认工作区根下的 `records/`。解析失败的 YAML 仍按成对的 `---` 跳过。Obsidian `%% … %%` 注释不参与分块和链接解析，`read` 保留原文。

`index`、`check`、`mv` 与 `process` 只在 CLI 提供。学习状态查询在 M2b，`ingest` 在 M3。
