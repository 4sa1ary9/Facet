# Facet 命令行与 MCP

从仓库根执行 `Scripts/bundle.sh`，可执行文件在 `build/Facet.app/Contents/Helpers/facet`。MCP 客户端直接启动这个文件，无需先打开「今天」窗口。调试时也可用 `App/.build/debug/facet`。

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
```

## 处理记录

```zsh
"$facet" process --workspace /path/to/Vault --list
"$facet" process --workspace /path/to/Vault --agent claude
"$facet" process --workspace /path/to/Vault --agent codex
"$facet" recall '原生双链 CodeMirror' --scope records --limit 5
```

`process --list` 只列出所有待处理投递（含未来投递），不启动 Agent 或写文件。去掉 `--list` 即执行一轮，默认 Claude Code。按预定时间从早到晚处理到期投递，每条向标准输出写一行 JSON，`status` 为 `pending`、`processed`、`failed` 或 `check`，附路径、适用的结果链接或错误。提示写到标准错误。应用和命令行共用处理锁。若另一进程持锁、找不到指定 Agent 或清单遗漏记录库，则跳过本轮。

内置队列 `knowledge` 让 Agent 写知识笔记，`memory` 由 Facet 保存只读 Agent 提炼的记忆草稿，`later` 只追加稍后读清单。未映射队列保留待处理。失败项需在 Clewline 中重新投递。中断后只补回写或提示核对已有产出，详见 [PLAN §3.5](PLAN.md)。应用的自动处理默认关闭，可用 `FACET_WORKSPACE=/path/to/Vault build/Facet.app/Contents/MacOS/FacetApp` 指定工作区。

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

所有子命令支持 `--workspace`，除 `process` 外均支持 `--database`。默认工作区是 `~/Documents/Vault`，默认缓存是 `~/Library/Application Support/Facet/index.sqlite`。缓存含原文片段和链接，按实际库根区分。退出客户端后可删除缓存重建。旧版缓存首次打开时会重建分块和全文索引。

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

- `库ID` 选整个库，`库ID:模式` 或 `库ID:专题` 选库内子集，例如 `cv-crack:segmentation`。工作区命名范围取所列选择的并集。MCP 必须指定范围，普通命令省略时可查询全部库。
- 路径匹配相对于库根，`*` 匹配单个路径分量内的字符，独立的 `**` 匹配零层或多层目录，例如 `notes/**/note.md` 同时匹配 `notes/note.md` 和 `notes/a/b/note.md`。默认 `knowledge` 取 wiki 和两份正式题库，`paper` 取 notes，`career` 取 career。清单可覆盖同名模式。声明 `cards` 后只按所列规则生成卡片。
- 只索引可见 Markdown 文件，跳过符号链接和包目录。请求路径用返回的 `库ID/相对路径.md`，单库范围也接受库内相对路径。绝对路径、点目录、越界路径和未索引文档会被拒绝。正文里的链接保留原文，不能借此读取范围外的文件。范围只约束 Facet 工具，客户端自身的其他文件工具独立工作。

## 只读工具

CLI 输出 JSON，MCP 返回含 JSON 的文本，调用失败时标记 `isError`。首选 `search` 定位，再用命中的 `path` 和 `line`、`heading` 或 `block` 读取上下文。

| 工具 | 参数与结果 |
|---|---|
| `recall` | 必填 `query`，可传 `limit`（默认 10，1–100）。CLI 对应 `facet recall <query> [--scope records] [--limit 10]`。只在范围包含工作区根的记录库时注册，遵守库内子范围。对 `type: decision` 的原记录做全文检索，多词先 AND 再 OR，每条决策返回一次。返回 `path`、`title`、`conclusion`、`reason`、`options`、`created`、当前 `reviewAt` 和更新后的 `latestConclusion`、`latestReason`、`updatedAt`。缺失字段省略，结束复查后不再返回复查日期。日志内容仅补充结果，不参与匹配。 |
| `search` | 必填 `query`，可传 `library`、`mode`、`path` 和 `limit`（默认 10，1–100）。返回库、路径、标题、层级标题、所在小节起始行 `line`（如有）、块 ID 和片段。多词先匹配全部词，不足时补入匹配任一词的结果。每轮按 BM25 排序，每篇优先取前两条，再补足条数。指定单篇时仍按任一词匹配，不限制同页片段。 |
| `read` | 必填 `path`。按 `heading`、`line` 或两者一起定位小节，不能同时传 `block`。标题可用完整的 ` › ` 或 ` > ` 路径，同名时默认取第一处。`line` 须为标题起始行，从 0 开始。块 ID 可带 `^`。每页最多 8,000 个字符，保留原参数并把 `nextOffset` 作为下一次的 `offset`，字段消失即读完。 |
| `outline` | 必填 `path`。返回标题层级与块，行号从 0 开始，结束行不包含在区间内。 |
| `links` | 必填 `path`。返回范围内可解析的出链、反链及锚点。wikilink 忽略大小写。附件默认相对库根，`../` 或 `./` 开头时相对当前文档目录。解析软链接后必须仍在所属库且符合范围规则。`read` 只读取 Markdown。 |
| `list` | 可传 `library`、`mode`，`filter` 默认 `libraries`，也支持 `papers`、`cards`、`wiki`、`documents`。项目题卡片用 `block` 读取结论，`answer` 给出所属三级标题和行号区间，将 `answer.line` 传给 `read` 可展开完整答案。 |
| `today` | 按本机日期读取 `.facet/plans/YYYY-MM-DD.md`。`text` 为勾选项，`notes` 为缩进子行。整项至少含一个 wikilink，所有链接都须带库 ID 且在范围内，例如 `- [x] [[computer-vision/wiki/topology-metrics/clDice#核心理解]]`。没有计划时返回空列表。 |

`records/` 的 `title`、`conclusion`、`reason`、`options`、`source`、`url` 参与全文检索，正文为空也能搜到。解析失败的 YAML 仍按成对的 `---` 跳过。Obsidian `%% … %%` 注释不参与分块和链接解析，`read` 保留原文。

`index` 与 `process` 只在 CLI 提供。学习状态查询在 M2b，`ingest` 在 M3。
