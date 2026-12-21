import FacetCore
import PDFKit
import SwiftUI

struct PaperBar: View {
    let paper: Paper
    let tab: WorkspaceTab
    private var path: String? { tab.path }
    let model: BrowserModel

    var body: some View {
        HStack(spacing: 8) {
            link("笔记", paper.path)
            if let original = paper.original { link("原文", original) }
            if let understanding = paper.understanding { link("个人理解", understanding) }
            else if let library = model.libraries.first(where: { paper.path.hasPrefix($0.id + "/") }),
                    let file = try? model.index?.fileURL(for: paper.path), library.allowsEditing(file, workspace: model.root) {
                Button("写理解", systemImage: "plus") {
                    do {
                        model.focus(tab)
                        guard let current = try Workspace(model.root).libraries.first(where: { $0.root == library.root && $0.id == library.id }) else {
                            throw FacetError("知识库已变化，请刷新后重试。")
                        }
                        let target = try current.sidebarDestination(in: file.deletingLastPathComponent(),
                            name: "understanding.md", directory: false, workspace: model.root)
                        try Data().write(to: target, options: .withoutOverwriting)
                        model.openNote(target)
                        model.refresh()
                    } catch { model.message = error.localizedDescription }
                }.help("在笔记旁新建 understanding.md")
            }
            if paper.pdfs.count == 1, let pdf = paper.pdfs.first { link("PDF", pdf) }
            else if !paper.pdfs.isEmpty {
                Menu("PDF") {
                    ForEach(paper.pdfs, id: \.self) { pdf in
                        Button((pdf as NSString).lastPathComponent) { model.focus(tab); model.open(pdf) }
                    }
                }.fixedSize()
            }
            Spacer(minLength: 0)
            Menu("分屏对照", systemImage: "rectangle.split.2x1") {
                if path != paper.path { Button("笔记") { compare(paper.path) } }
                if let original = paper.original, original != path { Button("原文") { compare(original) } }
                if let understanding = paper.understanding, understanding != path {
                    Button("个人理解") { compare(understanding) }
                }
                ForEach(paper.pdfs.filter { $0 != path }, id: \.self) { pdf in
                    Button((pdf as NSString).lastPathComponent) { compare(pdf) }
                }
            }
            .labelStyle(.iconOnly).menuIndicator(.hidden).fixedSize().help("在右侧分屏对照")
            .disabled(paper.original == nil && paper.understanding == nil && paper.pdfs.isEmpty)
        }
        .padding(.horizontal, 14)
        .buttonStyle(.borderless).controlSize(.small)
    }

    private func compare(_ target: String) {
        model.focus(tab)
        model.openBeside(target)
    }

    private func link(_ title: String, _ target: String) -> some View {
        Button(title) { model.focus(tab); model.open(target) }
            .fontWeight(path == target ? .semibold : .regular)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(.tint.opacity(path == target ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 5))
            .help(target)
    }
}

struct PaperPDF: NSViewRepresentable {
    let document: PDFDocument
    let tab: WorkspaceTab

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.displayMode = .singlePageContinuous
        view.autoScales = true
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.changed),
                                                name: .PDFViewPageChanged, object: view)
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        let page = tab.page
        context.coordinator.updating = true
        defer { context.coordinator.updating = false }
        if view.document !== document { view.document = document }
        guard let target = document.page(at: page - 1), view.currentPage !== target else { return }
        view.go(to: target)
    }

    func makeCoordinator() -> Coordinator { Coordinator(tab) }

    @MainActor final class Coordinator: NSObject {
        let tab: WorkspaceTab
        var updating = false
        init(_ tab: WorkspaceTab) { self.tab = tab }

        @objc func changed(_ event: Notification) {
            guard !updating, let view = event.object as? PDFView, let page = view.currentPage,
                  let document = view.document, document === tab.pdf else { return }
            let index = document.index(for: page)
            if index < document.pageCount { tab.page = index + 1 }
        }
    }
}
