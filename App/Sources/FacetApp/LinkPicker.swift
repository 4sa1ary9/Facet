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
        case .outline: "筛选标题或题目"
        case .backlinks: "筛选引用笔记、章节或题目"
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
    var alias: String?

    var icon: String {
        if path.contains("/raw/") { return "archivebox" }
        if path.contains("/wiki/") { return "rectangle.stack" }
        if path.hasSuffix("/note.md") { return "books.vertical" }
        return "doc.text"
    }

    static func note(_ item: LinkDestination) -> Self {
        Self(title: item.title, detail: item.path, path: item.path)
    }
}

struct LinkPicker: View {
    private struct Query: Equatable {
        let mode: PickerMode
        let term: String
        let path: String?
    }

    private struct Search: Equatable {
        let query: Query
        let revision: Int
    }

    let model: BrowserModel
    let mode: PickerMode
    let accent: Color
    @FocusState private var focused: Bool
    @State private var query = ""
    @State private var selection: TextSelection?
    @State private var selected = 0
    @State private var items = [ResultRow]()
    @State private var displayed: Search?
    @State private var submitted: Query?
    @State private var error: String?

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var request: Search {
        Search(query: Query(mode: mode, term: term, path: model.path), revision: model.revision)
    }
    private var loading: Bool { displayed != request }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(mode.prompt, text: $query, selection: $selection)
                    .textFieldStyle(.plain).interfaceFont(.title3).focused($focused)
                    .onSubmit {
                        // 只刷新索引时仍要响应回车，但必须等到新版结果返回。
                        if loading { submitted = request.query }
                        else if items.indices.contains(selected) { choose(items[selected]) }
                    }
                if loading { ProgressView().controlSize(.small) }
                Button("关闭", systemImage: "xmark.circle.fill") { model.dismissPicker(cancelled: true) }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary).help("关闭 (Esc)")
            }
            .padding(16)
            Picker("搜索范围", selection: Binding(get: { mode }, set: { if $0 != mode { model.present($0) } })) {
                ForEach(PickerMode.allCases, id: \.self) { option in
                    if model.isNote || option == .notes || option == .fullText {
                        Text(option == .backlinks ? "反向链接 (\(model.backlinks.count))" : option.rawValue).tag(option)
                    }
                }
            }
            .pickerStyle(.segmented).labelsHidden().padding(.horizontal, 14).padding(.bottom, 10)
            Divider()
            results.disabled(loading)
            Divider()
            HStack {
                Text(footer)
                Spacer()
                Text("Tab 切换     ↑ ↓ 选择     ↩ 打开     esc 关闭")
            }.interfaceFont(.caption).foregroundStyle(.secondary).padding(.horizontal, 16).padding(.vertical, 8)
        }
        .task(id: request) { [request] in await search(request) }
        .onAppear {
            if mode == .fullText, let last = model.lastSearch {
                query = last.term
                selection = TextSelection(range: query.startIndex..<query.endIndex)
            }
            // 等侧栏结束编辑并交还焦点，再激活浮层中的搜索框。
            DispatchQueue.main.async { focused = true }
        }
        .onChange(of: mode) { old, new in
            if new == .fullText { items.removeAll(); selected = 0; error = nil }
            if old == .outline || new == .outline || old == .backlinks || new == .backlinks { query = "" }
            focused = true
        }
        .onKeyPress(keys: [.upArrow, .downArrow]) { key in
            guard !loading else { return .ignored }
            selected = max(0, min(selected + (key.key == .upArrow ? -1 : 1), items.count - 1))
            return .handled
        }
        .onExitCommand { model.dismissPicker(cancelled: true) }
    }

    private var results: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(items.indices, id: \.self) { i in
                        let item = items[i]
                        Button { choose(item) } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 7) {
                                    if mode == .notes || mode == .fullText {
                                        Image(systemName: item.icon).foregroundStyle(.secondary).frame(width: 18)
                                    }
                                    highlight(item.title).fontWeight(.medium).lineLimit(mode == .outline ? 2 : 1)
                                    if mode == .notes || mode == .fullText {
                                        Text(item.path.prefix { $0 != "/" }).interfaceFont(.caption).fixedSize()
                                            .foregroundStyle(.secondary).padding(.horizontal, 5).padding(.vertical, 2)
                                            .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 4))
                                    }
                                }
                                if let alias = item.alias {
                                    highlight("别名：" + alias).interfaceFont(.callout).foregroundStyle(.secondary).lineLimit(1)
                                }
                                if let snippet = item.snippet {
                                    highlight(snippet.replacing("\n", with: " ")).lineLimit(2).interfaceFont(.callout)
                                }
                                if !item.detail.isEmpty {
                                    Text(item.detail).interfaceFont(.caption).foregroundStyle(.secondary)
                                        .lineLimit(1).truncationMode(.middle)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, CGFloat(item.level) * 14)
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(i == selected ? accent.opacity(0.13) : .clear,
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
            .onChange(of: term) { reader.scrollTo(0, anchor: .top) }
            .onChange(of: items.isEmpty) { if !items.isEmpty { reader.scrollTo(selected, anchor: selected == 0 ? .top : .center) } }
        }
    }

    private var footer: String {
        if mode == .notes && term.isEmpty && model.recent.contains(where: { $0 != model.path }) { return "最近打开" }
        if items.isEmpty { return mode.rawValue }
        return "\(mode.rawValue)   \(selected + 1) / \(items.count)"
    }

    private var emptyMessage: String {
        if model.refreshing && model.index == nil { return "正在建立索引…" }
        if mode == .fullText && term.isEmpty { return "输入关键词搜索正文" }
        if mode == .outline { return term.isEmpty ? "这篇笔记没有标题或题目" : "没有匹配的标题或题目" }
        if mode == .backlinks && term.isEmpty { return "还没有其他笔记链接到这里" }
        return "没有匹配的笔记"
    }

    private func highlight(_ string: String) -> Text {
        var value = AttributedString(string)
        if !term.isEmpty, let match = value.range(of: term, options: .caseInsensitive) {
            value[match].foregroundColor = accent
            value[match].inlinePresentationIntent = .stronglyEmphasized
        }
        return Text(value)
    }

    private func search(_ search: Search) async {
        guard !Task.isCancelled, request == search else { return }
        if submitted != search.query { submitted = nil }
        error = nil
        var rows = [ResultRow]()
        var initial = 0
        switch mode {
        case .notes where term.isEmpty:
            rows = model.recent.filter { $0 != model.path }.compactMap { model.notes[$0] }.map(ResultRow.note)
            if rows.isEmpty { rows = model.destinations.lazy.filter { $0.isNote && $0.path != model.path }.prefix(60).map(ResultRow.note) }
        case .outline:
            guard let path = model.path else { break }
            let headings = await model.outline()
            guard !Task.isCancelled else { return }
            rows = headings.compactMap { heading in
                guard let title = heading.path.last, term.isEmpty || title.localizedCaseInsensitiveContains(term) else { return nil }
                let parent = term.isEmpty ? "" : heading.path.dropLast().last ?? ""
                return ResultRow(title: title, detail: parent, path: path, line: heading.line,
                                 level: term.isEmpty ? heading.level - 1 : 0)
            }
            if term.isEmpty {
                let top = model.editor.readingLine
                initial = rows.lastIndex { ($0.line ?? 0) <= top } ?? 0
            }
        case .backlinks:
            let matcher = FuzzyMatcher(term)
            rows = model.backlinks.compactMap { ref in
                guard let item = model.notes[ref.path] else { return nil }
                if !term.isEmpty, item.matchScore(term, fuzzy: matcher.score) == nil,
                   matcher.score(ref.context ?? "") == nil { return nil }
                let context = ref.context == item.title ? nil : ref.context
                return ResultRow(title: item.title, detail: "\(item.path) · 第 \(ref.line + 1) 行",
                                 path: item.path, line: ref.line, snippet: context)
            }
        case .notes, .fullText:
            do { rows = try await Self.lookup(mode, term, model.destinations, model.recent, model.index) }
            catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            if mode == .fullText, let last = model.lastSearch, last.term == term {
                initial = rows.firstIndex { $0.path == last.path && $0.line == last.line } ?? 0
            }
        }
        guard !Task.isCancelled, request == search, model.picker == mode else { return }
        selected = initial
        items = rows
        displayed = search
        if submitted == search.query {
            submitted = nil
            if rows.indices.contains(initial) { choose(rows[initial]) }
        }
    }

    @concurrent private static func lookup(_ mode: PickerMode, _ term: String, _ candidates: [LinkDestination],
                                           _ recent: [String], _ index: FacetCore.Index?) async throws -> [ResultRow] {
        if mode == .notes {
            let matcher = FuzzyMatcher(term)
            return LinkDestination.quickOpen(term, in: candidates, recent: recent, fuzzy: matcher.score).prefix(60).map {
                ResultRow(title: $0.item.title, detail: $0.item.path, path: $0.item.path, alias: $0.alias)
            }
        } else {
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
        guard !loading, model.picker == mode else { return }
        focused = false
        model.dismissPicker()
        if mode == .notes, term.isEmpty {
            model.resume(item.path)
            return
        }
        if model.open(item.path, line: item.line), mode == .fullText, let snippet = item.snippet {
            model.lastSearch = (term, item.path, item.line)
            let document = model.active
            DispatchQueue.main.async { [term] in
                guard model.active === document, model.picker == nil else { return }
                document.editor.revealMatch(term, in: snippet, startingAt: item.line ?? 0)
            }
        }
    }
}
