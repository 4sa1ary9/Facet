import FacetCore
import enum FloCore.RenderPlanner
import SwiftUI

private enum SettingsSection: String, CaseIterable {
    case general = "通用", appearance = "外观", notes = "笔记与知识库"
    case learning = "学习与 Agent", services = "投递与集成"
}

private enum SettingsPage: String, CaseIterable {
    case startup = "启动与控制台", shortcuts = "快捷键", about = "关于 Facet"
    case theme = "主题", fonts = "字体与字号", interface = "侧栏与工具栏", reading = "阅读排版"
    case editor = "编辑与链接", workspace = "工作区与索引", library = "知识库目录"
    case study = "每日学习", agent = "Agent 与模型", presets = "任务预设"
    case delivery = "Clewline 投递", permissions = "系统权限", mcp = "MCP 服务"

    var info: (section: SettingsSection, symbol: String, subtitle: String, keywords: String) {
        switch self {
        case .startup: (.general, "power", "登录时打开、启动页面、日程和最近打开的笔记", "开机自启 上次打开的标签页 控制台 显示日程和提醒事项 日历 每天 Agent 推荐")
        case .shortcuts: (.general, "keyboard", "按命令或按键查找默认快捷键", "键盘 快速打开 搜索 查找 大纲 反向链接 标签页 保存 前进 后退 放大 缩小 分屏 控制台 侧栏 Agent 处理投递 开始复习 撤销学习操作")
        case .about: (.general, "info.circle", "版本、应用位置和本机数据", "工作区 应用数据")
        case .theme: (.appearance, "circle.lefthalf.filled", "界面模式、浅色主题和深色主题", "跟随系统 配色")
        case .fonts: (.appearance, "textformat.size", "界面、正文和代码的字体与大小", "界面字体 正文字体 代码字体 等宽字体 界面字号 正文字号 font")
        case .interface: (.appearance, "sidebar.left", "笔记名称、PDF 配图和工作台布局", "显示侧栏 侧栏宽度 边栏 文件名 笔记标题 自定义工具栏 界面")
        case .reading: (.appearance, "text.alignleft", "行距、段间距和正文宽度", "行高 列宽 窄 随窗口 阅读进度")
        case .editor: (.notes, "square.and.pencil", "默认文档模式、输入辅助和新建笔记位置", "源码 实时预览 阅读 编辑器 属性 frontmatter 拼写检查 文本替换 文件夹 双向链接 自动保存 自动补全 wikilink")
        case .workspace: (.notes, "externaldrive", "工作区清单、刷新索引和检查链接", "路径 目录 配置 断链 workspace.json")
        case .library: (.notes, "folder", "查看各库的文件位置和配置文件", "路径 清单 facet.yaml")
        case .study: (.learning, "clock", "时间预算、学习记录和推荐范围", "每天 分钟 知识点 课题 个人积累 复习")
        case .agent: (.learning, "bubble.left.and.bubble.right", "选择本机 Agent 或已添加的 API，设置模型和思考强度", "使用 来源 跟随预设 接入 添加 API 移除 API 本机 Agent Claude Code Codex Antigravity OpenCode API Key 显示 隐藏 复制 服务商 OpenAI DeepSeek 阿里云百炼 OpenRouter 自定义 API 接口地址 思考强度")
        case .presets: (.learning, "list.bullet.rectangle", "查看任务的权限、工具和提示词", "模型 范围 只读 重新加载")
        case .delivery: (.services, "tray.and.arrow.down", "自动处理到期投递、队列和处理状态", "投递与处理 记录库 稍后读 记忆 Agent 模型")
        case .permissions: (.services, "hand.raised", "日历和提醒事项的访问权限", "系统集成 控制台 日程 授权")
        case .mcp: (.services, "terminal", "选择检索范围并复制只读服务配置", "系统集成 CLI 命令行")
        }
    }
}

struct SettingsView: View {
    @Bindable var browser: BrowserModel
    let today: TodayModel
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var scheme
    @State private var selection = SettingsPage.startup
    @State private var scope: SettingsSection?
    @State private var query = ""
    @FocusState private var listFocused: Bool

    init(browser: BrowserModel, today: TodayModel) {
        self.browser = browser
        self.today = today
    }

    private var results: [SettingsPage] {
        let words = query.split(whereSeparator: \.isWhitespace)
        return SettingsPage.allCases.filter { page in
            let info = page.info
            if let scope, info.section != scope { return false }
            let text = [info.section.rawValue, page.rawValue, info.subtitle, info.keywords].joined(separator: " ")
            return words.allSatisfy { text.localizedStandardContains(String($0)) }
        }
    }

    var body: some View {
        let pages = results
        let active = pages.contains(selection) ? selection : pages.first
        HStack(spacing: 0) {
            sidebar(pages, active: active)
                .frame(width: 232)
                .background(Color(white: scheme == .dark ? 0.13 : 0.97))
            Divider()
            if let active {
                ScrollView {
                    VStack(alignment: .leading, spacing: 36) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(active.rawValue).interfaceFont(.title).fontWeight(.semibold)
                                .accessibilityAddTraits(.isHeader)
                            Text(active.info.subtitle).interfaceFont(.callout).foregroundStyle(.secondary)
                        }
                        detail(active)
                    }
                    .frame(maxWidth: 720, alignment: .leading)
                    .padding(.horizontal, 40).padding(.vertical, 34)
                    .frame(maxWidth: .infinity)
                    .labeledContentStyle(PreferenceRow()).toggleStyle(SwitchStyle())
                }
                .id(active)
            } else {
                ContentUnavailableView {
                    Label("未找到相关设置", systemImage: "magnifyingglass")
                } actions: {
                    Button("显示全部设置") { query = ""; scope = nil }
                }
            }
        }
        .background(Color(white: scheme == .dark ? 0.095 : 1))
        .interfaceFont(.body)
        .tint(.ink)
        .onChange(of: today.showAgentSettings, initial: true) {
            if today.showAgentSettings {
                query = ""
                scope = nil
                selection = .agent
                today.showAgentSettings = false
            }
        }
        .frame(minWidth: 840, maxWidth: .infinity, minHeight: 520, maxHeight: .infinity)
    }

    private func sidebar(_ pages: [SettingsPage], active: SettingsPage?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                dismissWindow()
                openWindow(id: "main")
            } label: {
                Label("返回 Facet", systemImage: "arrow.left")
                    .padding(.horizontal, 10).frame(height: 32).contentShape(Rectangle())
            }
            .buttonStyle(.plain).keyboardShortcut("[", modifiers: .command)
            .padding(.top, 8).padding(.bottom, 14)

            HStack(spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索设置", text: $query).textFieldStyle(.plain)
                        .onSubmit { if active != nil { listFocused = true } }
                    if !query.isEmpty {
                        Button("清除搜索", systemImage: "xmark.circle.fill") { query = "" }
                            .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 12).frame(height: 32)
                .overlay { Capsule().strokeBorder(.primary.opacity(0.18)) }
                Menu {
                    Picker("筛选板块", selection: $scope) {
                        Text("全部板块").tag(SettingsSection?.none)
                        ForEach(SettingsSection.allCases, id: \.self) { group in
                            Text(group.rawValue).tag(Optional(group))
                        }
                    }.pickerStyle(.inline).labelsHidden().toggleStyle(.automatic)
                } label: {
                    Image(systemName: scope == nil ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
                        .foregroundStyle(scope == nil ? Color.secondary : .accent)
                        .frame(width: 24, height: 30)
                }
                .buttonStyle(.quiet).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("筛选板块").help(scope?.rawValue ?? "筛选板块")
            }
            .padding(.bottom, 10)

            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 21) {
                        ForEach(SettingsSection.allCases, id: \.self) { group in
                            let items = pages.filter { $0.info.section == group }
                            if !items.isEmpty {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(group.rawValue).foregroundStyle(.secondary)
                                        .padding(.leading, 9).padding(.bottom, 6)
                                        .accessibilityAddTraits(.isHeader)
                                    ForEach(items, id: \.self) { item in
                                        SettingsLink(item: item, selected: item == active) {
                                            selection = item
                                            listFocused = true
                                        }.id(item)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.bottom, 14).padding(.trailing, 6)
                }
                .focusable().focusEffectDisabled().focused($listFocused)
                .onChange(of: pages) {
                    if let active {
                        selection = active
                        reader.scrollTo(active)
                    }
                }
                .onChange(of: selection) { reader.scrollTo(selection) }
            }
        }
        .padding(.horizontal, 8)
        .onKeyPress(keys: [.upArrow, .downArrow]) { key in
            guard let active, let index = pages.firstIndex(of: active) else { return .ignored }
            let next = index + (key.key == .upArrow ? -1 : 1)
            if pages.indices.contains(next) { selection = pages[next] }
            return .handled
        }
    }

    @ViewBuilder private func detail(_ page: SettingsPage) -> some View {
        switch page {
        case .startup:
            SettingsGroup("启动") { GeneralPreferences() }
            DashboardSettings()
        case .theme: AppearancePreferences(style: $browser.reading)
        case .fonts: FontPreferences(style: $browser.reading)
        case .interface:
            SidebarSettings()
            ToolbarSettings(browser: browser)
        case .editor: EditorSettings(browser: browser)
        case .reading: ReadingPreferences(style: $browser.reading)
        case .workspace: WorkspacePreferences(browser: browser)
        case .library: LibrarySettings(browser: browser)
        case .study: StudySettings(browser: browser, model: today)
        case .agent: AgentSettings(model: today)
        case .presets: PresetSettings(model: today)
        case .delivery: DeliverySettings(browser: browser, model: today)
        case .permissions: PermissionSettings()
        case .mcp: MCPSettings(browser: browser)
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
                FileLocation(label: "应用数据", url: .facetSupportDirectory)
            }
        }
    }
}

private struct SettingsLink: View {
    let item: SettingsPage
    let selected: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: item.info.symbol)
                    .environment(\.locale, Locale(identifier: "en"))
                    .frame(width: 16).accessibilityHidden(true)
                Text(item.rawValue).lineLimit(1)
            }
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
            .contentShape(Rectangle())
            .background(.primary.opacity(selected ? 0.085 : hovered ? 0.045 : 0), in: RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct SettingsGroup<Content: View>: View {
    let title: String?
    let content: Content

    init(_ title: String?, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                Text(title).interfaceFont(.title2).fontWeight(.semibold).accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 16) { content }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
    private var preferences = StudyPreferences()

    var body: some View {
        SettingsGroup("控制台") {
            Toggle(isOn: preferences.$dailyRecommendation) {
                Text("每天首次打开控制台时让 Agent 推荐")
                Text("每天调用一次当前选用的 Agent。").foregroundStyle(.secondary).interfaceFont(.callout)
            }
            Toggle("显示日程和提醒事项", isOn: preferences.$showAgenda)
            LabeledContent("最近打开") {
                OptionPicker("最近打开", selection: preferences.$recentCount, options: [(0, "不显示")] + [3, 5, 8, 12].map { ($0, "最近 \($0) 篇") })
                    .frame(width: 170)
            }
        }
    }
}

private struct ToolbarSettings: View {
    @Bindable var browser: BrowserModel
    var sidebar = SidebarPreferences()

    var body: some View {
        SettingsGroup("工作台") {
            Toggle("显示侧栏", isOn: $browser.showsSidebar)
            LabeledContent("侧栏宽度") {
                Text("\(Int(sidebar.width)) 点").monospacedDigit()
                Button("恢复默认") { sidebar.width = SidebarPreferences.standardWidth }
                    .disabled(sidebar.width == SidebarPreferences.standardWidth)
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
    @AppStorage(DefaultsKey.noteMode) private var mode = RenderPlanner.Mode.live
    @AppStorage(DefaultsKey.expandProperties) private var expand = false
    @AppStorage(DefaultsKey.wikiSuggestions) private var suggestions = true
    var editor = EditorPreferences()

    var body: some View {
        SettingsGroup("打开笔记") {
            LabeledContent("默认文档模式") {
                OptionPicker("默认文档模式", selection: $mode, options: RenderPlanner.Mode.displayOrder.map { ($0, $0.title) })
                    .frame(width: 170)
            }
            Text("在文档中切换模式后，这里会随之更新。仅影响之后打开的笔记，空白笔记始终以实时预览打开。").interfaceFont(.callout).foregroundStyle(.secondary)
            Toggle("打开笔记时展开属性", isOn: $expand)
        }
        SettingsGroup("输入") {
            Toggle("输入 [[ 时自动补全双向链接", isOn: $suggestions)
            Toggle("正文拼写检查", isOn: editor.$checkSpelling)
            Toggle("使用 macOS 文本替换", isOn: editor.$textReplacement)
        }
        SettingsGroup("文件") {
            Toggle("自动保存", isOn: $browser.autosave)
                .help("停止输入 2 秒后保存，切换标签页或离开应用时立即保存。")
            LabeledContent("新建笔记位置") {
                OptionPicker("新建笔记位置", selection: $browser.newNotesAtRoot,
                             options: [(false, "当前文件夹"), (true, "当前库根目录")])
                    .frame(width: 170)
            }
            Text("从「文件」菜单或按 ⌘N 新建时使用此位置。在侧栏右键新建时使用选中的文件夹。")
                .interfaceFont(.callout).foregroundStyle(.secondary)
        }
    }
}

private struct ShortcutSettings: View {
    @State private var filter = ""

    private static let bindings: [(String, String)] = {
        var rows: [(String, String)] = [
            ("新建笔记", "⌘N"), ("保存", "⌘S"), ("关闭标签页（控制台中关闭窗口）", "⌘W"),
            ("关闭窗口", "⇧⌘W"), ("重新打开关闭的标签页", "⌃⇧T"),
            ("下一个标签页", "⌃Tab"), ("上一个标签页", "⌃⇧Tab"),
            ("控制台", "⌘1"), ("第 2 至 8 个标签页", "⌘2–⌘8"), ("最后一个标签页", "⌘9"),
            ("快速打开", "⌘O"), ("全文搜索", "⇧⌘F"), ("在文档中查找", "⌘F"), ("查找下一个", "⌘G"), ("查找上一个", "⇧⌘G"),
            ("大纲", "⇧⌘O"), ("反向链接", "⇧⌘L"), ("后退", "⌘["), ("前进", "⌘]"),
            ("显示或隐藏边栏", "⌃⌘S")
        ]
        rows += StudySection.allCases.enumerated().map { ($1.rawValue, "⌃⇧\($0 + 1)") }
        rows += [
            ("Agent 侧栏", "⌥⌘A"), ("右侧控制台", "⌃⇧D"), ("左右分屏或合并分屏", "⌘\\"),
        ]
        rows += RenderPlanner.Mode.displayOrder.enumerated().map { ($1.title, "⌃⌘\($0 + 1)") }
        rows += [
            ("放大文字或 PDF", "⌘+"), ("缩小文字或 PDF", "⌘-"), ("恢复默认字号或适合宽度", "⌘0"),
            ("划线或移除划线", "⌃⇧H"), ("开始复习", "⌃⇧R"), ("复习时显示学习重点", "空格"), ("复习评分", "1–4"),
            ("复习时打开笔记", "O"), ("撤销上一次复习评分", "⌘Z"), ("退出复习", "Esc"), ("继续下一批复习", "↩"),
            ("撤销学习操作", "⌥⌘Z"), ("处理投递", "⌘R"), ("设置", "⌘,")
        ]
        return rows
    }()

    var body: some View {
        TextField("搜索命令或快捷键", text: $filter).inputField()
        let matches = Self.bindings.filter { filter.isEmpty || $0.0.localizedStandardContains(filter) || $0.1.localizedStandardContains(filter) }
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
