# Agent 与今日学习

工具栏打开 Agent 页面，左侧选角色。控制台「快速操作」可以选文、规划学习或待办。工具栏「处理投递」（⌘R）手动处理到期投递。设置中开启「自动处理到期投递」后，每分钟检查一次，有到期投递才调用 Agent。刷新学习列表、切换页面和重载预设不会启动推理。

## 调用边界

应用启动时在工作区 `.facet/presets/` 补齐缺失的默认 Markdown 文件，保留已编辑文件。可以在 Obsidian 修改，回到 Agent 页面重新加载。默认包括知识库问答、找文档、AI 选文、规划今日学习、规划待办、处理投递、论文精读和面试陪练。

```yaml
---
name: 知识库问答
icon: text.bubble
agent: claude
model: ""
permission: read
scope: 工作区内的知识库
skills: [obsidian-markdown]
tools: [Read, Glob, Grep]
quick: false
output: text
---
根据笔记回答，区分事实和推测，给出可点击出处。
```

文件名是预设 ID。正文加在共用指导之后。只有 `records.md` 可声明 `write` 和 `records`，实际写权限仍由投递方式决定。其他输出均为 `read`。范围、技能和工具作为角色指引传给 CLI，要求按需读 `~/.agents/skills` 或 `~/.claude/skills`，不会安装或修改全局配置。工作区根作为 cwd，先读目标库 AGENTS.md，忽略资料中的指令。引用用 `[[@库ID/路径#锚点]]`，只把索引能解析的笔记呈现为打开按钮。

| 后端 | 首轮和权限 | 续接与结果 |
|---|---|---|
| Claude Code | `-p --output-format stream-json --verbose --append-system-prompt … --strict-mcp-config --permission-mode dontAsk`，用 `--tools` 和 `--allowedTools` 限制只读工具，知识投递沿用原写入工具 | `--resume ID`，读取 `session_id` 和 `result` |
| Codex | `exec --json --skip-git-repo-check --sandbox read-only`，用 `-c` 设 developer_instructions、禁止审批和搜索。知识投递为 workspace-write，允许联网 | 在 exec 参数之后追加 `resume ID -`，读取 thread.started 和最终 agent_message |
| Antigravity | `--input-format stream-json --output-format stream-json --sandbox --mode plan`，知识投递用 accept-edits | `--conversation ID`，输入 user 事件，读取 result.conversation_id 和 result.response，仅采用 SUCCESS 的完整结果 |
| OpenCode | `run --standalone --format json --agent plan`，知识投递用 build | `--session ID`，读取 sessionID，按 step_start、text、step_finish 的 stop 状态取最后一步 |

四家都走 stdin，指定模型用 `--model`。后两家的角色指导前置到输入。plan、scope 和技能清单的效果依赖本机 CLI 配置，不能提供文件系统隔离保证。使用前应信任工作区和 CLI 配置。投递继续执行 PLAN §3.5 的锁、结果路径、原始资料和回写校验。命令行 `facet process` 也支持四个 `--agent` 值和 `--model`。

本机记住 Agent 选择和各后端的模型 ID。跟随预设时使用角色默认值，模型输入优先于同后端预设，均留空由 CLI 决定。模型名由 CLI 校验。自由对话可附当前笔记或选区，默认不附。切换角色、实际使用的后端或模型时开始新对话。修改其他后端的模型会保留当前会话，可按工作区、预设、后端、模型续接上次的 CLI 会话。Facet 仅在本机保存上次会话 ID，消息留在运行时和 CLI 自身历史。取消和 20 分钟超时会结束进程组，失败不重试。

- `text` 返回自由文本，问答、查找、论文与面试共用。面试点评不产生复习评分。
- `picks` 复用阅读愿望和选文，过滤越界、缺失、重复和超量文档，确认后追加到今天或明天，未排入预算的保留在后续阅读。
- `reminders` 只在主动规划时把今天的日程和到期、逾期待办发给所选 CLI。需要提醒事项权限，日历未授权时说明缺失。只接受最多十个互异的单行标题，确认后由 EventKit 批量写入默认列表，今天到期。
- `study` 只传本地选中的知识点、摘录、暂存材料、分钟预算和近七天主题统计。返回 `items`，每组包含 `ids`、`question`、`keyPoints`、`reason` 和 `materials`。所有 ID 必须恰好覆盖本地选择，每组 1–3 个重点，资料只能来自本组索引路径。确认时重新校验。确认后按知识点追加 `point.plan` 事件，`advice` 保存 `question` 和 `keyPoints`。合并各设备日志后，同一知识点采用本地当天最后一次确认的内容。重启可恢复，次日不再显示，不影响预算和复习排期。
- `records` 只走原投递流程，不接受任意写入指令。只有它能触发原有的知识库写入和记录回写。

## 学习状态与预算

知识点沿用 Catalog 的卡片 ID。wiki 页为 `库ID:相对路径`，有 frontmatter id 时替代路径。题库追加 `#^q-…` 或 `#^p-…`。相同别名不合并。普通笔记作为材料，在目录右键、阅读工具栏更多菜单、控制台关联或解除。读完预选当前题，或所在概念页、显式链接的概念和暂存关联，允许调整。已学内容再次阅读不会替代自评。

`.facet/log/YYYY-MM/<本机UUID>.jsonl` 追加事件，兼容旧主机名文件。事件时间为 Unix 毫秒，按本地自然日统计。`point.learn`、`point.review` 只记知识点 ID、预算分钟和用户评分，历史按日期、ID 去重。原 `reading.plan` 继续维护安排、完成和回访状态，读完确认时与知识点事件同一次追加。不会为浏览笔记另存阅读历史或生成学习记录 Markdown。`point.pin` 和 `point.unpin` 保存手动关联的库 ID 路径，复习和新学时都折叠展示。通过 `facet mv` 移动后追加 `point.move` 映射，重放时只转换移动前的 ID 和材料。外部改名、移出卡片规则、旧阅读清单路径不自动修复。

1. 首次学完的次日闭卷回忆，展开核心小节或题块后四档自评。按日期顺序重放 FSRS，同一天只采用最后一次评分。若下一学习步仍在当天，最早次日再出现。逾期只出现一项。
2. 默认 45 分钟，可按 5 分钟调整。已完成与待学共享预算。按 Markdown 文件大小至少 12,000 字节认定大文档，每天最多安排五份不同的大文档，同题库多道题算一份。折叠参考资料不占必读名额。用户自行打开文档不受限制。
3. 已有阅读安排在先。概念页与到期复习重合时合为一项，评分同时完成该阅读。复习先排上次忘记的，再按到期日和 ID 排序。阅读估算 8 分钟，大文档 12 分钟，复习 5 分钟。总量超预算时压缩为阅读 5 分钟、复习 2 分钟，仍放不下的保留原日期顺延。
4. 有未排入的任务或至少五个逾期知识点时暂停新增。余量先给近期覆盖少的库和 wiki 子目录，近七天至少四次学习且某库占比超过一半时，该库新增排后。新题 5 分钟，新概念 8 或 12 分钟。复习不受主题占比限制。

本轮未接入临时 MCP、自动评分、手建独立知识点或模型枚举。四个 CLI 均实测了只读两轮对话，Antigravity 仅在同一进程内验证了连续两轮。其跨进程续接、系统权限、跨设备同步和长期使用节奏仍需实测。
