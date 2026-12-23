import FacetCore
import SwiftUI

enum StudySection: String, CaseIterable {
    case files = "文件", knowledge = "知识点", paper = "论文", career = "求职", highlights = "划线"

    var symbol: String {
        switch self {
        case .files: "folder"
        case .knowledge: "rectangle.stack"
        case .paper: "books.vertical"
        case .career: "briefcase"
        case .highlights: "highlighter"
        }
    }
}

struct FavoriteButton: View {
    let browser: BrowserModel
    let id: String

    var body: some View {
        let pinned = browser.favorites.contains(id)
        Button(pinned ? "移出专注区" : "加入专注区", systemImage: pinned ? "star.slash" : "star") {
            browser.toggleFavorite(id)
        }
    }
}

struct FocusItems: View {
    let browser: BrowserModel
    let today: TodayModel

    private var pinned: [String] {
        var ids = browser.favorites
        if let study = today.learning {
            for id in browser.favorites {
                if let point = study.points[id], point.block == nil { ids.remove(point.path) }
            }
            if browser.focusOnly {
                for point in study.selected {
                    ids.remove(point.id)
                    if point.block == nil { ids.remove(point.path) }
                }
                ids.subtract(study.reading.compactMap { study.plan.targets[$0.path] })
            }
        }
        return ids.sorted()
    }

    var body: some View {
        let items = pinned
        if !items.isEmpty || (browser.focusOnly && browser.favorites.isEmpty) {
            Section("专注区") {
                if browser.favorites.isEmpty {
                    Text("右键点按笔记或卡片即可加入。")
                        .foregroundStyle(.secondary).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(items, id: \.self) { id in
                    if let point = today.learning?.points[id] {
                        CardButton(point: point, browser: browser, today: today)
                    } else if let note = browser.notes[id] {
                        NoteButton(note: note, browser: browser, today: today)
                    } else {
                        Text("未找到 · " + id).foregroundStyle(.secondary).lineLimit(1)
                            .contextMenu { FavoriteButton(browser: browser, id: id) }
                    }
                }
            }
        }
    }
}

struct StudySidebar: View {
    let browser: BrowserModel
    let today: TodayModel
    @State private var query = ""
    @State private var material = ""

    private func matches(_ text: String) -> Bool {
        query.isEmpty || text.localizedCaseInsensitiveContains(query)
    }

    private func matches(_ path: String, _ title: String) -> Bool {
        matches(path + " " + title + " " + (browser.notes[path]?.aliases.joined(separator: " ") ?? ""))
    }

    var body: some View {
        let career = browser.section == .career
        if !browser.focusOnly {
            VStack(spacing: 6) {
                TextField(career ? "公司、JD 或题目" : "搜索标题、库或分类", text: $query)
                    .textFieldStyle(.roundedBorder)
                if career, let notes = today.learning?.careerNotes, !notes.isEmpty {
                    Picker("关联材料", selection: $material) {
                        Text("全部面经与 JD").tag("")
                        ForEach(notes, id: \.self) { path in Text(browser.notes[path]?.title ?? path).tag(path) }
                    }.labelsHidden().controlSize(.small)
                }
            }.padding(.horizontal, 12).padding(.vertical, 8)
        }
        List {
            FocusItems(browser: browser, today: today)
            if browser.focusOnly {
                if let study = today.learning, !study.selected.isEmpty || !study.reading.isEmpty {
                    Section("今日待办") {
                        ForEach(study.selected) { CardButton(point: $0, browser: browser, today: today) }
                        ForEach(study.reading, id: \.path) { item in
                            if let path = study.plan.targets[item.path], let note = browser.notes[path] {
                                NoteButton(note: note, browser: browser, today: today, taskID: StudyTask.readingID(path))
                            }
                        }
                    }
                }
            } else if browser.section == .paper {
                let papers = browser.papers.filter { matches($0.path, $0.title) }
                let groups = Dictionary(grouping: papers, by: \.category)
                if papers.isEmpty { Text("没有匹配的论文").foregroundStyle(.secondary) }
                ForEach(groups.keys.sorted(), id: \.self) { category in
                    Section(category) {
                        ForEach(groups[category] ?? [], id: \.path) { paper in
                            if let note = browser.notes[paper.path] {
                                NoteButton(note: note, browser: browser, today: today)
                            }
                        }
                    }
                }
            } else if let study = today.learning {
                let items = study.points.values.filter { point in
                    guard career ? point.career : point.knowledge else { return false }
                    if !career { return matches(point.path, point.title) }
                    let links = point.related.union(point.pins)
                    guard material.isEmpty || links.contains(material) else { return false }
                    return matches(point.path, point.title) || links.contains { matches($0, browser.notes[$0]?.title ?? "") }
                }.sorted { ($0.path, $0.line ?? -1, $0.id) < ($1.path, $1.line ?? -1, $1.id) }
                let groups = Dictionary(grouping: items) { point in
                    if career { return point.block?.hasPrefix("p-") == true ? "项目题库" : "题库" }
                    return point.topic
                }
                if items.isEmpty { Text("没有匹配的卡片").foregroundStyle(.secondary) }
                ForEach(groups.keys.sorted(), id: \.self) { group in
                    let points = groups[group] ?? []
                    let learned = points.count { $0.due != nil }
                    Section {
                        ForEach(points) { CardButton(point: $0, browser: browser, today: today) }
                    } header: {
                        HStack {
                            Text(group).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 4)
                            Text("已学 \(learned) / \(points.count)").monospacedDigit().fixedSize()
                        }
                    }
                }
                if career {
                    Section("面经与 JD") {
                        ForEach(study.careerNotes, id: \.self) { path in
                            if let note = browser.notes[path], material.isEmpty || path == material, matches(path, note.title) {
                                NoteButton(note: note, browser: browser, today: today)
                            }
                        }
                    }
                }
            }
        }
        .onChange(of: browser.section) { query = ""; material = "" }
        .onChange(of: today.learning?.careerNotes) { if today.learning?.careerNotes.contains(material) != true { material = "" } }
    }
}

private struct NoteButton: View {
    let note: LinkDestination
    let browser: BrowserModel
    let today: TodayModel
    var taskID: String?

    var body: some View {
        let current = browser.path == note.path || browser.paper(for: browser.active)?.path == note.path
        Button { browser.resume(note.path, taskID: taskID) } label: {
            let pinned = browser.focusOnly && browser.favorites.contains(note.path)
            Label(browser.papers.first(where: { $0.path == note.path })?.title ?? note.title,
                  systemImage: pinned ? "star.fill" : "doc.text").interfaceFont(.body).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading).padding(5).contentShape(Rectangle())
        }.buttonStyle(.plain).help(note.path)
        .modifier(StudyRowBackground(selected: current))
        .contextMenu {
            FavoriteButton(browser: browser, id: note.path)
            Button("加入阅读候选") { today.offerReading(note.path, browser: browser) }
            Button("设为参考资料…") { today.presentMaterial(note.path, browser: browser) }
            Button("在右侧分屏打开") { browser.openBeside(note.path) }
        }
    }
}

private struct CardButton: View {
    let point: StudyPoint
    let browser: BrowserModel
    let today: TodayModel
    @State private var showing = false

    private var current: Bool {
        guard browser.path == point.path else { return false }
        guard let line = point.line else { return true }
        let editor = browser.editor
        let offset = editor.textView.selectedRange().location
        return offset <= editor.state.doc.length && editor.state.doc.lineAt(offset).number - 1 == line
    }

    var body: some View {
        let pinned = browser.focusOnly && (browser.favorites.contains(point.id) ||
            (point.block == nil && browser.favorites.contains(point.path)))
        let (icon, state) = switch point.mastery {
        case .new: ("circle", "未学")
        case .learning: ("circle.lefthalf.filled", "学习中")
        case .mastered: ("circle.fill", "已掌握")
        }
        let due = point.due.map { $0 <= (today.learning?.day ?? "") } == true
        let hint = state + (due ? " · 今日待复习" : "")
        Button { showing.toggle() } label: {
            HStack(spacing: 7) {
                Image(systemName: icon).interfaceFont(.caption)
                    .foregroundStyle(due ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .accessibilityLabel(hint)
                Text(point.title).interfaceFont(.body).lineLimit(2).multilineTextAlignment(.leading)
                if pinned { Image(systemName: "star.fill").interfaceFont(.caption).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(5).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(hint + "\n" + point.path)
        .modifier(StudyRowBackground(selected: showing || current))
        .contextMenu {
            FavoriteButton(browser: browser, id: point.id)
            if point.block == nil && browser.favorites.contains(point.path) {
                Button("移出置顶笔记") { browser.toggleFavorite(point.path) }
            }
            Button("打开笔记") { browser.resume(point.path, line: point.line, taskID: point.id) }
        }
        .popover(isPresented: $showing, arrowEdge: .trailing) {
            let selected = today.learning?.selected.first { $0.id == point.id }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(point.path).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    Spacer()
                    if selected != nil { Text("今日待办").foregroundStyle(.tint) }
                    else if let due = point.due, due > (today.learning?.day ?? "") { Text("下次复习 " + due) }
                    else {
                        Button("加入今日待办") {
                            today.updateStudy(browser, "加入今日待办") { try $0.addToToday(point.id) }
                            showing = false
                        }
                    }
                }
                Divider()
                StudyRow(task: StudyTask(point: selected ?? point), model: today, browser: browser)
            }
            .padding().frame(width: 428)
            .onChange(of: browser.path) { showing = false }
            .onChange(of: today.materials?.id) { showing = false }
            .onChange(of: today.relatedSource?.id) { showing = false }
            .onChange(of: selected?.id) { if selected == nil { showing = false } }
        }
    }
}
