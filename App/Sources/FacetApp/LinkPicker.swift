import FacetCore
import FloKit
import SwiftUI

extension BrowserModel {
    func matches(_ query: String, library: String? = nil, limit: Int) -> [LinkDestination] {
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
            let filename = (item.relative as NSString).lastPathComponent
            let stem = item.isNote ? String(filename.dropLast(3)) : filename
            let labels = [stem, item.title, item.relative] + item.aliases
            if let score = labels.compactMap(matcher.score).max() { results.append((item, score)) }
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
        return matches(term, library: id, limit: limit).map {
            WikiCompletion(label: $0.title, detail: $0.relative, insert: $0.target(from: source))
        }
    }
}

struct LinkPicker: View {
    let model: BrowserModel
    let quick: Bool
    @Binding var isPresented: Bool
    @FocusState private var focused: Bool
    @State private var query = ""
    @State private var selected = 0

    var body: some View {
        let items = quick ? model.matches(query.trimmingCharacters(in: .whitespaces), limit: 60) : model.backlinks
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                if quick {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("按文件名、标题或别名打开", text: $query)
                        .textFieldStyle(.plain)
                        .font(.title3)
                        .focused($focused)
                        .task {
                            await Task.yield()
                            if !Task.isCancelled { focused = true }
                        }
                        .onSubmit { openSelection(in: items) }
                } else {
                    Text("反向链接（\(items.count)）").font(.headline)
                        .focusable().focusEffectDisabled().focused($focused)
                        .onKeyPress(.return) { openSelection(in: items); return .handled }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            Divider()
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(items.enumerated()), id: \.element.path) { i, item in
                            Button { choose(item) } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.title).lineLimit(1)
                                    Text(item.path).font(.caption).foregroundStyle(.secondary)
                                        .lineLimit(1).truncationMode(.middle)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10).frame(height: 44)
                                .background(i == selected ? Color.accentColor.opacity(0.16) : .clear,
                                            in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).help(item.path)
                        }
                    }.padding(6)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay {
                    if items.isEmpty {
                        Text(model.refreshing ? "正在刷新索引…" : quick ? "没有匹配的笔记" : "还没有其他笔记链接到这里")
                            .foregroundStyle(.secondary)
                    }
                }
                .onChange(of: query) {
                    selected = 0
                    if let first = items.first { reader.scrollTo(first.path, anchor: .top) }
                }
                .onChange(of: selected) {
                    if items.indices.contains(selected) { reader.scrollTo(items[selected].path) }
                }
            }
        }
        .frame(width: quick ? nil : 380, height: quick ? nil : 426)
        .defaultFocus($focused, true, priority: .userInitiated)
        .onKeyPress(keys: [.upArrow, .downArrow]) { key in
            let delta = key.key == .upArrow ? -1 : 1
            selected = max(0, min(selected + delta, items.count - 1))
            return .handled
        }
        .onExitCommand { isPresented = false }
    }

    private func openSelection(in items: [LinkDestination]) {
        if items.indices.contains(selected) { choose(items[selected]) }
    }

    private func choose(_ item: LinkDestination) {
        isPresented = false
        model.open(item.path)
    }
}
