# Facet 命令行与 MCP

从仓库根执行 `Scripts/bundle.sh`，可执行文件在 `build/Facet.app/Contents/Helpers/facet`。M1 无主窗口，客户端直接启动这个文件。调试时也可用 `App/.build/debug/facet`。

```zsh
facet="$PWD/build/Facet.app/Contents/Helpers/facet"
"$facet" index
"$facet" list
"$facet" search '裂缝分割' --scope computer-vision --limit 3
"$facet" read 'computer-vision/wiki/topology-metrics/clDice.md' --heading '核心理解'
"$facet" outline 'artificial-intelligence/career/qbank.md'
"$facet" read 'artificial-intelligence/career/qbank.md' --block q-tool-search-eval
"$facet" links 'computer-vision/wiki/topology-metrics/clDice.md'
"$facet" list --scope artificial-intelligence:career --filter cards
"$facet" today --scope computer-vision
"$facet" mcp --scope computer-vision
```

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

所有子命令支持 `--workspace` 和 `--database`。默认工作区是 `~/Documents/Vault`，默认缓存是 `~/Library/Application Support/Facet/index.sqlite`。缓存含原文片段和链接，按实际库根区分。退出客户端后可删除缓存重建。CLI 每次调用、MCP 启动时按修改时间和大小增量索引。服务运行期间要检索外部新增或修改的内容，重启进程。读取原文和今日计划时直接访问文件。

## 库与范围

没有 `.facet/workspace.json` 时，每个可见的一级子目录就是一个库。库 ID 默认用目录名，有 `facet.yaml` 时用其 `id`。所以现在裂缝库的范围名是 `computer-vision`；拆库或在库根加 `facet.yaml` 写 `id: cv-crack` 后改用新 ID，也可以在工作区清单的 `scopes` 里起别名。记录库出现后可直接使用 `--scope records`。

指定工作区清单后只读列出的目录。相对路径从工作区根解析，路径也可用绝对路径或 `~/`。例如，以下配置接入两个领域库与 CareerHub 的准备材料，并把两个库的部分内容合成求职范围。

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
- 路径匹配相对于库根，`目录/**` 包含整棵子树，`*` 匹配单个路径分量内的字符。默认 `knowledge` 取 wiki 和两份正式题库，`paper` 取 notes，`career` 取 career。清单可覆盖同名模式。声明 `cards` 后只按所列规则生成卡片。
- 只索引可见 Markdown 文件，跳过符号链接和包目录。请求路径用返回的 `库ID/相对路径.md`，单库范围也接受库内相对路径。绝对路径、点目录、越界路径和未索引文档会被拒绝。正文里的链接保留原文，不能借此读取范围外的文件。范围只约束 Facet 工具，客户端自身的其他文件工具独立工作。

## 只读工具

CLI 输出 JSON，MCP 返回含 JSON 的文本，调用失败时标记 `isError`。首选 `search` 定位，再用命中的 `path` 和 `heading` 或 `block` 读取上下文。

| 工具 | 参数与结果 |
|---|---|
| `search` | 必填 `query`，可传 `library`、`mode`、`path` 和 `limit`（默认 10，1–100）。返回库、路径、标题、层级标题、块 ID 和片段。多词取并集，按 BM25 排序，同页可有多条结果。 |
| `read` | 必填 `path`。可选 `heading` 或 `block`，不能同时传。标题可用完整的 ` › ` 路径，单个同名标题取第一处，块 ID 可带 `^`。每页最多 8,000 个字符，保留原参数并把 `nextOffset` 作为下一次的 `offset`，字段消失即读完。 |
| `outline` | 必填 `path`。返回标题层级与块，行号从 0 开始，结束行不包含在区间内。 |
| `links` | 必填 `path`。返回范围内可解析的出链、反链及锚点。库根相对路径指向的现有附件可出现在出链里，`read` 只读取 Markdown。 |
| `list` | 可传 `library`、`mode`，`filter` 默认 `libraries`，也支持 `papers`、`cards`、`wiki`、`documents`。 |
| `today` | 按本机日期读取 `.facet/plans/YYYY-MM-DD.md`，仅返回带库 ID 的 wikilink 全部落在范围内的勾选项，例如 `- [x] [[computer-vision/wiki/topology-metrics/clDice#核心理解]]`。没有计划时返回空列表。 |

`index` 只在 CLI 提供。学习状态查询留到 M2，记录写入和消化留到 M3。
