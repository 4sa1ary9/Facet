import FacetCore
import SwiftUI

struct StudyTag: View {
    let path: String
    var point: StudyPoint?
    let study: Learning
    let browser: BrowserModel

    private var tag: (String, Color) {
        if study.plan.area(of: path) == .research { return ("课题", .purple) }
        if point?.career == true { return ("求职", .orange) }
        let library = String(path.prefix { $0 != "/" })
        let folder = browser.libraries.first { $0.id == library }?.root.lastPathComponent
        switch (folder ?? library).lowercased() {
        case "llm", "llms": return ("LLM", .blue)
        case "agent", "agents": return ("Agent", .teal)
        case "algorithm", "algorithms": return ("算法", .indigo)
        case "artificial-intelligence": return ("AI", .blue)
        default: return (library, .secondary)
        }
    }

    var body: some View {
        let (name, color) = tag
        Text(verbatim: name).font(.caption.weight(.medium)).foregroundStyle(color)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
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
            let hasChoices = !study.choices(for: source.id).isEmpty
            if menu {
                if !related.isEmpty || hasChoices {
                    Button("关联任务…", systemImage: "link") { model.relatedSource = source }
                }
            } else if !related.isEmpty || (source.pointID == nil && hasChoices) {
                let extra = related.count == 1 ? "" : " 等 \(related.count) 项"
                let label = related.first.map { "关联 " + $0.title + extra } ?? "选择关联任务"
                Button(label, systemImage: "link") { model.relatedSource = source }
                    .lineLimit(1).buttonStyle(.borderless).pointerStyle(.link).font(.callout)
                    .foregroundStyle(.tint)
                    .help(related.isEmpty ? "选择需要一起学的内容" : related.map(\.title).joined(separator: "、"))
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
            Text("今天读到这里").font(.title2.bold())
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

struct PaperDuration: View {
    let item: PlannedReading
    let minutes: Int
    let model: TodayModel
    let browser: BrowserModel

    var body: some View {
        Menu("本次 \(minutes) 分钟") {
            ForEach([5, 10, 15, 20, 25, 30, 45, 60], id: \.self) { value in
                Button("\(value) 分钟") {
                    do {
                        try model.updateStudy(browser.index) { try $0.setPaperMinutes(value, for: item) }
                    } catch { browser.message = error.localizedDescription }
                }.disabled(value == minutes)
            }
        }.menuStyle(.borderlessButton).fixedSize().font(.callout).monospacedDigit()
            .help("调整这次阅读的预留时间，论文可以分多天读")
    }
}
