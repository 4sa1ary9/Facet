import FacetCore
import SwiftUI

struct CandidateSection: View {
    let study: Learning
    let model: TodayModel
    let browser: BrowserModel
    let change: (PlannedReading, PlannedReading.Action) -> Void
    @State private var chosen = Set<String>()

    var body: some View {
        let items = study.candidates
        let groups = Dictionary(grouping: items) { study.plan.area(of: $0.path) }
        let selection = items.filter { chosen.isEmpty ? $0.recommended : chosen.contains($0.id) }
        let minutes = selection.reduce(0) { $0 + $1.minutes }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("候选区").font(.headline)
                Text(items.count, format: .number).foregroundStyle(.secondary)
                Spacer()
                if let role = model.presets.first(where: { $0.id == "reading" && $0.output == .picks }) {
                    Button("让 Agent 推荐") { model.send(role, browser: browser) }
                        .disabled(model.busy)
                }
                if !chosen.isEmpty {
                    Button("清空勾选") { chosen.removeAll() }.buttonStyle(.borderless)
                }
                if !selection.isEmpty {
                    Button(chosen.isEmpty ? "按推荐生成今日待办" : "生成今日待办") {
                        generate(Set(selection.map(\.id)))
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            if selection.isEmpty {
                Text(items.isEmpty ? "让 Agent 结合学习记录推荐知识点和文章。" : "可以直接勾选，也可以让 Agent 推荐。")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                Text(chosen.isEmpty
                     ? "推荐 \(selection.count) 项，共 \(minutes) 分钟。也可以勾选想做的几项。"
                     : "已选 \(selection.count) 项，共 \(minutes) 分钟。只会加入勾选的内容。")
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
                    if item.recommended { Text("推荐").foregroundStyle(.tint) }
                    Text("\(item.reason) · \(topic) · \(item.minutes) 分钟").foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }.font(.callout)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Menu("候选操作", systemImage: "ellipsis.circle") {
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

    private func generate(_ ids: Set<String>) {
        model.refreshStudy(browser)
        guard let current = model.learning else { return }
        do {
            guard current.day == study.day else { throw FacetError("日期已变更，请重新确认候选。") }
            try current.generate(ids)
            chosen.removeAll()
            model.refreshStudy(browser)
        } catch { model.selectionMessage = error.localizedDescription }
    }
}
