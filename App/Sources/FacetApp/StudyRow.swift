import FacetCore
import SwiftUI
import FloKit

struct StudyRowBackground: ViewModifier {
    let selected: Bool
    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: 7)
                    .fill(selected ? AnyShapeStyle(.tint.opacity(scheme == .dark ? 0.22 : 0.10)) :
                          AnyShapeStyle(.primary.opacity(hovering ? 0.065 : 0)))
            }
            .onHover { hovering = $0 }
    }
}

struct TodayTaskOptions: View {
    let task: StudyTask
    let model: TodayModel
    let browser: BrowserModel

    var body: some View {
        if task.point?.due == nil && task.point?.block == nil {
            Button("完成并记录用时…", systemImage: "clock") {
                model.presentMaterial(task.path, browser: browser, finish: true, pointID: task.point?.id)
            }
        }
        Button("退回候选区", systemImage: "arrow.uturn.backward") {
            model.updateStudy(browser, "退回候选区") { try $0.returnToCandidates(task) }
        }
        if let item = task.article {
            Menu("阅读安排", systemImage: "calendar.badge.clock") {
                // 与知识点合并的文章按整项改期，只有独立阅读能单独记录进度。
                Button("读到这里，明天继续", systemImage: "bookmark") {
                    model.change(item, to: .progress, browser: browser)
                }
                .disabled(task.point != nil)
                Button("明天再推荐") {
                    model.change(item, to: task.point == nil ? .unread : .tomorrow, browser: browser)
                }
                LaterReadingOptions(item: item, model: model, browser: browser)
            }
        } else {
            Label("阅读安排", systemImage: "calendar.badge.clock")
        }
    }
}

struct LaterReadingOptions: View {
    let item: PlannedReading
    let model: TodayModel
    let browser: BrowserModel

    var body: some View {
        let target = model.plan?.targets[item.path]
        Button("随机 3–7 天后再推荐") { change(.revisit) }
        if let target { Button("下次学 \(target.prefix { $0 != "/" }) 时再推荐") { change(.next) } }
        Button("同目录有新笔记时再推荐") { change(.similar) }.disabled(target == nil)
        Divider()
        Button("移除阅读安排", systemImage: "minus.circle") { change(.dismiss) }
    }

    private func change(_ action: PlannedReading.Action) {
        model.change(item, to: action, browser: browser)
    }
}

extension Learning.Grade {
    var label: String {
        switch self {
        case .again: "忘了"
        case .hard: "模糊"
        case .good: "记得"
        case .easy: "很熟"
        }
    }
}

extension BrowserModel {
    func continuationDetail(_ path: String, plan: ReadingPlan) -> String {
        let progress = readingPosition(path) ?? plan.lastSession(path).map { "上次读了 \($0) 分钟" }
        return progress.map { "继续读 · " + $0 } ?? "继续读"
    }

    func taskTitle(_ task: StudyTask) -> String {
        task.point?.title ?? papers.first { $0.path == task.path }?.title ?? notes[task.path]?.title ?? task.path
    }
}

struct GradeButtons: View {
    let task: StudyTask
    let model: TodayModel
    let browser: BrowserModel
    var fromDocument = false

    var body: some View {
        ForEach(Learning.Grade.allCases, id: \.self) { grade in
            Button(grade.label) { model.complete(task, browser: browser, grade: grade, fromDocument: fromDocument) }
                .pointerStyle(.link)
        }
    }
}

struct TaskCompletion: View {
    enum Panel { case grades, tasks }

    let task: StudyTask
    let tasks: [StudyTask]
    let tab: WorkspaceDocument
    let model: TodayModel
    let browser: BrowserModel

    var body: some View {
        // 按钮贴着窗口底部，系统菜单会上移盖住它，所以选项在按钮上方展开。点别处由 PaneFocus 收起。
        VStack(alignment: .trailing, spacing: 8) {
            if let panel = tab.completionPanel {
                Group {
                    switch panel {
                    case .grades: grades
                    case .tasks: choices
                    }
                }
                .interfaceFont(.callout)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 11))
                .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(.separator) }
                .shadow(color: .black.opacity(0.13), radius: 9, y: 4)
            }
            HStack(spacing: 0) {
                Button(title, systemImage: "checkmark.circle") {
                    if task.point?.due != nil { toggle(.grades) }
                    else { model.complete(task, browser: browser, fromDocument: true) }
                }
                .help(browser.taskTitle(task)).padding(.horizontal, 12)
                if tasks.count > 1 {
                    Divider().frame(height: 14)
                    Button("切换待办", systemImage: "chevron.up") { toggle(.tasks) }
                        .labelStyle(.iconOnly).padding(.horizontal, 9).help("切换待办")
                }
            }
            .buttonStyle(.plain).pointerStyle(.link).fixedSize().interfaceFont(.callout).fontWeight(.medium)
            .foregroundStyle(.tint).padding(.vertical, 6)
            .background(.regularMaterial, in: Capsule())
            .overlay { Capsule().strokeBorder(.separator) }
            .shadow(color: .black.opacity(0.12), radius: 4, y: 1)
        }
        .background(tab.completionControl)
    }

    private var title: String {
        if task.point?.block != nil { return "完成本题" }
        // 可切换时两种标题等宽，切换后按钮不变宽。
        return tasks.count > 1 ? "完成本篇" : "完成"
    }

    private func toggle(_ panel: Panel) {
        tab.completionPanel = tab.completionPanel == panel ? nil : panel
    }

    private var grades: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("本次复习自评").foregroundStyle(.secondary)
            HStack(spacing: 6) { GradeButtons(task: task, model: model, browser: browser, fromDocument: true) }
                .buttonStyle(.bordered)
        }
        .padding(12)
    }

    private var choices: some View {
        VStack(spacing: 2) {
            ForEach(tasks) { item in
                let selected = item.id == task.id
                Button {
                    tab.selectedTaskID = item.id
                    tab.completionPanel = nil
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "checkmark").foregroundStyle(.tint).opacity(selected ? 1 : 0)
                        Text(verbatim: browser.taskTitle(item)).lineLimit(2).multilineTextAlignment(.leading)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8).padding(.vertical, 6).contentShape(Rectangle())
                }
                .modifier(StudyRowBackground(selected: selected))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .buttonStyle(.plain).pointerStyle(.link).padding(5).frame(maxWidth: 380)
    }
}

struct DocumentCompletion: View {
    let path: String
    let study: Learning
    let model: TodayModel
    let browser: BrowserModel
    let document: WorkspaceDocument

    var body: some View {
        if study.scheduledTasks(for: path, taskID: document.taskID).isEmpty,
           document.pdf != nil || document.hasReadingContent, let status = study.documentStatus(path) {
            content(status).padding(.vertical, document.pdf == nil ? 0 : 8)
        }
    }

    @ViewBuilder private func content(_ status: Learning.DocumentStatus) -> some View {
        if status == .unplanned {
            Button("标为已读", systemImage: "checkmark.circle") {
                model.updateStudy(browser, "读完 \(study.link(path).title)") { current in
                    guard current.day == study.day, current.scheduledTasks(for: path, taskID: document.taskID).isEmpty
                    else { throw FacetError("学习安排已更新，请重新确认。") }
                    try current.finishDocument(path, status: status)
                }
            }
            .buttonStyle(.bordered).pointerStyle(.link).fixedSize().help("只记录这篇文档的阅读")
        } else if status == .read || status == .completed {
            Label(status == .read ? "已读完" : "已完成", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.secondary).frame(width: 280)
                .overlay(alignment: .trailing) {
                    if let next = study.nextDocument(after: path) {
                        Button("下一篇", systemImage: "arrow.right") { browser.resume(next.path, taskID: next.id) }
                            .buttonStyle(.bordered).pointerStyle(.link)
                            .help([next.status, next.title, next.path].compactMap { $0 }.joined(separator: "\n"))
                            .accessibilityHint(next.title)
                    }
                }
        }
    }
}

struct StudyRow: View {
    let task: StudyTask
    let model: TodayModel
    let browser: BrowserModel
    @State private var answer: StudyAnswer.Excerpt?

    private var scheduled: Bool {
        task.article != nil || model.learning?.selected.contains(where: { $0.id == task.id }) == true
    }

    private func open() {
        browser.resume(task.path, line: task.point?.line, taskID: task.id)
    }

    private func enterStudy() {
        guard let point = task.point, point.block != nil, let index = browser.index else { return open() }
        do {
            let source = try index.excerpt(point)
            browser.resume(source.path, line: source.line, taskID: task.id)
        } catch { browser.message = error.localizedDescription }
    }

    private func togglePreview() {
        if answer != nil { answer = nil; return }
        refreshPreview()
    }

    private func refreshPreview() {
        guard let index = browser.index else { return }
        let line = model.plan?.inProgress(task.path) == true ? browser.readingLines[task.path] : nil
        do { answer = try index.excerpt(task, readingLine: line) }
        catch { browser.message = error.localizedDescription }
    }

    @ViewBuilder private var actions: some View {
        if scheduled {
            TodayTaskOptions(task: task, model: model, browser: browser)
            Divider()
        }
        if let study = model.learning {
            RelatedTaskButton(source: study.link(task.path, point: task.point), model: model, keepVisible: scheduled)
        }
        Button("设为参考资料…", systemImage: "pin") { model.presentMaterial(task.path, browser: browser) }
        FavoriteButton(browser: browser, id: task.point?.id ?? task.path)
    }

    private var detail: String {
        var parts = [String]()
        if let point = task.point {
            let topic = point.topic.split(separator: "/").dropFirst().joined(separator: "/")
            if !topic.isEmpty { parts.append(topic) }
        }
        if let plan = model.plan, task.stage(in: plan) == .ongoing {
            parts.append(browser.continuationDetail(task.path, plan: plan))
        }
        if task.minutes > 0 { parts.append("\(task.minutes) 分钟") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        let point = task.point
        let paper = point == nil ? browser.papers.first { $0.path == task.path } : nil
        let title = point?.title ?? paper?.title ?? browser.notes[task.path]?.title ?? task.path
        let advice = point?.advice
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        if let plan = model.plan { StageIcon(stage: task.stage(in: plan)) }
                        Button(action: open) { Text(verbatim: paper?.shortTitle ?? title) }
                            .buttonStyle(.plain).foregroundStyle(.primary).pointerStyle(.link).fontWeight(.medium).lineLimit(2)
                            .multilineTextAlignment(.leading).accessibilityLabel(title)
                            .help([title, task.path, task.article?.reason].compactMap { $0 }.joined(separator: "\n"))
                        if let study = model.learning {
                            StudyTag(path: task.path, point: point, study: study, browser: browser)
                        }
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        let text = detail
                        if let plan = model.plan { StageTag(stage: task.stage(in: plan)) }
                        if !text.isEmpty { Text(text).lineLimit(1).truncationMode(.middle) }
                    }.interfaceFont(.callout).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
                let disclosure = answer == nil ? "展开学习重点" : "收起学习重点"
                Button(action: togglePreview) {
                    Image(systemName: answer == nil ? "chevron.down" : "chevron.up")
                        .foregroundStyle(.secondary).frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain).pointerStyle(.link).accessibilityLabel(disclosure).help(disclosure)
                Button("进入学习", action: enterStudy)
                    .pointerStyle(.link).fixedSize().help(point?.block != nil ? "定位到题目对应的答案" : "打开学习笔记")
                Menu("学习操作", systemImage: "ellipsis.circle") { actions }
                    .labelStyle(.iconOnly).menuIndicator(.hidden).pointerStyle(.link).help("学习操作")
            }
            Group {
                if task.article != nil, point?.due != nil {
                    Text("评分后同时完成阅读安排").interfaceFont(.caption).foregroundStyle(.secondary)
                }
                if let advice { Text(verbatim: advice.question) }
                if let answer {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("学习重点", systemImage: "text.book.closed").interfaceFont(.headline)
                        StudyAnswer(answer: answer, advice: advice, browser: browser, taskID: task.id)
                        if let point, point.due != nil, scheduled {
                            HStack(spacing: 6) {
                                GradeButtons(task: task, model: model, browser: browser)
                            }.buttonStyle(.bordered)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.vertical, 14)
                    .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
                }
                if let point, !point.pins.isEmpty {
                    DisclosureGroup("参考资料 · \(point.pins.count)") {
                        ForEach(point.pins.sorted(), id: \.self) { path in
                            HStack {
                                Button(browser.notes[path]?.title ?? path) { browser.resume(path) }.help(path)
                                Spacer()
                                Button("解除关联") {
                                    model.updateStudy(browser, "解除参考资料关联", undoable: false) {
                                        try $0.updatePins(path, from: [point.id], to: [])
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }.padding(.vertical, 5).buttonStyle(.borderless)
        // 悬停底色向两侧各留 6 pt，内容仍与分隔线对齐。
        .padding(.horizontal, 6).modifier(StudyRowBackground(selected: false)).padding(.horizontal, -6)
        .onChange(of: browser.revision) { if answer != nil { refreshPreview() } }
        .contextMenu { actions }
    }
}

struct StudyAnswer: View {
    typealias Excerpt = (path: String, line: Int?, text: String, truncated: Bool)
    let answer: Excerpt
    let advice: StudyPoint.Advice?
    let browser: BrowserModel
    let taskID: String
    @State private var clipped = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let advice {
                ForEach(advice.keyPoints.indices, id: \.self) { i in
                    Text(verbatim: "• " + advice.keyPoints[i]).fontWeight(.medium)
                }
                Divider()
            }
            if answer.text.isEmpty {
                Text("这篇笔记暂无正文。").foregroundStyle(.secondary)
            } else {
                StudyPreview(text: answer.text, path: answer.path, browser: browser, clipped: $clipped)
                    .id(answer.text).fixedSize(horizontal: false, vertical: true)
                if answer.truncated || clipped {
                    HStack {
                        Text("…").foregroundStyle(.secondary)
                        Button("打开全文") { browser.resume(answer.path, line: answer.line, taskID: taskID) }.buttonStyle(.borderless)
                    }
                }
            }
        }
    }
}

struct StudyPreview: NSViewRepresentable {
    let text: String
    let path: String?
    let browser: BrowserModel
    var clipped: Binding<Bool>?
    private var themes = ThemeChoice()

    func makeCoordinator() -> EditorController {
        let editor = EditorController(isExcerpt: true)
        editor.topInset = 0
        editor.textView.isEditable = false
        editor.textView.checksSpelling = false
        editor.scrollView.drawsBackground = false
        editor.scrollView.hasVerticalScroller = clipped != nil
        editor.setMode(.preview)
        editor.onLinkClick = { [weak browser, path] click in browser?.follow(click, from: path) }
        editor.openImageFile = { [weak browser] in browser?.openAttachment($0) }
        editor.resolveImage = { [weak browser, path] click in
            guard let path, let index = browser?.index, let target = try? index.resolve(click.markup, from: path).path else { return nil }
            return try? index.fileURL(for: target)
        }
        editor.load(text)
        return editor
    }

    func makeNSView(context: Context) -> PreviewHost {
        let host = PreviewHost()
        host.editor = context.coordinator
        if let clipped { host.onClip = { clipped.wrappedValue = $0 } }
        host.addSubview(context.coordinator.scrollView)
        // 公式异步渲染后可能多出一行，需要重新量高。
        NotificationCenter.default.addObserver(host, selector: #selector(PreviewHost.remeasure),
                                               name: NSView.frameDidChangeNotification, object: context.coordinator.textView)
        return host
    }

    func updateNSView(_ view: PreviewHost, context: Context) {
        let style = browser.reading
        guard view.theme != themes.active || view.style != style else { return }
        view.theme = themes.active
        view.style = style
        style.apply(to: context.coordinator, theme: themes.active, excerpt: true)
        view.measuredWidth = nil
        view.needsLayout = true
    }

    final class PreviewHost: NSView {
        var editor: EditorController!
        var theme: NoteTheme?
        var style: ReadingStyle?
        var onClip: ((Bool) -> Void)?
        var measuredWidth: CGFloat?
        private var clipped: Bool?
        private var height: CGFloat = 80
        override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: height) }

        @objc func remeasure() { needsLayout = true }

        override func layout() {
            super.layout()
            guard bounds.width > 0 else { return }
            editor.scrollView.frame = bounds
            if measuredWidth != bounds.width {
                measuredWidth = bounds.width
                editor.layoutColumn()
                editor.ensureFullLayout()
            }
            let measured = ceil(editor.textView.contentHeight() ?? 20) + 6
            let next = onClip == nil ? measured : min(360, measured)
            if clipped != (measured > next) {
                clipped = measured > next
                DispatchQueue.main.async { [weak self] in self?.onClip?(measured > next) }
            }
            if next != height {
                height = next
                invalidateIntrinsicContentSize()
            }
        }
    }
}
