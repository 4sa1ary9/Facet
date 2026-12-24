import FacetCore
import SwiftUI

struct CandidateSection: View {
    let study: Learning
    @Bindable var model: TodayModel
    let browser: BrowserModel
    @FocusState private var enteringTopic: Bool

    var body: some View {
        let main = study.mainCandidates
        let ids = Set(main.map(\.id))
        let others = study.candidates.filter { !ids.contains($0.id) }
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
            if study.candidates.isEmpty && !model.recommending && !model.choosingTopic && model.candidateNotice == nil {
                Text("可以让 Agent 推荐，或从笔记中加入阅读候选。")
                    .interfaceFont(.callout).foregroundStyle(.secondary)
            }
            groups(main)
            if !others.isEmpty {
                DisclosureGroup("其他候选 · \(others.count) 项") {
                    groups(others)
                }
            }
        }
    }

    @ViewBuilder private var header: some View {
        let role = model.readingPreset
        HStack {
            Text("候选区").interfaceFont(.headline)
            Text(study.candidates.count, format: .number).foregroundStyle(.secondary).monospacedDigit()
            Spacer()
            if model.recommending {
                Button { model.run?.cancel() } label: {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small).accessibilityHidden(true)
                        Text("取消")
                    }
                }
            } else {
                Button(study.recommendedToday ? "重新推荐" : "让 Agent 推荐") {
                    if let role { model.send(role, browser: browser) }
                }.disabled(model.busy || role == nil)
            }
            Menu("更多推荐方式", systemImage: "ellipsis.circle") {
                Button("按主题推荐…") {
                    model.choosingTopic = true
                    enteringTopic = true
                }
            }
            .menuStyle(.borderlessButton).labelStyle(.iconOnly).menuIndicator(.hidden)
            .fixedSize().disabled(model.busy || role == nil).help("更多推荐方式")
        }
        if model.choosingTopic, let role {
            let topic = model.wish.trimmingCharacters(in: .whitespacesAndNewlines)
            let recommend = {
                guard !model.busy, !topic.isEmpty else { return }
                model.send(role, browser: browser, input: .topic(topic, tomorrow: model.tomorrow))
            }
            HStack {
                TextField("想读什么？", text: $model.wish)
                    .textFieldStyle(.roundedBorder).focused($enteringTopic)
                    .onSubmit(recommend)
                Picker("安排到", selection: $model.tomorrow) {
                    Text("今天").tag(false)
                    Text("明天").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 102)
                Button("推荐", action: recommend).disabled(model.busy || topic.isEmpty)
                Button("关闭", systemImage: "xmark") { model.choosingTopic = false }
                    .labelStyle(.iconOnly).buttonStyle(.plain).help("关闭")
            }
        }
    }

    private func groups(_ items: [StudyTask]) -> some View {
        StudyGroups(items: items, study: study, browser: browser, addAll: { addToToday(Set($0.map(\.id))) }) { row($0) }
    }

    private func row(_ item: StudyTask) -> some View {
        let note = browser.notes[item.path]
        let full = browser.taskTitle(item)
        let title = item.point?.block == nil ? browser.papersByPath[item.path]?.shortTitle ?? full : full
        let library = note?.library ?? String(item.path.prefix { $0 != "/" })
        let stage = item.stage(in: study.plan)
        return HStack(alignment: .firstTextBaseline, spacing: 9) {
            Button("加入今日待办", systemImage: "plus.circle") { addToToday([item.id]) }
                .labelStyle(.iconOnly).buttonStyle(.borderless).interfaceFont(.title3)
                .pointerStyle(.link).help("加入今日待办")
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Button {
                        browser.resume(item.path, line: item.point?.line, taskID: item.id)
                    } label: {
                        StudyTitle(title: title, stage: stage).fontWeight(.semibold).foregroundStyle(.primary)
                            .multilineTextAlignment(.leading).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                    .buttonStyle(.plain).pointerStyle(.link).help(full + "\n" + item.path).accessibilityLabel(full)
                    StudyTag(path: item.path, point: item.point, browser: browser)
                    Spacer(minLength: 0)
                    Text("\(study.manualMinutes(for: item)) 分钟")
                        .monospacedDigit().interfaceFont(.callout).foregroundStyle(.secondary).fixedSize()
                    actions(item, library: library)
                }
                let detail = detail(item)
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    StageTag(stage: stage)
                    Text(verbatim: detail).interfaceFont(.callout).foregroundStyle(.secondary)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true).help(detail)
                }
            }
        }
        .padding(.vertical, 7)
        .modifier(StudyRowBackground(selected: false))
    }

    private func detail(_ item: StudyTask) -> String {
        let stage = item.stage(in: study.plan)
        let status = stage == .ongoing ? browser.continuationDetail(item.path, plan: study.plan)
            : item.point?.forgot == true ? "上次忘记" : item.unfinished ? "上次未完成" : nil
        let reason = item.suggestion ?? item.article?.reason ?? item.reason
        guard let status else { return item.isLocalCandidate && item.needsGrade ? "已到期" : reason }
        guard item.suggestion != nil, !status.contains(reason) else { return status }
        return reason.contains(status) ? reason : status + " · " + reason
    }

    private func actions(_ item: StudyTask, library: String) -> some View {
        Menu("候选操作", systemImage: "ellipsis.circle") {
            let peers = Set((study.relatedTasks[item.id] ?? []).map(\.id))
                .intersection(study.candidates.map(\.id))
            if !peers.isEmpty {
                Button("连同关联任务加入待办") {
                    addToToday(peers.union([item.id]))
                }
            }
            RelatedTaskButton(source: study.link(item.path, point: item.point), model: model)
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
                Button("下次学 \(library) 时读") { model.change(article, to: .next, browser: browser) }
                Button("明天再推荐") { model.change(article, to: .tomorrow, browser: browser) }
                if article.automatic != true { Button("移除阅读安排") { model.change(article, to: .dismiss, browser: browser) } }
            }
        }
        .menuStyle(.borderlessButton).labelStyle(.iconOnly).menuIndicator(.hidden)
        .fixedSize().pointerStyle(.link).help("候选操作")
    }

    private func addToToday(_ ids: Set<String>) {
        model.candidateNotice = nil
        model.updateStudy(browser, "将 \(ids.count) 项加入今日待办") { current in
            guard current.day == study.day else { throw FacetError("日期已变更，请重新确认候选。") }
            try current.generate(ids)
        }
    }
}
