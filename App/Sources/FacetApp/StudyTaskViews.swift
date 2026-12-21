import FacetCore
import SwiftUI

struct StudyTag: View {
    let path: String
    var point: StudyPoint?
    let study: Learning
    let browser: BrowserModel

    private var tag: (String, Color) {
        let library = String(path.prefix { $0 != "/" })
        let folder = browser.libraries.first { $0.id == library }?.root.lastPathComponent
        let names = [library, folder].compactMap { $0?.lowercased() }
        if point?.career == true || names.contains("career") { return ("career", .orange) }
        for name in names {
            switch name {
            case "computer-vision", "cv": return ("cv", .purple)
            case "llm", "llms": return ("llm", .blue)
            case "agent", "agents": return ("agent", .teal)
            case "algorithm", "algorithms": return ("algorithm", .indigo)
            case "artificial-intelligence", "ai": return ("ai", .blue)
            default: continue
            }
        }
        let name = names.first { $0.allSatisfy(\.isASCII) }
        if study.plan.area(of: path) == .research { return (name ?? "research", .purple) }
        return (name ?? "personal", .secondary)
    }

    var body: some View {
        let (name, color) = tag
        Text(verbatim: name)
            .font(.callout.weight(.regular))
            .foregroundStyle(color.mix(with: .primary, by: 0.35))
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 4))
            .lineLimit(1).layoutPriority(1)
    }
}

struct RelatedTaskButton: View {
    let source: StudyLink
    let model: TodayModel
    var menu = false

    var body: some View {
        if let study = model.learning {
            let related = study.relatedTasks[source.id] ?? []
            if menu {
                if !related.isEmpty || !study.choices(for: source.id).isEmpty {
                    Button("关联任务…", systemImage: "link") { model.relatedSource = source }
                }
            } else if let first = related.first {
                let extra = related.count == 1 ? "" : " 等 \(related.count) 项"
                Button("关联 " + first.title + extra, systemImage: "link") { model.relatedSource = source }
                    .lineLimit(1).buttonStyle(.borderless).pointerStyle(.link).font(.callout)
                    .help(related.map(\.title).joined(separator: "、"))
            }
        }
    }
}

struct RelatedTaskSheet: View {
    let source: StudyLink
    let model: TodayModel
    let browser: BrowserModel
    @Environment(\.dismiss) private var dismiss
    @State private var chosen = Set<String>()
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("关联任务").font(.title2.bold())
            Text(verbatim: source.title).font(.headline).lineLimit(2)
            Text("勾选这次需要一起学的内容。新选的会先加入候选，已有的只建立关联。每项单独记录进度。")
                .font(.callout).foregroundStyle(.secondary)
            if let study = model.learning {
                let related = study.relatedTasks[source.id] ?? []
                let choices = study.choices(for: source.id)
                List {
                    if !related.isEmpty {
                        Section("已关联") {
                            ForEach(related) { task in
                                peer(task, study: study)
                            }
                        }
                    }
                    if !choices.isEmpty {
                        Section("文中直接链接的内容") {
                            ForEach(choices) { task in
                                Toggle(isOn: Binding(get: { chosen.contains(task.id) }, set: { on in
                                    if on { chosen.insert(task.id) } else { chosen.remove(task.id) }
                                })) {
                                    HStack {
                                        Text(verbatim: task.title).lineLimit(2).help(task.path)
                                        StudyTag(path: task.path, point: task.pointID.flatMap { study.points[$0] },
                                                 study: study, browser: browser)
                                        Spacer()
                                        if let status = task.status { Text(status).foregroundStyle(.secondary) }
                                    }
                                }.toggleStyle(.checkbox)
                            }
                        }
                    }
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                if model.learning?.choices(for: source.id).isEmpty == false {
                    Button(chosen.isEmpty ? "确认关联" : "确认关联（\(chosen.count)）") {
                        do {
                            try model.updateStudy(browser.index) { try $0.offerRelated(chosen, to: source.id) }
                            dismiss()
                        } catch { self.error = error.localizedDescription }
                    }.keyboardShortcut(.defaultAction).disabled(chosen.isEmpty)
                }
            }
        }.frame(width: 460, height: 380).padding(20)
    }

    private func peer(_ task: StudyLink, study: Learning) -> some View {
        HStack {
            let point = task.pointID.flatMap { study.points[$0] }
            Button(task.title) {
                dismiss()
                browser.open(task.path, line: point?.line)
            }.buttonStyle(.borderless).lineLimit(2).help(task.path)
            StudyTag(path: task.path, point: point, study: study, browser: browser)
            Spacer()
            if let item = study.candidates.first(where: { $0.id == task.id }) {
                let limit = study.limit(for: [item])
                Button("加入待办") {
                    do {
                        try model.updateStudy(browser.index) { try $0.generate([item.id]) }
                        error = nil
                    } catch { self.error = error.localizedDescription }
                }.disabled(limit != nil).help(limit ?? "加入今天的待办")
            } else if let status = task.status {
                Text(status).font(.callout).foregroundStyle(.secondary)
            }
            Button("解除关联") {
                do {
                    try model.updateStudy(browser.index) { try $0.separate(task, from: source) }
                    error = nil
                } catch { self.error = error.localizedDescription }
            }.buttonStyle(.borderless).help("只解除关联，保留各自的任务")
        }
    }
}

struct ReadingProgressSheet: View {
    let item: PlannedReading
    let model: TodayModel
    let browser: BrowserModel
    @Environment(\.dismiss) private var dismiss
    @State private var read = true
    @State private var minutes = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("记录阅读进度").font(.title2.bold())
            if let study = model.learning, let path = study.plan.targets[item.path] {
                Text(verbatim: study.link(path).title).font(.headline).lineLimit(2)
            }
            Picker("阅读进度", selection: $read) {
                Text("读了一部分").tag(true)
                Text("今天没读").tag(false)
            }.pickerStyle(.segmented).labelsHidden()
            let actual = Int(minutes) ?? 0
            if read {
                HStack {
                    Text("今天读了")
                    TextField("分钟数", text: $minutes).frame(width: 58)
                    Text("分钟")
                    Stepper("阅读分钟数", value: Binding(get: { actual }, set: { minutes = String($0) }),
                            in: 1...1440).labelsHidden()
                }
            }
            Text(read ? "仅记录本次用时。明天回到候选区继续读，不算读完。" : "明天重新放入候选区，不计学习时间。")
                .font(.callout).foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("确认") {
                    do {
                        try model.updateStudy(browser.index) { try $0.saveProgress(item, minutes: read ? actual : 0) }
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction).disabled(read && !(1...1440).contains(actual))
            }
        }
        .padding(20).frame(width: 380)
        .onAppear { minutes = String(item.minutes ?? 1) }
    }
}

struct StudyDurationMenu: View {
    let task: StudyTask
    let model: TodayModel
    let browser: BrowserModel
    var maximum = 240

    var body: some View {
        let options = Set([2, 5, 8, 10, 12, 15, 20, 25, 30, 45, 60, task.minutes, min(60, maximum)])
        Menu("调整预计时长", systemImage: "clock") {
            Picker("时长", selection: Binding(get: { task.minutes }, set: { value in
                do {
                    try model.updateStudy(browser.index) { try $0.setMinutes(value, for: task) }
                } catch { browser.message = error.localizedDescription }
            })) {
                ForEach(options.filter { $0 <= maximum }.sorted(), id: \.self) { value in
                    Text("\(value) 分钟").tag(value)
                }
            }
            .pickerStyle(.inline).labelsHidden()
        }
    }
}
