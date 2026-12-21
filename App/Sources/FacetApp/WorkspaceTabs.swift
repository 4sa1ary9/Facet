import enum FloCore.RenderPlanner
import FloKit
import SwiftUI

private extension RenderPlanner.Mode {
    var title: String {
        switch self {
        case .source: "源码"
        case .live: "实时"
        case .preview: "阅读"
        }
    }
}

// 标题栏与正文由不同的 SwiftUI 根视图托管，标签的位置要经窗口换算到工作区。
struct TabAnchor: NSViewRepresentable {
    private let view = NSView()

    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ nsView: NSView, context: Context) {}

    func inWorkspace(_ point: CGPoint) -> CGPoint? {
        guard let window = view.window else { return nil }
        let position = view.convert(CGPoint(x: point.x, y: view.bounds.height - point.y), to: nil)
        return CGPoint(x: position.x, y: window.contentLayoutRect.maxY - position.y)
    }
}

extension WorkspaceView {
    private func needsHeader(_ tab: WorkspaceDocument) -> Bool {
        windowWidth < 760 || model.companion != nil || tab.conflict || tab.pdf != nil || model.paper(for: tab) != nil
    }

    var dashboardButton: some View {
        Button { model.showDashboard(model.library) } label: {
            Image(systemName: "rectangle.grid.2x2")
                .foregroundStyle(.secondary).workspaceTab(background: Color.clear)
        }
        .buttonStyle(.plain).accessibilityLabel("控制台").help("控制台")
    }

    private var modeButton: some View {
        let tab = model.active
        let next: RenderPlanner.Mode = switch tab.mode {
        case .source: .live
        case .live: .preview
        case .preview: .source
        }
        return Button(tab.mode.title) { tab.setMode(next) }
            .buttonStyle(.bordered).controlSize(.small).fixedSize().pointerStyle(.link)
            .accessibilityLabel("文档模式").accessibilityValue(tab.mode.title)
            .help("点按切换到\(next.title)模式")
    }

    var tabBar: some View {
        HStack(spacing: 8) {
            if let home = model.tabs.first(where: { $0.current.file == nil }) {
                label(home)
            } else {
                dashboardButton
            }
            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    HStack(spacing: 4) {
                        ForEach(model.tabs.filter { $0.current.file != nil }) { tab in label(tab) }
                    }
                }
                .scrollIndicators(.never)
                .onChange(of: model.active.id, initial: true) { reader.scrollTo(model.activeTab.id) }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { _ in reader.scrollTo(model.activeTab.id) }
            }
            if model.isNote, !needsHeader(model.active) {
                completion(model.active)
            }
            if model.isNote { modeButton }
            if model.companion != nil {
                Button("合并分屏", systemImage: "rectangle") { model.unsplit() }
                    .labelStyle(.iconOnly).help("合并分屏，保留所有标签页")
            }
        }
        .buttonStyle(.borderless)
        // 居中的标签区两侧各留 160 pt，容纳窗口按钮和默认工具。
        .frame(width: max(250, windowWidth - 320), height: 32)
        .background(tabAnchor)
        .coordinateSpace(name: "tabs")
    }

    var panes: some View {
        HSplitView {
            pane(model.left)
            if let right = model.right { pane(right) }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("workspace")) } action: { contentFrame = $0 }
        .overlay {
            if let drag, let point = tabAnchor.inWorkspace(drag), contentFrame.contains(point) {
                let right = point.x >= contentFrame.midX
                Text(right ? "在右侧分屏" : "在左侧分屏")
                    .interfaceFont(.headline).padding(12).background(.regularMaterial, in: Capsule())
                    .frame(width: contentFrame.width / 2 - 16, height: contentFrame.height - 16)
                    .background(.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                    .overlay { RoundedRectangle(cornerRadius: 12).stroke(.tint, lineWidth: 2) }
                    .frame(maxWidth: .infinity, alignment: right ? .trailing : .leading)
                    .padding(.horizontal, 8).allowsHitTesting(false)
            }
        }
    }

    private func label(_ group: WorkspaceTab) -> some View {
        let tab = group.current
        let paper = model.paper(for: tab)
        let active = tab === model.active
        let title = paper?.title ?? model.title(of: tab)
        let dashboard = tab.file == nil
        let symbol = if dashboard { "rectangle.grid.2x2" }
                     else if paper != nil || tab.editable { "doc.text" }
                     else if tab.pdf != nil { "doc.richtext" }
                     else { "lock" }
        return Button {
            model.activate(tab)
            if paper != nil { paperMenu = group.id } else { dismissPaperMenu() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                if !dashboard { Text(title).lineLimit(1).truncationMode(.middle).frame(maxWidth: 170) }
            }
            .padding(.trailing, dashboard ? 0 : 22)
            .foregroundStyle(active ? .primary : .secondary)
            .workspaceTab(background: .tint.opacity(active ? 0.14 : tab === model.companion ? 0.06 : 0))
        }
        .accessibilityLabel(title)
        .accessibilityAddTraits(active ? .isSelected : [])
        .help(paper == nil ? tab.path ?? title : "")
        .accessibilityHint(paper == nil ? tab.path ?? title : "悬停或点击切换论文文档")
        .overlay(alignment: .trailing) {
            if !dashboard {
                Button { model.close(tab) } label: {
                    Image(systemName: group.modified ? "circle.fill" : "xmark")
                        .font(.caption2).frame(width: 28).frame(maxHeight: .infinity).contentShape(Rectangle())
                }.accessibilityLabel("关闭" + title).help(group.modified ? "有未保存的修改，点按关闭" : "关闭标签页")
            }
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside, paper != nil, drag == nil { hoveredTab = group.id }
            else if hoveredTab == group.id { hoveredTab = nil }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("tabs")) } action: { tabFrames[group.id] = $0 }
        .onDisappear {
            tabFrames.removeValue(forKey: group.id)
            if hoveredTab == group.id || paperMenu == group.id { dismissPaperMenu() }
        }
        .overlay {
            if let drag, tabFrames[group.id]?.contains(drag) == true {
                RoundedRectangle(cornerRadius: 7).stroke(.tint).allowsHitTesting(false)
            }
        }
        .simultaneousGesture(DragGesture(minimumDistance: 6, coordinateSpace: .named("tabs"))
            .updating($drag) { value, point, _ in
                if model.tabs.count > 1 { point = value.location }
            }
            .onEnded { value in
                if let point = tabAnchor.inWorkspace(value.location), contentFrame.contains(point) {
                    model.split(tab, onRight: point.x >= contentFrame.midX)
                } else if !dashboard, let target = model.tabs.first(where: {
                    $0.current.file != nil && tabFrames[$0.id]?.contains(value.location) == true
                }) {
                    model.move(group, to: target)
                }
            })
        .contextMenu {
            if model.tabs.count > 1 {
                Button("在左侧分屏", systemImage: "rectangle.lefthalf.inset.filled") { model.split(tab, onRight: false) }
                Button("在右侧分屏", systemImage: "rectangle.righthalf.inset.filled") { model.split(tab, onRight: true) }
            }
            if model.companion != nil { Button("合并分屏") { model.unsplit() } }
            if !dashboard || model.tabs.count > 1 { Button("关闭标签页") { model.close(tab) } }
        }
    }

    func dismissPaperMenu() {
        hoveredTab = nil
        paperMenu = nil
    }

    @ViewBuilder var paperSwitcher: some View {
        if let id = paperMenu, let frame = tabFrames[id], let origin = tabAnchor.inWorkspace(frame.origin),
           let group = model.tabs.first(where: { $0.id == id }),
           let paper = model.paper(for: group.current), !model.agentPage, model.picker == nil, drag == nil {
            GeometryReader { window in
                let width: CGFloat = paper.pdfs.count > 1 ? 252 : 184
                PaperSwitcher(paper: paper, tab: group, model: model, dismiss: dismissPaperMenu)
                    .frame(width: width)
                    .padding(.top, 5)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside { hoveredTab = id }
                        else if hoveredTab == id { hoveredTab = nil }
                    }
                    .frame(maxHeight: min(296, window.size.height - 8), alignment: .top)
                    .offset(x: min(max(6, origin.x + (frame.width - width) / 2), window.size.width - width - 6))
            }
        }
    }

    @ViewBuilder private func completion(_ tab: WorkspaceDocument) -> some View {
        if let path = model.readingTarget(for: tab), let study = today.learning {
            DocumentCompletion(path: path, study: study, model: today, browser: model)
                .labelStyle(.titleAndIcon).controlSize(.small)
        }
    }

    private func documentHeader(_ tab: WorkspaceDocument) -> some View {
        HStack {
            Text(tab.path ?? "").lineLimit(1).truncationMode(.middle)
            Spacer()
            if tab.conflict {
                Label("保存冲突", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                Button("另存副本…") { model.saveCopy(tab) }.controlSize(.small)
            } else if tab.modified { Text("未保存") }
            if let pdf = tab.pdf {
                let sources = model.paperChoices(for: tab)
                if sources.count > 1 {
                    Menu(model.paper(for: tab) == nil ? "选择论文" : "关联论文") {
                        ForEach(sources, id: \.path) { paper in
                            let duplicate = sources.contains { $0.path != paper.path && $0.title == paper.title }
                            let title = duplicate ? "\(paper.title) · \(paper.path)" : paper.title
                            Button {
                                model.focus(tab)
                                tab.paperPath = paper.path
                            } label: {
                                if tab.paperPath == paper.path { Label(title, systemImage: "checkmark") }
                                else { Text(title) }
                            }
                        }
                    }.fixedSize().controlSize(.small)
                }
                Stepper("第 \(tab.page) / \(pdf.pageCount) 页", value: Binding(get: { tab.page }, set: { tab.page = $0 }),
                        in: 1...pdf.pageCount).fixedSize().controlSize(.small)
            } else if !tab.editable { Text("只读") }
            if let paper = model.paper(for: tab), paper.original != nil || paper.understanding != nil || !paper.pdfs.isEmpty {
                PaperComparison(paper: paper, tab: tab, model: model)
            }
            completion(tab)
        }
        .interfaceFont(.callout).foregroundStyle(.secondary)
        .padding(.horizontal, 20)
        .workspaceHeader()
    }

    private func pane(_ tab: WorkspaceDocument) -> some View {
        VStack(spacing: 0) {
            if tab.file == nil {
                TodayView(model: today, browser: model)
            } else {
                if needsHeader(tab) { documentHeader(tab) }
                if let pdf = tab.pdf {
                    PaperPDF(document: pdf, tab: tab)
                } else {
                    EditorView(editor: tab.editor)
                        .onChange(of: model.reading, initial: true) { applyStyle(tab.editor) }
                        .onChange(of: themes.active) { applyStyle(tab.editor) }
                }
            }
        }
        .frame(minWidth: 376, maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .top) {
            if model.companion != nil, tab === model.active { Rectangle().fill(.tint).frame(height: 2) }
        }
        .background {
            PaneFocus(model: model, tab: tab)
                .padding(.leading, model.sidebarVisible && tab === model.left ? sidebarResizeInset : 0)
        }
        .id(tab.id)
    }

    private func applyStyle(_ editor: EditorController) {
        model.reading.apply(to: editor, theme: themes.active)
    }
}

// NSTextView 和表格会自己处理鼠标事件，在控件接收点击前选中对应的分栏。
private struct PaneFocus: NSViewRepresentable {
    let model: BrowserModel
    let tab: WorkspaceDocument

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak view] event in
            if let view, event.window === view.window, model.picker == nil, tab === model.companion,
               view.bounds.contains(view.convert(event.locationInWindow, from: nil)) {
                model.focus(tab)
            }
            return event
        }
        return view
    }

    final class Coordinator { var monitor: Any? }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func updateNSView(_ nsView: NSView, context: Context) {}
    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        if let monitor = coordinator.monitor { NSEvent.removeMonitor(monitor) }
    }
}

private struct EditorView: NSViewRepresentable {
    let editor: EditorController
    @AppStorage(DefaultsKey.checkSpelling) private var checkSpelling = false
    @AppStorage(DefaultsKey.textReplacement) private var textReplacement = true

    func makeNSView(context: Context) -> NSView {
        let host = Host()
        host.editor = editor
        host.addSubview(editor.scrollView)
        return host
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        let text = editor.textView
        if text.checksSpelling != checkSpelling { text.checksSpelling = checkSpelling }
        if text.isAutomaticTextReplacementEnabled != textReplacement { text.isAutomaticTextReplacementEnabled = textReplacement }
    }

    private final class Host: NSView {
        weak var editor: EditorController?
        override func layout() {
            super.layout()
            guard let editor, editor.scrollView.superview === self else { return }
            editor.scrollView.frame = bounds
            editor.layoutColumn()
        }
    }
}
