import FacetCore
import FloKit
import SwiftUI

extension BrowserModel {
    nonisolated static func matches(_ query: String, in destinations: [LinkDestination], library: String? = nil, limit: Int) -> [LinkDestination] {
        let matcher = FuzzyMatcher(query)
        var results = [(item: LinkDestination, score: Int)]()
        for item in destinations {
            if let library {
                guard item.library == library else { continue }
            } else if !item.isNote { continue }
            if query.isEmpty {
                results.append((item, 0))
                if results.count == limit { break }
                continue
            }
            if Task.isCancelled { return [] }
            if let score = item.matchScore(query, fuzzy: matcher.score) {
                results.append((item, score))
            }
        }
        return results.sorted { $0.score > $1.score }.prefix(limit).map(\.item)
    }

    func completions(_ query: String, limit: Int) -> [WikiCompletion] {
        guard let source = library?.id else { return [] }
        var id = source
        var term = query
        if query.hasPrefix("@") {
            guard let slash = query.firstIndex(of: "/") else {
                let matcher = FuzzyMatcher(String(query.dropFirst()))
                return libraries.compactMap { library -> WikiCompletion? in
                    guard matcher.score(library.id) != nil else { return nil }
                    return WikiCompletion(label: "@" + library.id, detail: "知识库", insert: "@\(library.id)/")
                }
            }
            id = String(query[query.index(after: query.startIndex)..<slash])
            term = String(query[query.index(after: slash)...])
        }
        return Self.matches(term, in: destinations, library: id, limit: limit).map {
            WikiCompletion(label: $0.title, detail: $0.relative, insert: $0.target(from: source))
        }
    }
}

enum PickerMode: String, CaseIterable {
    case notes = "笔记", fullText = "全文", outline = "大纲", backlinks = "反向链接"

    var prompt: String {
        switch self {
        case .notes: "搜索文件名、标题或别名"
        case .fullText: "搜索所有知识库的内容"
        case .outline: "筛选当前笔记的标题"
        case .backlinks: "筛选链接到这里的笔记"
        }
    }
}

private struct ResultRow: Sendable {
    let title: String
    let detail: String
    let path: String
    var line: Int?
    var level = 0
    var snippet: String?

    static func note(_ item: LinkDestination) -> Self {
        Self(title: item.title, detail: item.path, path: item.path)
    }
}

struct LinkPicker: View {
    let model: BrowserModel
    let mode: PickerMode
    @FocusState private var focused: Bool
    @State private var query = ""
    @State private var selected = 0
    @State private var items = [ResultRow]()
    @State private var loading = false
    @State private var error: String?

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(mode.prompt, text: $query)
                    .textFieldStyle(.plain).font(.title3).focused($focused)
                    .onSubmit { if items.indices.contains(selected) { choose(items[selected]) } }
                if loading { ProgressView().controlSize(.small) }
                Button("关闭", systemImage: "xmark.circle.fill") { model.picker = nil }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary).help("关闭 (Esc)")
            }
            .padding(16)
            Picker("搜索范围", selection: Binding(get: { mode }, set: { model.picker = $0 })) {
                ForEach(PickerMode.allCases, id: \.self) { option in
                    if model.file != nil || option == .notes || option == .fullText {
                        Text(option == .backlinks ? "反向链接 (\(model.backlinks.count))" : option.rawValue).tag(option)
                    }
                }
            }
            .pickerStyle(.segmented).labelsHidden().padding(.horizontal, 14).padding(.bottom, 10)
            Divider()
            results
            Divider()
            HStack {
                Text(mode == .notes && term.isEmpty && !model.recent.isEmpty ? "最近打开" : mode.rawValue)
                Spacer()
                Text("↑ ↓ 选择     ↩ 打开     esc 关闭")
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 16).padding(.vertical, 8)
        }
        .task(id: [mode.rawValue, term, String(model.revision), model.path ?? ""]) { await search() }
        .defaultFocus($focused, true, priority: .userInitiated)
        .onAppear { focused = true }
        .onChange(of: mode) { old, new in
            if old == .outline || new == .outline || old == .backlinks || new == .backlinks { query = "" }
            focused = true
        }
        .onKeyPress(keys: [.upArrow, .downArrow]) { key in
            selected = max(0, min(selected + (key.key == .upArrow ? -1 : 1), items.count - 1))
            return .handled
        }
        .onExitCommand { model.picker = nil }
    }

    private var results: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(items.indices, id: \.self) { i in
                        let item = items[i]
                        Button { choose(item) } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                highlight(item.title).fontWeight(.medium).lineLimit(1)
                                if let snippet = item.snippet {
                                    highlight(snippet.replacing("\n", with: " ")).lineLimit(2).font(.callout)
                                }
                                if !item.detail.isEmpty {
                                    Text(item.detail).font(.caption).foregroundStyle(.secondary)
                                        .lineLimit(1).truncationMode(.middle)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, CGFloat(item.level) * 14)
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(i == selected ? Color.accentColor.opacity(0.15) : .clear,
                                        in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).help(item.detail.isEmpty ? item.title : item.detail)
                        .accessibilityAddTraits(i == selected ? .isSelected : [])
                    }
                }.padding(6)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                if items.isEmpty && !loading {
                    Text(error ?? emptyMessage).foregroundStyle(.secondary).padding()
                }
            }
            .onChange(of: selected) { reader.scrollTo(selected) }
            .onChange(of: items.isEmpty) { if !items.isEmpty { reader.scrollTo(0, anchor: .top) } }
        }
    }

    private var emptyMessage: String {
        if model.refreshing && model.index == nil { return "正在建立索引…" }
        if mode == .fullText && term.isEmpty { return "输入关键词搜索正文" }
        if mode == .outline { return term.isEmpty ? "这篇笔记没有标题" : "没有匹配的标题" }
        if mode == .backlinks && term.isEmpty { return "还没有其他笔记链接到这里" }
        return "没有匹配的笔记"
    }

    private func highlight(_ string: String) -> Text {
        var value = AttributedString(string)
        if !term.isEmpty, let match = value.range(of: term, options: .caseInsensitive) {
            value[match].foregroundColor = .accentColor
            value[match].font = .body.bold()
        }
        return Text(value)
    }

    private func search() async {
        selected = 0
        items = []
        error = nil
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        if mode == .notes && term.isEmpty {
            items = model.recent.compactMap { model.notes[$0] }.map(ResultRow.note)
            if items.isEmpty { items = model.destinations.lazy.filter(\.isNote).prefix(60).map(ResultRow.note) }
            return
        }
        let candidates = mode == .backlinks ? model.backlinks : model.destinations
        let text = mode == .outline ? model.editor.text : ""
        do {
            let rows = try await Self.lookup(mode, term, candidates, model.index, model.path, text)
            if !Task.isCancelled { items = rows }
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    @concurrent private static func lookup(_ mode: PickerMode, _ term: String, _ candidates: [LinkDestination],
                                           _ index: FacetCore.Index?, _ path: String?, _ text: String) async throws -> [ResultRow] {
        switch mode {
        case .notes, .backlinks:
            return BrowserModel.matches(term, in: candidates, limit: mode == .notes ? 60 : candidates.count).map(ResultRow.note)
        case .outline:
            guard let path else { return [] }
            let page = Markdown(text, filename: path)
            var rows = page.headings.map { heading in
                ResultRow(title: heading.path.last ?? "", detail: "", path: path, line: heading.line, level: heading.level - 1)
            }
            if page.bodyStart > 0 {
                rows.insert(ResultRow(title: "笔记属性", detail: "", path: path, line: 0), at: 0)
            }
            return rows.filter { term.isEmpty || $0.title.localizedCaseInsensitiveContains(term) }
        case .fullText:
            guard !term.isEmpty, let index else { return [] }
            try await Task.sleep(for: .milliseconds(160))
            return try index.searchBody(term, limit: 40).map { hit in
                let section = hit.heading.split(separator: "›").last?.trimmingCharacters(in: .whitespaces)
                let title = section.flatMap { $0 == hit.title ? nil : hit.title + " › " + $0 } ?? hit.title
                return ResultRow(title: title, detail: hit.path, path: hit.path,
                                 line: hit.destinationLine(in: index), snippet: hit.snippet)
            }
        }
    }

    private func choose(_ item: ResultRow) {
        model.picker = nil
        if model.open(item.path, line: item.line), let snippet = item.snippet {
            model.editor.revealMatch(term, in: snippet, startingAt: item.line ?? 0)
        }
    }
}
