import FacetCore
import SwiftUI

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
            Text(request.finish ? "确认学过的知识点" : "暂存到知识点").font(.title3.bold())
            Text(request.id).foregroundStyle(.secondary)
            TextField("搜索知识点、库或路径", text: $search).textFieldStyle(.roundedBorder)
            if let study = model.learning {
                let points = study.points.values.filter {
                    search.isEmpty || ($0.title + $0.path).localizedCaseInsensitiveContains(search)
                }.sorted { (request.initial.contains($0.id) ? 0 : 1, $0.id) < (request.initial.contains($1.id) ? 0 : 1, $1.id) }
                List(points) { point in
                    Toggle(isOn: Binding(get: { chosen.contains(point.id) }, set: { enabled in
                        if enabled { chosen.insert(point.id) } else { chosen.remove(point.id) }
                    })) {
                        VStack(alignment: .leading) {
                            Text(point.title).lineLimit(1)
                            Text(point.path).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Text("已选 \(chosen.count) 项").foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("确认", action: save).keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 480, height: 480).padding()
        .onAppear { chosen = request.initial }
    }

    private func save() {
        model.refreshStudy(browser)
        guard let study = model.learning else { error = model.selectionMessage; return }
        do {
            try study.confirm(request, chosen: chosen)
            model.refreshStudy(browser)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

struct ReadingSection: View {
    @Bindable var model: TodayModel
    let browser: BrowserModel
    let now: Date
    private var day: String { localDay(now) }
    private var wish: String { model.wish.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("今日待办").font(.title2.bold())
                    Spacer()
                    if let study = model.learning {
                        Text("已用 \(study.spent) · 待学 \(study.planned) 分钟").foregroundStyle(.secondary).monospacedDigit()
                    }
                    Stepper("预算 \(model.minutes) 分钟", value: $model.minutes, in: 5...240, step: 5)
                        .fixedSize().onChange(of: model.minutes) { model.refreshStudy(browser) }
                }
                HStack {
                    TextField("阅读愿望，比如复习 RAG 的分块策略", text: $model.wish)
                        .textFieldStyle(.roundedBorder).onSubmit(select)
                    Picker("安排到", selection: $model.tomorrow) {
                        Text("今天").tag(false)
                        Text("明天").tag(true)
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 102)
                    Button("按愿望选文", action: select).buttonStyle(.bordered).disabled(wish.isEmpty)
                }.disabled(model.busy || model.plan == nil)
            }.padding(.vertical, 12).selectionDisabled()
            if let study = model.learning {
                let reviews = study.reviews
                let fresh = study.fresh
                if !reviews.isEmpty { Text("待复习").font(.headline).padding(.top, 8).selectionDisabled(); points(reviews) }
                if !study.reading.isEmpty { Text("继续读").font(.headline).padding(.top, 8).selectionDisabled(); rows(study.reading, scheduled: true) }
                if !fresh.isEmpty { Text("新知识").font(.headline).padding(.top, 8).selectionDisabled(); points(fresh) }
                if study.planned == 0 {
                    Text(study.spent > 0 ? "今天的学习已完成。" : "还没有今日待办。生成后会显示在这里。")
                        .foregroundStyle(.secondary)
                }
                if !study.candidates.isEmpty {
                    CandidateSection(study: study, model: model, browser: browser, change: change)
                        .id(study.day)
                }
                let later = study.later
                if !later.isEmpty {
                    DisclosureGroup("后续阅读 · \(later.count)") { rows(later, scheduled: false) }
                }
                DisclosureGroup("学习记录 · \(study.history.count) 天") {
                    ForEach(study.history.keys.sorted(by: >), id: \.self) { date in
                        Text(date).font(.headline)
                        ForEach((study.history[date] ?? []).sorted(), id: \.self) { id in
                            if let point = study.points[id] {
                                Button(point.title) { browser.open(point.path, line: point.line) }.buttonStyle(.borderless)
                            } else { Text(id + " · 暂未找到").foregroundStyle(.secondary) }
                        }
                    }
                }
            }
        }
        .onAppear { model.refreshStudy(browser) }
        .onChange(of: now) { model.refreshStudy(browser) }
    }

    private func points(_ items: [StudyPoint]) -> some View {
        ForEach(items) { point in
            StudyRow(point: point, model: model, browser: browser)
                .contextMenu {
                    Button("关联知识点…") { model.presentMaterial(point.path, browser: browser) }
                    if let item = point.assignment {
                        Button("退回候选区") { change(item, .add) }
                        Button("下次学 \(point.library) 时读") { change(item, .next) }
                        Button("阅读移到明天") { change(item, .tomorrow) }
                        Button("随机 3–7 天后回访") { change(item, .revisit) }
                        Button("同目录有新笔记时回访") { change(item, .similar) }
                        Button("移除阅读安排") { change(item, .dismiss) }
                    } else {
                        Button("退回候选区") { model.returnToCandidates(point, browser: browser) }
                    }
                }
                .selectionDisabled()
        }
    }

    private func rows(_ items: [PlannedReading], scheduled: Bool) -> some View {
        ForEach(items, id: \.path) { item in
            let target = model.plan?.targets[item.path]
            HStack(spacing: 12) {
                if scheduled, let target {
                    Button("读完并确认知识点", systemImage: "circle") { model.presentMaterial(target, browser: browser, finish: true) }
                        .labelStyle(.iconOnly).font(.title3).help("读完并确认知识点")
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(target.flatMap { browser.notes[$0]?.title } ?? item.path)
                        .fontWeight(.medium).lineLimit(2).help(item.path)
                    Text((item.day != day ? item.day + " · " : "") + item.reason)
                        .foregroundStyle(.secondary).font(.callout).lineLimit(2).help(item.reason)
                }.frame(maxWidth: .infinity, alignment: .leading)
                if let target {
                    Button("继续读") { browser.resume(target) }.buttonStyle(.bordered)
                } else { Text("文件已移走").foregroundStyle(.secondary) }
                Menu("阅读安排", systemImage: "ellipsis.circle") {
                    if let target { Button("关联知识点…") { model.presentMaterial(target, browser: browser) } }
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
                }.labelStyle(.iconOnly).menuIndicator(.hidden).help("阅读安排")
            }.padding(.vertical, 5).buttonStyle(.borderless).selectionDisabled()
        }
    }

    private func change(_ item: PlannedReading, _ action: PlannedReading.Action) {
        guard let index = browser.index else { return }
        do {
            var plan = try Learning(index, minutes: model.minutes).plan
            try plan.change(item, to: action)
            model.refreshStudy(browser)
            if action == .revisit, let next = plan.items.first(where: { $0.path == item.path }) {
                model.selectionMessage = "已安排在 \(next.day) 回访。"
            } else if action == .similar {
                model.selectionMessage = "同目录出现新笔记时，将一起列入候选区。"
            }
        } catch { model.refreshStudy(browser); model.selectionMessage = error.localizedDescription }
    }

    private func select() {
        guard !wish.isEmpty, let role = model.presets.first(where: { $0.id == "reading" }) else { return }
        model.send(role, browser: browser, instruction: wish, next: model.tomorrow)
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

private struct StudyRow: View {
    let point: StudyPoint
    let model: TodayModel
    let browser: BrowserModel
    @State private var answer: String?

    var body: some View {
        let advice = point.advice
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                if point.due == nil {
                    Button("学完", systemImage: "circle") {
                        model.presentMaterial(point.path, browser: browser, finish: true, pointID: point.id)
                    }.labelStyle(.iconOnly).font(.title3).help("学完并确认知识点")
                } else {
                    Image(systemName: "arrow.clockwise").font(.title3).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Button(point.title) { browser.open(point.path, line: point.line) }
                        .buttonStyle(.plain).fontWeight(.medium).lineLimit(2).help(point.path)
                    Text("\(point.topic) · \(point.minutes) 分钟").font(.callout).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }.frame(maxWidth: .infinity, alignment: .leading)
                Button(answer == nil ? "查看重点" : "收起重点") {
                    do { answer = answer == nil ? try browser.index?.coreText(point) : nil }
                    catch { browser.message = error.localizedDescription }
                }.buttonStyle(.bordered)
            }
            if let item = point.assignment {
                Text(item.reason).font(.callout).foregroundStyle(.secondary).padding(.leading, 28)
                if point.due != nil { Text("评分后同时完成阅读安排").font(.caption).foregroundStyle(.secondary) }
            }
            if let advice { Text(advice.question).padding(.leading, 28) }
            if let answer {
                if let advice { Text(advice.keyPoints.joined(separator: "\n")).fontWeight(.medium) }
                Text(answer).textSelection(.enabled).lineLimit(10)
                if point.due != nil {
                    HStack(spacing: 18) {
                        ForEach(Learning.Grade.allCases, id: \.self) { grade in
                            Button(grade.label) {
                                do {
                                    model.refreshStudy(browser)
                                    try model.learning?.rate(point.id, grade: grade)
                                    model.refreshStudy(browser)
                                } catch { browser.message = error.localizedDescription }
                            }
                        }
                    }.buttonStyle(.bordered)
                }
            }
            if !point.pins.isEmpty {
                DisclosureGroup("暂存材料 · \(point.pins.count)") {
                    ForEach(point.pins.sorted(), id: \.self) { path in
                        HStack {
                            Button(path) { browser.resume(path) }
                            Spacer()
                            Button("解除关联") {
                                do {
                                    try model.learning?.updatePins(path, from: [point.id], to: [])
                                    model.refreshStudy(browser)
                                } catch { browser.message = error.localizedDescription }
                            }
                        }
                    }
                }
            }
        }.padding(.vertical, 5).buttonStyle(.borderless)
    }
}
