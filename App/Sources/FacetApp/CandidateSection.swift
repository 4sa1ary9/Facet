import FacetCore
import SwiftUI

struct CandidateSection: View {
    let study: Learning
    @Bindable var model: TodayModel
    let browser: BrowserModel
    let change: (PlannedReading, PlannedReading.Action) -> Void
    @FocusState private var enteringTopic: Bool
    @State private var expanded = false

    var body: some View {
        let items = study.candidates
        let chosen = model.checkedCandidates
        let compact = items.enumerated().filter { i, item in
            i < 8 || item.suggestion != nil || item.recommended || chosen.contains(item.id) || study.relatedTasks[item.id]?.isEmpty == false
        }.map(\.element)
        VStack(alignment: .leading, spacing: 10) {
            header
            if let notice = model.candidateNotice {
                HStack(alignment: .firstTextBaseline) {
                    Text(notice).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    Spacer()
                    Button("关闭提示", systemImage: "xmark") { model.candidateNotice = nil }
                        .labelStyle(.iconOnly).buttonStyle(.plain)
                }
            }
            if !items.isEmpty {
                addControls
            } else if !model.recommending && !model.choosingTopic && model.candidateNotice == nil {
                Text("可以让 Agent 推荐，或从笔记中加入阅读候选。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(expanded ? items : compact) { row($0) }
            if compact.count < items.count {
                Button(expanded ? "收起候选" : "显示其余 \(items.count - compact.count) 项") {
                    expanded.toggle()
                }.buttonStyle(.borderless)
            }
        }
    }

    @ViewBuilder private var header: some View {
        let role = model.presets.first { $0.id == "reading" && $0.output == .picks }
        let topic = model.choosingTopic ? model.wish.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let canRecommend = !model.busy && (!model.choosingTopic || !topic.isEmpty)
        let recommend = {
            guard let role, canRecommend else { return }
            model.send(role, browser: browser, instruction: topic, next: model.choosingTopic && model.tomorrow)
        }
        HStack {
            Text("候选区").font(.headline)
            Text(study.candidates.count, format: .number).foregroundStyle(.secondary).monospacedDigit()
            Spacer()
            if role != nil {
                Toggle("按主题选文", isOn: $model.choosingTopic)
                    .toggleStyle(.button).disabled(model.busy)
                    .help("指定阅读主题和日期，再次点击可收起")
            }
            if role != nil || model.recommending {
                Button {
                    if model.recommending { model.run?.cancel() } else { recommend() }
                } label: {
                    HStack(spacing: 6) {
                        if model.recommending {
                            ProgressView().controlSize(.small).accessibilityHidden(true)
                            Text("取消推荐")
                        } else {
                            Text("让 Agent 推荐")
                        }
                    }.frame(minWidth: 84)
                }
                .disabled(!model.recommending && !canRecommend)
                .help(model.recommending ? "正在推荐，点击取消" : "让 Agent 从知识库中推荐候选")
            }
        }
        if model.choosingTopic, role != nil {
            HStack {
                TextField("想读什么？", text: $model.wish)
                    .textFieldStyle(.roundedBorder).focused($enteringTopic)
                    .onChange(of: model.recommending, initial: true) { _, running in
                        if !running { DispatchQueue.main.async { enteringTopic = true } }
                    }
                    .onSubmit(recommend)
                Picker("安排到", selection: $model.tomorrow) {
                    Text("今天").tag(false)
                    Text("明天").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 102)
            }.disabled(model.busy)
        }
    }

    @ViewBuilder private var addControls: some View {
        let items = study.candidates
        let chosen = model.checkedCandidates
        let selection = chosen.isEmpty ? items : items.filter { chosen.contains($0.id) }
        let minutes = selection.reduce(0) { $0 + $1.minutes }
        let limit = study.limit(for: selection)
        let recommended = items.filter(\.recommended)
        HStack {
            Text("\(chosen.isEmpty ? "共" : "已选") \(selection.count) 项 · \(minutes) 分钟")
                .font(.callout).foregroundStyle(.secondary).monospacedDigit()
            Spacer(minLength: 4)
            if !chosen.isEmpty {
                Button("清空勾选") { model.checkedCandidates.removeAll() }.buttonStyle(.borderless)
            } else if !recommended.isEmpty && recommended.count < items.count {
                Button("勾选推荐") { model.checkedCandidates = Set(recommended.map(\.id)) }.buttonStyle(.borderless)
            }
            Button(chosen.isEmpty ? "全部加入今日待办" : "加入待办") {
                addToToday(selection)
            }
            .buttonStyle(.borderedProminent).disabled(limit != nil)
        }
        if let limit { Text(limit).font(.callout).foregroundStyle(chosen.isEmpty ? Color.secondary : .orange) }
    }

    private func row(_ item: StudyCandidate) -> some View {
        let note = browser.notes[item.path]
        let paper = browser.papers.first { $0.path == item.path }
        let full = item.point?.title ?? paper?.title ?? note?.title ?? item.path
        let title = item.point?.block == nil ? paper?.shortTitle ?? full : full
        let library = note?.library ?? String(item.path.prefix { $0 != "/" })
        let isPaper = item.point?.block == nil && study.plan.isResearchPaper(item.path)
        let selected = model.checkedCandidates.contains(item.id)
        return HStack(alignment: .firstTextBaseline, spacing: 9) {
            Toggle(title, isOn: Binding(get: { selected }, set: { value in
                if value { model.checkedCandidates.insert(item.id) } else { model.checkedCandidates.remove(item.id) }
            })).toggleStyle(.checkbox).labelsHidden()
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Button {
                        if let point = item.point { browser.open(point.path, line: point.line) }
                        else { browser.resume(item.path) }
                    } label: {
                        Text(verbatim: title).fontWeight(.semibold).foregroundStyle(.tint)
                            .multilineTextAlignment(.leading).lineLimit(2)
                    }
                    .buttonStyle(.plain).pointerStyle(.link).help(full + "\n" + item.path).accessibilityLabel(full)
                    StudyTag(path: item.path, point: item.point, study: study, browser: browser)
                    Spacer(minLength: 0)
                    if item.recommended {
                        Image(systemName: "star.fill").font(.caption).foregroundStyle(.tint)
                            .accessibilityLabel("推荐").help("当前预算内的推荐项")
                    }
                    if isPaper, let article = item.article {
                        PaperDuration(item: article, minutes: item.minutes, model: model, browser: browser)
                    } else {
                        Text("\(item.minutes) 分钟").monospacedDigit().font(.callout).foregroundStyle(.secondary).fixedSize()
                    }
                    actions(item, library: library)
                }
                HStack(spacing: 10) {
                    if item.article != nil, let minutes = study.plan.lastSession(item.path) {
                        Label("继续读 · 上次读了 \(minutes) 分钟", systemImage: "bookmark.fill")
                    } else if item.unfinished {
                        Text(item.article == nil ? "上次未完成" : "上次未读")
                    } else if item.point?.due != nil {
                        Text(item.point?.forgot == true ? "待复习 · 上次忘记" : "待复习")
                    } else {
                        Text(item.point == nil ? "待阅读" : "新知识点")
                    }
                    RelatedTaskButton(source: study.link(item.path, point: item.point), model: model)
                }.font(.callout).foregroundStyle(.secondary)
                if let suggestion = item.suggestion {
                    Text(verbatim: suggestion).lineSpacing(2).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                } else if let article = item.article, !item.unfinished && !study.plan.inProgress(item.path) {
                    Text(verbatim: article.reason).font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(selected ? Color.accentColor.opacity(0.09) : Color.primary.opacity(0.035),
                    in: RoundedRectangle(cornerRadius: 9))
    }

    private func actions(_ item: StudyCandidate, library: String) -> some View {
        Menu("候选操作", systemImage: "ellipsis.circle") {
            Button("加入待办") { addToToday([item]) }
                .disabled(study.limit(for: [item]) != nil)
            let peers = Set((study.relatedTasks[item.id] ?? []).map(\.id))
                .intersection(study.candidates.map(\.id))
            if !peers.isEmpty {
                Button("一起勾选关联任务") {
                    model.checkedCandidates.formUnion(peers.union([item.id]))
                }
            }
            RelatedTaskButton(source: study.link(item.path, point: item.point), model: model, menu: true)
            Divider()
            FavoriteButton(browser: browser, id: item.point?.id ?? item.path)
            Button("设为参考资料…") { model.presentMaterial(item.path, browser: browser) }
            if item.suggestion != nil {
                Button(item.article?.suggested == true && item.article?.automatic != true ? "今天不优先推荐" : "忽略这条推荐") {
                    do {
                        try model.updateStudy(browser.index) { try $0.ignore(item.id) }
                        model.candidateNotice = nil
                    } catch { model.candidateNotice = error.localizedDescription }
                }
            }
            if item.removable {
                Button("移出候选区") {
                    do { try model.updateStudy(browser.index) { try $0.removeCandidate(item.id) } }
                    catch { model.candidateNotice = error.localizedDescription }
                }
            }
            if let article = item.article, study.plan.items.contains(where: { $0.path == article.path }) {
                Button("下次学 \(library) 时读") { change(article, .next) }
                Button("明天再推荐") { change(article, .tomorrow) }
                if article.automatic != true { Button("移除阅读安排") { change(article, .dismiss) } }
            }
        }
        .menuStyle(.borderlessButton).labelStyle(.iconOnly).menuIndicator(.hidden)
        .fixedSize().pointerStyle(.link).help("候选操作")
    }

    private func addToToday(_ items: [StudyCandidate]) {
        do {
            try model.updateStudy(browser.index) { current in
                guard current.day == study.day else { throw FacetError("日期已变更，请重新确认候选。") }
                try current.generate(Set(items.map(\.id)))
            }
            model.candidateNotice = nil
        } catch { model.candidateNotice = error.localizedDescription }
    }
}
