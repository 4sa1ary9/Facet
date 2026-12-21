import FacetCore
import SwiftUI

struct CandidateSection: View {
    let study: Learning
    @Bindable var model: TodayModel
    let browser: BrowserModel
    let change: (PlannedReading, PlannedReading.Action) -> Void
    @FocusState private var enteringTopic: Bool
    @State private var chosen = Set<String>()

    var body: some View {
        let items = study.candidates
        let groups = Dictionary(grouping: items) { study.plan.area(of: $0.path) }
        VStack(alignment: .leading, spacing: 10) {
            header
            if !items.isEmpty {
                addControls
            } else if !model.recommending && !model.choosingTopic {
                Text("让 Agent 结合学习记录推荐知识点和文章。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(StudyArea.allCases, id: \.self) { area in
                if let group = groups[area] {
                    Text(area.rawValue).font(.subheadline.weight(.semibold))
                    ForEach(group) { item in
                        if item.id != group.first?.id { Divider().padding(.leading, 28) }
                        row(item)
                    }
                }
            }
        }
        .onChange(of: items.map(\.id)) { _, ids in chosen.formIntersection(ids) }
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
        let selection = chosen.isEmpty ? items : items.filter { chosen.contains($0.id) }
        let minutes = selection.reduce(0) { $0 + $1.minutes }
        let limit = study.limit(for: selection)
        let recommended = items.filter(\.recommended)
        HStack {
            Text("\(chosen.isEmpty ? "共" : "已选") \(selection.count) 项 · \(minutes) 分钟")
                .font(.callout).foregroundStyle(.secondary).monospacedDigit()
            Spacer(minLength: 4)
            if !chosen.isEmpty {
                Button("清空勾选") { chosen.removeAll() }.buttonStyle(.borderless)
            } else if !recommended.isEmpty && recommended.count < items.count {
                Button("勾选推荐") { chosen = Set(recommended.map(\.id)) }.buttonStyle(.borderless)
            }
            Button(chosen.isEmpty ? "全部加入今日待办" : "加入待办") {
                addToToday(selection)
            }
            .buttonStyle(.borderedProminent).disabled(limit != nil)
        }
        if let limit { Text(limit).font(.callout).foregroundStyle(.orange) }
    }

    private func row(_ item: StudyCandidate) -> some View {
        let title = item.point?.title ?? browser.notes[item.path]?.title ?? item.path
        let topic = item.point?.topic ?? String(item.path.prefix { $0 != "/" })
        return HStack(spacing: 12) {
            Toggle(title, isOn: Binding(get: { chosen.contains(item.id) }, set: { value in
                if value { chosen.insert(item.id) } else { chosen.remove(item.id) }
            })).toggleStyle(.checkbox).labelsHidden().pointerStyle(.link)
            VStack(alignment: .leading, spacing: 4) {
                Button(title) {
                    if let point = item.point { browser.open(point.path, line: point.line) }
                    else { browser.resume(item.path) }
                }.buttonStyle(.plain).pointerStyle(.link).fontWeight(.medium).lineLimit(2).help(item.suggestion ?? item.article?.reason ?? item.path)
                HStack(spacing: 6) {
                    if item.recommended { Text("推荐").foregroundStyle(.tint).help("当前预算内的推荐项") }
                    Text("\(item.reason) · \(topic) · \(item.minutes) 分钟").foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }.font(.callout)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Menu("候选操作", systemImage: "ellipsis.circle") {
                Button("加入待办") { addToToday([item]) }
                    .disabled(study.limit(for: [item]) != nil)
                Divider()
                Button("关联知识点…") { model.presentMaterial(item.path, browser: browser) }
                if let article = item.article, study.plan.items.contains(where: { $0.path == article.path }) {
                    Button("下次学 \(topic.split(separator: "/").first ?? "") 时读") { change(article, .next) }
                    Button("明天再推荐") { change(article, .tomorrow) }
                    Button("移除阅读安排") { change(article, .dismiss) }
                }
            }
            .menuStyle(.borderlessButton).labelStyle(.iconOnly).menuIndicator(.hidden)
            .fixedSize().pointerStyle(.link).help("候选操作")
        }
        .padding(.vertical, 3)
    }

    private func addToToday(_ items: [StudyCandidate]) {
        do {
            try model.updateStudy(browser.index) { current in
                guard current.day == study.day else { throw FacetError("日期已变更，请重新确认候选。") }
                try current.generate(Set(items.map(\.id)))
            }
            chosen.subtract(items.map(\.id))
        } catch { model.selectionMessage = error.localizedDescription }
    }
}
