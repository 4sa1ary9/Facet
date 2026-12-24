import FacetCore
import SwiftUI

struct HighlightSidebar: View {
    let browser: BrowserModel
    let today: TodayModel
    @Environment(\.colorScheme) private var scheme
    @State private var query = ""
    @State private var tag = ""

    var body: some View {
        TextField("搜索划线", text: $query)
            .textFieldStyle(.roundedBorder).padding(.horizontal, 12).padding(.top, 8)
        if let study = today.learning {
            results(study)
        } else if let error = today.studyError {
            Text(error).foregroundStyle(.secondary).padding()
        }
    }

    private func results(_ study: Learning) -> some View {
        let papers = Dictionary(uniqueKeysWithValues: browser.papers.map { ($0.path, $0.title) })
        let group = study.highlightGroup
        func title(_ key: String) -> String {
            papers[key] ?? browser.notes[key]?.title ?? (key as NSString).lastPathComponent
        }
        func domain(_ path: String) -> String {
            StudyTag.resolve(path, study: study, browser: browser).0
        }
        let tags = browser.highlightTags(study)
        let matches = study.marks.values.filter { mark in
            let path = mark.path ?? mark.file
            return query.isEmpty || [mark.anchor.text, path, mark.file, title(path), title(group(mark))].contains {
                $0.localizedCaseInsensitiveContains(query)
            } || mark.anchor.heading.contains { $0.localizedCaseInsensitiveContains(query) }
        }
        let counts = Dictionary(grouping: matches) { $0.tag ?? domain($0.path ?? $0.file) }
        let items = (tag.isEmpty ? matches : counts[tag] ?? []).sorted { $0.created > $1.created }
        let groups = Dictionary(grouping: items, by: group)
        let available = items.filter { !$0.paused }
        let due = items.filter { $0.isDue(on: study.day) }
        var seen = Set<String>()
        let keys = items.map(group).filter { seen.insert($0).inserted }
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Picker("领域", selection: $tag) {
                    Text("全部标签 · \(matches.count)").tag("")
                    ForEach(counts.keys.sorted(), id: \.self) { name in
                        Text("\(name) · \(counts[name]?.count ?? 0)").tag(name)
                    }
                    if !tag.isEmpty && counts[tag] == nil { Text("\(tag) · 0").tag(tag) }
                }.labelsHidden()
                Spacer(minLength: 4)
                Menu("复习") {
                    Button("到期的 \(due.count) 条") { today.startHighlights(browser, selection: due) }.disabled(due.isEmpty)
                    Button("全部 \(available.count) 条") { today.startHighlights(browser, selection: available) }.disabled(available.isEmpty)
                }
                .fixedSize().disabled(available.isEmpty)
            }.controlSize(.small).padding(.horizontal, 12).padding(.vertical, 8)
            List {
                if study.marks.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("暂无划线")
                        Text("选中文字后点“划线”，或按 ⌃⇧H").interfaceFont(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else if items.isEmpty {
                    Text("没有匹配的划线").foregroundStyle(.secondary)
                }
                ForEach(keys, id: \.self) { key in
                    let entries = groups[key] ?? []
                    Section {
                        ForEach(entries) { mark in
                            row(mark, study: study, tags: tags)
                        }
                    } header: {
                        HStack {
                            Text(title(key)).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 4)
                            Text("\(entries.count)").monospacedDigit().padding(.trailing, 6)
                        }.help(key)
                    }
                }
            }
        }
    }

    private func row(_ mark: Highlight, study: Learning, tags: [String]) -> some View {
        let path = mark.path ?? mark.file
        let due = mark.isDue(on: study.day)
        let icon = mark.paused ? "pause.circle" : Learning.isMastered(intervalDays: mark.intervalDays) ? "circle.fill" : "circle.lefthalf.filled"
        let detail = mark.page.map { "PDF · 第 \($0) 页" } ?? mark.anchor.heading.last ?? "正文"
        let current = browser.path == mark.path && browser.active.selectedHighlight == mark.id
        return Button { browser.openHighlight(mark) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: icon).interfaceFont(.caption)
                    .foregroundStyle(due ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .accessibilityLabel(mark.paused ? "已暂停" : due ? "今日待复习" : "下次复习 " + mark.due)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: mark.anchor.text).interfaceFont(.body).lineLimit(3).multilineTextAlignment(.leading)
                    HStack(spacing: 5) {
                        Text(mark.path == nil ? "文件未找到" : detail)
                            .interfaceFont(.caption).foregroundStyle(.secondary).lineLimit(1)
                        if let tag = mark.tag { StudyTag(path: tag, study: study, browser: browser) }
                    }
                }
                .padding(.leading, 9)
                .overlay(alignment: .leading) {
                    Capsule().fill(Color(nsColor: mark.color.ink(dark: scheme == .dark, line: true))).frame(width: 3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(5).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(path)
        .modifier(StudyRowBackground(selected: current))
        .contextMenu {
            Button("打开原文") { browser.openHighlight(mark) }.disabled(mark.path == nil)
            HighlightMenu(browser: browser, today: today, mark: mark, tags: tags)
            Divider()
            Button("移除划线") {
                today.changeHighlight(browser, "移除划线") { try $0.removeHighlight(mark.id) }
            }
        }
    }
}

extension BrowserModel {
    func highlightTags(_ study: Learning) -> [String] {
        Set(libraries.map { StudyTag.resolve($0.id, study: study, browser: self).0 })
            .union(study.marks.values.compactMap(\.tag)).sorted()
    }
}

struct HighlightMenu: View {
    let browser: BrowserModel
    let today: TodayModel
    let mark: Highlight
    let tags: [String]

    var body: some View {
        let path = mark.path ?? mark.file
        Button("复制引用") {
            let target = path.lowercased().hasSuffix(".md") ? String(path.dropLast(3)) : path
            let anchor = mark.page.map { "#page=\($0)" } ?? mark.anchor.heading.last.map { "#" + $0 } ?? ""
            let quote = mark.anchor.text.replacingOccurrences(of: "\n", with: "\n> ")
            BrowserModel.copyHighlightText("> \(quote)\n[[@\(target)\(anchor)]]")
            browser.active.dismissHighlight()
        }
        Menu("更改标签") {
            ForEach(tags, id: \.self) { name in
                Button {
                    today.changeHighlight(browser, "更改标签") { try $0.editHighlight(mark.id, tag: name) }
                } label: {
                    if mark.tag == name { Label(name, systemImage: "checkmark") } else { Text(name) }
                }
            }
            Divider()
            Button("恢复默认标签") {
                today.changeHighlight(browser, "恢复默认标签") { try $0.editHighlight(mark.id, tag: "") }
            }.disabled(mark.tag == nil)
        }
        Button(mark.paused ? "恢复复习" : "暂停复习") {
            today.changeHighlight(browser, mark.paused ? "恢复复习" : "暂停复习") {
                try $0.editHighlight(mark.id, paused: !mark.paused)
            }
        }
    }
}
