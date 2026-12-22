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

struct DocumentCompletion: View {
    let path: String
    let study: Learning
    let model: TodayModel
    let browser: BrowserModel

    var document: WorkspaceDocument?

    var body: some View {
        if let status = study.documentStatus(path) {
            let primary = document?.pdf == nil && study.plan.canonical(path) == path
            let assigned = study.scheduledTask(for: path) != nil
            if document == nil || document?.pdf != nil || (primary && assigned) || document?.hasReadingContent == true {
                content(status, prominent: primary && assigned)
            }
        }
    }

    @ViewBuilder private func content(_ status: Learning.DocumentStatus, prominent: Bool) -> some View {
        switch status {
        case .unplanned, .assigned:
            let action = Button(status == .unplanned ? "标为已读" : "完成", systemImage: "checkmark.circle") {
                finish(status)
            }
            .pointerStyle(.link).fixedSize()
            .help(status == .unplanned ? "只记录这篇文档的阅读" : "完成这篇文档的今日待办")
            if prominent { action.buttonStyle(.borderedProminent) }
            else { action.buttonStyle(.bordered) }
        case .review:
            let grades = Menu("完成", systemImage: "checkmark.circle") {
                Text("本次复习自评")
                ForEach(Learning.Grade.allCases, id: \.self) { grade in
                    Button(grade.label) { finish(status, grade: grade) }
                }
            }.fixedSize().help("自评后完成今日复习")
            if prominent { grades.menuStyle(.button).buttonStyle(.borderedProminent) }
            else { grades }
        case .read, .completed:
            // 状态留在原按钮位置，避免连点时误跳到下一篇。
            Label(status == .read ? "已读完" : "已完成", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.secondary).frame(width: 280)
                .overlay(alignment: .trailing) {
                    if let next = study.nextDocument(after: path) {
                        Button("下一篇", systemImage: "arrow.right") { browser.resume(next.path) }
                            .buttonStyle(.bordered).pointerStyle(.link)
                            .help([next.status, next.title, next.path].compactMap { $0 }.joined(separator: "\n"))
                            .accessibilityHint(next.title)
                    }
                }
        }
    }

    private func finish(_ status: Learning.DocumentStatus, grade: Learning.Grade? = nil) {
        let title = study.link(path).title
        model.updateStudy(browser, grade == nil ? "完成 \(title)" : "为 \(title) 评分") { current in
            guard current.day == study.day else { throw FacetError("日期已更新，请重新确认。") }
            try current.finishDocument(path, status: status, grade: grade)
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
        browser.resume(task.path, line: task.point?.line)
    }

    private func enterStudy() {
        guard let point = task.point, point.block != nil, let index = browser.index else { return open() }
        do {
            let source = try index.excerpt(point)
            browser.open(source.path, line: source.line)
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
            RelatedTaskButton(source: study.link(task.path, point: task.point), model: model, menu: true, keepVisible: scheduled)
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
        if model.plan?.inProgress(task.path) == true, let position = browser.readingPosition(task.path) {
            parts.append(position)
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
                if point?.due == nil {
                    Button("完成", systemImage: "circle") {
                        if scheduled { model.complete(task, browser: browser) }
                        else { model.presentMaterial(task.path, browser: browser, finish: true, pointID: point?.id) }
                    }.labelStyle(.iconOnly).interfaceFont(.title3).frame(width: 18).pointerStyle(.link)
                        .help("完成此项，有其他知识点时先确认")
                } else {
                    Image(systemName: "arrow.clockwise").interfaceFont(.title3).frame(width: 18).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Button(action: open) { Text(verbatim: paper?.shortTitle ?? title) }
                            .buttonStyle(.plain).foregroundStyle(.primary).pointerStyle(.link).fontWeight(.medium).lineLimit(2)
                            .multilineTextAlignment(.leading).accessibilityLabel(title)
                            .help([title, task.path, task.article?.reason].compactMap { $0 }.joined(separator: "\n"))
                        if let study = model.learning {
                            StudyTag(path: task.path, point: point, study: study, browser: browser)
                        }
                    }
                    HStack(spacing: 10) {
                        let text = detail
                        if !text.isEmpty { Text(text).lineLimit(1).truncationMode(.middle) }
                        if let study = model.learning {
                            RelatedTaskButton(source: study.link(task.path, point: point), model: model)
                        }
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
                        StudyAnswer(answer: answer, advice: advice, browser: browser)
                        if let point, point.due != nil, scheduled {
                            HStack(spacing: 6) {
                                ForEach(Learning.Grade.allCases, id: \.self) { grade in
                                    Button(grade.label) {
                                        model.updateStudy(browser, "为 \(point.title) 评分") { try $0.rate(point.id, grade: grade) }
                                    }.pointerStyle(.link)
                                }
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
            }.padding(.leading, 30)
        }.padding(.vertical, 5).buttonStyle(.borderless)
        .modifier(StudyRowBackground(selected: false))
        .onChange(of: browser.revision) { if answer != nil { refreshPreview() } }
        .contextMenu { actions }
    }
}

struct StudyAnswer: View {
    typealias Excerpt = (path: String, line: Int?, text: String, truncated: Bool)
    let answer: Excerpt
    let advice: StudyPoint.Advice?
    let browser: BrowserModel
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
                        Button("打开全文") { browser.open(answer.path, line: answer.line) }.buttonStyle(.borderless)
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
