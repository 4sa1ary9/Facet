import FacetCore
import FloKit
import SwiftUI

struct WorkspaceView: View {
    let model: BrowserModel
    @State private var quickOpen = false
    @State private var backlinks = false

    private var libraryMenu: some View {
        Menu {
            ForEach(model.libraries, id: \.id) { library in
                Button(library.id) { model.select(library) }
            }
        } label: {
            Label(model.library?.id ?? "选择库", systemImage: "books.vertical")
                .labelStyle(.titleAndIcon).fixedSize()
        }
        .fixedSize()
        .padding(.trailing, 12)
    }

    private func togglePicker(_ presented: Binding<Bool>) {
        if !presented.wrappedValue {
            model.editor.textView.window?.makeFirstResponder(nil)
            quickOpen = false
            backlinks = false
        }
        presented.wrappedValue.toggle()
    }

    @ViewBuilder private var quickOpenBackdrop: some View {
        if quickOpen {
            Color.clear.contentShape(Rectangle())
                .onTapGesture { quickOpen = false }
        }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { model.file }, set: model.openFile)) {
                if let library = model.library {
                    FolderContents(folder: library.root, model: model).id(library.id)
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 260)
            .allowsHitTesting(!quickOpen)
            .overlay { quickOpenBackdrop }
        } detail: {
            EditorView(editor: model.editor)
                .background(.background)
                .overlay {
                    if model.file == nil {
                        ContentUnavailableView(model.library == nil ? "没有可用的库" : "选择一篇笔记", systemImage: "doc.text")
                    }
                }
                .allowsHitTesting(!quickOpen)
                .overlay { quickOpenBackdrop }
                .overlay {
                    if quickOpen {
                        LinkPicker(model: model, quick: true, isPresented: $quickOpen)
                            .frame(maxWidth: 560, maxHeight: 432)
                            .background {
                                RoundedRectangle(cornerRadius: 14)
                                    .fill(.regularMaterial)
                                    .strokeBorder(.separator, lineWidth: 0.5)
                                    .shadow(color: .black.opacity(0.16), radius: 16, y: 6)
                            }
                            .padding(20)
                    }
                }
                .navigationTitle(model.file?.deletingPathExtension().lastPathComponent ?? "Facet")
                .navigationSubtitle(model.file == nil ? "" : model.editable ? (model.modified ? "已修改" : "") : "只读")
                .toolbar {
                    ToolbarItemGroup(placement: .navigation) {
                        Button("后退", systemImage: "chevron.left") { model.navigate(backwards: true) }
                            .keyboardShortcut("[").help("后退 (⌘[)").disabled(!model.canGoBack)
                        Button("前进", systemImage: "chevron.right") { model.navigate(backwards: false) }
                            .keyboardShortcut("]").help("前进 (⌘])").disabled(!model.canGoForward)
                    }
                    ToolbarItem(placement: .navigation) { libraryMenu }
                    ToolbarItemGroup {
                        Button("快速打开", systemImage: "magnifyingglass") { togglePicker($quickOpen) }
                            .keyboardShortcut("o").help("快速打开 (⌘O)")
                        Button("反向链接", systemImage: "link") { togglePicker($backlinks) }
                            .help("反向链接（\(model.backlinks.count)）").disabled(model.file == nil)
                            .popover(isPresented: $backlinks) {
                                LinkPicker(model: model, quick: false, isPresented: $backlinks)
                            }
                        Button("刷新", systemImage: "arrow.clockwise", action: model.refresh)
                            .help("刷新工作区").disabled(model.refreshing)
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
        .onChange(of: quickOpen || backlinks) { _, presented in
            guard !presented, model.file != nil else { return }
            let textView = model.editor.textView
            textView.window?.makeFirstResponder(textView)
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
}

private struct FolderContents: View {
    let folder: URL
    let model: BrowserModel
    @State private var expanded = Set<URL>()
    @State private var loadedRevision: Int?
    @State private var entries = [URL]()
    @State private var error: String?

    var body: some View {
        Group {
            if let error { Text(error).foregroundStyle(.secondary) }
            if loadedRevision != model.revision { ProgressView().onAppear(perform: load) }
            ForEach(entries, id: \.self) { url in
                if url.hasDirectoryPath {
                    DisclosureGroup(isExpanded: Binding(get: { expanded.contains(url) }, set: { value in
                        if value { expanded.insert(url) } else { expanded.remove(url) }
                    })) {
                        FolderContents(folder: url, model: model)
                    } label: {
                        Label(url.lastPathComponent, systemImage: "folder")
                    }
                } else {
                    Label(url.deletingPathExtension().lastPathComponent, systemImage: "doc.text")
                        .lineLimit(1).help(url.lastPathComponent).tag(url)
                }
            }
        }
        .onChange(of: model.file) { revealFile() }
    }

    private func revealFile() {
        guard let file = model.file, let child = entries.first(where: {
            $0.hasDirectoryPath && file.path.hasPrefix($0.path + "/")
        }) else { return }
        expanded.insert(child)
    }

    private func load() {
        loadedRevision = model.revision
        error = nil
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
            revealFile()
        } catch {
            entries = []
            self.error = error.localizedDescription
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
