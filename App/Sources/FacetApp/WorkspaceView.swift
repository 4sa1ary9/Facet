import FacetCore
import FloKit
import SwiftUI

struct WorkspaceView: View {
    let model: BrowserModel
    @Environment(\.openWindow) private var openWindow

    private var libraryMenu: some View {
        Menu {
            ForEach(model.libraries, id: \.id) { library in
                Button { model.select(library) } label: {
                    if model.library?.id == library.id { Label(library.id, systemImage: "checkmark") }
                    else { Text(library.id) }
                }
            }
        } label: {
            Label(model.library?.id ?? "选择库", systemImage: "books.vertical")
                .labelStyle(.titleAndIcon).fontWeight(.medium).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .menuStyle(.borderlessButton)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .help("切换知识库")
    }

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                libraryMenu
                if let library = model.library {
                    NoteList(root: library.root, model: model).id(library.root)
                } else { List { } }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 190, ideal: 265, max: 450)
            .allowsHitTesting(model.picker == nil)
            .overlay { backdrop }
        } detail: {
            EditorView(editor: model.editor)
                .background(Color(nsColor: .textBackgroundColor))
                .overlay { if model.file == nil { startPage } }
                .allowsHitTesting(model.picker == nil)
                .overlay { backdrop }
                .overlay {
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
                .frame(minWidth: 460, minHeight: 340)
                .navigationTitle(model.title)
                .navigationSubtitle(subtitle)
                .toolbar { actions }
        }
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
                VStack(alignment: .leading, spacing: 16) {
                    Text(library.id).font(.largeTitle.bold())
                    HStack {
                        Button { model.present(.notes) } label: {
                            Label("快速打开  ⌘O", systemImage: "magnifyingglass")
                        }.buttonStyle(.borderedProminent)
                        Button("全文搜索  ⇧⌘F") { model.present(.fullText) }
                        Button(Copy.today) { openWindow(id: "today") }
                    }.controlSize(.large)
                    if !recent.isEmpty {
                        Text("最近打开").font(.headline).foregroundStyle(.secondary).padding(.top, 12)
                        ForEach(recent, id: \.path) { item in
                            Button { model.resume(item.path) } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "doc.text").foregroundStyle(.secondary)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(item.title).fontWeight(.medium).lineLimit(1)
                                        Text(item.path).font(.caption).foregroundStyle(.secondary)
                                            .lineLimit(1).truncationMode(.middle)
                                    }
                                    Spacer()
                                    if let line = model.readingLines[item.path] {
                                        Text("读到第 \(line + 1) 行").font(.caption).foregroundStyle(.secondary)
                                    }
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain).help(item.path)
                        }
                    }
                }
                .frame(maxWidth: 470, alignment: .leading)
                .padding(.horizontal, 28).padding(.vertical, 54)
            }.frame(maxWidth: .infinity).background(Color(nsColor: .textBackgroundColor))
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
        ToolbarItemGroup {
            Button("快速打开", systemImage: "magnifyingglass") { model.present(.notes) }.help("快速打开 (⌘O)")
            Button("大纲", systemImage: "list.bullet.indent") { model.present(.outline) }
                .help("笔记大纲 (⇧⌘O)").disabled(model.file == nil)
            Button("反向链接", systemImage: "link") { model.present(.backlinks) }
                .help("反向链接（\(model.backlinks.count)）").disabled(model.file == nil)
            Button(Copy.today, systemImage: "calendar") { openWindow(id: "today") }.help(Copy.today)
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
            }
        }
    }
}

private struct NoteList: View {
    let root: URL
    let model: BrowserModel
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
                    row(url).padding(.leading, CGFloat(url.pathComponents.count - root.pathComponents.count - 1) * 14)
                        .selectionDisabled(url.hasDirectoryPath)
                        .contextMenu {
                            Button("在访达中显示", systemImage: "folder") {
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            }
                        }
                }
            }
            .overlay { if let error { Text(error).foregroundStyle(.secondary).padding() } }
            .onChange(of: model.file) { if let file = model.file { reader.scrollTo(file.path) } }
            .task(id: model.notes.keys) {
                do {
                    let tree = try await Self.contents(of: root)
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
                HStack(spacing: 5) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(width: 12)
                    Image(systemName: expanded ? "folder.fill" : "folder").foregroundStyle(.tint)
                    Text(url.lastPathComponent).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel(url.lastPathComponent)
            .accessibilityValue(expanded ? "已展开" : "已折叠")
        } else {
            Text(url.deletingPathExtension().lastPathComponent)
                .lineLimit(1).padding(.leading, 17).help(url.lastPathComponent).tag(url.path)
        }
    }

    // 冷启动时也能浏览目录。只列出含笔记的分支，不让附件目录占用侧栏。
    @concurrent private static func contents(of root: URL) async throws -> [String: [URL]] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        var failure: Error?
        guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, error in
                failure = error
                return false
            }) else { throw FacetError("无法读取笔记目录。") }
        var tree = [String: [URL]]()
        while let file = files.nextObject() as? URL {
            guard file.pathExtension.lowercased() == "md" else { continue }
            try Task.checkCancellation()
            let info = try file.resourceValues(forKeys: keys)
            guard info.isRegularFile == true, info.isSymbolicLink != true else { continue }
            // 枚举器可能把 /tmp 展开成 /private/tmp。与索引一样从库根拼接相对路径。
            let relative = file.pathComponents.suffix(files.level).joined(separator: "/")
            var url = root.appendingPathComponent(relative, isDirectory: false)
            for _ in 0..<files.level {
                let parent = url.deletingLastPathComponent()
                let known = tree[parent.path] != nil
                tree[parent.path, default: []].append(url)
                if known { break }
                url = parent
            }
        }
        if let failure { throw failure }
        return tree.mapValues { entries in
            entries.sorted {
                if $0.hasDirectoryPath != $1.hasDirectoryPath { return $0.hasDirectoryPath }
                return $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
            }
        }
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
