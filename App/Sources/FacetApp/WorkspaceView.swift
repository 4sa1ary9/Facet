import FacetCore
import FloKit
import SwiftUI

@Observable @MainActor
final class BrowserModel {
    private(set) var libraries: [FacetCore.Library] = []
    private(set) var library: FacetCore.Library?
    private(set) var file: URL?
    private(set) var editable = false
    private(set) var modified = false
    var message: String?
    private let root: URL
    private var original = Data()

    @ObservationIgnored lazy var editor: EditorController = {
        let editor = EditorController(theme: EditorTheme(baseSize: 16, fontFamilies: [], foreground: .labelColor,
            headingColor: .labelColor, subheadingColor: .labelColor, background: .textBackgroundColor))
        editor.topInset = 24
        editor.textView.isEditable = false
        editor.onDocChanged = { [weak self] _ in
            guard let self, self.editable else { return }
            self.modified = !self.original.elementsEqual(self.editor.text.utf8)
        }
        return editor
    }()

    init(root: URL) {
        self.root = root.standardizedFileURL.resolvingSymlinksInPath()
        do {
            libraries = try Workspace(root).libraries
            library = libraries.first
        } catch { message = error.localizedDescription }
    }

    func select(_ library: FacetCore.Library) {
        guard library.id != self.library?.id, canLeave() else { return }
        self.library = library
        file = nil
        editable = false
        editor.textView.isEditable = false
        editor.load("")
        original = Data()
    }

    private func canEdit(_ url: URL) -> Bool {
        guard ProcessInfo.processInfo.environment["FACET_WORKSPACE"] != nil, let library,
              [URL(filePath: "/private/tmp"), FileManager.default.temporaryDirectory].contains(where: {
                  root.path.hasPrefix($0.resolvingSymlinksInPath().path + "/")
              }), library.root.path.hasPrefix(root.path + "/"),
              url.path.hasPrefix(library.root.path + "/"), url.resolvingSymlinksInPath().path == url.path else { return false }
        let parts = url.pathComponents.dropFirst(root.pathComponents.count).map { $0.lowercased() }
        return !parts.contains("raw") && !parts.contains("records")
    }

    func open(_ url: URL?) {
        guard let url, let library, url != file, url.pathExtension.lowercased() == "md" else { return }
        do {
            let data = try Data(contentsOf: url)
            guard let text = String(data: data, encoding: .utf8) else { throw FacetError("无法按 UTF-8 读取笔记。") }
            guard canLeave() else { return }
            editor.scrollView.contentView.scroll(to: .zero)
            editor.workspaceRoot = library.root.path
            editor.documentPath = url.path
            editor.load(text)
            original = data
            // FloKit 会归一化换行，只允许原文可逐字节往返的文件进入编辑。
            editable = canEdit(url) && data.elementsEqual(editor.text.utf8)
            editor.textView.isEditable = editable
            file = url
        } catch { message = error.localizedDescription }
    }

    func save() {
        guard let file, editable, modified else { return }
        do {
            guard canEdit(file), try Data(contentsOf: file) == original else {
                throw FacetError("文件或路径已更改，未覆盖原文件。请先复制编辑内容。")
            }
            let data = Data(editor.text.utf8)
            try data.write(to: file, options: .atomic)
            original = data
            modified = false
        } catch { message = error.localizedDescription }
    }

    func canLeave() -> Bool {
        guard modified else { return true }
        let alert = NSAlert()
        alert.messageText = "要保存对当前笔记的修改吗？"
        alert.addButton(withTitle: Copy.save)
        alert.addButton(withTitle: Copy.cancel)
        alert.addButton(withTitle: "放弃修改")
        switch alert.runModal() {
        case .alertFirstButtonReturn: save()
        case .alertThirdButtonReturn: modified = false
        default: return false
        }
        return !modified
    }

    func openInObsidian() {
        guard let file, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "md.obsidian") else {
            message = "找不到 Obsidian。"
            return
        }
        NSWorkspace.shared.open([file], withApplicationAt: app, configuration: .init()) { _, error in
            if let error { Task { @MainActor in self.message = error.localizedDescription } }
        }
    }
}

struct WorkspaceView: View {
    let model: BrowserModel

    private var libraryMenu: some View {
        Menu {
            ForEach(model.libraries, id: \.id) { library in
                Button(library.id) { model.select(library) }
            }
        } label: {
            Label(model.library?.id ?? "选择库", systemImage: "books.vertical")
        }.labelStyle(.titleAndIcon)
    }

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { model.file }, set: model.open)) {
                if let library = model.library {
                    FolderContents(folder: library.root).id(library.id)
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 260)
        } detail: {
            EditorView(editor: model.editor)
                .background(.background)
                .overlay {
                    if model.file == nil {
                        ContentUnavailableView(model.library == nil ? "没有可用的库" : "选择一篇笔记", systemImage: "doc.text")
                    }
                }
                .navigationTitle(model.file?.deletingPathExtension().lastPathComponent ?? "Facet")
                .navigationSubtitle(model.file == nil ? "" : model.editable ? (model.modified ? "已修改" : "临时副本") : "只读")
                .toolbar {
                    ToolbarItem(placement: .navigation) {
                        libraryMenu
                    }
                    ToolbarItemGroup {
                        if model.editable {
                            Button(Copy.save, systemImage: "square.and.arrow.down", action: model.save)
                                .keyboardShortcut("s").disabled(!model.modified)
                        }
                        Button("在 Obsidian 中打开", systemImage: "arrow.up.forward.app", action: model.openInObsidian)
                            .help("在 Obsidian 中打开").disabled(model.file == nil)
                    }
                }
        }
        .windowDismissBehavior(model.modified ? .disabled : .automatic)
        .alert(model.message ?? "", isPresented: Binding(get: { model.message != nil }, set: { _ in model.message = nil })) {
            Button("好") {}
        }
    }
}

private struct FolderContents: View {
    let folder: URL
    @State private var entries: [URL]?
    @State private var error: String?

    var body: some View {
        Group {
            if let error { Text(error).foregroundStyle(.secondary) }
            if entries == nil && error == nil { ProgressView().onAppear(perform: load) }
            ForEach(entries ?? [], id: \.self) { url in
                if url.hasDirectoryPath {
                    DisclosureGroup {
                        FolderContents(folder: url)
                    } label: {
                        Label(url.lastPathComponent, systemImage: "folder")
                    }
                } else {
                    Label(url.deletingPathExtension().lastPathComponent, systemImage: "doc.text")
                        .lineLimit(1).help(url.lastPathComponent).tag(url)
                }
            }
        }
    }

    private func load() {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        do {
            entries = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys),
                options: .skipsHiddenFiles).filter {
                    let info = try $0.resourceValues(forKeys: keys)
                    return info.isSymbolicLink != true && (info.isDirectory == true ||
                        (info.isRegularFile == true && $0.pathExtension.lowercased() == "md"))
                }.sorted {
                    if $0.hasDirectoryPath != $1.hasDirectoryPath { return $0.hasDirectoryPath }
                    return $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
                }
        } catch { self.error = error.localizedDescription }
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
