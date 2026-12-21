import FacetCore
import FloKit
import SwiftUI

extension View {
    func workspaceHeader(compact: Bool = false) -> some View {
        VStack(spacing: 0) {
            self.frame(height: compact ? 40 : 54)
            Divider()
        }
    }
}

struct WorkspaceView: View {
    let model: BrowserModel
    @Bindable var today: TodayModel
    private var themes = ThemeChoice()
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
            Label(model.library?.id ?? "选择库", systemImage: "books.vertical.fill")
                .labelStyle(.titleAndIcon).fontWeight(.medium).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .menuStyle(.borderlessButton)
        .padding(.horizontal, 14)
        .help("切换知识库")
    }

    var body: some View {
        let palette = themes.active.palette
        let background = palette.background
        let accent = palette.accent
        NavigationSplitView {
            VStack(spacing: 0) {
                if model.agentPage {
                    List(today.presets, selection: Binding(get: { today.presetID }, set: today.selectPreset)) { role in
                        Label(role.name, systemImage: role.icon).tag(role.id)
                    }
                    .disabled(today.busy)
                    Button("重新加载预设") { today.loadPresets() }.disabled(today.busy).padding()
                } else {
                    libraryMenu.workspaceHeader()
                    if let library = model.library {
                        NoteList(library: library, model: model, today: today).id(library.root)
                    } else { List { } }
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 190, ideal: 265, max: 450)
            .allowsHitTesting(model.picker == nil)
            .overlay { backdrop }
        } detail: {
            EditorView(editor: model.editor)
                .background(background)
                .disabled(model.agentPage)
                .overlay {
                    if model.agentPage { AgentPage(model: today, browser: model).background(background) }
                    else if model.file == nil { TodayView(model: today, browser: model).background(background) }
                }
                .allowsHitTesting(model.picker == nil)
                .overlay { backdrop }
                .overlay {
                    if let mode = model.picker {
                        LinkPicker(model: model, mode: mode, accent: accent)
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
                .frame(minWidth: 460, minHeight: 340)
                .navigationTitle(model.agentPage ? "Agent" : model.title)
                .navigationSubtitle(model.agentPage ? "" : subtitle)
                .toolbar(id: "Facet.workspace") { actions }
        }
        .tint(accent)
        .onChange(of: model.reading, initial: true) { applyReadingStyle() }
        .onChange(of: themes.active) { applyReadingStyle() }
        .focusedSceneValue(model)
        .windowDismissBehavior(model.modified ? .disabled : .automatic)
        .onChange(of: model.picker) { _, mode in
            guard mode == nil else { return }
            // 回车提交后 SwiftUI 还会结束搜索框的编辑，等它释放焦点再交给正文。
            DispatchQueue.main.async {
                guard model.picker == nil, model.file != nil, !model.editor.features.isFindOpen else { return }
                let view = model.editor.textView
                view.window?.makeFirstResponder(view)
            }
        }
        .onChange(of: model.revision) { today.refreshStudy(model) }
        .sheet(item: $today.materials) { request in
            MaterialSheet(request: request, model: today, browser: model)
        }
        .onAppear(perform: model.start)
        .onDisappear(perform: model.stop)
        .overlay(alignment: .bottom) {
            if let message = model.message {
                HStack {
                    Text(message)
                    Button("关闭", systemImage: "xmark") { model.message = nil }
                        .buttonStyle(.plain).labelStyle(.iconOnly)
                }
                .padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                .shadow(color: .black.opacity(0.12), radius: 6).padding()
                .task(id: message) {
                    try? await Task.sleep(for: .seconds(5))
                    if !Task.isCancelled { model.message = nil }
                }
            }
        }
    }

    private func applyReadingStyle() {
        let style = model.reading
        let palette = themes.active.palette
        model.editor.setReadingStyle(size: CGFloat(style.size), lineHeight: style.lineHeight,
            paragraphSpacing: CGFloat(style.paragraphSpacing),
            width: style.width == 0 ? .greatestFiniteMagnitude : CGFloat(style.width),
            families: style.songti ? ["Songti SC"] : [], colors: palette.colors, syntax: palette.syntax)
    }

    private var subtitle: String {
        guard let path = model.path else { return model.refreshing ? "正在更新索引…" : "" }
        let state = model.modified ? "未保存  ·  " : model.editable ? "" : "只读  ·  "
        return state + path.split(separator: "/").dropLast().joined(separator: " › ")
    }

    @ViewBuilder private var backdrop: some View {
        if model.picker != nil {
            Color.primary.opacity(0.05).contentShape(Rectangle()).onTapGesture { model.picker = nil }
        }
    }

    @ToolbarContentBuilder private var actions: some CustomizableToolbarContent {
        ToolbarItem(id: "back", placement: .primaryAction) {
            Button("后退", systemImage: "chevron.left") { model.navigate(backwards: true) }
                .help("后退 (⌘[)").disabled(!model.canGoBack)
        }.defaultCustomization(.hidden)
        ToolbarItem(id: "forward", placement: .primaryAction) {
            Button("前进", systemImage: "chevron.right") { model.navigate(backwards: false) }
                .help("前进 (⌘])").disabled(!model.canGoForward)
        }.defaultCustomization(.hidden)
        ToolbarItem(id: "open", placement: .primaryAction) {
            Button("快速打开", systemImage: "magnifyingglass") { model.present(.notes) }
                .help(model.file == nil ? "快速打开 (⌘O) · 全文搜索" : "快速打开 (⌘O) · 全文搜索 · 大纲 · 反向链接")
                .pointerStyle(.link)
        }
        ToolbarItem(id: "dashboard", placement: .primaryAction) {
            Button("控制台", systemImage: "rectangle.grid.2x2") { model.showDashboard(model.library) }
                .help("控制台").pointerStyle(.link)
        }
        if #available(macOS 26, *) {
            ToolbarSpacer(.flexible, placement: .primaryAction)
        } else {
            ToolbarItem(id: "space", placement: .primaryAction) { Spacer() }
        }
        ToolbarItem(id: "search", placement: .primaryAction) {
            Button("全文搜索", systemImage: "text.magnifyingglass") { model.present(.fullText) }
                .help("全文搜索 (⇧⌘F)").pointerStyle(.link)
        }.defaultCustomization(.hidden)
        if model.file != nil && !model.agentPage {
            ToolbarItem(id: "outline", placement: .primaryAction) {
                Button("大纲", systemImage: "list.bullet") { model.present(.outline) }
                    .help("笔记大纲 (⇧⌘O)").pointerStyle(.link)
            }.defaultCustomization(.hidden)
            ToolbarItem(id: "links", placement: .primaryAction) {
                Button("反向链接", systemImage: "link") { model.present(.backlinks) }
                    .help("反向链接（\(model.backlinks.count)） ⇧⌘L").pointerStyle(.link)
            }.defaultCustomization(.hidden)
            if model.editable && model.modified {
                ToolbarItem(id: "save", placement: .primaryAction) {
                    Button(Copy.save, action: model.save).help("保存 (⌘S)").pointerStyle(.link)
                }
            }
        }
        ToolbarItem(id: "agent", placement: .primaryAction) {
            Button(model.agentPage ? "返回工作台" : "Agent",
                   systemImage: model.agentPage ? "arrow.uturn.backward" : "bubble.left.and.bubble.right") {
                model.picker = nil
                model.agentPage.toggle()
                if model.agentPage { today.loadPresets() }
            }.help(model.agentPage ? "返回工作台" : "Agent").pointerStyle(.link)
        }
        ToolbarItem(id: "more", placement: .primaryAction) {
            Menu("更多", systemImage: "ellipsis.circle") {
                if let path = model.path {
                    Button("关联知识点…", systemImage: "pin") { today.presentMaterial(path, browser: model) }
                    Button("下次学 \(path.prefix { $0 != "/" }) 时读", systemImage: "bookmark") {
                        today.readNext(path, browser: model)
                    }
                    Button("读完并确认知识点…", systemImage: "checkmark.circle") {
                        today.presentMaterial(path, browser: model, finish: true)
                    }
                }
                if model.file != nil {
                    Button("在笔记中查找", systemImage: "text.magnifyingglass", action: model.find)
                }
                Button("全文搜索", systemImage: "magnifyingglass") { model.present(.fullText) }
                Menu("正文字号（\(model.reading.size)）", systemImage: "textformat.size") {
                    TextSizeCommands(model: model)
                }
                Divider()
                Button("在访达中显示", systemImage: "folder") {
                    if let file = model.file { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                }.disabled(model.file == nil)
                Button("在 Obsidian 中打开", systemImage: "arrow.up.forward.app", action: model.openInObsidian)
                    .disabled(model.file == nil)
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
                ForEach(visible, id: \.path) { url in
                    row(url).padding(.leading, CGFloat(url.pathComponents.count - root.pathComponents.count - 1) * Self.indent)
                        .selectionDisabled(url.hasDirectoryPath || url.pathExtension.lowercased() == "pdf")
                        .contextMenu {
                            if url.pathExtension.lowercased() == "md" {
                                Button("关联知识点…", systemImage: "pin") {
                                    today.presentMaterial(library.id + "/" + url.path.dropFirst(root.path.count + 1), browser: model)
                                }
                            }
                            Button("在访达中显示", systemImage: "folder") {
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            }
                        }
                }
            }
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
        } else if url.pathExtension.lowercased() == "pdf" {
            Button { model.openFile(url) } label: {
                entry(url.deletingPathExtension().lastPathComponent) {
                    Text("PDF").font(.system(size: 8, weight: .bold).width(.condensed))
                        .foregroundStyle(.red)
                }
            }
            .buttonStyle(.plain).accessibilityLabel("快速查看 \(url.lastPathComponent)")
            .help("快速查看 \(url.lastPathComponent)")
        } else {
            let filename = url.deletingPathExtension().lastPathComponent
            let key = library.id + "/" + url.path.dropFirst(root.path.count + 1)
            let useTitle = sidebar.names == .title || (sidebar.names == .automatic && filename == "note")
            entry(useTitle ? model.notes[key]?.title ?? filename : filename) {
                Text("M↓").font(.system(size: 9, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)
            }.help(url.lastPathComponent).tag(url.path)
        }
    }

    private func entry(_ name: String, expanded: Bool? = nil, @ViewBuilder icon: () -> some View) -> some View {
        HStack(spacing: Self.gap) {
            Image(systemName: expanded == true ? "chevron.down" : "chevron.right")
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .opacity(expanded == nil ? 0 : 1).frame(width: Self.iconWidth).accessibilityHidden(true)
            icon().lineLimit(1).minimumScaleFactor(0.75)
                .frame(width: Self.iconWidth, height: Self.iconWidth, alignment: .leading)
                .accessibilityHidden(true)
            Text(name).fontWeight(expanded == nil ? .regular : .medium)
                .lineLimit(1).truncationMode(.middle)
        }
        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }

    @concurrent private static func contents(of library: FacetCore.Library, pdfs: SidebarPDF) async throws -> [String: [URL]] {
        try library.sidebarTree(pdfs: pdfs)
    }
}

private struct EditorView: NSViewRepresentable {
    let editor: EditorController

    func makeNSView(context: Context) -> NSView {
        let host = Host()
        host.editor = editor
        host.addSubview(editor.scrollView)
        return host
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class Host: NSView {
        weak var editor: EditorController?
        override func layout() {
            super.layout()
            editor?.scrollView.frame = bounds
            editor?.layoutColumn()
        }
    }
}
