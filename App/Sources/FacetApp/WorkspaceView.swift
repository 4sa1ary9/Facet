import FacetCore
import FloKit
import SwiftUI

struct WorkspaceView: View {
    let model: BrowserModel
    @Bindable var today: TodayModel
    var themes = ThemeChoice()
    @GestureState var drag: CGPoint?
    var panel: BrowserModel.Panel? { model.rightPanel }
    @State var tabAnchor = WorkspaceAnchor()
    @State var panelAnchor = WorkspaceAnchor()
    @State var paperAnchor = WorkspaceAnchor()
    @State var tabFrames = [UUID: CGRect]()
    @State var contentFrame = CGRect.zero
    @State var hoveredTab: UUID?
    @State var paperMenu: UUID?
    @Environment(\.openSettings) private var openSettings

    private var libraryMenu: some View {
        Menu {
            ForEach(model.libraries, id: \.id) { library in
                Button { model.select(library) } label: {
                    if model.library?.id == library.id { Label(library.id, systemImage: "checkmark") }
                    else { Text(library.id) }
                }
            }
        } label: {
            Text(model.library?.id ?? "选择库")
                .fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .menuStyle(.borderlessButton)
        .pointerStyle(.link)
        .help("切换知识库 · " + (model.library?.id ?? ""))
        .contextMenu {
            if let library = model.library {
                NewItems(folder: library.root, library: library, model: model)
            }
        }
    }

    private var sidebarControls: some View {
        let files = model.section == .files && !model.focusOnly
        return HStack(spacing: 8) {
            Menu {
                ForEach(StudySection.allCases, id: \.self) { section in
                    Button(section.rawValue, systemImage: section.symbol) { model.showSection(section) }
                }
            } label: {
                let label = Label(model.section.rawValue, systemImage: model.section.symbol)
                if files { label.labelStyle(.iconOnly) } else { label.labelStyle(.titleAndIcon) }
            }.menuStyle(.borderlessButton).fixedSize().help("切换侧栏 · " + model.section.rawValue)
            if files { libraryMenu } else { Spacer(minLength: 0) }
            Toggle(isOn: Binding(get: { model.focusOnly }, set: { model.focusOnly = $0 })) {
                Label("专注区", systemImage: "scope").labelStyle(.iconOnly)
                    .foregroundStyle(model.focusOnly ? Color.ink : .secondary)
                    .workspaceTab(background: .primary.opacity(model.focusOnly ? 0.085 : 0))
            }
            .toggleStyle(.button).buttonStyle(.plain)
            .help("只看专注区和今日待办")
        }
        .padding(.horizontal, 12)
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            sidebarControls.workspaceHeader()
            if model.section == .highlights && !model.focusOnly {
                HighlightSidebar(browser: model, today: today)
            } else if model.focusOnly || model.section != .files {
                StudySidebar(browser: model, today: today)
            } else if let library = model.library {
                NoteList(library: library, model: model, today: today).id(library.root)
            } else { List { } }
        }
        .listStyle(.sidebar)
    }

    private var workspace: some View {
        let fits = model.windowWidth >= model.minimumDetailWidth + rightPanelWidth
        return WorkspaceLayout(sidebarVisible: model.showsSidebar, minimumDetailWidth: model.minimumDetailWidth) {
            behindPicker(sidebar.disabled(model.picker != nil))
        } detail: {
            behindPicker(panes).overlay {
                if let mode = model.picker {
                    LinkPicker(model: model, mode: mode)
                        .frame(maxWidth: 580, maxHeight: 488)
                        .background {
                            RoundedRectangle(cornerRadius: 16)
                                .fill(.regularMaterial)
                                .strokeBorder(.separator, lineWidth: 0.5)
                                .shadow(color: .black.opacity(0.18), radius: 18, y: 8)
                        }
                        .padding(18)
                }
            }
        }
        .padding(.trailing, panel != nil && fits ? rightPanelWidth : 0)
        .overlay(alignment: .trailing) {
            if let panel {
                let covered = !fits && model.picker != nil
                behindPicker(Group {
                    switch panel {
                    case .agent:
                        AgentSidebar(model: today, browser: model)
                    case .dashboard: TodayView(model: today, browser: model, sidePanel: true)
                    }
                }.disabled(model.picker != nil))
                .frame(width: rightPanelWidth)
                .background(.background)
                .background(panelAnchor)
                .overlay(alignment: .leading) { Rectangle().fill(.separator).frame(width: 1) }
                .opacity(covered ? 0 : 1)
                .allowsHitTesting(!covered)
                .accessibilityHidden(covered)
            }
        }
        .onChange(of: model.showsDashboard) {
            if model.showsDashboard && panel == .dashboard { model.rightPanel = nil }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { model.windowWidth = $0 }
        .background(themes.active.palette.background)
        .overlay(alignment: .topLeading) { paperSwitcher }
        .task(id: hoveredTab) {
            // 留出从标签移入浮层的时间，拖动或快速经过标签时不弹出。
            try? await Task.sleep(for: .milliseconds(hoveredTab == nil ? 180 : 120))
            guard !Task.isCancelled, drag == nil else { return }
            paperMenu = hoveredTab
        }
        .onChange(of: drag != nil || model.picker != nil) { _, blocked in
            if blocked { dismissPaperMenu() }
        }
        .onExitCommand(perform: paperMenu == nil ? nil : { dismissPaperMenu() })
    }

    var body: some View {
        // 只作用于窗口内容，工具栏保持系统样式。
        workspace.controlStyles()
        .navigationTitle(model.title)
        .navigationSubtitle(model.file == nil ? "" : subtitle)
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.visible, for: .windowToolbar)
        .toolbar(id: "Facet.workspace") { actions }
        .windowToolbarFullScreenVisibility(.visible)
        .tint(.ink)
        .focusedSceneValue(model)
        .windowDismissBehavior(!model.autosave && model.hasDrafts ? .disabled : .automatic)
        .background(WindowCloseButton(model: model))
        .onChange(of: model.picker) { _, mode in
            guard mode == nil else { return }
            // 等搜索框释放焦点。取消时回到原输入框，选中结果时交给正文。
            DispatchQueue.main.async {
                guard model.picker == nil, !model.editor.features.isFindOpen else { return }
                if model.composerSelection != nil && panel == .agent {
                    model.focusComposer()
                    return
                }
                guard model.isNote else { return }
                if let composer = model.composer, NSApp.keyWindow?.firstResponder === composer { return }
                let view = model.editor.textView
                view.window?.makeFirstResponder(view)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in model.refreshStudyFiles() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.refreshStudyFiles() }
        .onChange(of: today.minutes) { today.refreshStudy(model) }
        .onChange(of: model.studyRevision) { today.refreshStudy(model) }
        .sheet(item: $today.materials) { request in
            MaterialSheet(request: request, model: today, browser: model)
        }
        .sheet(item: $today.relatedSource) { source in
            RelatedTaskSheet(source: source, model: today, browser: model)
        }
        .onAppear { model.start { [today] in today.deliveries.refresh() } }
        .onDisappear(perform: model.stop)
        .overlay(alignment: .bottom) {
            if let notice = model.notice {
                WorkspaceNotice(notice: notice) {
                    if model.notice?.id == notice.id { model.notice = nil }
                }
                .id(notice.id)
                .padding(.bottom, notice.action == nil ? 0 : 52)
            }
        }
    }

    private var subtitle: String {
        guard let path = model.path else { return "" }
        let state = !model.autosave && model.modified ? "未保存  ·  " : model.editable ? "" : "只读  ·  "
        return state + path.split(separator: "/").dropLast().joined(separator: " › ")
    }

    private func behindPicker(_ content: some View) -> some View {
        content.allowsHitTesting(model.picker == nil).accessibilityHidden(model.picker != nil).overlay {
            if model.picker != nil {
                Color.primary.opacity(0.05).contentShape(Rectangle()).onTapGesture { model.dismissPicker(cancelled: true) }
            }
        }
    }

    @ToolbarContentBuilder private var navigation: some CustomizableToolbarContent {
        ToolbarItem(id: "sidebar", placement: .navigation) {
            Button(model.showsSidebar ? "隐藏边栏" : "显示边栏", systemImage: "sidebar.left", action: model.toggleSidebar)
                .help(model.showsSidebar ? "隐藏边栏 (⌃⌘S)" : "显示边栏 (⌃⌘S)").pointerStyle(.link)
        }
        ToolbarItem(id: "back", placement: .navigation) {
            Button("后退", systemImage: "chevron.left") { model.navigate(backwards: true) }
                .help("后退 (⌘[)").disabled(!model.canGoBack)
        }.defaultCustomization(.hidden)
        ToolbarItem(id: "forward", placement: .navigation) {
            Button("前进", systemImage: "chevron.right") { model.navigate(backwards: false) }
                .help("前进 (⌘])").disabled(!model.canGoForward)
        }.defaultCustomization(.hidden)
        ToolbarItem(id: "open", placement: .navigation) {
            Button("快速打开", systemImage: "magnifyingglass") { model.present(.notes) }
                .help(model.file == nil ? "快速打开 (⌘O) · 全文搜索" : "快速打开 (⌘O) · 全文搜索 · 大纲 · 反向链接")
                .pointerStyle(.link)
        }
        ToolbarItem(id: "dashboard", placement: .navigation) {
            Button("控制台", systemImage: model.file == nil ? "rectangle.grid.2x2.fill" : "rectangle.grid.2x2") {
                model.showDashboard(model.library)
            }.help("完整控制台 (⌘1)").pointerStyle(.link)
                .accessibilityAddTraits(model.file == nil ? .isSelected : [])
        }.customizationBehavior(.disabled)
        ToolbarItem(id: "tabs", placement: .navigation) {
            tabBar.disabled(model.picker != nil).allowsHitTesting(model.picker == nil)
        }.customizationBehavior(.disabled)
    }

    @ToolbarContentBuilder private var actions: some CustomizableToolbarContent {
        navigation
        if #available(macOS 26, *) {
            ToolbarSpacer(.flexible, placement: .primaryAction)
        } else {
            ToolbarItem(id: "space", placement: .primaryAction) { Spacer() }
        }
        ToolbarItem(id: "search", placement: .primaryAction) {
            Button("全文搜索", systemImage: "text.magnifyingglass") { model.present(.fullText) }
                .help("全文搜索 (⇧⌘F)").pointerStyle(.link)
        }.defaultCustomization(.hidden)
        if model.companion != nil {
            ToolbarItem(id: "unsplit", placement: .primaryAction) {
                Button("合并分屏", systemImage: "rectangle", action: model.toggleSplit)
                    .help("合并分屏，保留所有标签页")
            }
        }
        if model.isNote {
            ToolbarItem(id: "outline", placement: .primaryAction) {
                Button("大纲", systemImage: "list.bullet") { model.present(.outline) }
                    .help("笔记大纲 (⇧⌘O)").pointerStyle(.link)
            }.defaultCustomization(.hidden)
            ToolbarItem(id: "links", placement: .primaryAction) {
                Button("反向链接", systemImage: "link") { model.present(.backlinks) }
                    .help("反向链接（\(model.backlinks.count)） ⇧⌘L").pointerStyle(.link)
            }.defaultCustomization(.hidden)
            if !model.autosave && model.editable && model.modified {
                ToolbarItem(id: "save", placement: .primaryAction) {
                    Button(Copy.save, action: model.save).help("保存 (⌘S)").pointerStyle(.link)
                }
            }
            ToolbarItem(id: "mode", placement: .primaryAction) { modePicker }
                .customizationBehavior(.disabled)
        } else if model.file == nil {
            ToolbarItem(id: "process", placement: .primaryAction) {
                Button("处理投递", systemImage: "tray", action: today.deliveries.process)
                    .help("处理投递 (⌘R)").disabled(today.deliveries.run != nil)
            }
        }
        ToolbarItem(id: "agent", placement: .primaryAction) {
            Button("Agent", systemImage: panel == .agent ? "bubble.left.and.bubble.right.fill" : "bubble.left.and.bubble.right") {
                model.togglePanel(.agent, today: today)
            }.help(panel == .agent ? "收起 Agent (⌥⌘A)" : "打开 Agent 侧栏 (⌥⌘A)").pointerStyle(.link)
                .accessibilityAddTraits(panel == .agent ? .isSelected : [])
        }
        ToolbarItem(id: "today", placement: .primaryAction) {
            Button("右侧控制台", systemImage: "sidebar.right") {
                model.togglePanel(.dashboard, today: today)
            }
            .symbolVariant(panel == .dashboard ? .fill : .none)
            .disabled(model.showsDashboard)
            .help(model.showsDashboard ? "已显示完整控制台" : panel == .dashboard ? "收起右侧控制台 (⌃⇧D)" : "在右侧打开控制台 (⌃⇧D)")
            .accessibilityAddTraits(panel == .dashboard ? .isSelected : [])
        }
        ToolbarItem(id: "more", placement: .primaryAction) {
            Menu("更多", systemImage: "ellipsis.circle") {
                if model.companion == nil, model.tabs.count > 1 {
                    Button("左右分屏", systemImage: "rectangle.split.2x1", action: model.toggleSplit)
                }
                if let path = model.readingTarget {
                    FavoriteButton(browser: model, id: path)
                    let tab = model.active
                    let assignment = today.learning.flatMap { tab.scheduledTask(for: path, in: $0) }
                    let task = assignment.flatMap { today.learning?.link($0.path, point: $0.point) }
                        ?? today.learning?.activeTask(for: path)
                    if let assignment { TodayTaskOptions(task: assignment, model: today, browser: model) }
                    if let task {
                        RelatedTaskButton(source: task, model: today)
                    } else {
                        Button("加入阅读候选", systemImage: "book") { today.offerReading(path, browser: model) }
                    }
                    Button("设为参考资料…", systemImage: "pin") { today.presentMaterial(path, browser: model) }
                    if assignment == nil {
                        Button("下次学 \(path.prefix { $0 != "/" }) 时读", systemImage: "bookmark") {
                            today.offerReading(path, browser: model, next: true)
                        }
                    }
                    if let assignment, assignment.needsGrade {
                        Menu(assignment.point?.block == nil ? "完成" : "完成本题", systemImage: "checkmark.circle") {
                            Text("本次复习自评")
                            GradeButtons(task: assignment, model: today, browser: model, fromDocument: true)
                        }
                    } else {
                        Button("读完并确认知识点…", systemImage: "checkmark.circle") {
                            let question = assignment?.point?.block == nil ? nil : assignment
                            today.presentMaterial(question?.path ?? path, browser: model, finish: true, pointID: question?.id)
                        }
                    }
                }
                if model.isNote || model.isPDF {
                    Button("在文档中查找", systemImage: "text.magnifyingglass", action: model.find)
                }
                Button("全文搜索", systemImage: "magnifyingglass") { model.present(.fullText) }
                Menu(model.isPDF ? "PDF 缩放" : "正文字号（\(model.reading.size)）", systemImage: "textformat.size") {
                    TextSizeCommands(model: model)
                }
                if let file = model.file, model.active.missingPart == nil {
                    Divider()
                    Button("在访达中显示", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                    if model.isNote { Button("在 Obsidian 中打开", systemImage: "arrow.up.forward.app") { model.openInObsidian(file) } }
                    else { Button("用默认应用打开") { model.openWithDefaultApp(file) } }
                }
                Divider()
                Button(model.refreshing ? "正在刷新…" : "刷新工作区", systemImage: "arrow.clockwise") { model.refresh() }
                    .disabled(model.refreshing)
                Divider()
                Button("自定义工具栏…", systemImage: "slider.horizontal.3") {
                    NSApp.keyWindow?.toolbar?.runCustomizationPalette(nil)
                }
                Button("设置…", systemImage: "gearshape") { openSettings() }
            }.menuIndicator(.hidden).help("更多操作").pointerStyle(.link)
        }
    }
}

private struct NoteList: View {
    // 每层前进一列，子项图标从父目录的文字起点开始。
    private static let iconWidth: CGFloat = 14
    private static let gap: CGFloat = 5
    private static let indent = iconWidth + gap

    let library: FacetCore.Library
    let model: BrowserModel
    let today: TodayModel
    private var root: URL { library.root }
    private var sidebar = SidebarPreferences()
    @State private var children = [String: [URL]]()
    @State private var error: String?

    private var visible: [URL] {
        var rows = [URL]()
        func append(_ folder: URL) {
            for url in children[folder.path] ?? [] {
                rows.append(url)
                if url.hasDirectoryPath && model.expanded.contains(url.path) { append(url) }
            }
        }
        append(root)
        return rows
    }

    var body: some View {
        ScrollViewReader { reader in
            List(selection: Binding(get: { model.file?.path }, set: { path in
                if let path { model.openFile(URL(fileURLWithPath: path)) }
            })) {
                FocusItems(browser: model, today: today)
                ForEach(visible, id: \.path) { url in
                    row(url).pointerStyle(.link).padding(.leading, CGFloat(url.pathComponents.count - root.pathComponents.count - 1) * Self.indent)
                        .selectionDisabled(url.hasDirectoryPath || url.pathExtension.lowercased() == "pdf")
                        .contextMenu { itemMenu(url) }
                }
            }
            .contextMenu { NewItems(folder: root, library: library, model: model) }
            .overlay { if let error { Text(error).foregroundStyle(.secondary).padding() } }
            .onChange(of: model.file) { if let file = model.file { reader.scrollTo(file.path) } }
            .task(id: [String(model.revision), sidebar.pdfs.rawValue]) {
                do {
                    let tree = try await Self.contents(of: library, pdfs: sidebar.pdfs)
                    guard !Task.isCancelled else { return }
                    error = nil
                    if children != tree {
                        children = tree
                        if let file = model.file { reader.scrollTo(file.path) }
                    }
                } catch {
                    if !Task.isCancelled { self.error = error.localizedDescription }
                }
            }
        }
    }

    @ViewBuilder private func itemMenu(_ url: URL) -> some View {
        let note = !url.hasDirectoryPath && url.pathExtension.lowercased() == "md"
        if url.hasDirectoryPath {
            NewItems(folder: url, library: library, model: model)
            Button("展开所有子文件夹", systemImage: "arrow.up.left.and.arrow.down.right") {
                model.expanded.insert(url.path)
                model.expanded.formUnion(children.keys.filter { $0.hasPrefix(url.path + "/") })
            }
            Button("折叠文件夹", systemImage: "arrow.down.right.and.arrow.up.left") {
                model.expanded = model.expanded.filter { $0 != url.path && !$0.hasPrefix(url.path + "/") }
            }
        } else if note, let path = library.documentPath(for: url) {
            FavoriteButton(browser: model, id: path)
            Button("在标签页打开", systemImage: "macwindow") { model.openFile(url) }
            Button("在右侧分屏打开", systemImage: "rectangle.split.2x1") { model.openBeside(url) }
            Button("在 Obsidian 中打开", systemImage: "arrow.up.forward.app") { model.openInObsidian(url) }
            Divider()
            Button("设为参考资料…", systemImage: "pin") {
                today.presentMaterial(path, browser: model)
            }
            Button("复制内部链接", systemImage: "link") { NSPasteboard.general.copyText("[[@" + path.dropLast(3) + "]]") }
        } else if !note {
            Button("在右侧分屏打开", systemImage: "rectangle.split.2x1") { model.openBeside(url) }
            Button("快速查看", systemImage: "eye") { model.editor.previewPDF(url) }
            Button("用默认应用打开", systemImage: "arrow.up.forward.app") { model.openWithDefaultApp(url) }
        }
        if let relative = url.path(relativeTo: root) {
            Button("复制库内路径", systemImage: "doc.on.doc") { NSPasteboard.general.copyText(relative) }
        }
        Button("复制完整路径") { NSPasteboard.general.copyText(url.path) }
        Button("在访达中显示", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        if library.allowsOrganizing(url, workspace: model.root) {
            Divider()
            Button("重命名…", systemImage: "pencil") { model.manage(.rename, url, in: library) }
            Button("移至…", systemImage: "folder") { model.manage(.move, url, in: library) }
        }
        if note && library.allowsEditing(url, workspace: model.root) {
            Button("创建副本…", systemImage: "plus.square.on.square") { model.manage(.duplicate, url, in: library) }
            Divider()
            Button("移到废纸篓…", systemImage: "trash", role: .destructive) { model.manage(.trash, url, in: library) }
        }
    }

    @ViewBuilder private func row(_ url: URL) -> some View {
        if url.hasDirectoryPath {
            let expanded = model.expanded.contains(url.path)
            Button {
                if expanded { model.expanded.remove(url.path) }
                else { model.expanded.insert(url.path) }
            } label: {
                entry(url.lastPathComponent, expanded: expanded) {
                    Image(systemName: "folder").resizable().scaledToFit().foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain).accessibilityLabel(url.lastPathComponent)
            .accessibilityValue(expanded ? "已展开" : "已折叠")
            .help(url.lastPathComponent + "\n" + url.path)
        } else if url.pathExtension.lowercased() == "pdf" {
            Button { model.openFile(url) } label: {
                entry(url.deletingPathExtension().lastPathComponent) {
                    Text("PDF").font(.system(size: 8, weight: .bold).width(.condensed))
                        .foregroundStyle(.red)
                }
            }
            .buttonStyle(.plain).accessibilityLabel("打开 PDF \(url.lastPathComponent)")
            .help(url.lastPathComponent + "\n" + url.path)
        } else {
            let filename = url.deletingPathExtension().lastPathComponent
            let useTitle = sidebar.names == .title || (sidebar.names == .automatic && filename == "note")
            let name = useTitle ? library.documentPath(for: url).flatMap { model.notes[$0]?.title } ?? filename : filename
            entry(name) {
                Text("M↓").font(.system(size: 9, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)
            }.help(name + "\n" + url.path).tag(url.path)
                .background(PlainListSelection())
                .listRowBackground(RoundedRectangle(cornerRadius: 7).padding(.horizontal, 10)
                    .foregroundStyle(.primary.opacity(model.file?.path == url.path ? 0.1 : 0)))
        }
    }

    private func entry(_ name: String, expanded: Bool? = nil, @ViewBuilder icon: () -> some View) -> some View {
        HStack(spacing: Self.gap) {
            Image(systemName: expanded == true ? "chevron.down" : "chevron.right")
                .interfaceFont(.caption).fontWeight(.semibold).foregroundStyle(.secondary)
                .opacity(expanded == nil ? 0 : 1).frame(width: Self.iconWidth).accessibilityHidden(true)
            icon().lineLimit(1).minimumScaleFactor(0.75)
                .frame(width: Self.iconWidth, height: Self.iconWidth, alignment: .leading)
                .accessibilityHidden(true)
            Text(name).interfaceFont(.body).fontWeight(expanded == nil ? .regular : .medium)
                .lineLimit(1).truncationMode(.tail)
        }
        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }

    @concurrent private static func contents(of library: FacetCore.Library, pdfs: SidebarPDF) async throws -> [String: [URL]] {
        try library.sidebarTree(pdfs: pdfs)
    }
}

// 系统列表的选中行在窗口激活时是整块蓝色。去掉后由行背景显示浅灰选中，与其他侧栏一致。
private struct PlainListSelection: NSViewRepresentable {
    final class Anchor: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            (enclosingScrollView?.documentView as? NSTableView)?.selectionHighlightStyle = .none
        }
    }

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) {}
}

private struct NewItems: View {
    let folder: URL
    let library: FacetCore.Library
    let model: BrowserModel

    var body: some View {
        if library.allowsCreatingNote(in: folder, workspace: model.root) {
            Button("新建笔记…", systemImage: "square.and.pencil") { model.manage(.note, folder, in: library) }
            Button("新建文件夹…", systemImage: "folder.badge.plus") { model.manage(.folder, folder, in: library) }
        }
    }
}

// willClose 通知已无法取消关窗。让红色关闭按钮与菜单在关闭前走同一保存检查。
private struct WindowCloseButton: NSViewRepresentable {
    let model: BrowserModel

    final class Anchor: NSView {
        var model: BrowserModel?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let button = window?.standardWindowButton(.closeButton) else { return }
            button.target = self
            button.action = #selector(closeWindow)
        }

        @objc private func closeWindow() {
            if let window { model?.closeWindow(window) }
        }
    }

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) { view.model = model }
}

private struct WorkspaceNotice: View {
    let notice: BrowserModel.Notice
    let dismiss: () -> Void
    @State private var hovering = false
    @State private var remaining: Duration

    init(notice: BrowserModel.Notice, dismiss: @escaping () -> Void) {
        self.notice = notice
        self.dismiss = dismiss
        _remaining = State(initialValue: .seconds(notice.action == nil ? 5 : 8))
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(verbatim: notice.text).lineLimit(notice.action == nil ? nil : 3)
                .allowsHitTesting(false)
            if let action = notice.action {
                Button(action.title, action: action.perform).buttonStyle(.control).fixedSize()
            }
            Button("关闭提示", systemImage: "xmark", action: dismiss)
                .buttonStyle(.plain).labelStyle(.iconOnly)
        }
        .padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .shadow(color: .black.opacity(0.12), radius: 6)
        .accessibilityElement(children: .contain)
        .onAppear {
            let hint = notice.action.map { "。可\($0.title)" } ?? ""
            AccessibilityNotification.Announcement(notice.text + hint).post()
        }
        .onHover { if notice.action != nil { hovering = $0 } }
        .task(id: hovering) {
            guard !hovering else { return }
            let start = ContinuousClock.now
            do {
                try await Task.sleep(for: remaining)
                dismiss()
            } catch { remaining -= start.duration(to: .now) }
        }
        .padding()
    }
}
