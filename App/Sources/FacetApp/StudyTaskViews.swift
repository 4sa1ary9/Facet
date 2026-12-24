import FacetCore
import SwiftUI

struct StudyTag: View {
    @Environment(\.colorScheme) private var scheme
    let path: String
    var point: StudyPoint?
    let study: Learning
    let browser: BrowserModel

    static func resolve(_ path: String, career: Bool = false, study: Learning, browser: BrowserModel) -> (String, Color) {
        let library = String(path.prefix { $0 != "/" })
        let folder = browser.libraries.first { $0.id == library }?.root.lastPathComponent
        let names = [library, folder].compactMap { $0?.lowercased() }
        if career || names.contains("career") { return ("career", .orange) }
        for name in names {
            switch name {
            case "computer-vision", "cv": return ("cv", .purple)
            case "llm", "llms": return ("llm", .blue)
            case "agent", "agents": return ("agent", .teal)
            case "backend": return ("backend", .green)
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
        let (name, color) = Self.resolve(path, career: point?.career == true, study: study, browser: browser)
        Text(verbatim: name)
            .interfaceFont(.callout).fontWeight(.regular)
            .foregroundStyle(color.mix(with: .primary, by: scheme == .dark ? 0.65 : 0.35))
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(color.opacity(scheme == .dark ? 0.24 : 0.10), in: RoundedRectangle(cornerRadius: 4))
            .lineLimit(1).layoutPriority(1)
    }
}

// 学习状态用描边胶囊放在第二行，与标题旁填色的领域标签区分。
struct StageTag: View {
    let stage: StudyTask.Stage

    var body: some View {
        let (name, hint, style): (String, String, AnyShapeStyle) = switch stage {
        case .fresh: ("new", "之前没有学过", AnyShapeStyle(.tint))
        case .ongoing: ("continue", "读过一部分，还没读完", AnyShapeStyle(.secondary))
        case .review: ("review", "之前学过或读完过", AnyShapeStyle(.secondary))
        }
        Text(verbatim: name).interfaceFont(.caption).fontWeight(.medium)
            .padding(.horizontal, 7).padding(.vertical, 1)
            .overlay { Capsule().strokeBorder(style, lineWidth: 1) }
            .foregroundStyle(style).fixedSize().help(hint).accessibilityLabel(hint)
    }
}

// 只标明状态，不可点击，半圆与侧栏的「学习中」一致。读屏由同行的 StageTag 说明。
struct StageIcon: View {
    let stage: StudyTask.Stage

    var body: some View {
        let name = switch stage {
        case .fresh: "circle"
        case .ongoing: "circle.lefthalf.filled"
        case .review: "arrow.clockwise"
        }
        // 各图标宽度不同，统一占一个圆的宽度，标题才能对齐。
        Image(systemName: "circle").hidden().overlay { Image(systemName: name) }
            .foregroundStyle(.secondary).accessibilityHidden(true)
    }
}

// 优先按主线分组，其余按领域和关联分组，组内依次为复习、续读和新内容。
struct StudyGroups<Row: View>: View {
    let items: [StudyTask]
    let study: Learning
    let browser: BrowserModel
    var dividerInset: CGFloat = 30
    @ViewBuilder let row: (StudyTask) -> Row

    private var groups: [[StudyTask]] {
        var groups = [(name: String, items: [StudyTask])]()
        for item in items {
            let peers = Set((study.relatedTasks[item.id] ?? []).map(\.id))
            let track = study.placement(of: item)?.track
            let name = track?.uuidString ?? StudyTag.resolve(item.path, career: item.point?.career == true, study: study, browser: browser).0
            if let i = groups.firstIndex(where: { group in
                track == nil && group.items.contains { peers.contains($0.id) && study.placement(of: $0) == nil }
            })
                ?? groups.firstIndex(where: { $0.name == name }) { groups[i].items.append(item) }
            else { groups.append((name, [item])) }
        }
        return groups.map { group in
            [StudyTask.Stage.review, .ongoing, .fresh].flatMap { stage in group.items.filter { $0.stage(in: study.plan) == stage } }
        }
    }

    var body: some View {
        ForEach(groups, id: \.first?.id) { group in
            StudyGroupCard {
                if let first = group.first, let id = study.placement(of: first)?.track,
                   let track = study.tracks.first(where: { $0.id == id }) {
                    Text(verbatim: track.title).interfaceFont(.callout).foregroundStyle(.secondary)
                }
                ForEach(group) { item in
                    if item.id != group.first?.id { Divider().padding(.leading, dividerInset) }
                    if let topic = study.placement(of: item)?.topic { row(item).help(topic) }
                    else { row(item) }
                }
            }
        }
    }
}

struct StudyGroupCard<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 4) { content }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(.primary.opacity(scheme == .dark ? 0.075 : 0.035), in: RoundedRectangle(cornerRadius: 9))
    }
}

struct RelatedTaskButton: View {
    let source: StudyLink
    let model: TodayModel
    var keepVisible = false

    var body: some View {
        if let study = model.learning {
            let available = study.relatedTasks[source.id]?.isEmpty == false || !study.choices(for: source.id).isEmpty
            if available || keepVisible {
                Button("关联任务…", systemImage: "link") { model.relatedSource = source }
                    .disabled(!available)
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
                        error = model.updateStudy(browser, "添加关联任务", undoable: false) { try $0.offerRelated(chosen, to: source.id) }.error
                        if error == nil { dismiss() }
                    }.keyboardShortcut(.defaultAction).disabled(chosen.isEmpty)
                }
            }
        }.frame(width: 460, height: 380).padding(20)
    }

    private func peer(_ task: StudyLink, study: Learning) -> some View {
        HStack {
            let point = task.pointID.flatMap { study.points[$0] }
            Button {
                dismiss()
                browser.resume(task.path, line: point?.line, taskID: task.id)
            } label: {
                Text(verbatim: task.title).interfaceFont(.body).lineLimit(2).multilineTextAlignment(.leading)
            }.buttonStyle(.plain).pointerStyle(.link).help(task.path)
            StudyTag(path: task.path, point: point, study: study, browser: browser)
            Spacer()
            if let item = study.candidates.first(where: { $0.id == task.id }) {
                let limit = study.limit(for: [item])
                Button("加入待办") {
                    error = model.updateStudy(browser, "加入今日待办") { try $0.generate([item.id]) }.error
                    if error == nil { dismiss() }
                }.disabled(limit != nil).help(limit ?? "加入今天的待办")
            } else if let status = task.status {
                Text(status).interfaceFont(.callout).foregroundStyle(.secondary)
            }
            Button("解除关联") {
                error = model.updateStudy(browser, "解除关联", undoable: false) { try $0.separate(task, from: source) }.error
            }.buttonStyle(.borderless).help("只解除关联，保留各自的任务")
        }
    }
}
