# Facet 架构与修改入口

产品范围和验收以 [PLAN](PLAN.md) 为准。这里记录实现的分工，方便不同开发者按业务独立改动。学习相关用语见[领域词汇](../GLOSSARY.md)，当前批次、验证与待确认项见[治理记录](REFACTORING.md)。

## 依赖方向

箭头从调用方指向被调用方。SwiftPM 的实际依赖声明在 [Package.swift](../App/Package.swift)。

```mermaid
flowchart LR
    app[FacetApp] --> core[FacetCore]
    cli["FacetCLI · facet / MCP"] --> core
    cli --> transport["ArgumentParser / MCP SDK"]
    app --> mac["SwiftUI / AppKit / PDFKit / Observation / Combine / CoreServices / EventKit / ServiceManagement"]
    app --> kit[FloKit]
    app --> flo[FloCore]
    kit --> flo
    kit --> draw["AppKit / Quartz / PDFKit / WebKit / ImageIO / UniformTypeIdentifiers / CoreText"]
    flo --> js["Foundation / JavaScriptCore"]
    core --> data["GRDB / Yams / NaturalLanguage"]
    core --> fsrs[FSRS]
    core --> system["Foundation / os / POSIX"]
    appTests[FacetAppTests] --> app & core & flo & kit
    coreTests[FacetCoreTests] --> core & fsrs
    cliTests[FacetCLITests] --> cli & transport
    appTests & coreTests & cliTests --> fixtures[FacetFixtures]
```

自有源码在 `App/Sources`。公开的检索接口属于 `Index`，同包的界面和命令用 `package` 接口，文件格式、数据库行、进程细节留在模块内。两个可执行程序互不调用。三个测试目标通过 `FacetFixtures` 包内资源读取 [样本库](../App/Tests/FacetFixtures/Fixtures) 和[预录 Agent](../App/Tests/FacetFixtures/fake-agent)。只读请求可以直接查样本，有写入的测试先复制到各自临时目录。假 Agent 在临时工作区运行，脚本留在资源包。生产目标禁止导入测试资源。FacetCoreTests 用 FSRS 检查排期，不依赖编辑器或窗口。FacetCLITests 导入 FacetCLI、MCP 和 ArgumentParser，覆盖范围与传输协议。FacetAppTests 的 `RenderPlannerTests` 用 FloCore 验证渲染和表格源码，原生交互用例直接使用 FloKit。`AppTestWorkspace` 为每个测试分别创建偏好域、临时知识库位置、库外索引、Key 和 Clewline 队列配置路径。同一用例重开窗口复用这些路径，保留真实的 FSEvents 通知。

`LearningTests` 统一配置学习用例的日期与知识点 ID。评分、日志、撤销与移动在主文件，来源核验和资料选择在 `+Sources`，候选和预算在 `+Candidates`。`ReadingPlanTests` 以文档路径和跨年日期验证阅读状态，论文与名额在 `+Papers`，选文和推荐在 `+Recommendation`。两组都沿用原套件筛选名，只有 `LearningTests` 串行。修改工作区副本时复用 `WorkspaceFixture.swift` 的 `withWorkspace`。

`WorkspaceTests` 是同一个主线程套件，保留统一的筛选名。窗口、分屏、保存与文件监听在 `WorkspaceTests.swift`。编辑器、投递、学习、Agent 和论文分别在同名前缀的 `+Editor`、`+Delivery`、`+Learning`、`+Agent` 和 `+Papers`。只有编辑器用例访问 FloKit 的内部接口，只有论文用例直接使用 PDFKit。

## 业务之间怎样交接

下图只画一次读写中的数据流。一次操作结束后，下一次刷新从磁盘重新取数。扩展同一个 Swift 类型的文件共同实现一个模块。

```mermaid
flowchart LR
    manifest["workspace.json / facet.yaml"] --> space["Workspace · Library · Rule"]
    notes["Markdown / 附件"] --> scan["IndexCache.scan"]
    space --> scan --> index["Index · LinkGraph"]
    index --> query["查询 / 导航 / 移动预演"]
    index --> study["Learning · ReadingPlan"]
    log["按设备追加的日志"] --> replay["WorkspaceLog"]
    replay --> study & today["today / recall"]
    index --> today
    study --> selection["候选、待办、知识点复习"]
    study --> marks["划线与划线复习"]
    study --> tracks["主线目标与学习进度"]
    records["Clewline 记录"] --> queue["DeliveryQueue"]
    queue --> delivery["投递 / 补写"]
    records -->|重新处理或整理为笔记| delivery
    selection -->|选文| run["ProcessingRun"]
    tracks -->|调研| run
    delivery -->|尚无进度的知识或记忆投递| run
    chat["预设对话"] --> run
    run --> local["本机命令"]
    run --> api["Responses API / AgentTools"]
```

| 改动范围 | 写入权与交接条件 | 不可替代的另一条路径 |
|---|---|---|
| 编辑与导航 | SwiftUI 创建窗口，AppDelegate 持有 BrowserModel 与 TodayModel。BrowserModel 管标签、分屏和索引。每份 WorkspaceDocument 自管编辑器回调、变动状态、字节往返、保存基准、延迟任务、选区和当前 PDF 位置。ReadingPositions 持有工作区最近记录和跨次打开的位置。刷新成功后重新定位已打开的文件 | FloKit 维护编辑事务。索引解析不负责光标、组字和增量排版 |
| 学习与对话 | TodayModel 维护已发布的学习结果、提示、会话和未确认建议。BrowserModel 对它只持弱引用。复习中的队列与撤销点由 ReviewSession 维护 | CLI 与 MCP 按用途重放工作区日志，只输出当前范围允许的结果 |
| 记录与系统数据 | Clewline 决定原投递。`Deliveries` 持有收件箱、定时器、催处理请求和投递句柄，按启动时的配置执行。停止时取消当前投递和排队的自动检查，下一次计时仍有效。单条重试和整理先保存目标记录。Agenda 持有 EventKit 存储和取消句柄，AgendaPermissions 统一控制台与设置页的授权状态和系统入口 | 阅读清单无需 Agent。日历与系统提醒不进入提示词 |
| Agent 接入 | `AgentConfiguration` 读写连接和偏好，结合预设生成 `AgentSelection`。`AgentPreferences` 是可编辑的来源、模型和思考强度。设置直接绑定，侧栏暂存草稿 | 草稿没有 Key 和地址，应用时按已保存的连接校验。`TodayModel` 只根据有效选择的变化重置会话或刷新投递队列 |
| 外部调用 | 交互与推荐共用 `TodayModel.interaction`，从同一运行句柄和输出类型派生忙闲、停止和推荐状态。投递与主线调研各有独立的运行句柄。开始时固定选择，停止只作用于对应运行 | API 会话保存对话历史，本机命令只交还会话 ID。两种模式都由业务模块解释最终答复 |

## 改一条规则时从哪里开始

| 业务 | 权威实现与输入 | 结果与调用方 | 主要回归入口 |
|---|---|---|---|
| 工作区、库清单、范围 | `Workspace` 读取 workspace.json、facet.yaml，`Library` 解释层、模式、课题归属和领域标签，换算文档路径与文件位置，`Rule` 判定相对路径 | Index 固定范围，App 可重新发现库 | IndexTests |
| Markdown | `Markdown` 生成 Note、标题、块和有原文范围的链接 | 索引、导航、按节读取和移动预演 | IndexTests、LinkTests |
| 数据与检索 | `IndexCache` 封装 GRDB、分词与排序，`Index.refresh` 发布快照，Queries 和 Catalog 负责查询、列表与今日计划 | CLI/MCP 与 App 共用，结果字段见 [MCP](MCP.md) | IndexTests |
| 跳转与改名 | `LinkGraph.resolve` 解释同库、跨库、记录链接和附件，`Index.move` 用同样规则验证投影 | 编辑器、反链、诊断、Agent 引用与 mv | LinkTests |
| 投递 | `Record` 保留原文，`DeliveryQueue` 发现与排序，`Workspace.inbox` 为 `Deliveries` 生成展示数据，`ProcessingRun.process` 执行并回写 | Clewline 管理投递，App 和 process 共用处理锁 | ProcessingTests |
| Clewline 跳转与催处理 | Info.plist 注册 `facet`，AppDelegate 暂存启动链接，`Deliveries.handleLink` 解析 | `open` 显示主窗口并沿用 `Workspace.file` 校验，`process` 在后台处理投递 | WorkspaceTests.clewlineLinks |
| 决策 | `Workspace.review` 追加事件，`reviews` 重放，`Index.recall` 只搜范围内原记录 | DecisionView、inbox、recall | ProcessingTests |
| 稍后读与阅读计划 | `Reading.swift` 原位勾选速记链接，`ReadingPlan` 按主笔记重放安排、读完和回访 | 控制台、today、选文 | ProcessingTests、ReadingPlanTests |
| 知识点与预算 | Catalog 识别卡片，Learning 重放学习历史，按知识点给出自动估时，LearningOverview 按自然日汇总完成项与到期分布，StudyCandidates 安排预算，Scheduling 计算下次复习日期并判断是否已掌握，知识点和划线共用，StudyLinks 管关联任务，StudyMaterials 确认读完与参考资料，StudySources 校验来源并定位原文，StudyAdvice 用同一份学习状态出题和核对回包，WorkspaceFiles 管专注区 | 控制台、学习建议和评分，规则见 [AGENTS.md](../AGENTS.md) §8 | LearningTests、SchedulingTests |
| 学习主线 | Tracks.swift 保存目标与调研结果，Learning 重放归属与进度 | TodayModel 排队调研，TrackSection 展示主线，StudyGroups 按主线归组 | TrackTests、WorkspaceTests |
| Agent 推荐 | Recommendation.swift 从最新学习状态生成预览、检索主线方向、组装提示词、校验选文并写入候选。`Learning.recommend` 在后台取得结果，`Learning.save` 写入前重新核对 | TodayView 只观察前台和偏好。`TodayModel.recommendationTrigger` 用同一规则决定是否排队和执行。当天失败或取消后只接受手动重试，成功调研后的额外推荐独立于每日开关。CandidateSection 展示 | ReadingPlanTests、TrackTests、WorkspaceTests |
| 划线与复习 | FacetCore/Highlights 保存摘录、匹配原文、重放排期并排列复习队列。FacetApp/Highlights 跟随 FloKit 的编辑事务，PDFHighlights 按页转换 PDFSelection | HighlightButton、HighlightSidebar、ReviewSession、LearningOverview | HighlightTests、WorkspaceTests |
| 预设、进程与建议 | `AgentPreset` 读角色与工具权限，`RecordAgent`、`ResponsesAPI` 分别处理 CLI 和 API，`AgentTools` 执行函数工具，`ModelCatalog` 从 CLI 或服务商读取模型，按 models.dev 补充名称和思考强度 | 投递与主动对话各持一个 `ProcessingRun`，消费方校验结构化答复 | AgentTests、ProcessingTests、ReadingPlanTests 的 fake-agent，ResponsesTests 的 URLProtocol、AgentToolsTests、ModelCatalogTests |
| 命令与工具 | FacetCLI 的 Facet.swift 定义命令、输出和工作区选项，MCPCommand 注册工具，Session 固定范围并串行刷新 | CLI 输出 JSON，process 逐行输出，MCP 文本携带 JSON | ToolTests、包内 facet |
| 窗口与编辑器 | FacetApp 管窗口与命令，WorkspaceView 组合侧栏与编辑器，BrowserModel 管标签、分屏、导航、文档标题和刷新，WorkspaceDocument 持有每份草稿、大纲缓存和阅读状态，ReadingOverlay 绘制进度与大纲，PaperView 管论文占位、PDFKit 分页与异步查找 | SidebarTree 按库枚举，Workspace 在同一文件内负责新建、复制和移到废纸篓。WorkspaceFiles 处理保存、另存和粘贴，LinkPicker 调用 LinkDestination.quickOpen 排序，双链补全保留 matchScore，WorkspaceWatcher 接收文件通知，写入交给 Workspace | WorkspaceTests、RenderPlannerTests、IndexTests、打包与本机交互 |
| Agent 侧栏 | AgentView 展示示例、预设和回复，AgentComposer 处理组字、选区和发送，StudyPreview 复用 FloKit 渲染 Markdown | TodayModel 保存草稿与对话，`Index.citations` 按发起时的文档解析回复链接 | WorkspaceTests、输入法与滚动实测 |
| 控制台与偏好 | Deliveries 持有收件箱。TodayModel 管学习状态、复习会话、对话请求和待确认建议。TodayView 切换控制台和 ReviewSessionView，ReadingSection 组合 LearningOverview、StudyRow 与 CandidateSection，MaterialSheet 确认学习内容和参考资料 | PaneFocus 处理活动窗格的复习按键，AgentResult 和 DecisionView 展示建议与决策，Copy 提供文案和剪贴板写入，NoteTheme 管笔记配色，ControlStyles 统一界面颜色和按钮、选项、输入框的样式，App 的 Reading.swift 管排版与侧栏偏好 | WorkspaceTests、系统外观与键盘操作 |
| 系统日程 | Agenda 按权限一次读取当天起七天的数据，接受用户发起的授权和完成提醒操作。AgendaView 展示结果，AgendaRange 按所选范围分天 | 只在本机显示，不发给 Agent，除标为完成外不写系统数据，授权说明在 Info.plist | AgendaTests 的范围与跨天规则、需授权的本机验收 |

标题栏左侧依次放置导航、常驻控制台和文档标签。右侧依次是文档模式、Agent、右侧控制台和更多操作。控制台固定为首个标签，不参与关闭和重排。文档模式以图标表示当前标签的模式，点按展开「阅读」「实时」「源码」菜单。分屏可从「更多」打开，也可拖动标签到正文左右两侧。

Agent 和控制台共用右侧栏，切换笔记时保留侧栏。两侧空间不足时，打开右栏会临时收起左栏，关闭右栏后恢复原来的偏好。待办完成按钮悬浮在活动窗格的右下角，查找时隐藏，划线按钮或操作条与它重叠时让位。未安排笔记的已读操作放在编辑器的滚动留白内。悬停笔记标签可查看完整路径。窄窗口、分屏、论文、PDF 和保存冲突时，文档在 `workspaceHeader()` 内显示路径和相关操作。`WorkspaceLayout` 负责侧栏、拖动手柄和正文布局。侧栏切换、库选择和专注区共用一行。

`WorkspaceTab` 保持标签身份和当前文档，`WorkspaceDocument` 按文件持有编辑器、草稿或 PDF 页码。论文标签按 `Index.papers` 归组。同一篇笔记和同一附件被多个库识别时只列一次。切换内容只更换当前文档，关闭标签、刷新、移动和退出时检查标签内的全部文档。多篇论文共用 PDF 时，切换来源优先复用已打开的文档。

`ReadingPositions` 维护最近 12 条记录、笔记位置和 PDF 页码，沿用旧偏好键。笔记按最近打开的有效路径取整组行号与百分比，旧记录只有行号时仍可续读。PDF 按清单顺序匹配文件和关联论文，独立打开与每篇论文分别记页。改名时窗口历史和阅读位置共用路径换算，能留在原库时保持打开的库，移出嵌套库后按同样的读取规则合并进度。

`WorkspaceAnchor` 负责标题栏和正文间的坐标换算，分屏点击监听据此排除右栏和论文浮层。窄窗搜索临时隐藏覆盖正文的右栏，退出搜索时恢复原状态。`LinkPicker` 按关键词、范围和来源笔记保留回车操作，索引刷新后只接受最新版本的结果。

## 配置与失败处理

| 入口 | 约束与失败表现 |
|---|---|
| 工作区 | App 从 `FACET_WORKSPACE` 取根目录，CLI 从 `--workspace` 取值，默认路径由 Workspace 提供。workspace.json 管库、组合范围和队列映射，facet.yaml 管库内规则。清单错误中止当前加载，已发布的索引保留到下次成功刷新。 |
| 范围与传输 | MCP 启动时要求 `--all` 和 `--scope` 二选一，全部范围包括接入的外部只读库，每次调用只接受工具已声明的字段。范围错误使用 FacetError，其他本地文件错误返回通用提示。CLI 把执行结果和诊断分到 stdout 与 stderr。 |
| 进程与身份 | 本机 Agent 从 PATH 等位置查找，认证交给各 CLI。App 在 Application Support/Facet/api-keys.json 按服务商保存 API Key，文件以 0600 创建并原子替换。预设服务商地址固定，必须提供 Key。自定义地址要求 HTTPS，仅 localhost、127.0.0.1、::1 和 *.local 允许 HTTP。模型列表与 Responses 共用地址与认证，有 Key 时发送 Bearer 请求。取消或超时时停止请求或进程组。失败不自动重试，已产出的记录优先恢复回写。 |
| 日志与提示 | 追加日志用于重建学习与决策状态，processing.json 记录投递进度。App 把文件错误、投递提示和对话消息分别交给相应视图。预设和 Clewline 队列名解析失败后可修正原文件再加载。 |
| 桌面与构建 | ServiceManagement 管登录项，EventKit 管系统授权。打包脚本读取 `FACET_SIGN_IDENTITY`，`--install` 在临时目录签名验证，退出运行中的实例，替换 /Applications/Facet.app 并核验 facet:// 处理路径，失败回滚，依赖及编译语言版本见 Package.swift，SDK、测试宏和导入限制由 Scripts/swiftpm.sh 管理。 |

并行改动时，先按业务表选择规则所在的文件和测试。窗口和面板的展示通常只需修改 App。业务规则先在 Core 固定行为，再接通实际调用方。改变序列化字段或范围时同时核对旧文件、CLI 与 MCP 的消费路径。FloCore 与 FloKit 只承担编辑器功能。更新 Vendor 时按[保留范围](OPEN_SOURCE_REFERENCES.md#2-依赖与选型)核对调用方，工作区、保存、监听和会话沿用 Facet 的实现。

## 状态所有权

| 权威状态 | 写入者 | 派生状态及失效条件 |
|---|---|---|
| 领域库原文件 | 用户编辑后的手动或自动保存、显式 mv、知识投递 | WorkspaceDocument 持有未保存缓冲和磁盘原文。保存要复核权限和原文。WorkspaceWatcher 随库清单更新 FSEvents 监听，触发重新索引，外部更改不能覆盖编辑。 |
| records 原文件 | Clewline 创建与投递。用户在 Facet 改正文，Facet 写处理字段，仅整理为笔记时改投 | `.facet/processing.json` 按路径、槽和时间识别同次投递。已有产出只补回写。锁内重试先删除同次旧进度再恢复待处理。整理为笔记先改投再勾清单。两者只处理目标记录。 |
| `.facet/log` 各设备追加日志 | 决策、阅读、评分、划线、暂存、建议、移动共用 `Workspace.appendLog` | WorkspaceLog 按需重放，Learning 持有本次阅读计划。设备快照可重建，手写计划独立保留。 |
| `.facet/tracks.json` | TodayModel 按 ID 读改写，Workspace 原子保存 | Learning 每次刷新读取主线，调研队列与额外推荐标记只保留在内存。 |
| `.facet/focus.json` | BrowserModel 切换置顶，MovePlan 核对旧集合后更新路径，均用 Workspace.saveFocus | BrowserModel 刷新后读取置顶集合 |
| `.facet/reading.md` | Workspace.addReading 追加，finishReading 勾选，持有同一文件锁 | 收件箱只读未勾选的原记录链接。整理为笔记先改投再勾选 |
| `.facet/memory/` | 记忆投递时 Agent 只读提炼，RecordDelivery 中的 Workspace.memory 新建草稿 | 文件名冲突时另取序号，原记录保留产出链接 |
| 预设与建议 | 用户编辑 `Workspace.presetDirectory`，应用补缺失文件。旧版 `reminders` 按 YAML 输出字段跳过，仅清理 `todo.md` 的原版模板和已有兼容用例中的空正文标记。改名、改写和包含示例的预设保留 | TodayModel 持有交互请求、待确认建议与会话。选文校验后直接保存候选，加入今日待办、保存自测题各有独立的用户操作。 |
| 本机偏好和系统数据 | UserDefaults 记录外观、排版、划线样式与颜色、最近阅读、所选来源、自定义接口地址 `apiBaseURL`、各后端的模型与思考强度、模型列表与更新时间、会话 ID 和分钟预算。系统管理授权和日历 | `AgentCatalogs` 按来源存放模型、请求和错误。表单出现和切换来源时按小时刷新。保存 API 后立即验证，任务启动时读取当前连接，旧请求不能覆盖后来的结果。地址变更、移除或认证失败时清空列表。仅换 Key 时立即过期内存和磁盘缓存，断网保留上次成功的列表。API 自由对话存于 Application Support/Facet/sessions，保存时清理超过 30 天未更新的会话。主题跟随 AppKit 外观。无日历权限时仍能浏览知识库。 |
| 可丢弃缓存 | GRDB WAL 按真实库根和相对路径索引 | 修改时间、大小和数据库行号决定复用。MCP Session 串行刷新固定范围，App 重新发现库。数据库不回写笔记。 |

## 决策记录

1. **保留三层和本地编辑器。** SwiftPM 已隔离可执行程序和核心。继续用具体值类型与窄接口，按规则所有权组织源码，不增设通用仓储、服务容器或全局状态。Vendor 保持独立的 Swift 5 编译模式。上游基点见 [依赖记录](OPEN_SOURCE_REFERENCES.md)，本地补丁以 `git log -- App/Vendor` 为准。
2. **按语义区分路径。** 对外检索和编辑器用库 ID 路径，它与文件位置的换算只在 `Library`，按路径或文件找库只在 `[Library]` 的扩展。记录链接、移动计划和阅读日志用工作区实际目录。本机索引、Key、会话和设置页的应用数据入口共用 `URL.facetSupportDirectory`，Clewline 的队列配置留在其自身目录。`.facet` 相对路径由 `Workspace` 定义，日志文件和移动预演共用 `logMonth`，只有写入才分配设备 ID。`WorkspaceLog` 和文件监听共用月份、设备文件名判定，读取旧设备名和 UUID，排除隐藏临时文件。手写计划和设备生成的快照分目录存放，只监听前者。卡片用库 ID、稳定标识或相对路径以及可选块 ID。换库 ID、换目录、换文件名是三个不同操作。
3. **保留有契约的差异。** 编辑器增量语法树与知识索引的全文解析有不同的性能和原文需求。宽容索引可以跳过错误 YAML，严格记录回写必须保留字节和换行。手写计划、设备快照、稍后读清单各有写入者，不作格式迁移。
4. **用编译器约束模块方向。** SwiftPM 管理目标图和版本，测试时 `swiftc -emit-imported-modules` 校验生产源码和三个测试目标的直接导入，覆盖重导出、`@testable` 和指定类型的导入。Core 按文件检查，GRDB 和 NaturalLanguage 只由 IndexCache 导入，FSRS 只由 Scheduling 导入。Yams 限于工作区清单、Markdown、记录和预设的解析，os 限于进程与写入状态的锁。App 的 ReadingPositions 仅依赖 Foundation。只有 Agenda 直接导入 EventKit 和 Combine，WorkspaceWatcher 导入 CoreServices，FacetApp 入口导入 ServiceManagement。仅开 SwiftPM 显式依赖检查会漏掉部分传递依赖。本地和 CI 共用 [验证入口](../Scripts/swiftpm.sh)，[macOS 镜像](https://github.com/actions/runner-images/blob/main/images/macos/macos-26-Readme.md)使用 26.5 SDK。
5. **权限按操作叠加。** `Workspace.file` 检查物理路径每一层，允许尚未创建的末级。`Library.allowsEditing` 约束可编辑目录，`Library.allowsCreatingNote` 据此判断目录里能否新建笔记。`Workspace.knowledgeLink` 额外要求可链接且已落盘的 Markdown。`Library.declaredRawDirectories` 给出本库默认和清单声明的原始资料目录，投递按这些实际目录比对。发现嵌套库时合并父子库的 `protectedRawPaths`，写入、主线推荐和快速打开按相同的大小写规则判定。`LinkDestination.Kind` 为快速打开提供排序类别与图标依据。阅读 raw、更新目录索引和显式移动仍按各自契约处理。
6. **范围在加载工作区时选定。** `Library` 一次解析各层目录、论文单元、卡片来源、模式覆盖和显示配置。原始清单只在 `Workspace.swift` 中读取。论文单元里的 `{slug}` 可跨层，范围模式里的 `*` 只匹配一层。`Workspace.select` 合并同库规则，`Index` 只遍历选中库，先识别磁盘上仍存在的文件再过滤范围。`LinkGraph` 也保留范围外的库名以区分越界和断链。移动必须使用完整范围，投影和改写后各建一次查找表。
7. **只发布完整快照。** `IndexCache.scan` 只接收已选中的库和匹配规则，事务结束后才构造链接图并替换整个 Index。App 重开和 MCP 刷新共用入口。SQLite 路径、设备号与 inode 一致才复用连接池及上一版快照。库根、文件路径和行号相同才复用笔记元数据，避免索引重建后行号重用串入旧标题。链接图保留清单顺序。重叠库的阅读和划线日志用 `LinkGraph.sourcePaths` 取当前范围内第一份实际索引的笔记或 PDF，卡片和 `today` 共用阅读路径。`Index.libraryPaths` 按清单换算同文件路径。资料删除后仍可按范围配对旧日志中的固定和解除。窗口保留打开时的库 ID，复用标签和划线按实际文件识别。学习时先用 `ReadingPlan.primaryPath` 统一同文件的多个库路径，只有整篇阅读再用 `canonical` 把论文附页映射到主笔记。记录里的真实路径可同时属于父库和子库，依次查找当前范围内可解析的目标，所有匹配库均不允许时才返回范围外。记录字段按库根目录名索引。`Library.isRecords(in:)` 以工作区内的真实路径判定记录库，处理用工作区清单，`recall` 只从当前范围选取。
8. **列表协议只在输出时构造。** `Document.cards` 解释库规则，`Document.cardID` 同时接受当前或投影路径。`Entry` 保持 CLI/MCP 字段和省略规则，不承载学习状态。
9. **预演与执行共享计划。** 路径投影、链接目标与 UTF-16 原文区间分开处理。目标路径向上核对已存在目录的磁盘拼写。在不区分大小写的卷上，同批新目录的拼写也要一致。`MovePlan` 按目标目录保存移动后的 `Library`。整库改名携带原清单，新增一级目录用默认清单。链接和卡片冲突预演共用这份目标映射。用最终库 ID 检查范围重名。整库改名会移除旧 ID 时，按 `Workspace.select` 复核已有命名范围，拒绝让可用范围失效。文件位置变化就按目标规则重算卡片，先排除同文件重复，再合并原卡历史检查跨文件冲突。`MovePlan` 只有验证通过才可构造，`apply` 成功后才标记 applied。保留逐文件原子替换与原有 CLI 统计。
10. **日志按用途读取。** `LogEvent.Kind` 声明磁盘上的 type，`WorkspaceLog` 把阅读、知识点和移动放在同一条时间线上，同一毫秒内按月份、设备文件名和行序重放。移动只改写先前事件的路径，磁盘路径和知识点 ID 分别映射。`today` 扫描一次日志，只有当天存在知识点待办才解码学习进度，再从当前范围内的唯一卡片生成链接并附上手写计划。读完和知识点事件同批追加。控制台刷新在内存预览候选和同目录配对。手动或每日推荐成功时追加候选事件，用户加入待办时再写任务事件。
11. **历史与预算分开计算。** `ReadingPlan` 按日期和论文主笔记重放预留、实际阅读与读完记录，合并日志时保留已发生的阅读。`Learning` 计算已用分钟和复习到期日。本地初选和批量复习按剩余时间分配，手动加入按正常估时。两者共用 `StudyBudget` 按条目检查论文和大文档名额。同一文件的题块共用大文档名额，论文里的题块不占论文名额。FSRS 的移植差异只在 `Scheduling.swift` 校正。
12. **先选择，再用最新快照确认。** `TodayModel.updateStudy` 在用户操作前读取最新学习状态，读取失败就返回错误。尝试写入后重新加载，即使阅读快照生成失败也能显示已追加的日志。`WorkspaceDocument` 保存手动选中的任务、来源任务和阅读行。`Learning.scheduledTask` 依次按这三项匹配，都没有时取本页第一项。整篇确认独立匹配整页任务。`StudyTask.needsGrade` 标明知识点已学过、完成时要自评。`Learning.complete` 核对任务并选择材料确认或评分。学习和复习确认前重读清单，核对库 ID、根目录和父子库顺序。卡片规则或 wiki 目录变化时，等新索引处理全库 ID 冲突。按当前规则和原文核对卡片 ID、题目与答案章节。清单无法读取时保留复习队列，`ReviewSourceError` 让专注复习跳过失效项，存储错误仍留在当前操作处理。确认材料或退回候选时核对原任务及其加入时间。`MaterialRequest` 保留打开时的实际文件和题目。同一库 ID 改绑到其他目录后，原窗口的确认失效。首次学习和变更参考资料都按所选条目核对原题、当前索引和磁盘，同一份文件一次只读一遍。新增关联必须指向有效资料，解除关联只核对仍存在的旧关联。整页阅读与对应复习一起完成时只扣阅读分钟，题块按独立 ID 计时。`Learning.changeReading` 按最新安排处理改期，独立阅读才能记进度。待办里的未读操作受当日限制，候选区可推迟昨天的遗留项。手动安排共用 `manualMinutes` 和 `limit`，快照和事件由 `ReadingPlan` 写入。
13. **锁住进度文件所在目录。** 原子替换会改变文件描述符对应的对象。投递执行、重新处理、整理为笔记、人工核对与已有 .facet 的实际移动共用同一目录锁。空工作区的移动不会为取锁新建 .facet。稍后读使用文件原位追加和勾选，保留自身的文件锁。
14. **区分执行结果和回写状态。** `DeliveryOutcome` 只表示产出链接或处理错误。回写本身失败时 `ProcessingResult.Status.check` 可同时带原链接和新错误。保留 processing.json 的可空字段和独立的 finished 标记。
15. **传输层只交付最终回复。** 本机 Agent 读取 CLI 结果和会话。API 在每轮 SSE 完整结束后解析，原样保留返回项，按顺序补齐工具结果。续接 API 自由对话时沿用原指令，追加消息并更新思考强度。发出的函数声明和本地执行都限于原会话与当前授权的交集。收窄时仅在本轮补充实际可用工具，不改写原会话的指令和授权上限。`AgentResponse.decode` 处理说明文字。Recommendation、RecordDelivery 和 StudyAdvice 分别解释各自的结构。
16. **由操作决定写权限。** `ProcessingRun.ask` 没有写入参数。只有 records 预设与 knowledge 投递配对才能请求写操作。`ProcessingRun.invoke` 在分流前生成 `AgentPreset.Invocation`，用同一组工具生成提示、Claude 参数和 API 声明。Skill 只由 Claude 调用，API 的搜索由服务商执行。`AgentTools` 按枚举检查函数权限和路径，raw 只允许新建和更新 README.md。工具声明和参数解析共用文本、行号两类字段，可选参数缺失或为 `null` 时沿用默认值。传错类型返回工具错误，避免丢掉范围筛选。其他 CLI 传各自的只读或写入模式，未假设它们提供相同的文件系统隔离。
17. **每个 ProcessingRun 同时只允许一次调用。** 同一把锁管理调用时限、进程组和当前网络请求。每次调用共用 20 分钟，API 最多 50 轮，defuddle 和模型目录命令各限 60 秒。进程异常退出也要等待输入写入结束并回收子进程。
18. **在传输边界验证协议。** CLI 测试以只读 fixture 和库外缓存启动与实际命令相同的服务器。SDK 内存传输只替换 stdio。Core 测试不依赖 MCP、ArgumentParser 或可执行目标。
19. **查询规则属于 Core。** `QueryLimits` 管理条数与页长，`Index.list` 用枚举穷举列表类别，接口仍接收字符串。可执行程序只翻译为选项和 MCP schema。`FACET_WORKSPACE` 仍只影响 App，CLI 使用显式参数。
20. **声明工具时绑定具体查询。** `MCPCommand.makeServer` 在固定范围内注册，字段表同时决定可接受的参数名，Decodable 输入类型约束必填项和类型。各工具直接返回查询结果，注册入口统一用 CLI 的 `json` 编码为 MCP 文本。转换错误与索引读取错误分开处理，避免对外返回本地文件错误细节。
21. **界面偏好留在 App。** 主题、侧栏、编辑器和学习的跨视图偏好分别由 ThemeChoice、SidebarPreferences、EditorPreferences 和 StudyPreferences 读取。每项 AppStorage 只声明一次，设置页与界面共用绑定。侧栏宽度统一按可用空间裁定，临时收窄不改偏好。排版在 BrowserModel 保留一份 ReadingStyle，写回原有键。启动等非视图入口通过 DefaultsKey 读取同一配置。
22. **投递和对话独立运行。** `TodayModel.run` 管对话和学习请求，`Deliveries.run` 串行处理投递。两者分别取消。处理中收到的 `facet://process` 合并为一轮，停止时清除。定时刷新按映射后的方式判断到期项，稍后读不检查 Agent，也不受自动开关影响。自由会话按请求开始时的工作区、预设、后端、接口地址和模型保存，投递始终取 records 预设对应的选择。
23. **在模型中完成状态转换。** 控制台快速操作和候选选文独立执行，只有侧栏的自由对话会续接会话。`TodayModel` 保存待确认建议和它所在的会话，重置会话时只清除该对话的建议。`Learning.studyPrompt` 取当前题目与固定资料。`Learning.proposal` 核对回包，生成 `StudyProposal`，保留出题日期、题目和引用资料的文件位置。展示的标题取自出题时的记录。打开引用资料和采用建议都检查原文件、当前清单和索引路径。`URL.isReadableRegularFile` 为阅读计划和建议核对磁盘现状，避开旧 URL 的资源属性缓存。采用建议还核对当日安排与原题，整批通过才写入自测题与重点，失败保留建议。
24. **系统日程以单次请求为界。** `Agenda.Week` 固定一次查询的日期、权限和日程。刷新或关闭时取消旧请求，已排队的提醒回调按这次查询的身份判断是否还有效。授权弹窗返回后只刷新尚在显示的控制台，使用当前日期。读取恢复后撤下读取错误，保留需要用户处理的操作错误。始终读取七天，切换范围只重新分组，不再查询系统。逾期项跟今天一起显示，不混进明天。跨天日程在覆盖到的每一天都列出。
25. **按当下索引核对候选。** 两处控制台共用 `TodayModel` 的每日推荐判断。`Learning` 从合并日志判断当天是否已有推荐，本机按工作区在 UserDefaults 记录尝试日。程序提供初选、可选文章和直接链接。选文先按发起时的范围校验，返回后再按最新计划、索引和进度复核。第二次只核对首次通过的条目，并保留 Agent 指定的方向，超量项不会补进来。`ReadingPlan` 只重放和写入安排，不依赖 `Learning`。关联只接受已选条目或待办的一跳链接，追加配对事件后双方独立排期。主列表先列未完成的待办，再按推荐批次和批内顺序显示。到期复习超过 5 项时，没被推荐的复习收进「其他候选」，未完成的待办仍留在主列表。无有效结果时保留原候选。设备快照写物理路径和理由，对外查询只返回当前范围允许的库 ID 链接。
26. **检索随共享缓存更新。** 已打开的 Index 可搜到同一库、同一路径的最新片段。返回的标题必须和命中行属于同一版文档。库集合与权限仍取打开时的范围，目录和链接表随 refresh 更新。
27. **保留一个评分枚举。** `Scheduling.swift` 是生产代码唯一导入 FSRS 的位置，以 `Learning.Grade` 命名已有的 Rating，保持日志的 1 到 4。App 只决定中文标签，不根据按钮位置推断分数。
28. **打开时通过只代表当时可编辑。** 保存从磁盘重读清单，用 `Workspace.saveNote` 核对库 ID 与根、权限、内容，再更新文件。`Library.allowsTextEditing` 额外允许年月目录下的记录正文，保存时按字节核对头部，改动头部抛出 `RecordHeaderError`，不当作磁盘冲突，附件仍只读。`WorkspaceDocument` 合并编辑资格和当前模式，决定编辑器能否输入。桌面端处理输入法和单元格编辑，已打开文件的删除和复制要在 Core 核对磁盘基准。`duplicateNote` 按目标卡片规则移除顶层 ID，`saveDraftCopy` 原样保留草稿。移动、知识产出和学习推荐沿用原范围。App 仅在成功后替换缓冲基准。图片粘贴由 `Workspace.savePastedImage` 检查原笔记和目标附件路径，记录库无附件写权。FloKit 只有收到相对路径后才插入链接。这里没有对其他编辑器加锁。
29. **监听范围随工作区刷新。** `Workspace.WatchScope` 只判断监听目录和可见路径。记录变化直接刷新收件箱。没有决策时跳过复查日志。最近融入和打开产出复用 BrowserModel 的索引。WorkspaceWatcher 区分笔记变更与需要重载附件的变更。注册时保存系统路径和物理路径，删除通知也能匹配。BrowserModel 合并刷新，窗口停止时释放监听。
30. **先解析根目录，再固定访问目标。** 打开工作区时解析显式配置的路径。旧实例再次枚举或访问时，若已解析的根被符号链接替换则拒绝访问。新文件路径继续逐级检查，文件名的大小写和相对路径规则保持原有语义。
31. **会话由生效的选择决定。** TodayModel 统一比较变更前后的选择。实际对话后端、接口地址或模型改变才重置会话。投递配置改变时刷新可用性。多个窗口或面板不各自处理同一次偏好更改。
32. **外部显示配置不控制写入。** Clewline 负责创建和维护 slots.json，App 只读队列名。投递方式始终由 `Workspace.method` 按 slots 映射和内置方式决定，时间安排以 records 原记录为准。
33. **撤销只追加事件。** 多设备共享日志不能就地删行。WorkspaceLog 按设备文件名与原始时间精确匹配，截止时间之后的撤销不影响历史查询。撤销后据此重建阅读快照。
34. **每份文档独立自动保存。** 分屏和同一论文的多个草稿可以交替编辑。BrowserModel 根据自动保存偏好安装或解除文档回调，关闭时解除。WorkspaceDocument 按最后一次编辑的时间确定保存期限，新输入只取消本份草稿的计时。延时与即时保存都避开组字、单元格编辑和冲突。混合换行等不能逐字节还原的文件只读，索引读回本次保存时保留编辑器。`WorkspaceDocument.commitInput` 统一阻止正文或表格组字时强制提交。移动预演同时检查未提交单元格的链接，无关移动照常执行。
35. **复习会话自己管进度。** `TodayModel` 持有 `ReviewSession`，查看笔记再返回时保留题目和已显示的学习重点。开局固定队列。会话负责记分、暂停、跳过失效项和按时间撤销，`TodayModel` 发起记录、弹提示和跳转。`StudyExcerpt` 统一预览和答案的路径、行号、文本与截断标记。链接图确定目标文件，`Note.line(for:)` 同时服务索引和当前正文。`StudySources` 只在一次操作中按 URL 复用已读正文。题块、标题和答案行号取自同一份正文，已删除的链接目标可以跳过。预览按来源和正文更新，打开全文时重新定位。出题只取已核对的原题和显式固定的资料。评分前，知识点复核任务和文件，划线复核日志里的摘录、暂停状态与最近评分。
36. **索引就绪后恢复标签。** 只有此时才能判断路径是否有效。`BrowserModel.currentPath` 校验标签文件和当前库的绑定。旧草稿保留在原窗口，不带入新库的阅读、划线、链接或最近记录。按实际保存的标签计算下标，再按这些下标恢复顺序和分屏，跳过缺失文件。启动中途退出不覆盖上次会话。
37. **划线独立于知识点。** Learning.marks 以 UUID 保留摘录和评分。只有打开的文档持有编辑器范围。原文定位使用 LF 归一化后的 UTF-16 偏移和上下文，无法消歧时保留摘录。FloKit 按每条划线的样式和颜色绘制可见且未折叠的文字，命中检测共用文字矩形，查找结果在上层。移动按物理路径重放，单独移动 PDF 也记录映射。
38. **同一套专注复习界面分别展示知识点和划线。** 划线卡片从日志生成，`Highlight.gap` 还原摘录与前后文之间的换行，句中的划线才能随正文排列。每日名额按当天评分过的不同划线扣减，学习概览按天合并完成记录。
39. **PDF 划线按文件和页内 UTF-16 偏移定位。** 来源论文用于归组和打开文档。各视图用 `highlightedSelections` 显示高亮，`ReadingPDFView.show` 处理文档替换和标注刷新。范围、样式或颜色变化时，在主线程构造全部页面的下划线，锁内一次替换。点击与 PDFKit 后台分块绘制只读完整结果，绘制方法不能限定在主线程。查找使用 `currentSelection`，不创建 PDF 注释。
40. **只在推荐时检索方向。** 调研使用独立的只读 ProcessingRun。推荐请求在后台逐词检索，用发起时的方向 key 绑定主线 UUID 和方向名，落库前复核主线是否仍在进行。进度复用移动和撤销后的日志顺序。
41. **API 与本机 Agent 在 `ProcessingRun.invoke` 分流。** `RecordAgent.isLocal` 穷举来源，CLI、预设、可执行文件发现和模型列表按此分类，菜单按枚举顺序显示。`AgentCommand.claudeStreamOptions` 共用隔离和流式输出参数。`AgentConfiguration.choice` 将预设和偏好解析为含最终地址的 `AgentSelection`，API 模式忽略预设的 Agent。设置和控制台共用 `AgentForm`，来源菜单只列跟随预设、已安装的本机 Agent 和已添加的 API。设置里的 `ProviderAccess` 一次保存地址和 Key，保存后再验证，验证结果不影响是否已添加。移除当前 API 时将 `AgentPreferences.source` 设为 nil，恢复跟随预设。保存和移除都在 Key 文件写入成功后一次更新偏好。读取失败禁止覆盖，写入失败保留当前来源。对话按实际来源、模型和地址变化重置。OpenRouter 用 `models/user` 验证 Key，其余用 `models`。预设取可用模型和 models.dev 中支持工具与文本输出的未弃用模型的交集，自定义服务沿用接口的全部模型及顺序。命令行和预设头部只接受本机 Agent。上层共用提示词、答复解码和结果校验，思考强度不参与会话标识。
