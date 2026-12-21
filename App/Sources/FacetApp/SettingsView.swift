import FacetCore
import SwiftUI

private enum SettingsPage: String, CaseIterable {
    case general = "通用", appearance = "外观", interface = "界面", editor = "编辑与链接", reading = "阅读排版"
    case library = "知识库", study = "学习", agent = "Agent", delivery = "投递与处理"
    case integrations = "系统集成", shortcuts = "快捷键", about = "关于"

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "paintpalette"
        case .interface: "sidebar.left"
        case .editor: "square.and.pencil"
        case .reading: "text.alignleft"
        case .library: "books.vertical"
        case .study: "graduationcap"
        case .agent: "bubble.left.and.bubble.right"
        case .delivery: "tray.and.arrow.down"
        case .integrations: "puzzlepiece.extension"
        case .shortcuts: "keyboard"
        case .about: "info.circle"
        }
    }

    var keywords: String {
        switch self {
        case .general: "启动时打开 登录时打开 开机自启 上次阅读的笔记 控制台 最近打开 显示日程和提醒事项 日历"
        case .appearance: "界面模式 跟随系统 浅色主题 深色主题 字体 字号 界面字体 正文字体 代码字体 等宽字体 font"
        case .interface: "显示侧栏 侧栏宽度 边栏 笔记名称 文件名 笔记标题 PDF 配图 自定义工具栏"
        case .editor: "默认文档模式 源码 实时预览 阅读 编辑器 属性 frontmatter 拼写检查 文本替换 新建笔记位置 文件夹 双向链接 自动补全 wikilink"
        case .reading: "行距 行高 段间距 正文宽度 列宽 窄 随窗口"
        case .library: "工作区 路径 清单 配置 文件 目录 索引 刷新 链接 断链 workspace.json facet.yaml"
        case .study: "每天 分钟 时间预算 学习记录 知识点 课题 个人积累 复习"
        case .agent: "模型 ID 预设 权限 工具 提示词 Claude Code Codex Antigravity OpenCode"
        case .delivery: "Clewline 记录库 自动处理到期投递 队列 稍后读 记忆 Agent 模型"
        case .integrations: "控制台 日程 日历 提醒事项 权限 MCP 检索范围 CLI 命令行"
        case .shortcuts: "键盘 命令 快速打开 搜索 查找 大纲 反向链接 标签页 保存 前进 后退 放大 缩小"
        case .about: "Facet 版本 应用位置"
        }
    }
}

struct SettingsView: View {
    @Bindable var browser: BrowserModel
    let today: TodayModel
    @State private var page = SettingsPage.general
    @State private var query = ""

    private var results: [SettingsPage] {
        let terms = query.split(whereSeparator: \.isWhitespace)
        return SettingsPage.allCases.filter { item in
            let searchable = item.rawValue + " " + item.keywords
            return terms.allSatisfy { searchable.localizedStandardContains(String($0)) }
        }
    }

    var body: some View {
        let pages = results
        let active = pages.contains(page) ? page : pages.first
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索设置", text: $query).textFieldStyle(.plain)
                    if !query.isEmpty {
                        Button("清除搜索", systemImage: "xmark.circle.fill") { query = "" }
                            .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                }
                .padding(8).background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8)).padding(12)
                List(selection: Binding(get: { active }, set: { if let value = $0 { page = value } })) {
                    ForEach(pages, id: \.self) { item in
                        if item == .library || item == .integrations, pages.count == SettingsPage.allCases.count {
                            Divider().selectionDisabled().accessibilityHidden(true)
                        }
                        Label(item.rawValue, systemImage: item.symbol).interfaceFont(.body)
                            .lineLimit(1).padding(.vertical, 3).tag(item)
                    }
                }
                .listStyle(.sidebar)
            }
            .frame(width: 196).background(.regularMaterial)
            Divider()
            if let active {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        Text(active.rawValue).interfaceFont(.title2).fontWeight(.semibold).accessibilityAddTraits(.isHeader)
                        detail(active)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 32).padding(.vertical, 26)
                    .labeledContentStyle(PreferenceRow()).toggleStyle(.switch)
                }.id(active)
            } else {
                ContentUnavailableView("未找到相关设置", systemImage: "magnifyingglass")
            }
        }
        .interfaceFont(.body)
        .frame(width: 816, height: 596)
    }

    @ViewBuilder private func detail(_ page: SettingsPage) -> some View {
        switch page {
        case .general:
            SettingsGroup("启动") { GeneralPreferences() }
            DashboardSettings()
        case .appearance: AppearancePreferences(style: $browser.reading)
        case .interface:
            SidebarSettings()
            ToolbarSettings(browser: browser)
        case .editor: EditorSettings(browser: browser)
        case .reading: ReadingPreferences(style: $browser.reading)
        case .library: LibrarySettings(browser: browser)
        case .study: StudySettings(browser: browser, model: today)
        case .agent: AgentSettings(model: today)
        case .delivery: DeliverySettings(browser: browser, model: today)
        case .integrations: IntegrationSettings(browser: browser)
        case .shortcuts: ShortcutSettings()
        case .about:
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 68, height: 68)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Facet").interfaceFont(.title2).bold()
                    let info = Bundle.main.infoDictionary
                    Text("版本 \(info?["CFBundleShortVersionString"] as? String ?? "开发版")（\(info?["CFBundleVersion"] as? String ?? "本地构建")）")
                        .foregroundStyle(.secondary)
                }
            }
            SettingsGroup("本机文件") {
                FileLocation(label: "应用位置", url: Bundle.main.bundleURL)
                FileLocation(label: "工作区", url: browser.root)
                FileLocation(label: "应用数据", url: URL.applicationSupportDirectory.appendingPathComponent("Facet"))
            }
        }
    }
}

struct SettingsGroup<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title).interfaceFont(.headline).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 16) { content }
                .frame(maxWidth: .infinity, alignment: .leading).padding(16)
                .background(.background, in: RoundedRectangle(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.separator.opacity(0.4)) }
        }
    }
}

struct FileLocation: View {
    let label: String
    let url: URL

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: label)
                Text(verbatim: (url.path as NSString).abbreviatingWithTildeInPath)
                    .interfaceFont(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    .textSelection(.enabled).help(url.path)
            }
            Spacer()
            Button("在访达中显示", systemImage: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }.labelStyle(.iconOnly).help("在访达中显示" + label)
        }
    }
}

private struct DashboardSettings: View {
    @AppStorage(DefaultsKey.recentCount) private var count = 5
    @AppStorage(DefaultsKey.showAgenda) private var showAgenda = true

    var body: some View {
        SettingsGroup("控制台") {
            Toggle("显示日程和提醒事项", isOn: $showAgenda)
            LabeledContent("最近打开") {
                Picker("最近打开", selection: $count) {
                    Text("不显示").tag(0)
                    ForEach([3, 5, 8, 12], id: \.self) { Text("最近 \($0) 篇").tag($0) }
                }.labelsHidden().frame(width: 170)
            }
        }
    }
}

private struct ToolbarSettings: View {
    @Bindable var browser: BrowserModel
    @AppStorage(DefaultsKey.sidebarWidth) private var width = 240.0

    var body: some View {
        SettingsGroup("工作台") {
            Toggle("显示侧栏", isOn: $browser.sidebarVisible)
            LabeledContent("侧栏宽度") {
                Text("\(Int(width)) 点").monospacedDigit()
                Button("恢复默认") { width = 240 }.disabled(width == 240)
            }
            Button("自定义工具栏…") {
                guard let window = NSApp.windows.first(where: { $0.toolbar?.allowsUserCustomization == true }) else { return }
                window.makeKeyAndOrderFront(nil)
                window.toolbar?.runCustomizationPalette(nil)
            }
            .disabled(!NSApp.windows.contains { $0.toolbar?.allowsUserCustomization == true })
        }
    }
}

private struct EditorSettings: View {
    @Bindable var browser: BrowserModel
    @AppStorage(DefaultsKey.noteMode) private var mode = "live"
    @AppStorage(DefaultsKey.expandProperties) private var expand = false
    @AppStorage(DefaultsKey.wikiSuggestions) private var suggestions = true
    @AppStorage(DefaultsKey.checkSpelling) private var spelling = false
    @AppStorage(DefaultsKey.textReplacement) private var replacement = true

    var body: some View {
        SettingsGroup("打开笔记") {
            LabeledContent("默认文档模式") {
                Picker("默认文档模式", selection: $mode) {
                    Text("源码").tag("source")
                    Text("实时预览").tag("live")
                    Text("阅读").tag("preview")
                }.labelsHidden().frame(width: 170)
            }
            Text("仅影响之后打开的笔记。空白笔记始终以实时预览打开。").interfaceFont(.callout).foregroundStyle(.secondary)
            Toggle("打开笔记时展开属性", isOn: $expand)
        }
        SettingsGroup("输入") {
            Toggle("输入 [[ 时自动补全双向链接", isOn: $suggestions)
            Toggle("正文拼写检查", isOn: $spelling)
            Toggle("使用 macOS 文本替换", isOn: $replacement)
        }
        SettingsGroup("文件") {
            LabeledContent("新建笔记位置") {
                Picker("新建笔记位置", selection: $browser.newNotesAtRoot) {
                    Text("当前文件夹").tag(false)
                    Text("当前库根目录").tag(true)
                }.labelsHidden().frame(width: 170)
            }
            Text("适用于工具栏和 ⌘T。在侧栏右键新建时使用选中的文件夹。")
                .interfaceFont(.callout).foregroundStyle(.secondary)
        }
    }
}

private struct ShortcutSettings: View {
    @State private var filter = ""

    private let bindings = [
        ("新建笔记", "⌘T"), ("关闭标签页", "⌥⌘W"), ("保存", "⌘S"),
        ("快速打开", "⌘O"), ("全文搜索", "⇧⌘F"), ("在笔记中查找", "⌘F"),
        ("大纲", "⇧⌘O"), ("反向链接", "⇧⌘L"), ("后退", "⌘["), ("前进", "⌘]"),
        ("显示或隐藏边栏", "⌃⌘S"), ("放大文字", "⌘="), ("缩小文字", "⌘-"),
        ("恢复默认字号", "⌘0"), ("处理投递（控制台）", "⌘R"), ("设置", "⌘,")
    ]

    var body: some View {
        TextField("搜索命令或快捷键", text: $filter).textFieldStyle(.roundedBorder)
        let matches = bindings.filter { filter.isEmpty || $0.0.localizedStandardContains(filter) || $0.1.localizedStandardContains(filter) }
        SettingsGroup("默认快捷键") {
            if matches.isEmpty { Text("未找到匹配的命令").foregroundStyle(.secondary) }
            ForEach(matches, id: \.0) { name, keys in
                LabeledContent(name) {
                    Text(verbatim: keys).font(.system(.body, design: .monospaced))
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 5))
                }
            }
        }
    }
}
