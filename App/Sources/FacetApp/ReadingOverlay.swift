import FacetCore
import SwiftUI

struct ReadingOverlay: View {
    let tab: WorkspaceDocument
    let browser: BrowserModel
    @AppStorage(DefaultsKey.showReadingProgress) private var showProgress = true
    @State private var progress: CGFloat?
    @State private var room = false
    @State private var headings = [Heading]()
    @State private var current = 0
    @State private var expanded = false
    @State private var hovered = false
    @State private var anchor = WorkspaceAnchor()
    @State private var resumed = false

    private var clip: NSClipView { tab.editor.scrollView.contentView }

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .top) {
                if showProgress, let progress {
                    Rectangle().fill(.tint.opacity(0.55))
                        .frame(width: proxy.size.width * progress, height: 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                if resumed {
                    HStack(spacing: 12) {
                        Text("已恢复上次阅读位置")
                        Button("回到开头") {
                            resumed = false
                            clip.scroll(to: .zero)
                            tab.editor.scrollView.reflectScrolledClipView(clip)
                        }.buttonStyle(.borderless)
                    }
                    .interfaceFont(.callout).padding(.horizontal, 14).padding(.vertical, 7)
                    .background(.regularMaterial, in: Capsule()).padding(.top, 10)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .overlay(alignment: .trailing) {
                if room, headings.count >= 3 {
                    outline(height: max(0, proxy.size.height - 60))
                        .padding(.trailing, 18).padding(.bottom, 60)
                }
            }
            .overlay { HighlightButton(tab: tab, browser: browser) }
            .task(id: room ? tab.textRevision : nil) {
                guard room else { expanded = false; headings = []; return }
                if tab.outlineTask == nil { try? await Task.sleep(for: .milliseconds(280)) }
                guard !Task.isCancelled else { return }
                let rows = await browser.outline(in: tab, headingsOnly: true)
                guard !Task.isCancelled else { return }
                headings = rows.filter { $0.level <= 3 }
                updatePosition()
            }
            .task(id: tab.resumedReading) {
                guard tab.resumedReading else { return }
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled else { return }
                tab.resumedReading = false
                if let fraction = tab.readingProgress, fraction > 0.1 { resumed = true }
            }
            .task(id: resumed) {
                guard resumed else { return }
                try? await Task.sleep(for: .seconds(6))
                if !Task.isCancelled { resumed = false }
            }
            // 只在用户滚动时收起。公式渲染后保持正文位置也会改变滚动值。
            .onReceive(NotificationCenter.default.publisher(for: NSScrollView.didLiveScrollNotification, object: tab.editor.scrollView)) { _ in
                resumed = false
                tab.dismissHighlight()
            }
            .task(id: browser.reading.width) {
                await Task.yield()
                updatePosition()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSView.boundsDidChangeNotification, object: clip)
                .throttle(for: .milliseconds(60), scheduler: RunLoop.main, latest: true)) { _ in updatePosition() }
            .onReceive(NotificationCenter.default.publisher(for: NSView.frameDidChangeNotification, object: tab.editor.textView).receive(on: RunLoop.main)) { _ in
                updatePosition()
            }
        }
    }

    private func updatePosition() {
        let text = tab.editor.textView
        if let container = text.textContainer {
            room = clip.bounds.width - text.textContainerOrigin.x - container.size.width >= 80
        }
        progress = tab.readingProgress
        tab.readingLine = tab.editor.readingLine
        guard !headings.isEmpty else { return }
        current = headings.lastIndex { $0.line <= tab.readingLine } ?? 0
    }

    private func outline(height: CGFloat) -> some View {
        let headings = self.headings
        let count = min(25, headings.count, max(3, Int(height / 10) - 4))
        let start = min(max(0, current - count / 2), headings.count - count)
        return ZStack(alignment: .trailing) {
            VStack(alignment: .trailing, spacing: 8) {
                ForEach(start..<(start + count), id: \.self) { i in
                    Capsule().fill(.primary.opacity(i == current ? 0.85 : 0.24))
                        .frame(width: CGFloat(40 - headings[i].level * 8), height: 2)
                }
            }
            .padding(8).contentShape(Rectangle())
            .onTapGesture { expanded = true }
            .accessibilityElement().accessibilityLabel("大纲")
            .accessibilityAction { expanded = true }
            if expanded {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(headings.indices, id: \.self) { i in
                                let heading = headings[i]
                                Button {
                                    browser.focus(tab)
                                    tab.editor.revealLine(heading.line)
                                    expanded = false
                                } label: {
                                    Text(heading.path.last ?? "").lineLimit(1)
                                        .padding(.leading, CGFloat(heading.level - 1) * 12)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(6).contentShape(Rectangle())
                                        .background(.tint.opacity(i == current ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 6))
                                }.buttonStyle(.plain).id(i)
                            }
                        }
                    }
                    .onAppear { reader.scrollTo(current, anchor: .center) }
                }
                .padding(8).frame(width: 260, height: min(400, height * 0.8, CGFloat(headings.count * 34 + 16)))
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
            }
        }
        .contentShape(Rectangle())
        .background(anchor)
        .onHover { if $0 { hovered = true; expanded = true } }
        .task(id: expanded) {
            guard expanded else { hovered = false; return }
            // 面板弹出会重建跟踪区域，指针没动也会报告离开，所以按实际位置收起。
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                if anchor.containsPointer { hovered = true }
                else if hovered { expanded = false; return }
            }
        }
    }
}

struct HighlightButton: View {
    let tab: WorkspaceDocument
    let browser: BrowserModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered: String?

    var body: some View {
        GeometryReader { proxy in
            if let placement = tab.highlightButton, tab === browser.active {
                let frame = placement.frame(in: proxy.size)
                let shape = RoundedRectangle(cornerRadius: placement.id == nil ? 18 : 11)
                Group {
                    if let id = placement.id, let mark = tab.highlights[id], let today = browser.studyModel {
                        toolbar(mark, today: today)
                    } else {
                        Button {
                            browser.toggleHighlight(tab, range: tab.selection)
                        } label: {
                            Label("划线", systemImage: browser.highlightStyle == .underline ? "underline" : "highlighter")
                                .frame(width: frame.width, height: frame.height).contentShape(Capsule())
                        }
                        .help("划线")
                    }
                }
                .buttonStyle(.plain).focusable(false).interfaceFont(.callout)
                .frame(width: frame.width, height: frame.height)
                .background(.regularMaterial, in: shape)
                .overlay { shape.strokeBorder(.separator, lineWidth: 0.5) }
                .background(tab.highlightControl)
                .shadow(color: .black.opacity(0.12), radius: 4, y: 1)
                .position(x: frame.midX, y: frame.midY)
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.12), value: tab.highlightButton != nil)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { event in
            if event.object as? NSWindow === (tab.pdfView?.window ?? tab.editor.textView.window) {
                tab.dismissHighlight()
            }
        }
        .onChange(of: browser.active.id) { if tab !== browser.active { tab.dismissHighlight() } }
        .onDisappear { tab.dismissHighlight() }
    }

    private func toolbar(_ mark: Highlight, today: TodayModel) -> some View {
        HStack(spacing: 1) {
            icon("高亮", "highlighter", selected: mark.style == .highlight) {
                browser.formatHighlight(mark, style: .highlight)
            }
            icon("下划线", "underline", selected: mark.style == .underline) {
                browser.formatHighlight(mark, style: .underline)
            }
            Divider().frame(height: 18).padding(.horizontal, 3)
            ForEach(Highlight.Color.allCases, id: \.self) { color in
                let selected = color == mark.color
                Button { browser.formatHighlight(mark, color: color) } label: {
                    Circle().fill(Color(nsColor: color.ink(dark: scheme == .dark, line: true)))
                        .frame(width: 15, height: 15)
                        .padding(3)
                        .overlay { if selected { Circle().strokeBorder(.primary, lineWidth: 1.3) } }
                        .frame(width: 26, height: 28)
                        .contentShape(Rectangle())
                }
                .accessibilityAddTraits(selected ? .isSelected : [])
                .highlightAction(color.name, hovered: $hovered)
            }
            Divider().frame(height: 18).padding(.horizontal, 3)
            icon("复制文字", "doc.on.doc") {
                BrowserModel.copyHighlightText(mark.anchor.text)
                tab.dismissHighlight()
            }
            Menu {
                if let study = today.learning {
                    HighlightMenu(browser: browser, today: today, mark: mark, tags: browser.highlightTags(study))
                }
            } label: {
                Image(systemName: "ellipsis").frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .menuStyle(.button).menuIndicator(.hidden).fixedSize()
            .highlightAction("更多", hovered: $hovered)
            icon("移除划线", "trash") {
                today.changeHighlight(browser, "移除划线") { try $0.removeHighlight(mark.id) }
            }
        }
    }

    private func icon(_ title: String, _ symbol: String, selected: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .background(.tint.opacity(selected ? 0.20 : 0), in: RoundedRectangle(cornerRadius: 6))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .highlightAction(title, hovered: $hovered)
    }
}

private extension View {
    func highlightAction(_ title: String, hovered: Binding<String?>) -> some View {
        focusable(false).help(title).accessibilityLabel(title)
            .background(.primary.opacity(hovered.wrappedValue == title ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 6))
            .onHover { inside in
                if inside { hovered.wrappedValue = title }
                else if hovered.wrappedValue == title { hovered.wrappedValue = nil }
            }
    }
}
