import FacetCore
import PDFKit
import SwiftUI

struct PaperSwitcher: View {
    let paper: Paper
    let tab: WorkspaceTab
    let model: BrowserModel
    let dismiss: () -> Void

    var body: some View {
        ViewThatFits(in: .vertical) {
            options.fixedSize(horizontal: false, vertical: true)
            ScrollView { options }
        }
        .padding(5)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 11))
        .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(.separator.opacity(0.6)) }
        .shadow(color: .black.opacity(0.13), radius: 9, y: 4)
    }

    private var options: some View {
        let writable = model.canCreatePart(of: paper)
        return VStack(spacing: 2) {
            ForEach(Paper.Part.allCases, id: \.self) { part in
                let files = paper.paths(for: part)
                if files.isEmpty {
                    PaperOption(part: part, name: part.rawValue, selected: false, missing: true, writable: writable) {
                        dismiss()
                        create(part)
                    }
                } else {
                    ForEach(files, id: \.self) { path in
                        let name = files.count > 1 ? "PDF · " + (path as NSString).lastPathComponent : part.rawValue
                        PaperOption(part: part, name: name, selected: path == tab.current.path) {
                            dismiss()
                            model.selectPart(path, in: tab)
                        }
                    }
                }
            }
        }
    }

    private func create(_ part: Paper.Part) {
        var pdf: URL?
        if part == .pdf {
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.pdf]
            panel.message = "选择一份 PDF，复制到论文目录并命名为 paper.pdf。"
            panel.prompt = "导入"
            guard panel.runModal() == .OK else { return }
            pdf = panel.url
        }
        do { try model.createPart(part, in: tab, importing: pdf) }
        catch { model.message = error.localizedDescription }
    }
}

private struct PaperOption: View {
    let part: Paper.Part
    let name: String
    let selected: Bool
    var missing = false
    var writable = true
    let action: () -> Void
    @State private var hovering = false

    private var symbol: String {
        switch part {
        case .note: "doc.text"
        case .original: "text.document"
        case .understanding: "lightbulb"
        case .pdf: "doc.richtext"
        }
    }

    var body: some View {
        let hint = writable ? "点击创建" : "目录只读"
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol).frame(width: 16)
                Text(name).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if selected {
                    Image(systemName: "checkmark").fontWeight(.semibold)
                } else if missing {
                    if hovering { Text(hint).interfaceFont(.callout) }
                    else if writable { Image(systemName: "plus").interfaceFont(.caption) }
                }
            }
            .foregroundStyle(missing ? Color.secondary : selected ? Color.accentColor : Color.primary)
            .padding(.horizontal, 9).frame(height: 29)
            .background(.tint.opacity(selected ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 6))
            .background(.primary.opacity(hovering ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!writable)
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(missing ? hint : "")
        .onHover { hovering = $0 }
        .pointerStyle(writable ? .link : .default)
    }
}

struct PaperComparison: View {
    let paper: Paper
    let tab: WorkspaceDocument
    let model: BrowserModel

    var body: some View {
        Menu("分屏对照", systemImage: "rectangle.split.2x1") {
            ForEach(Paper.Part.allCases, id: \.self) { part in
                ForEach(paper.paths(for: part).filter { $0 != tab.path }, id: \.self) { target in
                    Button(part == .pdf ? (target as NSString).lastPathComponent : part.rawValue) {
                        model.focus(tab)
                        model.openBeside(target)
                    }
                }
            }
        }
        .labelStyle(.iconOnly).menuIndicator(.hidden).fixedSize().help("在右侧分屏对照")
        .buttonStyle(.borderless).controlSize(.small)
    }
}

struct PaperPDF: NSViewRepresentable {
    let document: PDFDocument
    let tab: WorkspaceDocument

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
        let tab: WorkspaceDocument
        var updating = false
        init(_ tab: WorkspaceDocument) { self.tab = tab }

        @objc func changed(_ event: Notification) {
            guard !updating, let view = event.object as? PDFView, let page = view.currentPage,
                  let document = view.document, document === tab.pdf else { return }
            let index = document.index(for: page)
            if index < document.pageCount { tab.page = index + 1 }
        }
    }
}
