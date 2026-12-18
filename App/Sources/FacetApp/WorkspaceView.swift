import FacetCore
import FloKit
import SwiftUI

struct WorkspaceView: View {
    let model: BrowserModel
    @Environment(\.openWindow) private var openWindow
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
        .padding(.horizontal, 14).padding(.vertical, 11)
        .help("切换知识库")
    }

    var body: some View {
        let palette = themes.active.palette
        let background = palette.background
        let accent = palette.accent
        NavigationSplitView {
            VStack(spacing: 0) {
                libraryMenu
                if let library = model.library {
                    NoteList(library: library, model: model).id(library.root)
                } else { List { } }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 190, ideal: 265, max: 450)
            .allowsHitTesting(model.picker == nil)
            .overlay { backdrop }
        } detail: {
            EditorView(editor: model.editor)
                .background(background)
                .overlay { if model.file == nil { startPage.background(background) } }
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
                .navigationTitle(model.title)
                .navigationSubtitle(subtitle)
                .toolbar { actions }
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

    @ViewBuilder private var startPage: some View {
        if let library = model.library {
            let recent = model.recent.compactMap { model.notes[$0] }.prefix(5)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 10) {
                        Image(systemName: "books.vertical.fill").foregroundStyle(.tint)
                        Text(library.id)
                    }
                        .font(.system(size: 25, weight: .semibold, design: .rounded))
                        .padding(.horizontal, 12).padding(.bottom, 20)
                    Button { model.present(.notes) } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "magnifyingglass").foregroundStyle(.tint)
                            Text("快速打开笔记").font(.title3)
                            Spacer()
                            Text("⌘O").foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 16).frame(height: 48)
                        .background(.background.opacity(0.65), in: RoundedRectangle(cornerRadius: 12))
                        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.separator, lineWidth: 0.5) }
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    HStack(spacing: 22) {
                        Button { model.present(.fullText) } label: {
                            HStack(spacing: 6) {
                                Label("全文搜索", systemImage: "text.magnifyingglass")
                                Text("⇧⌘F").foregroundStyle(.secondary)
                            }
                        }
                        Button(Copy.today, systemImage: "calendar") { openWindow(id: "today") }
                    }
                    .buttonStyle(.borderless).padding(.horizontal, 12).padding(.top, 14)
                    if !recent.isEmpty {
                        Label("最近打开", systemImage: "clock")
                            .font(.callout.weight(.medium)).foregroundStyle(.secondary)
                            .padding(.horizontal, 12).padding(.top, 34).padding(.bottom, 8)
                        ForEach(recent, id: \.path) { item in
                            Button { model.resume(item.path) } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "doc.text").font(.title3).foregroundStyle(.secondary)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(item.title).fontWeight(.medium).lineLimit(1)
                                        Text(item.path).font(.caption).foregroundStyle(.secondary)
                                            .lineLimit(1).truncationMode(.middle)
                                    }
                                    Spacer()
                                    if let line = model.readingLines[item.path] {
                                        Text("读到第 \(line + 1) 行").font(.caption).foregroundStyle(.secondary)
                                    }
                                }.padding(.horizontal, 12).padding(.vertical, 9).contentShape(Rectangle())
                            }.buttonStyle(RecentButton()).help(item.path)
                        }
                    }
                }
                .frame(maxWidth: 510, alignment: .leading)
                .padding(.horizontal, 28).padding(.vertical, 54)
                .frame(maxWidth: .infinity)
            }
        } else {
            ContentUnavailableView("没有可用的库", systemImage: "books.vertical")
        }
    }

    @ToolbarContentBuilder private var actions: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button("后退", systemImage: "chevron.left") { model.navigate(backwards: true) }
                .help("后退 (⌘[)").disabled(!model.canGoBack)
            Button("前进", systemImage: "chevron.right") { model.navigate(backwards: false) }
                .help("前进 (⌘])").disabled(!model.canGoForward)
        }
        if #available(macOS 26, *) { ToolbarSpacer(.fixed, placement: .navigation) }
        ToolbarItemGroup(placement: .navigation) {
            Button("快速打开", systemImage: "magnifyingglass") { model.present(.notes) }.help("快速打开 (⌘O)")
            Button(Copy.today, systemImage: "calendar") { openWindow(id: "today") }.help(Copy.today)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button("大纲", systemImage: "list.bullet") { model.present(.outline) }
                .help("笔记大纲 (⇧⌘O)").disabled(model.file == nil)
            Button("反向链接", systemImage: "link") { model.present(.backlinks) }
                .help("反向链接（\(model.backlinks.count)） ⇧⌘L").disabled(model.file == nil)
        }
        if #available(macOS 26, *) { ToolbarSpacer(.fixed, placement: .primaryAction) }
        ToolbarItemGroup(placement: .primaryAction) {
            Button(Copy.save, systemImage: "square.and.arrow.down", action: model.save)
                .help("保存 (⌘S)").disabled(!model.editable || !model.modified)
            Menu("更多", systemImage: "ellipsis.circle") {
                Button("在笔记中查找", systemImage: "text.magnifyingglass", action: model.find).disabled(model.file == nil)
                Button("全文搜索", systemImage: "magnifyingglass") { model.present(.fullText) }
                Menu("正文字号（\(model.textSize)）", systemImage: "textformat.size") {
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
                Button("设置…", systemImage: "gearshape") { openSettings() }
            }.menuIndicator(.hidden).help("更多操作")
        }
    }
}

private struct RecentButton: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(.tint.opacity(configuration.isPressed ? 0.16 : hovering ? 0.08 : 0),
                        in: RoundedRectangle(cornerRadius: 9))
            .onHover { hovering = $0 }
    }
}

private struct NoteList: View {
    // 每层前进一列，子项图标从父目录的文字起点开始。
    private static let iconWidth: CGFloat = 14
    private static let gap: CGFloat = 5
    private static let indent = iconWidth + gap

    let library: FacetCore.Library
    let model: BrowserModel
    private var root: URL { library.root }
    @AppStorage("sidebarPDF") private var pdfs = SidebarPDF.documents
    @AppStorage("sidebarNames") private var names = SidebarNames.automatic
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
                            Button("在访达中显示", systemImage: "folder") {
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            }
                        }
                }
            }
            .overlay { if let error { Text(error).foregroundStyle(.secondary).padding() } }
            .onChange(of: model.file) { if let file = model.file { reader.scrollTo(file.path) } }
            .task(id: [String(model.revision), pdfs.rawValue]) {
                do {
                    let tree = try await Self.contents(of: library, pdfs: pdfs)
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
            let useTitle = names == .title || (names == .automatic && filename == "note")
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
