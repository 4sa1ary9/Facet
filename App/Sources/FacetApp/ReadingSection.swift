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
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(request.finish ? (request.pointID == nil ? "读完并确认知识点" : "确认学过的知识点") : "设为参考资料").font(.title3.bold())
            Text(verbatim: browser.notes[request.id]?.title ?? request.id).font(.headline).lineLimit(2).help(request.id)
            if request.finish && request.pointID == nil {
                Text("只勾选这次确实学会的知识点。已加入今日待办的其他任务请分别完成。").font(.callout).foregroundStyle(.secondary)
            } else if !request.finish {
                Text("学到所选知识点时，可从「参考资料」打开这篇笔记。不会加入候选或待办。")
                    .font(.callout).foregroundStyle(.secondary)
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
                                Text(verbatim: point.title).lineLimit(1)
                                StudyTag(path: point.path, point: point, study: study, browser: browser)
                            }
                            Text(point.path).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }.overlay {
                    if points.isEmpty {
                        Text(search.isEmpty ? "没有直接相关的知识点，可搜索其他内容。" : "没有匹配的知识点")
                            .foregroundStyle(.secondary)
                    }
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
        do {
            try model.updateStudy(browser.index) { try $0.confirm(request, chosen: chosen) }
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

struct ReadingSection: View {
    @Bindable var model: TodayModel
    let browser: BrowserModel
    let now: Date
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
                    DisclosureGroup("后续阅读 · \(later.count)") { rows(later, scheduled: false) }.dashboardCard()
                }
                let dates = Set(study.history.keys).union(study.readingHistory.keys)
                DisclosureGroup("学习记录 · \(dates.count) 天") {
                    if dates.isEmpty {
                        Text("读完文章、学完知识点或完成复习后，记录会显示在这里。").foregroundStyle(.secondary)
                    }
                    ForEach(dates.sorted(by: >), id: \.self) { date in
                        Text(date).font(.headline)
                        ForEach((study.readingHistory[date] ?? []).sorted(), id: \.self) { file in
                            if let path = study.plan.targets[file] {
                                HStack {
                                    articleLink(path).buttonStyle(.borderless)
                                    if let minutes = study.plan.progress(on: date, file: file) {
                                        Text("读了一部分 · \(minutes) 分钟").foregroundStyle(.secondary)
                                    }
                                }
                            } else { Text(file + " · 暂未找到").foregroundStyle(.secondary) }
                        }
                        ForEach((study.history[date] ?? []).sorted(), id: \.self) { id in
                            if let point = study.points[id] {
                                Button(point.title) { browser.open(point.path, line: point.line) }.buttonStyle(.borderless).pointerStyle(.link)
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
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("今日待办").font(.title3.weight(.semibold))
                        if let study = model.learning {
                            let count = study.selected.count + study.reading.count + pending
                            if count > 0 { Text("\(count) 项").foregroundStyle(.secondary).monospacedDigit() }
                        }
                    }
                    .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
                    if let study = model.learning, let summary = studySummary(study) {
                        Text(summary).font(.callout).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                Spacer(minLength: 0)
                Stepper("每天 \(model.minutes) 分钟", value: $model.minutes, in: 5...240, step: 5)
                    .fixedSize().controlSize(.small).foregroundStyle(.secondary)
                    .onChange(of: model.minutes) { model.refreshStudy(browser) }
            }
            if !model.handwritten.isEmpty {
                let detail = handwrittenDone == 0 ? "\(pending) 项" : "\(pending) 项待办 · 已完成 \(handwrittenDone) 项"
                taskGroup("手写计划", detail) { handwrittenRows }
            }
            if let study = model.learning {
                points("待复习", study.reviews)
                let grouped = Dictionary(grouping: study.reading) { item in
                    study.plan.targets[item.path].map(study.plan.inProgress) ?? false
                }
                articles("继续读", grouped[true] ?? [])
                articles("待阅读", grouped[false] ?? [])
                points("新知识点", study.fresh)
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
    private func taskGroup(_ title: String, _ detail: String, @ViewBuilder content: () -> some View) -> some View {
        Divider()
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
            .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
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
                        Text(verbatim: row.notes.joined(separator: "\n")).font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func articles(_ title: String, _ items: [PlannedReading]) -> some View {
        if !items.isEmpty {
            let minutes = items.reduce(0) { $0 + ($1.minutes ?? 0) }
            taskGroup(title, "\(items.count) 项 · 约 \(minutes) 分钟") {
                rows(items, scheduled: true)
            }
        }
    }

    @ViewBuilder
    private func points(_ title: String, _ items: [StudyPoint]) -> some View {
        if !items.isEmpty {
            let minutes = items.reduce(0) { $0 + $1.minutes }
            taskGroup(title, "\(items.count) 项 · 约 \(minutes) 分钟") {
                ForEach(items) { point in
                    if point.id != items.first?.id { Divider().padding(.leading, 30) }
                    StudyRow(point: point, model: model, browser: browser)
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

    private func rows(_ items: [PlannedReading], scheduled: Bool) -> some View {
        ForEach(items, id: \.path) { item in
            if item.path != items.first?.path { Divider().padding(.leading, scheduled ? 30 : 0) }
            let target = model.plan?.targets[item.path]
            HStack(spacing: 12) {
                if scheduled, let target {
                    Button("读完并确认知识点", systemImage: "circle") { model.presentMaterial(target, browser: browser, finish: true) }
                        .labelStyle(.iconOnly).font(.title3).frame(width: 18).pointerStyle(.link).help("读完并确认知识点")
                }
                VStack(alignment: .leading, spacing: 3) {
                    if let target, let study = model.learning {
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            articleLink(target, reason: item.reason).buttonStyle(.plain).fontWeight(.medium).lineLimit(2)
                            StudyTag(path: target, study: study, browser: browser)
                        }
                        HStack(spacing: 10) {
                            if scheduled, study.plan.isResearchPaper(target), let minutes = item.minutes {
                                PaperDuration(item: item, minutes: minutes, model: model, browser: browser)
                            } else {
                                Text(readingDetail(item, target: target))
                                    .foregroundStyle(.secondary).font(.callout).lineLimit(1).truncationMode(.middle)
                            }
                            if scheduled {
                                RelatedTaskButton(source: study.link(target), model: model)
                            }
                        }
                    } else { Text(item.path).lineLimit(2).help(item.path) }
                }.frame(maxWidth: .infinity, alignment: .leading)
                if let target {
                    Button { browser.resume(target) } label: {
                        Text(model.plan?.inProgress(target) == true ? "继续读" : "开始读").frame(minWidth: 52)
                    }.buttonStyle(.borderless).pointerStyle(.link)
                } else { Text("文件已移走").foregroundStyle(.secondary) }
                Menu("阅读安排", systemImage: "ellipsis.circle") {
                    if scheduled {
                        Button("今天读到这里…", systemImage: "bookmark") { model.readingProgress = item }
                        if let target, let study = model.learning {
                            RelatedTaskButton(source: study.link(target), model: model, menu: true)
                        }
                    }
                    if let target { Button("设为参考资料…") { model.presentMaterial(target, browser: browser) } }
                    if scheduled {
                        Button("退回候选区") { change(item, .add) }
                    } else {
                        Button("放入候选区") { change(item, .add) }
                    }
                    if item.day <= day { Button("移到明天") { change(item, .tomorrow) } }
                    Menu("有价值，以后再读") {
                        if let target { Button("下次学 \(target.prefix { $0 != "/" }) 时读") { change(item, .next) } }
                        Button("随机 3–7 天后") { change(item, .revisit) }
                        Button("同目录有新笔记时") { change(item, .similar) }.disabled(target == nil)
                    }
                    Divider()
                    Button("不读了") { change(item, .dismiss) }
                }.labelStyle(.iconOnly).menuIndicator(.hidden).pointerStyle(.link).help("阅读安排")
            }.padding(.vertical, 5).buttonStyle(.borderless)
        }
    }

    private func readingDetail(_ item: PlannedReading, target: String?) -> String {
        let path = target ?? item.path
        var details = [String]()
        if item.action == .next { details.append("下次学习时推荐") }
        else if item.day != day { details.append(item.day) }
        if let line = browser.readingLines[path] { details.append("读到第 \(line + 1) 行") }
        if item.action == .today, let minutes = item.minutes { details.append("约 \(minutes) 分钟") }
        if details.isEmpty { details.append(item.reason) }
        return details.joined(separator: " · ")
    }

    private func change(_ item: PlannedReading, _ action: PlannedReading.Action) {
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

struct StudyRow: View {
    let point: StudyPoint
    let model: TodayModel
    let browser: BrowserModel
    @State private var answer: (path: String, line: Int?, text: String)?

    private func change(_ item: PlannedReading, _ action: PlannedReading.Action) {
        model.change(item, to: action, browser: browser)
    }

    @ViewBuilder private var actions: some View {
        FavoriteButton(browser: browser, id: point.id)
        if let study = model.learning {
            RelatedTaskButton(source: study.link(point.path, point: point), model: model, menu: true)
        }
        Button("设为参考资料…") { model.presentMaterial(point.path, browser: browser) }
        if let item = point.assignment {
            Button("退回候选区") { change(item, .add) }
            Button("下次学 \(point.library) 时读") { change(item, .next) }
            Button("阅读移到明天") { change(item, .tomorrow) }
            Button("随机 3–7 天后回访") { change(item, .revisit) }
            Button("同目录有新笔记时回访") { change(item, .similar) }
            Button("移除阅读安排") { change(item, .dismiss) }
        } else if model.learning?.selected.contains(where: { $0.id == point.id }) == true {
            Button("退回候选区") {
                do { try model.updateStudy(browser.index) { try $0.returnToCandidates(point.id) } }
                catch { browser.message = error.localizedDescription }
            }
        }
    }

    var body: some View {
        let advice = point.advice
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                if point.due == nil {
                    Button("学完", systemImage: "circle") {
                        model.presentMaterial(point.path, browser: browser, finish: true, pointID: point.id)
                    }.labelStyle(.iconOnly).font(.title3).frame(width: 18).pointerStyle(.link).help("学完并确认知识点")
                } else {
                    Image(systemName: "arrow.clockwise").font(.title3).frame(width: 18).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Button(point.title) { browser.open(point.path, line: point.line) }
                            .buttonStyle(.plain).pointerStyle(.link).fontWeight(.medium).lineLimit(2)
                            .multilineTextAlignment(.leading).help(point.title + "\n" + point.path)
                        if let study = model.learning {
                            StudyTag(path: point.path, point: point, study: study, browser: browser)
                        }
                    }
                    HStack(spacing: 10) {
                        let topic = point.topic.split(separator: "/").dropFirst().joined(separator: "/")
                        let minutes = point.minutes > 0 ? "\(point.minutes) 分钟" : ""
                        Text([topic, minutes].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        if let study = model.learning {
                            RelatedTaskButton(source: study.link(point.path, point: point), model: model)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                Button(answer == nil ? "查看重点" : "收起重点", systemImage: answer == nil ? "chevron.down" : "chevron.up") {
                    do { answer = answer == nil ? try browser.index?.excerpt(point) : nil }
                    catch { browser.message = error.localizedDescription }
                }.buttonStyle(.borderless).pointerStyle(.link)
                Menu("知识点操作", systemImage: "ellipsis.circle") { actions }
                    .labelStyle(.iconOnly).menuIndicator(.hidden).pointerStyle(.link).help("知识点操作")
            }
            Group {
                if point.assignment != nil, point.due != nil {
                    Text("评分后同时完成阅读安排").font(.caption).foregroundStyle(.secondary)
                }
                if let advice { Text(verbatim: advice.question) }
                if let answer {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Label("学习重点", systemImage: "text.book.closed").font(.headline)
                            Spacer()
                            Button("查看原文", systemImage: "arrow.up.right") {
                                browser.open(answer.path, line: answer.line)
                            }.buttonStyle(.borderless).pointerStyle(.link)
                        }
                        if let item = point.assignment { Text(verbatim: item.reason).font(.callout).foregroundStyle(.secondary) }
                        if let advice {
                            ForEach(advice.keyPoints.indices, id: \.self) { i in
                                Text(verbatim: "• " + advice.keyPoints[i]).fontWeight(.medium)
                            }
                            Divider()
                        }
                        StudyPreview(text: answer.text, path: answer.path, browser: browser)
                            .id(answer.text).fixedSize(horizontal: false, vertical: true)
                        if point.due != nil && model.learning?.selected.contains(where: { $0.id == point.id }) == true {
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
                if !point.pins.isEmpty {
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
        let start = Markdown(text, filename: path).bodyStart
        var body = text.components(separatedBy: "\n").dropFirst(start)
        if body.first?.wholeMatch(of: /#{1,6}\s+核心理解\s*/) != nil { body = body.dropFirst() }
        editor.load(body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
        return editor
    }

    func makeNSView(context: Context) -> PreviewHost {
        let host = PreviewHost()
        host.editor = context.coordinator
        host.addSubview(context.coordinator.scrollView)
        return host
    }

    func updateNSView(_ view: PreviewHost, context: Context) {
        guard view.theme != themes.active else { return }
        view.theme = themes.active
        let palette = themes.active.palette
        context.coordinator.setReadingStyle(size: 14, lineHeight: 1.5, paragraphSpacing: 2,
            width: .greatestFiniteMagnitude, families: [], colors: palette.colors, syntax: palette.syntax)
        view.needsLayout = true
    }

    final class PreviewHost: NSView {
        var editor: EditorController!
        var theme: NoteTheme?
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
