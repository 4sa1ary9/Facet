import FacetCore
import SwiftUI

struct StudyTag: View {
    @Environment(\.colorScheme) private var scheme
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
            .interfaceFont(.callout).fontWeight(.regular)
            .foregroundStyle(color.mix(with: .primary, by: scheme == .dark ? 0.65 : 0.35))
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(color.opacity(scheme == .dark ? 0.24 : 0.10), in: RoundedRectangle(cornerRadius: 4))
            .lineLimit(1).layoutPriority(1)
    }
}

struct RelatedTaskButton: View {
    let source: StudyLink
    let model: TodayModel
    var menu = false
    var keepVisible = false

    var body: some View {
        if let study = model.learning {
            let related = study.relatedTasks[source.id] ?? []
            if menu {
                let available = !related.isEmpty || !study.choices(for: source.id).isEmpty
                if available || keepVisible {
                    Button("关联任务…", systemImage: "link") { model.relatedSource = source }
                        .disabled(!available)
                }
            } else if let first = related.first {
                let extra = related.count == 1 ? "" : " 等 \(related.count) 项"
                Button("关联 " + first.title + extra, systemImage: "link") { model.relatedSource = source }
                    .lineLimit(1).buttonStyle(.borderless).pointerStyle(.link).interfaceFont(.callout)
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
            Text("关联任务").interfaceFont(.title2).bold()
            Text(verbatim: source.title).interfaceFont(.headline).lineLimit(2)
            Text("勾选这次需要一起学的内容。新选的会先加入候选，已有的只建立关联。每项单独记录进度。")
                .interfaceFont(.callout).foregroundStyle(.secondary)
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
                                        Text(verbatim: task.title).interfaceFont(.body).lineLimit(2).help(task.path)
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
                browser.resume(task.path, line: point?.line)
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
                Text(status).interfaceFont(.callout).foregroundStyle(.secondary)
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
