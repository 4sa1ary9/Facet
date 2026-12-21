import FacetCore
import SwiftUI
import FloKit

struct MaterialSheet: View {
    let request: MaterialRequest
    let model: TodayModel
    let browser: BrowserModel
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var chosen = Set<String>()
    @State private var duration = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(request.finish ? (request.pointID == nil ? "读完并确认知识点" : "确认学过的知识点") : "设为参考资料").interfaceFont(.title3).bold()
            Text(verbatim: browser.notes[request.id]?.title ?? request.id).interfaceFont(.headline).lineLimit(2).help(request.id)
            if request.finish && request.pointID == nil {
                Text("只勾选这次确实学会的知识点。已加入今日待办的其他任务请分别完成。").interfaceFont(.callout).foregroundStyle(.secondary)
            } else if !request.finish {
                Text("学到所选知识点时，可从「参考资料」打开这篇笔记。不会加入候选或待办。")
                    .interfaceFont(.callout).foregroundStyle(.secondary)
            }
            TextField("在全部知识点中搜索标题、库或路径", text: $search).textFieldStyle(.roundedBorder)
            if let study = model.learning {
                let points = study.points.values.filter { point in
                    if request.finish && (point.due != nil || request.separate.contains(point.id)) { return false }
                    if !request.finish && point.path == request.id && point.block == nil && !request.initial.contains(point.id) { return false }
                    if search.isEmpty { return request.suggested.contains(point.id) || chosen.contains(point.id) }
                    return (point.title + point.path).localizedCaseInsensitiveContains(search)
                }.sorted { (request.initial.contains($0.id) ? 0 : 1, $0.id) < (request.initial.contains($1.id) ? 0 : 1, $1.id) }
                List(points) { point in
                    Toggle(isOn: Binding(get: { chosen.contains(point.id) }, set: { enabled in
                        if enabled { chosen.insert(point.id) } else { chosen.remove(point.id) }
                    })) {
                        VStack(alignment: .leading) {
                            HStack {
                                Text(verbatim: point.title).interfaceFont(.body).lineLimit(1)
                                StudyTag(path: point.path, point: point, study: study, browser: browser)
                            }
                            Text(point.path).interfaceFont(.caption).foregroundStyle(.secondary)
                        }
                    }
                }.overlay {
                    if points.isEmpty {
                        Text(search.isEmpty ? "没有直接相关的知识点，可搜索其他内容。" : "没有匹配的知识点")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if request.canRecordTime {
                HStack {
                    Text("本次用时")
                    TextField("选填", text: $duration).frame(width: 56)
                        .accessibilityLabel("本次用时，分钟，选填")
                    Text("分钟")
                    Text("用于估算以后同类任务的时间").interfaceFont(.callout).foregroundStyle(.secondary)
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Text("已选 \(chosen.count) 项").foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(request.finish && request.pointID == nil && chosen.isEmpty ? "只记录读完" : "确认", action: save)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 480, height: 480).padding()
        .onAppear {
            chosen = request.finish && request.pointID == nil
                ? request.initial.filter { model.learning?.points[$0]?.path == request.id }
                : request.initial
        }
    }

    private func save() {
        let input = duration.trimmingCharacters(in: .whitespacesAndNewlines)
        let minutes = Int(input)
        guard input.isEmpty || minutes != nil else { error = "请填写整数分钟，或留空。"; return }
        do {
            try model.updateStudy(browser.index) { try $0.confirm(request, chosen: chosen, actualMinutes: minutes) }
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

struct ReadingSection: View {
    @Bindable var model: TodayModel
    let browser: BrowserModel
    let now: Date
    @AppStorage(DefaultsKey.historyDays) private var historyDays = 0
    private var day: String { localDay(now) }

    var body: some View {
        Group {
            todayTasks.dashboardCard()
            if let study = model.learning {
                if !study.conflicts.isEmpty {
                    DisclosureGroup("已暂停 \(study.conflicts.count) 个 ID 重复的知识点") {
                        ForEach(study.conflicts.keys.sorted(), id: \.self) { id in
                            Text(id).fontWeight(.medium)
                            ForEach((study.conflicts[id] ?? []).sorted(), id: \.self) { path in
                                Button(path) { browser.open(path) }.buttonStyle(.borderless)
                            }
                        }
                    }.dashboardCard()
                }
                CandidateSection(study: study, model: model, browser: browser, change: change)
                    .id(study.day).dashboardCard()
                let later = study.later
                if !later.isEmpty {
                    DisclosureGroup("后续阅读 · \(later.count)") { laterRows(later) }.dashboardCard()
                }
                let dates = Set(study.history.keys).union(study.readingHistory.keys).sorted(by: >)
                    .prefix(historyDays > 0 ? historyDays : Int.max)
                DisclosureGroup("学习记录 · \(dates.count) 天") {
                    if dates.isEmpty {
                        Text("读完文章、学完知识点或完成复习后，记录会显示在这里。").foregroundStyle(.secondary)
                    }
                    ForEach(dates, id: \.self) { date in
                        Text(date).interfaceFont(.headline)
                        ForEach((study.readingHistory[date] ?? []).sorted(), id: \.self) { file in
                            if let path = study.plan.targets[file] {
                                HStack {
                                    articleLink(path).buttonStyle(.borderless)
                                    if let session = study.plan.session(on: date, file: file) {
                                        if session.action == .progress {
                                            Text(session.minutes.map { "读了一部分 · \($0) 分钟" } ?? "读了一部分")
                                                .foregroundStyle(.secondary)
                                        } else if let minutes = session.actualMinutes {
                                            Text("\(minutes) 分钟").foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            } else { Text(file + " · 暂未找到").foregroundStyle(.secondary) }
                        }
                        ForEach((study.history[date] ?? []).sorted(), id: \.self) { id in
                            if let point = study.points[id] {
                                HStack {
                                    Button(point.title) { browser.open(point.path, line: point.line) }
                                        .buttonStyle(.borderless).pointerStyle(.link)
                                    if point.block == nil, let minutes = study.actualMinutes(on: date, path: point.path) {
                                        Text("\(minutes) 分钟").foregroundStyle(.secondary)
                                    }
                                }
                            } else { Text(id + " · 暂未找到").foregroundStyle(.secondary) }
                        }
                    }
                }.dashboardCard()
            }
        }
    }

    private var todayTasks: some View {
        let handwrittenDone = model.handwritten.count(where: \.done)
        let pending = model.handwritten.count - handwrittenDone
        let tasks = model.learning?.today ?? []
        let groups = model.learning.map { study in Dictionary(grouping: tasks) { $0.stage(in: study.plan) } } ?? [:]
        let single = model.handwritten.isEmpty && groups.count == 1 ? groups.keys.first : nil
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("今日待办").interfaceFont(.title3).fontWeight(.semibold)
                        let count = tasks.count + pending
                        if count > 0 {
                            Text(single.map { "\($0.rawValue) \(count) 项" } ?? "\(count) 项")
                                .foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                    .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
                    if let study = model.learning, let summary = studySummary(study) {
                        Text(summary).interfaceFont(.callout).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                Spacer(minLength: 0)
                StudyBudget(model: model)
                    .fixedSize().controlSize(.small).foregroundStyle(.secondary)
            }
            if !model.handwritten.isEmpty {
                let detail = handwrittenDone == 0 ? "\(pending) 项" : "\(pending) 项待办 · 已完成 \(handwrittenDone) 项"
                taskGroup("手写计划", detail) { handwrittenRows }
            }
            ForEach(StudyTask.Stage.allCases, id: \.self) { stage in
                if let items = groups[stage] {
                    let minutes = items.reduce(0) { $0 + $1.minutes }
                    taskGroup(single == nil ? stage.rawValue : nil, "\(items.count) 项 · 约 \(minutes) 分钟") {
                        ForEach(items) { task in
                            if task.id != items.first?.id { Divider().padding(.leading, 30) }
                            StudyRow(task: task, model: model, browser: browser)
                        }
                    }
                }
            }
        }
    }

    private func studySummary(_ study: Learning) -> String? {
        let minutes = study.planned
        if minutes > 0 {
            return study.spent == 0 ? "预计学习 \(minutes) 分钟" : "已学约 \(study.spent) 分钟，还需约 \(minutes) 分钟"
        }
        if study.spent > 0 { return "今天已学约 \(study.spent) 分钟" }
        return model.handwritten.isEmpty ? "可从候选区加入今天想学的内容。" : nil
    }

    @ViewBuilder
    private func taskGroup(_ title: String?, _ detail: String, @ViewBuilder content: () -> some View) -> some View {
        Divider()
        VStack(alignment: .leading, spacing: 6) {
            if let title {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title).interfaceFont(.headline)
                    Text(detail).interfaceFont(.callout).foregroundStyle(.secondary).monospacedDigit()
                }
                .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
            }
            content()
        }
    }

    private var handwrittenRows: some View {
        ForEach(model.handwritten.indices, id: \.self) { i in
            let row = model.handwritten[i]
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: row.done ? "checkmark.circle.fill" : "circle").frame(width: 18).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 3) {
                    if let target = row.target, let path = target.path {
                        Button(row.text) { browser.open(path, line: target.line) }.buttonStyle(.borderless)
                    } else { Text(verbatim: row.text) }
                    if !row.notes.isEmpty {
                        Text(verbatim: row.notes.joined(separator: "\n")).interfaceFont(.callout).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func articleLink(_ path: String, reason: String? = nil) -> some View {
        let paper = browser.papers.first { $0.path == path }
        let title = paper?.title ?? browser.notes[path]?.title ?? path
        return Button(paper?.shortTitle ?? title) { browser.resume(path) }
            .pointerStyle(.link).help([title, path, reason].compactMap { $0 }.joined(separator: "\n"))
            .accessibilityLabel(title).accessibilityHint(reason ?? "")
    }

    private func laterRows(_ items: [PlannedReading]) -> some View {
        ForEach(items) { item in
            if item.path != items.first?.path { Divider() }
            let target = model.plan?.targets[item.path]
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    if let target, let study = model.learning {
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            articleLink(target, reason: item.reason).buttonStyle(.plain).fontWeight(.medium).lineLimit(2)
                            StudyTag(path: target, study: study, browser: browser)
                        }
                        Text(readingDetail(item, target: target))
                            .foregroundStyle(.secondary).interfaceFont(.callout).lineLimit(1).truncationMode(.middle)
                    } else { Text(item.path).lineLimit(2).help(item.path) }
                }.frame(maxWidth: .infinity, alignment: .leading)
                if let target {
                    Button("进入学习") { browser.resume(target) }.pointerStyle(.link)
                } else { Text("文件已移走").foregroundStyle(.secondary) }
                Menu("阅读安排", systemImage: "ellipsis.circle") {
                    if let target { Button("设为参考资料…") { model.presentMaterial(target, browser: browser) } }
                    Button("放入候选区") { change(item, .add) }
                    LaterReadingOptions(item: item, model: model, browser: browser)
                }.labelStyle(.iconOnly).menuIndicator(.hidden).pointerStyle(.link).help("阅读安排")
            }.padding(.vertical, 5).buttonStyle(.borderless)
        }
    }

    private func readingDetail(_ item: PlannedReading, target path: String) -> String {
        var details = [String]()
        if item.action == .next { details.append("下次学习时推荐") }
        else if item.day != day { details.append(item.day) }
        if let line = browser.readingLines[path] { details.append("读到第 \(line + 1) 行") }
        if details.isEmpty { details.append(item.reason) }
        return details.joined(separator: " · ")
    }

    private func change(_ item: PlannedReading, _ action: PlannedReading.Action) {
        model.change(item, to: action, browser: browser)
    }
}

struct TodayTaskOptions: View {
    let task: StudyTask
    let model: TodayModel
    let browser: BrowserModel

    var body: some View {
        Button("退回候选区", systemImage: "arrow.uturn.backward") {
            if let item = task.article {
                model.change(item, to: .add, browser: browser)
            } else {
                do { try model.updateStudy(browser.index) { try $0.returnToCandidates(task.id) } }
                catch { browser.message = error.localizedDescription }
            }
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

private struct LaterReadingOptions: View {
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

private extension Learning.Grade {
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

    var body: some View {
        if let status = study.documentStatus(path) {
            switch status {
            case .unplanned, .assigned:
                Button(status == .unplanned ? "读完" : "完成", systemImage: "checkmark.circle") {
                    finish(status)
                }
                .buttonStyle(.borderedProminent).pointerStyle(.link)
                .fixedSize()
                .help(status == .unplanned ? "只记录这篇文档的阅读" : "完成这篇文档的今日待办")
            case .review:
                Menu("完成", systemImage: "checkmark.circle") {
                    Text("本次复习自评")
                    ForEach(Learning.Grade.allCases, id: \.self) { grade in
                        Button(grade.label) { finish(status, grade: grade) }
                    }
                }.fixedSize().help("自评后完成今日复习")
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
    }

    private func finish(_ status: Learning.DocumentStatus, grade: Learning.Grade? = nil) {
        do {
            try model.updateStudy(browser.index) { current in
                guard current.day == study.day else { throw FacetError("日期已更新，请重新确认。") }
                try current.finishDocument(path, status: status, grade: grade)
            }
        } catch { browser.message = error.localizedDescription }
    }
}

struct StudyRow: View {
    let task: StudyTask
    let model: TodayModel
    let browser: BrowserModel
    @State private var answer: (path: String, line: Int?, text: String)?

    private var scheduled: Bool {
        task.article != nil || model.learning?.selected.contains(where: { $0.id == task.id }) == true
    }

    private func open() {
        if let point = task.point { browser.open(point.path, line: point.line) }
        else { browser.resume(task.path) }
    }

    private func enterStudy() {
        guard let point = task.point, point.block != nil, let index = browser.index else { return open() }
        do {
            let source = try answer ?? index.excerpt(point)
            browser.open(source.path, line: source.line)
        } catch { browser.message = error.localizedDescription }
    }

    private func togglePreview() {
        if answer != nil { answer = nil; return }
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
        } else if model.plan?.inProgress(task.path) == true, let line = browser.readingLines[task.path] {
            parts.append("读到第 \(line + 1) 行")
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
                        model.presentMaterial(task.path, browser: browser, finish: true, pointID: point?.id)
                    }.labelStyle(.iconOnly).interfaceFont(.title3).frame(width: 18).pointerStyle(.link)
                        .help(point == nil ? "读完并确认知识点" : "学完并确认知识点")
                } else {
                    Image(systemName: "arrow.clockwise").interfaceFont(.title3).frame(width: 18).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Button(action: open) { Text(verbatim: paper?.shortTitle ?? title) }
                            .buttonStyle(.plain).pointerStyle(.link).fontWeight(.medium).lineLimit(2)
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
                        if let advice {
                            ForEach(advice.keyPoints.indices, id: \.self) { i in
                                Text(verbatim: "• " + advice.keyPoints[i]).fontWeight(.medium)
                            }
                            Divider()
                        }
                        if answer.text.isEmpty {
                            Text("这篇笔记暂无正文。").foregroundStyle(.secondary)
                        } else {
                            StudyPreview(text: answer.text, path: answer.path, browser: browser)
                                .id(answer.text).fixedSize(horizontal: false, vertical: true)
                        }
                        if let point, point.due != nil, scheduled {
                            HStack(spacing: 6) {
                                ForEach(Learning.Grade.allCases, id: \.self) { grade in
                                    Button(grade.label) {
                                        do {
                                            try model.updateStudy(browser.index) { try $0.rate(point.id, grade: grade) }
                                        } catch { browser.message = error.localizedDescription }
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
                                    do {
                                        try model.updateStudy(browser.index) { try $0.updatePins(path, from: [point.id], to: []) }
                                    } catch { browser.message = error.localizedDescription }
                                }
                            }
                        }
                    }
                }
            }.padding(.leading, 30)
        }.padding(.vertical, 5).buttonStyle(.borderless)
        .onChange(of: browser.revision) { answer = nil }
        .contextMenu { actions }
    }
}

struct StudyPreview: NSViewRepresentable {
    let text: String
    let path: String
    let browser: BrowserModel
    private var themes = ThemeChoice()

    func makeCoordinator() -> EditorController {
        let editor = EditorController(isExcerpt: true)
        editor.topInset = 0
        editor.textView.isEditable = false
        editor.textView.checksSpelling = false
        editor.scrollView.drawsBackground = false
        editor.setMode(.preview)
        editor.onLinkClick = { [weak browser, path] click in browser?.follow(click, from: path) }
        editor.openImageFile = { [weak browser] in browser?.openAttachment($0) }
        editor.resolveImage = { [weak browser, path] click in
            guard let index = browser?.index, let target = try? index.resolve(click.markup, from: path).path else { return nil }
            return try? index.fileURL(for: target)
        }
        editor.load(text)
        return editor
    }

    func makeNSView(context: Context) -> PreviewHost {
        let host = PreviewHost()
        host.editor = context.coordinator
        host.addSubview(context.coordinator.scrollView)
        return host
    }

    func updateNSView(_ view: PreviewHost, context: Context) {
        let style = browser.reading
        guard view.theme != themes.active || view.style != style else { return }
        view.theme = themes.active
        view.style = style
        style.apply(to: context.coordinator, theme: themes.active, excerpt: true)
        view.needsLayout = true
    }

    final class PreviewHost: NSView {
        var editor: EditorController!
        var theme: NoteTheme?
        var style: ReadingStyle?
        private var height: CGFloat = 80
        override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: height) }

        override func layout() {
            super.layout()
            guard bounds.width > 0 else { return }
            editor.scrollView.frame = bounds
            editor.layoutColumn()
            editor.ensureFullLayout()
            let next = min(360, ceil(editor.textView.contentHeight() ?? 20) + 6)
            if next != height {
                height = next
                invalidateIntrinsicContentSize()
            }
        }
    }
}

struct StudyBudget: View {
    @Bindable var model: TodayModel

    var body: some View {
        Stepper("每天 \(model.minutes) 分钟", value: $model.minutes, in: 5...240, step: 5)
    }
}
