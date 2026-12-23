import enum FloCore.RenderPlanner
import FloKit
import SwiftUI

// 标题栏与正文由不同的 SwiftUI 根视图托管，标签的位置要经窗口换算到工作区。
struct WorkspaceAnchor: NSViewRepresentable {
    private let view = NSView()

    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ nsView: NSView, context: Context) {}

    func contains(_ event: NSEvent) -> Bool {
        view.window === event.window && view.bounds.contains(view.convert(event.locationInWindow, from: nil))
    }

    var containsPointer: Bool {
        guard let window = view.window else { return false }
        return view.bounds.contains(view.convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    func inWorkspace(_ point: CGPoint) -> CGPoint? {
        guard let window = view.window else { return nil }
        let position = view.convert(CGPoint(x: point.x, y: view.bounds.height - point.y), to: nil)
        return CGPoint(x: position.x, y: window.contentLayoutRect.maxY - position.y)
    }
}

extension WorkspaceView {
    private func needsHeader(_ tab: WorkspaceDocument) -> Bool {
        model.windowWidth < 760 || model.companion != nil || tab.conflict || tab.pdf != nil || model.paper(for: tab) != nil
    }

    var modePicker: some View {
        let tab = model.active
        // 三个图标宽窄不一，固定宽度，切换模式时不会挤到相邻按钮。
        return Menu("文档模式", systemImage: tab.mode.symbol) {
            Picker("文档模式", selection: Binding(get: { tab.mode }, set: tab.setMode)) {
                ForEach(RenderPlanner.Mode.displayOrder, id: \.self) { mode in
                    Label(mode.title, systemImage: mode.symbol).tag(mode)
                }
            }.pickerStyle(.inline).labelsHidden()
        }
        .menuIndicator(.hidden).pointerStyle(.link).frame(width: 38)
        .help("文档模式：\(tab.mode.title)").accessibilityLabel("文档模式").accessibilityValue(tab.mode.title)
    }

    var tabBar: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                HStack(spacing: 4) {
                    ForEach(model.tabs.dropFirst()) { tab in label(tab) }
                }
            }
            .scrollIndicators(.never)
            .onChange(of: model.active.id, initial: true) {
                if model.file != nil { reader.scrollTo(model.activeTab.id) }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { _ in
                if model.file != nil { reader.scrollTo(model.activeTab.id) }
            }
        }
        // 左右常驻工具占 372 点，另为合并分屏和保存各留一个按钮位，避免编辑时标签跳动。
        // 工具栏给的宽度比窗口慢一步，写死宽度会在窗口大幅缩放后盖住两侧图标，所以允许压缩。
        .frame(minWidth: 100, maxWidth: max(100, model.windowWidth - 372 - 2 * 34), minHeight: 32, maxHeight: 32)
        .background(tabAnchor)
        .coordinateSpace(name: "tabs")
    }

    var panes: some View {
        Group {
            if let right = model.right {
                HSplitView {
                    pane(model.left)
                    pane(right)
                }
            } else {
                pane(model.left)
            }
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
        let part: String? = if let missing = tab.missingPart { missing.rawValue }
        else if let paper, model.tabs.contains(where: {
            $0 !== group && model.paper(for: $0.current)?.path == paper.path
        }) {
            if tab.pdf != nil { "PDF" }
            else if tab.path == paper.understanding { "理解" }
            else if tab.path == paper.original { "原文" }
            else { "笔记" }
        } else { nil }
        let label = part.map { title + " · " + $0 } ?? title
        let indicateDraft = model.autosave ? group.documents.contains(where: \.conflict) : group.modified
        let symbol = if paper != nil || tab.editable { "doc.text" }
                     else if tab.pdf != nil { "doc.richtext" }
                     else { "lock" }
        return Button {
            model.activate(tab)
            if paper != nil { paperMenu = group.id } else { dismissPaperMenu() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                Text(title).lineLimit(1).truncationMode(.tail).frame(maxWidth: 170)
                if let part { Text(part).interfaceFont(.caption).fontWeight(.medium).fixedSize() }
            }
            .padding(.trailing, 22)
            .foregroundStyle(active ? .primary : .secondary)
            .workspaceTab(background: .tint.opacity(active ? 0.14 : tab === model.companion ? 0.06 : 0))
        }
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? .isSelected : [])
        .help(label + "\n" + (tab.file?.path ?? ""))
        .accessibilityHint(paper == nil ? tab.path ?? title : "悬停或点击切换论文文档")
        .overlay(alignment: .trailing) {
            Button { model.close(tab) } label: {
                Image(systemName: indicateDraft ? "circle.fill" : "xmark")
                    .font(.caption2).frame(width: 28).frame(maxHeight: .infinity).contentShape(Rectangle())
            }.accessibilityLabel("关闭" + label).help(indicateDraft ? "修改尚未写入，点按关闭" : "关闭标签页")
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
                point = value.location
            }
            .onEnded { value in
                if let point = tabAnchor.inWorkspace(value.location), contentFrame.contains(point) {
                    model.split(tab, onRight: point.x >= contentFrame.midX)
                } else if let target = model.tabs.dropFirst().first(where: { tabFrames[$0.id]?.contains(value.location) == true }) {
                    model.move(group, to: target)
                }
            })
        .contextMenu {
            Button("在左侧分屏", systemImage: "rectangle.lefthalf.inset.filled") { model.split(tab, onRight: false) }
            Button("在右侧分屏", systemImage: "rectangle.righthalf.inset.filled") { model.split(tab, onRight: true) }
            if model.companion != nil { Button("合并分屏") { model.unsplit() } }
            Button("关闭标签页") { model.close(tab) }
        }
    }

    func dismissPaperMenu() {
        hoveredTab = nil
        paperMenu = nil
    }

    @ViewBuilder var paperSwitcher: some View {
        if let id = paperMenu, let frame = tabFrames[id], let origin = tabAnchor.inWorkspace(frame.origin),
           let group = model.tabs.first(where: { $0.id == id }),
           let paper = model.paper(for: group.current), model.picker == nil, drag == nil {
            GeometryReader { window in
                let width: CGFloat = paper.pdfs.count > 1 ? 252 : 184
                PaperSwitcher(paper: paper, tab: group, model: model, dismiss: dismissPaperMenu)
                    .frame(width: width)
                    .padding(.top, 5)
                    .background(paperAnchor)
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
            DocumentCompletion(path: path, study: study, model: today, browser: model, document: tab)
                .labelStyle(.titleAndIcon).controlSize(.regular)
                .tint(themes.active.palette.accent)
        }
    }

    @ViewBuilder private func floatingCompletion(_ tab: WorkspaceDocument) -> some View {
        if tab === model.active, !tab.findOpen, tab.pdfSearch == nil,
           let path = model.readingTarget(for: tab), let study = today.learning,
           let task = tab.scheduledTask(for: path, in: study) {
            let tasks = study.scheduledTasks(for: path, taskID: tab.taskID)
            GeometryReader { proxy in
                // 只在划线按钮出现在同一角落时让位，避免选中文字就闪动。
                let corner = CGRect(x: proxy.size.width - 190, y: proxy.size.height - 62, width: 190, height: 62)
                let covered = tab.highlightButton?.frame(in: proxy.size).intersects(corner) == true
                HStack(spacing: 0) {
                    TaskCompletion(task: task, model: today, browser: model)
                        .help(model.taskTitle(task)).padding(.horizontal, 12)
                    if tasks.count > 1 {
                        Divider().frame(height: 14)
                        Menu("切换待办", systemImage: "chevron.down") {
                            ForEach(tasks) { item in
                                Button {
                                    tab.selectedTaskID = item.id
                                } label: {
                                    if item.id == task.id { Label(model.taskTitle(item), systemImage: "checkmark") }
                                    else { Text(verbatim: model.taskTitle(item)) }
                                }
                            }
                        }
                        .labelStyle(.iconOnly).padding(.horizontal, 9).help("切换待办")
                    }
                }
                .buttonStyle(.plain).menuStyle(.borderlessButton).menuIndicator(.hidden)
                .fixedSize().interfaceFont(.callout).fontWeight(.medium)
                .foregroundStyle(.tint).tint(themes.active.palette.accent)
                .padding(.vertical, 6)
                .background(.regularMaterial, in: Capsule())
                .overlay { Capsule().strokeBorder(.separator) }
                .shadow(color: .black.opacity(0.12), radius: 4, y: 1)
                .padding(18)
                .opacity(covered ? 0 : 1).allowsHitTesting(!covered)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            }
        }
    }

    private func documentHeader(_ tab: WorkspaceDocument) -> some View {
        HStack {
            Text(tab.path ?? "").lineLimit(1).truncationMode(.middle)
            Spacer()
            if tab.conflict {
                Label("保存冲突", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                Button("另存副本…") { model.saveCopy(tab) }.controlSize(.small)
            } else if !model.autosave && tab.modified { Text("未保存") }
            if let pdf = tab.pdf {
                let sources = model.paperChoices(for: tab)
                if sources.count > 1 {
                    Menu(model.paper(for: tab) == nil ? "选择论文" : "关联论文") {
                        ForEach(sources, id: \.path) { paper in
                            let duplicate = sources.contains { $0.path != paper.path && $0.title == paper.title }
                            let title = duplicate ? "\(paper.title) · \(paper.path)" : paper.title
                            Button {
                                model.associate(tab, with: paper)
                            } label: {
                                if tab.paperPath == paper.path { Label(title, systemImage: "checkmark") }
                                else { Text(title) }
                            }
                        }
                    }.fixedSize().controlSize(.small)
                }
                PDFPageControl(tab: tab, count: pdf.pageCount)
            } else if !tab.editable { Text("只读") }
            if let paper = model.paper(for: tab), paper.original != nil || paper.understanding != nil || !paper.pdfs.isEmpty {
                PaperComparison(paper: paper, tab: tab, model: model)
            }
        }
        .interfaceFont(.callout).foregroundStyle(.secondary)
        .padding(.horizontal, 20)
        .workspaceHeader()
    }

    private func pane(_ tab: WorkspaceDocument) -> some View {
        VStack(spacing: 0) {
            if let part = tab.missingPart, let paper = model.paper(for: tab),
               let group = model.tabs.first(where: { $0.current === tab }) {
                MissingPaperPart(part: part, paper: paper, tab: group, model: model)
            } else if tab.file == nil {
                TodayView(model: today, browser: model, showingAgent: panel == .agent)
            } else {
                if needsHeader(tab) { documentHeader(tab) }
                if let pdf = tab.pdf {
                    PaperPDF(document: pdf, tab: tab)
                        .overlay { HighlightButton(tab: tab, browser: model) }
                        .overlay { floatingCompletion(tab) }
                        .overlay(alignment: .bottomTrailing) {
                            if let search = tab.pdfSearch {
                                PDFFindBar(search: search, tab: tab, document: pdf)
                                    .padding(.horizontal, 12).padding(.bottom, 8)
                            }
                        }
                    if tab.page == pdf.pageCount { completion(tab) }
                } else {
                    EditorView(editor: tab.editor) { completion(tab) }
                        .overlay { ReadingOverlay(tab: tab, browser: model) }
                        .overlay { floatingCompletion(tab) }
                        .onChange(of: model.reading, initial: true) { applyStyle(tab.editor) }
                        .onChange(of: themes.active) { applyStyle(tab.editor) }
                }
            }
        }
        .frame(minWidth: 376, maxWidth: .infinity, maxHeight: .infinity)
        .task(id: tab.highlightJump) {
            guard let id = tab.highlightJump else { return }
            await Task.yield()
            guard !Task.isCancelled, tab.highlightJump == id else { return }
            tab.revealHighlight(id)
            tab.highlightJump = nil
        }
        .overlay(alignment: .top) {
            if model.companion != nil, tab === model.active {
                Capsule().fill(.tint).frame(width: 44, height: 3).allowsHitTesting(false)
            }
        }
        .background {
            PaneFocus(model: model, today: today, tab: tab, panel: panelAnchor, paper: paperAnchor)
                .padding(.leading, model.showsSidebar && tab === model.left ? sidebarResizeInset : 0)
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
    let today: TodayModel
    let tab: WorkspaceDocument
    let panel, paper: WorkspaceAnchor

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown, .scrollWheel]) { [weak view] event in
            guard let view, let window = view.window, event.window === window else { return event }
            if (tab.highlightDelay != nil || tab.highlightButton != nil) &&
                (event.type != .leftMouseDown || !tab.highlightControl.contains(event)) {
                tab.dismissHighlight()
            }
            if event.type == .scrollWheel { return event }
            if event.type == .keyDown {
                // 在 Window 的默认关闭命令和编辑器之前处理，仅活动窗格接管本窗口的按键。
                guard tab === model.active, window.isKeyWindow, window.attachedSheet == nil,
                      !model.composingText else { return event }
                let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
                if event.keyCode == 48, flags.isEmpty || flags == .shift, let mode = model.picker {
                    let modes = PickerMode.allCases.filter { model.isNote || $0 == .notes || $0 == .fullText }
                    if let index = modes.firstIndex(of: mode) {
                        let step = flags == .shift ? -1 : 1
                        model.present(modes[(index + step + modes.count) % modes.count])
                    }
                    return nil
                }
                if tab.file == nil, today.review != nil, model.picker == nil,
                   (window.firstResponder as? NSTextView)?.isEditable != true,
                   today.handleReviewKey(event, flags: flags, browser: model) { return nil }
                if model.isPDF, model.picker == nil, flags == .command || flags == [.command, .shift],
                   event.charactersIgnoringModifiers?.lowercased() == "g" {
                    model.findNext(backwards: flags.contains(.shift))
                    return nil
                }
                if flags == .command || flags == [.command, .shift], event.charactersIgnoringModifiers == "+" {
                    model.resizeText(by: 1)
                    return nil
                }
                if flags == .command, let key = event.charactersIgnoringModifiers {
                    if key == "w" { model.closeCurrent(); return nil }
                    if let number = Int(key), (1...9).contains(number) {
                        model.selectTab(number: number)
                        return nil
                    }
                }
                if event.keyCode == 48, flags == .control || flags == [.control, .shift] {
                    model.cycleTab(backwards: flags.contains(.shift))
                    return nil
                }
                return event
            }
            if model.picker == nil, tab === model.companion,
               view.bounds.contains(view.convert(event.locationInWindow, from: nil)),
               !panel.contains(event), !paper.contains(event) {
                model.focus(tab)
            }
            if tab === model.active, model.isPDF, model.picker == nil, model.pdfMouseDown(event, tab: tab) { return nil }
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

private struct EditorView<Footer: View>: NSViewRepresentable {
    let editor: EditorController
    @ViewBuilder let footer: Footer
    @AppStorage(DefaultsKey.checkSpelling) private var checkSpelling = false
    @AppStorage(DefaultsKey.textReplacement) private var textReplacement = true

    func makeCoordinator() -> NSHostingView<Footer> {
        let view = NSHostingView(rootView: footer)
        view.sizingOptions = []
        view.frame.size = NSSize(width: 300, height: 44)
        return view
    }

    func makeNSView(context: Context) -> NSView {
        let host = Host()
        host.editor = editor
        host.addSubview(editor.scrollView)
        editor.scrollView.contentView.addSubview(context.coordinator)
        editor.textView.footer = context.coordinator
        // NSScrollView 默认只向辅助功能公开正文和滚动条。
        host.setAccessibilityChildren([editor.scrollView, context.coordinator])
        return host
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: NSHostingView<Footer>) {
        coordinator.removeFromSuperview()
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.rootView = footer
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
