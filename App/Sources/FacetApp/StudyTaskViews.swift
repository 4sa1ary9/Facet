import FacetCore
import SwiftUI

struct StudyTag: View {
    @Environment(\.colorScheme) private var scheme
    let name: String
    let color: Color

    var body: some View {
        Text(verbatim: name)
            .interfaceFont(.callout).fontWeight(.regular)
            .foregroundStyle(color.mix(with: .primary, by: scheme == .dark ? 0.65 : 0.35))
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(color.opacity(scheme == .dark ? 0.24 : 0.10), in: RoundedRectangle(cornerRadius: 4))
            .lineLimit(1).layoutPriority(1)
    }
}

extension StudyTag {
    init(path: String, point: StudyPoint? = nil, browser: BrowserModel) {
        // 原文件找不到的划线只有磁盘路径，开头不一定是库 ID。
        let library = browser.libraries.library(for: path)
            ?? browser.libraries.document(at: URL(fileURLWithPath: path, relativeTo: browser.root))?.library
        // 放在其他库里的求职内容单独归为 career，见 PLAN §3.2。
        if point?.career == true, library?.isCareer != true {
            self.init(name: "career", color: .orange)
        } else {
            self.init(name: library?.tag ?? path.prefix { $0 != "/" }.lowercased(), color: library?.color.tint ?? .secondary)
        }
    }

    // 日志只存改过的标签名，颜色取自声明了同名标签的库。
    init(_ mark: Highlight, browser: BrowserModel) {
        if let tag = mark.tag {
            self.init(name: tag, color: browser.libraries.first { $0.tag == tag }?.color.tint ?? .secondary)
        } else {
            self.init(path: mark.currentOrOriginalPath, browser: browser)
        }
    }
}

private extension FacetCore.Library.Color {
    var tint: Color {
        switch self {
        case .orange: .orange
        case .green: .green
        case .teal: .teal
        case .blue: .blue
        case .indigo: .indigo
        case .purple: .purple
        case .pink: .pink
        case .brown: .brown
        case .gray: .secondary
        }
    }
}

// 学习状态用描边胶囊放在第二行，与标题旁填色的领域标签区分。
struct StageTag: View {
    let stage: StudyTask.Stage

    var body: some View {
        let (name, hint, style): (String, String, AnyShapeStyle) = switch stage {
        case .fresh: ("new", "之前没有学过", AnyShapeStyle(.accent))
        case .ongoing: ("continue", "读过一部分，还没读完", AnyShapeStyle(.secondary))
        case .review: ("review", "之前学过或读完过", AnyShapeStyle(.secondary))
        }
        Text(verbatim: name).interfaceFont(.caption).fontWeight(.medium)
            .padding(.horizontal, 7).padding(.vertical, 1)
            .overlay { Capsule().strokeBorder(style, lineWidth: 1) }
            .foregroundStyle(style).fixedSize().help(hint).accessibilityLabel(hint)
    }
}

// 学过的内容在标题前加重复图标，其余不加。读屏由同行的 StageTag 说明。
struct StudyTitle: View {
    let title: String
    let stage: StudyTask.Stage?

    var body: some View {
        let title = Text(verbatim: title)
        if stage == .review {
            Text("\(Text(Image(systemName: "arrow.clockwise")).foregroundStyle(.secondary)) \(title)")
        } else { title }
    }
}

// 优先按主线分组，其余按领域和关联分组，组内依次为复习、续读和新内容。
struct StudyGroups<Row: View>: View {
    let items: [StudyTask]
    let study: Learning
    let browser: BrowserModel
    var dividerInset: CGFloat = 30
    var addAll: (([StudyTask]) -> Void)?
    // 第二个参数是行内要写的领域标签，组名已写明时为空。
    @ViewBuilder let row: (StudyTask, StudyTag?) -> Row

    private var groups: [[StudyTask]] {
        var groups = [(name: String, items: [StudyTask])]()
        for item in items {
            let peers = Set((study.relatedTasks[item.id] ?? []).map(\.id))
            let track = study.placement(of: item)?.track
            let name = track?.uuidString ?? tag(item).name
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
            let id = group.first.flatMap { study.placement(of: $0)?.track }
            let title = study.tracks.first { $0.id == id }.map {
                Text(verbatim: $0.title).interfaceFont(.callout).foregroundStyle(.secondary)
            }
            StudyGroupCard {
                if let addAll, group.count > 1 {
                    // 没有主线时用领域标签作组名。
                    let name = title == nil ? tag(group[0]) : nil
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        addButton(group, action: addAll)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .firstTextBaseline, spacing: 7) {
                                title
                                name
                                Spacer(minLength: 0)
                                Text("共 \(group.reduce(0) { $0 + study.manualMinutes(for: $1) }) 分钟")
                                    .monospacedDigit().interfaceFont(.callout).foregroundStyle(.secondary).fixedSize()
                                // 占住行内菜单的宽度，与各行时长对齐。
                                Image(systemName: "ellipsis.circle").hidden()
                            }
                            rows(group, under: name)
                        }
                    }
                    .padding(.top, 7)
                } else {
                    title
                    rows(group)
                }
            }
        }
    }

    private func rows(_ group: [StudyTask], under name: StudyTag? = nil) -> some View {
        ForEach(group) { item in
            if item.id != group.first?.id { Divider().padding(.leading, dividerInset) }
            let tag = tag(item)
            let row = row(item, tag.name == name?.name ? nil : tag)
            if let topic = study.placement(of: item)?.topic { row.help(topic) }
            else { row }
        }
    }

    private func tag(_ item: StudyTask) -> StudyTag {
        StudyTag(path: item.path, point: item.point, browser: browser)
    }

    private func addButton(_ group: [StudyTask], action: @escaping ([StudyTask]) -> Void) -> some View {
        let limit = study.limit(for: group)
        return Button("整组加入今日待办", systemImage: "plus.circle") { action(group) }
            .labelStyle(.iconOnly).buttonStyle(.quiet).interfaceFont(.title3)
            .pointerStyle(.link).disabled(limit != nil).help(limit ?? "将这 \(group.count) 项加入今日待办")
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
                                        StudyTag(path: task.path, point: task.pointID.flatMap { study.points[$0] }, browser: browser)
                                        Spacer()
                                        if let status = task.status { Text(status).foregroundStyle(.secondary) }
                                    }
                                }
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
                        error = model.updateStudy(browser, "添加关联任务", undoable: false) { try $0.offerRelated(chosen, to: source.id) }.error?.localizedDescription
                        if error == nil { dismiss() }
                    }.keyboardShortcut(.defaultAction).disabled(chosen.isEmpty)
                }
            }
        }.frame(width: 460, height: 380).padding(20).controlStyles()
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
            StudyTag(path: task.path, point: point, browser: browser)
            Spacer()
            if let item = study.candidates.first(where: { $0.id == task.id }) {
                let limit = study.limit(for: [item])
                Button("加入待办") {
                    error = model.updateStudy(browser, "加入今日待办") { try $0.generate([item.id]) }.error?.localizedDescription
                    if error == nil { dismiss() }
                }.disabled(limit != nil).help(limit ?? "加入今天的待办")
            } else if let status = task.status {
                Text(status).interfaceFont(.callout).foregroundStyle(.secondary)
            }
            Button("解除关联") {
                error = model.updateStudy(browser, "解除关联", undoable: false) { try $0.separate(task, from: source) }.error?.localizedDescription
            }.buttonStyle(.quiet).help("只解除关联，保留各自的任务")
        }
    }
}
