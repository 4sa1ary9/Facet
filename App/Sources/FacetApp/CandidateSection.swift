import FacetCore
import SwiftUI

struct CandidateSection: View {
    let study: Learning
    @Bindable var model: TodayModel
    let browser: BrowserModel
    let change: (PlannedReading, PlannedReading.Action) -> Void
    @FocusState private var enteringTopic: Bool
    @State private var expandedReviews = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let items = study.candidates
        let groups = Dictionary(grouping: items) { $0.stage(in: study.plan) }
        VStack(alignment: .leading, spacing: 10) {
            header
            if let notice = model.candidateNotice {
                HStack(alignment: .firstTextBaseline) {
                    Text(notice).interfaceFont(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    Spacer()
                    Button("关闭提示", systemImage: "xmark") { model.candidateNotice = nil }
                        .labelStyle(.iconOnly).buttonStyle(.plain)
                }
            }
            if !items.isEmpty || study.remainingMinutes == 0 {
                addControls
            } else if !model.recommending && !model.choosingTopic && model.candidateNotice == nil {
                Text("可以让 Agent 推荐，或从笔记中加入阅读候选。")
                    .interfaceFont(.callout).foregroundStyle(.secondary)
            }
            ForEach(StudyTask.Stage.allCases, id: \.self) { stage in
                if let group = groups[stage] {
                    let minutes = group.reduce(0) { $0 + $1.minutes }
                    let detail = "\(group.count) 项 · 约 \(minutes) 分钟"
                    let folded = stage == .review && group.count > 5
                    HStack(spacing: 8) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(stage.rawValue).interfaceFont(.headline)
                            Text(detail).interfaceFont(.callout).foregroundStyle(.secondary).monospacedDigit()
                        }.accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 0)
                        if folded {
                            Button("加入推荐复习") { addToToday(study.recommendedReviews, recommended: true) }
                                .disabled(study.recommendedReviews.isEmpty).controlSize(.small)
                            Button(expandedReviews ? "收起复习" : "展开复习", systemImage: expandedReviews ? "chevron.up" : "chevron.down") {
                                expandedReviews.toggle()
                            }.labelStyle(.iconOnly).buttonStyle(.plain)
                        }
                    }
                    if !folded || expandedReviews { ForEach(group) { row($0) } }
                }
            }
        }
    }

    @ViewBuilder private var header: some View {
        let role = model.presets.first { $0.id == "reading" && $0.output == .picks }
        let topic = model.choosingTopic ? model.wish.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let canRecommend = !model.busy && (!model.choosingTopic || !topic.isEmpty)
        let recommend = {
            guard let role, canRecommend else { return }
            model.send(role, browser: browser, input: .topic(topic, tomorrow: model.choosingTopic && model.tomorrow))
        }
        HStack {
            Text("候选区").interfaceFont(.headline)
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
        let selection = items.filter { chosen.isEmpty ? $0.recommended : chosen.contains($0.id) }
        let minutes = selection.reduce(0) { $0 + $1.minutes }
        let limit = study.limit(for: selection)
        if selection.isEmpty {
            Text(study.remainingMinutes == 0 ? "今日预算已排满，可调整预算" : "剩余时间不足，可调整预算或手动勾选")
                .interfaceFont(.callout).foregroundStyle(.secondary)
        } else {
            HStack {
                if !chosen.isEmpty {
                    Button("清空勾选") { model.checkedCandidates.removeAll() }.buttonStyle(.borderless)
                }
                Spacer(minLength: 0)
                Button("加入\(chosen.isEmpty ? "推荐" : "所选") \(selection.count) 项 · \(minutes) 分钟") {
                    addToToday(selection, recommended: chosen.isEmpty)
                }.buttonStyle(.borderedProminent).disabled(limit != nil)
            }
            if let limit { Text(limit).interfaceFont(.callout).foregroundStyle(.orange) }
        }
    }

    private func row(_ item: StudyTask) -> some View {
        let note = browser.notes[item.path]
        let paper = browser.papers.first { $0.path == item.path }
        let full = item.point?.title ?? paper?.title ?? note?.title ?? item.path
        let title = item.point?.block == nil ? paper?.shortTitle ?? full : full
        let library = note?.library ?? String(item.path.prefix { $0 != "/" })
        let selected = model.checkedCandidates.contains(item.id)
        let stage = item.stage(in: study.plan)
        return HStack(alignment: .firstTextBaseline, spacing: 9) {
            Toggle(title, isOn: Binding(get: { selected }, set: { value in
                if value { model.checkedCandidates.insert(item.id) } else { model.checkedCandidates.remove(item.id) }
            })).toggleStyle(.checkbox).labelsHidden()
                .overlay {
                    if scheme == .dark && !selected {
                        RoundedRectangle(cornerRadius: 4).strokeBorder(.primary.opacity(0.55)).allowsHitTesting(false)
                    }
                }
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Button {
                        browser.resume(item.path, line: item.point?.line)
                    } label: {
                        Text(verbatim: title).fontWeight(.semibold).foregroundStyle(.primary)
                            .multilineTextAlignment(.leading).lineLimit(2)
                    }
                    .buttonStyle(.plain).pointerStyle(.link).help(full + "\n" + item.path).accessibilityLabel(full)
                    StudyTag(path: item.path, point: item.point, study: study, browser: browser)
                    Spacer(minLength: 0)
                    if item.recommended {
                        Image(systemName: "star.fill").interfaceFont(.caption).foregroundStyle(.tint)
                            .accessibilityLabel("推荐").help("当前预算内的推荐项")
                    }
                    Text("\(item.minutes) 分钟")
                        .monospacedDigit().interfaceFont(.callout).foregroundStyle(.secondary).fixedSize()
                    actions(item, library: library)
                }
                if let detail = progress(item, stage) { Text(detail).interfaceFont(.callout).foregroundStyle(.secondary) }
                RelatedTaskButton(source: study.link(item.path, point: item.point), model: model)
                if let reason = item.suggestion ?? item.article?.reason,
                   !["", "复习", "上次未读", "新知识", "手动选读", "继续读", "手动选择"].contains(reason) {
                    Text(verbatim: reason).lineSpacing(2).interfaceFont(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(selected ? Color.accentColor.opacity(scheme == .dark ? 0.22 : 0.09)
                             : Color.primary.opacity(scheme == .dark ? 0.075 : 0.035),
                    in: RoundedRectangle(cornerRadius: 9))
    }

    private func progress(_ item: StudyTask, _ stage: StudyTask.Stage) -> String? {
        if stage == .ongoing, let minutes = study.plan.lastSession(item.path) {
            return "上次读了 \(minutes) 分钟"
        }
        if item.point?.forgot == true { return "上次忘记" }
        return nil
    }

    private func actions(_ item: StudyTask, library: String) -> some View {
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
                    model.candidateNotice = nil
                    model.updateStudy(browser, "忽略推荐") { try $0.ignore(item.id) }
                }
            }
            if item.removable {
                Button("移出候选区") {
                    model.updateStudy(browser, "移出候选区") { try $0.removeCandidate(item.id) }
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

    private func addToToday(_ items: [StudyTask], recommended: Bool = false) {
        model.candidateNotice = nil
        model.updateStudy(browser, "将 \(items.count) 项加入今日待办") { current in
            guard current.day == study.day else { throw FacetError("日期已变更，请重新确认候选。") }
            let ids = Set(items.map(\.id))
            if recommended, !ids.isSubset(of: current.candidates.filter(\.recommended).map(\.id)) {
                throw FacetError("推荐已变化，请重新确认。")
            }
            try current.generate(ids)
        }
    }
}
