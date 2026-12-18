# AGENTS.md — Facet 开发约定

## 1. 项目目标与执行权限

Facet 是 macOS 原生的个人知识系统，面向本机单用户：读取本机一个或多个 Markdown 知识库，提供管理与编辑、多模式主动学习，以及通过 MCP / 命令行对外提供分范围检索和 Agent Memory。它与 Clewline（菜单栏速记与中转小工具）配合，消化 Clewline 写进记录库并投递过来的内容。技术栈为 Swift 6、AppKit + SwiftUI、SwiftPM。Markdown 渲染优先原生，也可以用轻量的 WKWebView 组件（`Docs/PLAN.md` D1）；不引入 Electron 或常驻后台服务器。外观与交互按 `~/.agents/guides/app-design.md` 做好，但功能和数据正确优先，不在外观上反复返工。

**功能优先，简单实现，直接开发。不要把本地桌面工具做成企业级平台。**

- 里程碑与验收进度以 `Docs/PLAN.md` §6 为准。用户明确要求开始实现某个阶段或功能，即视为授权该范围的开发，不必再问。
- 常规实现细节自行决定。产品行为、功能范围或重大技术选型变化时，才向用户确认。
- 不改与当前任务无关的文件，不覆盖用户已有的修改。推送、发布和其他破坏性操作须经用户明确授权。

## 2. 文档权威与阅读范围

- 优先级：用户最新的明确要求 > `Docs/PLAN.md`（范围、需求、里程碑、验收） > 各专项文档 > 本文件（实现方法和开发节奏）。
- `Docs/OPEN_SOURCE_REFERENCES.md`：参考项目、依赖候选、构建环境、M0 实测记录。
- `Docs/ECOSYSTEM_RESEARCH.md`：应用联动、产品形态与知识库结构的调研，PLAN 的 D1、D4 出自这里。
- `~/Projects/Clewline/Docs/PLAN.md` §5：记录库的文件格式，Clewline 与 Facet 共同遵守。
- `Docs/MCP.md`：M1 命令行与 stdio MCP 接入、工作区配置、范围和返回值。
- `Docs/AGENT_LEARNING.md`：统一 Agent 入口、预设与权限、知识点日志、FSRS 排期、推荐预算和暂存召回。
- `Docs/ARCHITECTURE.md`：模块依赖、状态所有权、修改入口与架构决策。治理进度和任务池见 `Docs/REFACTORING.md`。
- 其他专项文档在对应里程碑开始时新建，并在本节登记。
- 新接手项目或开始新阶段时，先读 PLAN 和相关专项文档。普通修改只读相关内容。

## 3. 用户知识库的读写边界

用户的库（当前在 `~/Documents/Knowledge`）是 Facet 处理的数据，不是本仓库的一部分。

- 开发和测试不大幅改动用户的库：可以为实测新增少量 raw 或做小幅修改，不批量改写笔记内容。自动化测试用 `App/Tests/**/Fixtures/` 下的小样本库，样本照真实库的结构和写法构造。
- 产品行为上：`raw/` 只增不改，记录被消化时 Agent 可按库规则新建原始资料并更新目录索引；用户的笔记只在用户操作或用户投递的记录被消化时写入；记录库 `records/` 由 Clewline 写入，Facet 只回写处理字段（`processed_at`、`result`、`error`）；Facet 自己的数据只写工作区 `.facet/`；Agent 记忆只写 `.facet/memory/`。
- 拆库、改 frontmatter 等对库的结构性调整属于库的维护任务，按库里的 `AGENTS.md` 单独做，不混进 Facet 的开发任务。
- 解析行为以 Obsidian 为准（wikilink、嵌入、callout、块 ID），各领域库的写法规则见库里的 `AGENTS.md`。

## 4. 实现原则：不过度工程化

- 选满足需求的最直接实现。能用普通的 struct、enum、函数和原生 API 解决的，不加抽象层、工厂、插件框架、依赖注入容器或自制状态机。
- 保留 FacetCore / facet（命令行）/ FacetApp 三层，以及规划里确实需要的扩展点（`facet.yaml` 的模式与范围规则、Agent 输出解析）。不为每个类套 protocol / manager / service / repository。
- 文件是唯一真相，SQLite 索引可以随时删掉重建。不做索引与文件的双向同步。
- 不为虚构场景（多用户、云同步、跨平台）预先搭基础设施。不自行引入哈希指纹、加密、签名校验、审计日志之类的“安全”机制。MCP 的范围检查和路径规范化是产品正确性，必须做。
- 认真处理正常、失败、取消这几条实际路径。不层层重复校验，不堆 fallback 和 retry，不静默吞掉错误。
- 不新建与任务无关的 TODO、检查清单、风险报告或临时规划文档。

## 5. 依赖

- 只用 `Docs/OPEN_SOURCE_REFERENCES.md §2` 里定版的依赖，用 `exact:` 固定版本。仅无标签的 bitbemol/swift-fsrs 用完整 `revision:` 固定，其余用 Apple 原生 API。确需新增依赖时，先说明原因。
- 优先复用 micod、Caby 的现成代码和成熟开源实现。项目自用，不考虑许可证。

## 6. 验证政策：最少必要验证

- 纯文档、文案或资源修改，不编译也不测试。普通代码修改，用现有构建命令做一次编译检查。
- 本机只有 Command Line Tools。Facet 部署目标 macOS 15，指定 26.5 SDK，测试显式加载 Testing 宏插件。从仓库根执行对应命令即可，打包会自行构建。

```zsh
swift build --package-path App --sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
swift test --package-path App --disable-sandbox --sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk -Xswiftc -load-plugin-library -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib
Scripts/bundle.sh
```

- 调试命令行为 `App/.build/debug/facet`，打包产物为 `build/Facet.app`，内含 `Contents/Helpers/facet`。对 fixture 或真实库实测时用 `--database` 指向库外的临时索引。
- 只为核心规则补测试：Markdown 解析（frontmatter、标题、块 ID、wikilink、嵌入）、范围判定与越界拒绝、卡片识别、FSRS 重放、中文切词检索、Agent 输出解析。用 fixture，不为 getter、样式或简单模型写测试。
- 测试 Agent 调用时，用输出预录 JSON 流的假 Agent 可执行文件，不调用真实 Agent，不消耗额度。真实 Agent 只在里程碑验收时手动运行。
- 不写冒烟测试、临时验证脚本或覆盖率工程。不篡改测试，不放宽断言，不声称未执行的测试已通过。

## 7. 工作方式与交付

1. 理解本次目标，读相关文档和代码，选最直接的方案。小任务直接改，大任务先给简短计划。
2. 先打通真实的用户操作路径，再处理影响正常使用的问题。
3. 做第 6 节允许的必要检查。
4. 完成并通过必要检查后，创建本地 Git 提交，提交说明用中文，只纳入本次更新的文件。用户明确要求暂不提交时照办。
5. 简短交付：完成了什么、关键改动文件、实际做过的检查、提交哈希、仍然存在的限制（包括待实测项）。

**判断标准：用户用起来是否更方便，功能是否按计划工作，代码是否足够简单。**
