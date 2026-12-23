import FacetCore
import SwiftUI

struct ReadingSection: View {
    @Bindable var model: TodayModel
    let browser: BrowserModel
    let now: Date
    let compact: Bool
    @State private var showCompleted = false
    private var day: String { localDay(now) }

    var body: some View {
        Group {
            if let study = model.learning {
                LearningOverview(study: study, browser: browser, compact: compact).dashboardCard()
            }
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
            }
        }
    }

    private var todayTasks: some View {
        let handwrittenDone = model.handwritten.count(where: \.done)
        let pending = model.handwritten.count - handwrittenDone
        let tasks = model.learning?.today ?? []
        let marks = model.learning?.dailyHighlightCount ?? 0
        let count = tasks.count + pending + (marks > 0 ? 1 : 0)
        let markMinutes = (marks + 1) / 2
        let groups = model.learning.map { study in Dictionary(grouping: tasks) { $0.stage(in: study.plan) } } ?? [:]
        let learning = (groups[.ongoing] ?? []) + (groups[.fresh] ?? [])
        let reviews = groups[.review] ?? []
        let completed = model.learning.map { $0.completed(on: $0.day).count } ?? 0
        let finished = count == 0 && (completed > 0 || handwrittenDone > 0)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("今日待办").interfaceFont(.title3).fontWeight(.semibold).accessibilityAddTraits(.isHeader)
                if count > 0 {
                    Text("\(count) 项").foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer(minLength: 0)
                Button("开始复习") { model.startReview(browser) }
                    .disabled(!model.canStartReview).help(model.canStartReview ? "开始复习 (⌃⇧R)" : "没有待复习内容，或今日预算已排满")
            }
            HStack {
                if finished {
                    Text("今日待办已全部完成")
                } else if let study = model.learning {
                    let minutes = study.planned + markMinutes
                    if study.spent + study.planned > study.budget {
                        let excess = study.spent + minutes - study.budget
                        Text("预计学习 \(minutes) 分钟，合计超出 \(excess) 分钟").foregroundStyle(.orange)
                    } else {
                        Text("预计学习 \(minutes) 分钟")
                    }
                }
                Spacer(minLength: 0)
                StudyBudget(model: model).fixedSize().controlSize(.small)
            }.interfaceFont(.callout).foregroundStyle(.secondary)
            if let error = model.studyError {
                Label("无法加载学习记录", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                Text(error).textSelection(.enabled).foregroundStyle(.secondary)
                Button("重新加载") { model.refreshStudy(browser) }
            }
            if !model.handwritten.isEmpty {
                let detail = handwrittenDone == 0 ? "\(pending) 项" : "\(pending) 项待办 · 已完成 \(handwrittenDone) 项"
                taskGroup("手写计划", detail) { handwrittenRows }
            }
            if !learning.isEmpty {
                if model.handwritten.isEmpty && reviews.isEmpty && marks == 0 {
                    taskRows(learning)
                } else {
                    taskGroup("今日学习", "\(learning.count) 项 · 约 \(learning.reduce(0) { $0 + $1.minutes }) 分钟") {
                        taskRows(learning)
                    }
                }
            }
            if !reviews.isEmpty || marks > 0 {
                let minutes = reviews.reduce(markMinutes) { $0 + $1.minutes }
                taskGroup("复习", "\(reviews.count + (marks > 0 ? 1 : 0)) 项 · 约 \(minutes) 分钟") {
                    taskRows(reviews)
                    if marks > 0 {
                        if !reviews.isEmpty { Divider().padding(.leading, 30) }
                        HStack(spacing: 12) {
                            Image(systemName: "highlighter").frame(width: 18).foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("划线复习").fontWeight(.medium)
                                Text("\(marks) 条 · 约 \(markMinutes) 分钟").interfaceFont(.callout).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("开始") { model.startHighlights(browser) }.buttonStyle(.borderless)
                        }.padding(.vertical, 5)
                    }
                }
            }
            if completed > 0, let study = model.learning {
                Divider()
                DisclosureGroup("已完成 · \(completed) 项", isExpanded: $showCompleted) {
                    CompletedRows(study: study, browser: browser, date: study.day)
                }
            }
        }
        .onChange(of: finished, initial: true) { showCompleted = finished }
    }

    private func taskRows(_ items: [StudyTask]) -> some View {
        ForEach(items) { task in
            if task.id != items.first?.id { Divider().padding(.leading, 30) }
            StudyRow(task: task, model: model, browser: browser)
        }
    }

    @ViewBuilder
    private func taskGroup(_ title: String, _ detail: String, @ViewBuilder content: () -> some View) -> some View {
        Divider()
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title).interfaceFont(.headline)
                Text(detail).interfaceFont(.callout).foregroundStyle(.secondary).monospacedDigit()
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
        if let position = browser.readingPosition(path) { details.append(position) }
        if details.isEmpty { details.append(item.reason) }
        return details.joined(separator: " · ")
    }

    private func change(_ item: PlannedReading, _ action: PlannedReading.Action) {
        model.change(item, to: action, browser: browser)
    }
}

struct StudyBudget: View {
    @Bindable var model: TodayModel

    var body: some View {
        Stepper("每天 \(model.minutes) 分钟", value: $model.minutes, in: 5...240, step: 5)
    }
}
