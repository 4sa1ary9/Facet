import AppKit
import Quartz
import FloCore

private extension Widget {
    var includesImage: Bool {
        switch kind {
        case .image, .wikiLink(_, true): return true
        case .table(let source): return source.contains("![")
        default: return false
        }
    }
}

// 选区按每行实际文字宽度绘制，不延伸到行尾、段距或左侧折叠栏。
private final class EditorLayoutManager: NSTextLayoutManager {
    override func enumerateTextSegments(in range: NSTextRange, type: SegmentType, options: SegmentOptions,
                                        using block: (NSTextRange?, CGRect, CGFloat, NSTextContainer) -> Bool) {
        guard type == .selection, !range.isEmpty else {
            super.enumerateTextSegments(in: range, type: type, options: options, using: block)
            return
        }
        let trimmed = options.subtracting([.headSegmentExtended, .tailSegmentExtended, .middleFragmentsExcluded])
        var hasText = false
        super.enumerateTextSegments(in: range, type: .standard, options: trimmed) { segment, rect, baseline, container in
            var highlight = rect.insetBy(dx: 0, dy: rect.height * 0.08)
            // 单独选中换行时也要看得见。
            if !hasText && rect.width == 0 { highlight.size.width = min(6, rect.height / 4) }
            if rect.width > 0 { hasText = true }
            return block(segment, highlight, baseline, container)
        }
    }
}

public final class EditorController: NSObject, NSTextViewDelegate, NSTextLayoutManagerDelegate, NSTextStorageDelegate {
    private let contentStorage = NSTextContentStorage()
    public let theme: EditorTheme
    let applier: AttributeApplier
    public let textView: FloTextView
    public let scrollView: NSScrollView
    /// Document + history + command environment (FloCore Commands).
    public let session: EditorSession
    public var state: EditorState { session.state }
    let layout = TextKitLayout()
    /// userEvent for the next native (NSTextView-driven) edit.
    var nativeUserEvent = "input"
    /// Called after every document change (for autosave etc.).
    public var onDocChanged: ((EditorState) -> Void)?
    package var onTableCellModified: ((Bool) -> Void)?
    package var onTextChanges: (([ChangeSet]) -> Void)?
    package var onMouseSelection: ((_ multipleClick: Bool) -> Void)?
    package var onHighlightClick: ((UUID, NSRect, Bool) -> Void)?
    package var readingMenu: ((NSRange, LinkClick?, NSPoint) -> NSMenu)?
    package var highlightAction: ((NSRange) -> (String, () -> Void)?)?
    package var textHighlights = [UUID: TextHighlight]() {
        didSet { if oldValue != textHighlights { textView.needsDisplay = true } }
    }
    public var onSelectionChanged: ((EditorState) -> Void)?
    /// A click on a rendered link / URL (`href`) or wiki link (`wiki` = inner text).
    public var onLinkClick: ((LinkClick) -> Void)?
    package var savePastedImage: ((_ data: Data, _ format: String) -> String?)?
    public var resolveImage: ((LinkClick) -> URL?)? {
        get { applier.images.resolvePath }
        set { applier.images.resolvePath = newValue }
    }

    @MainActor public var editingTableCell: Bool {
        guard let cell = textView.window?.firstResponder as? CellEditor else { return false }
        return cell.isDescendant(of: scrollView)
    }

    @MainActor package func setMode(_ mode: RenderPlanner.Mode) {
        guard mode != planCache.mode else { return }
        commitTableCell()
        let anchor = scrollAnchor()
        planCache.mode = mode
        if mode == .source { folds.removeAll() }
        render(force: true)
        layoutColumn()
        if let anchor { restoreScrollAnchor(anchor) }
        refreshViewport()
        textView.refreshCursor()
    }

    @MainActor package func commitTableCell() {
        if editingTableCell { textView.window?.makeFirstResponder(textView) }
        // 失焦回调在下一个主线程周期执行，保存和切换文档必须先同步合并单元格。
        tableOverlay?.commitEditing()
    }

    public func revealLine(_ line: Int) {
        guard state.doc.lineStarts.indices.contains(line) else { return }
        let pos = state.doc.lineStarts[line]
        let visible = folds.filter { !(pos > $0.from && pos <= $0.to) && !(line == 0 && propertiesFolded && $0 == foldSections[1]) }
        if visible.count != folds.count { setFolds(visible) }
        textView.setSelectedRange(NSRange(location: pos, length: 0))
        if let rect = lineBlockRect(pos) {
            let clip = scrollView.contentView
            let y = min(rect.minY - topInset, textView.frame.height - clip.bounds.height)
            clip.scroll(to: CGPoint(x: 0, y: max(0, y)))
            scrollView.reflectScrolledClipView(clip)
        }
    }
    /// Files dropped from Finder onto the text: (paths, UTF-16 offset of the drop point) → handled?
    /// NSTextView otherwise takes file drops itself (inserting a path, or nothing) before the window sees them.
    public var onFileDrop: (([String], Int) -> Bool)?

    public enum LinkClick: Equatable {
        case href(String)
        case wiki(String)
    }

    /// The link under a document position, if clicking there navigates.
    public func link(at pos: Int) -> LinkClick? {
        guard let plan = plan, pos >= 0, pos < state.doc.length else { return nil }
        // wiki links (rendered widget or revealed source)
        for w in plan.widgetsOverlapping(pos, pos) where w.from <= pos && pos < w.to {
            if case .wikiLink = w.kind {
                let raw = state.doc.slice(w.from, w.to)
                if let open = raw.range(of: "[["), let close = raw.range(of: "]]", options: .backwards) {
                    return .wiki(String(raw[open.upperBound..<close.lowerBound]))
                }
            }
        }
        guard plan.style(at: pos).clickableLink else { return nil }
        // the enclosing Link / URL node
        var found: LinkClick? = nil
        state.tree.iterate(from: pos, to: pos, enter: { n, _ in
            if found != nil { return false }
            if n.name == "URL" && n.from <= pos && pos < n.to {
                found = .href(LinkPaths.normalizeMarkdownDestination(self.state.doc.slice(n.from, n.to))); return false
            }
            if n.name == "Link", let url = n.children.last(where: { $0.name == "URL" }) {  // last: autolinks in the text are URL children too
                found = .href(LinkPaths.normalizeMarkdownDestination(self.state.doc.slice(url.from, url.to))); return false
            }
            if n.name == "Autolink" || n.name == "URL" {
                let t = self.state.doc.slice(n.from, n.to)
                found = .href(t.hasPrefix("<") && t.hasSuffix(">") ? String(t.dropFirst().dropLast()) : t); return false
            }
            return true
        })
        return found
    }

    private var plan: RenderPlan?
    var currentPlan: RenderPlan? { plan }
    let planCache = PlanCache()
    /// Find/replace, wiki autocomplete, context menu, paste (EditorFeatures.swift).
    public private(set) lazy var features = EditorFeatures(editor: self)
    /// Folded heading sections (sorted by `from`), mapped through edits.
    public internal(set) var folds: [Fold] = []
    /// Foldable sections by heading line number (1-based), for the current doc.
    public internal(set) var foldSections: [Int: Fold] = [:]
    /// Lines to re-apply on the next render regardless of their signature.
    var forceLines = IndexSet()
    /// Heading line (1-based) under the mouse, and whether it's over the chevron.
    var hoverLine: Int? { didSet { if hoverLine != oldValue { redrawLines([oldValue, hoverLine]) } } }
    var hoverChevron = false { didSet { if hoverChevron != oldValue { redrawLines([hoverLine]) } } }

    func setFolds(_ new: [Fold], preserving anchor: (offset: Int, dy: CGFloat)? = nil) {
        let doc = state.doc
        let before = foldedLineSet(folds, doc)
        let old = Set(folds.map(\.from))
        folds = new.sorted { $0.from < $1.from }
        forceLines.formUnion(before.symmetricDifference(foldedLineSet(folds, doc)))
        for pos in old.symmetricDifference(folds.map(\.from)) { forceLines.insert(doc.lineAt(pos).number - 1) }
        defer { onFoldsChanged?(folds) }

        // 查找、跳转会自行定位，返回前就需要准确的目标坐标。
        textView.defersHeightLayout = anchor != nil
        // 光标不能落在标题行，否则实时模式显出 # 标记，箭头左移，在原处再点就点不中。
        if !clampSelectionOutOfFolds(forward: true, scroll: false) { render() }
        guard var anchor else { refreshViewport(); return }
        if let parent = folds.first(where: { anchor.offset > $0.from && anchor.offset <= $0.to }) {
            anchor = (doc.lineAt(parent.from).from, 0)
        }
        restoreScrollAnchor(anchor)
        refreshViewport()
        textView.displayIfNeeded()
        textView.defersHeightLayout = false

        // 先显示可见段落。全文排完后坐标会变，只有用户还停在原处才恢复锚点。
        let y = scrollView.contentView.bounds.minY
        let revision = renderCount
        DispatchQueue.main.async { [weak self] in
            guard let self, self.renderCount == revision else { return }
            let moved = abs(self.scrollView.contentView.bounds.minY - y) > 0.5
            if let current = moved ? self.scrollAnchor() : anchor { self.restoreScrollAnchor(current) }
            self.refreshViewport()
        }
    }

    public var onFoldsChanged: (([Fold]) -> Void)?

    func foldedLineSet(_ fs: [Fold], _ doc: Text) -> IndexSet {
        var set = IndexSet()
        for f in fs {
            let first = doc.lineAt(f.from).number      // heading line number = next line's 0-based index
            let last = doc.lineAt(f.to).number - 1     // 0-based index of the section's last line
            if last >= first { set.insert(integersIn: first...last) }
        }
        return set
    }

    private func redrawLines(_ lines: [Int?]) {
        guard let tlm = textView.textLayoutManager, let tcm = tlm.textContentManager else { return }
        for case let n? in lines where n >= 1 && n <= state.doc.lines {
            let pos = state.doc.line(n).from
            guard let loc = tcm.location(tcm.documentRange.location, offsetBy: pos), let f = tlm.textLayoutFragment(for: loc) else { continue }
            var r = f.layoutFragmentFrame.insetBy(dx: -200, dy: -4)
            r.origin.x += textView.textContainerOrigin.x; r.origin.y += textView.textContainerOrigin.y
            textView.setNeedsDisplay(r)
        }
    }
    private var lineSigs: [Int] = []
    /// Line index (new doc) touched by the last text edit, re-applied even if its signature is unchanged.
    private var editedLines: ClosedRange<Int>?
    private var suppressSync = false
    private var pendingEdit: (range: NSRange, delta: Int)?
    /// Caret before the last render (which way it was moving, to step over rendered tables).
    var tableEscapeLastHead = 0
    public var renderCount = 0
    static let trace = ProcessInfo.processInfo.environment["PERF_TRACE"] != nil
    /// (parse, plan, signatures, apply) seconds per render when PERF_TRACE is set
    public var perfLog: [(Double, Double, Double, Double)] = []

    public init(theme: EditorTheme = EditorTheme(), isExcerpt: Bool = false) {
        self.isExcerpt = isExcerpt
        self.theme = theme
        applier = AttributeApplier(theme: theme, gutter: isExcerpt ? 12 : 48)
        session = EditorSession(state: EditorState(""))
        let manager = EditorLayoutManager()
        let container = NSTextContainer()
        contentStorage.addTextLayoutManager(manager)
        manager.textContainer = container
        textView = FloTextView(frame: .zero, textContainer: container)
        scrollView = isExcerpt ? ExcerptScrollView() : NSScrollView()
        super.init()
        layout.controller = self
        session.env.layout = layout
        configure()
        _ = features
        installAsyncWidgetHooks()
    }

    private func configure() {
        textView.controller = self
        textView.delegate = self
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = false // history lives in the session (CM history)
        textView.drawsBackground = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = true
        textView.isContinuousSpellCheckingEnabled = true
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.usesFindBar = false // the app's own find card (FindOverlay.swift)
        textView.isIncrementalSearchingEnabled = false
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = false
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.insertionPointColor = theme.primaryColor
        textView.selectedTextAttributes = [.backgroundColor: theme.selectionColor]
        textView.textLayoutManager?.delegate = self
        // TextKit 2 keeps only a few hundred layout fragments and drops the ones
        // above the viewport as you scroll; keeping the document fully laid out
        // (see refreshDocumentHeight) then re-typeset them all on every scroll
        // step (~30ms a step in a long note). Keep every fragment.
        let cap = NSSelectorFromString("setMaximumNumberOfCachedTextLayoutFragments:")
        if let tlm = textView.textLayoutManager, tlm.responds(to: cap) { tlm.setValue(Int.max / 2, forKey: "maximumNumberOfCachedTextLayoutFragments") }
        textView.textStorage?.delegate = self
        textView.typingAttributes = [.font: theme.font(size: theme.baseSize, weight: 400, mono: false),
                                     .foregroundColor: theme.textColor]
        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
    }

    // MARK: layout column (App.css / prosemark-theme.css)

    /// Top of the first line: frontmatter wrapper pt 9rem + pb-6 + 12px border.
    public var topInset: CGFloat = 180

    /// Set while the sidebar slides: the column keeps its wrap width and only
    /// re-centres, since re-wrapping a long note costs ~100ms a frame. The new
    /// width is applied once, when the slide ends.
    public static var holdsColumnWidth = false

    private let isExcerpt: Bool

    public func layoutColumn() {
        let oldInset = textView.textContainerInset, oldW = textView.textContainer?.size.width
        var anchor: (offset: Int, dy: CGFloat)?
        defer {
            if let a = anchor { restoreScrollAnchor(a) }
            // the column moved or resized: images moved too; the hover box comes back on the next hover
            if imageOverlay.hit != nil, oldInset != textView.textContainerInset || oldW != textView.textContainer?.size.width { imageOverlay.show(nil) }
        }
        let w = scrollView.contentSize.width
        let sidePad = isExcerpt ? 12 : min(64, max(48, 0.04 * w))
        var textW = max(100, min(theme.maxTextWidth, w - 2 * sidePad))
        if Self.holdsColumnWidth, let held = oldW, held > applier.gutter { textW = held - applier.gutter }
        let left = (w - textW) / 2 - applier.gutter
        // TextKit drops paragraphSpacingBefore on the first paragraph; CSS doesn't.
        var firstPad: CGFloat = 0
        if state.doc.lines > 0, let ps = textView.textStorage?.length ?? 0 > 0 ? textView.textStorage?.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle : nil {
            firstPad = ps.paragraphSpacingBefore
        }
        // Assign only real changes: setting the same inset / container size again still makes TextKit drop
        // the document's layout, and this runs on layout passes during scrolling (every step then re-typeset
        // the whole note — tens of ms per step deep in long notes).
        let inset = NSSize(width: max(0, left), height: topInset + firstPad)
        if textView.textContainerInset != inset { textView.textContainerInset = inset }
        let size = NSSize(width: textW + applier.gutter, height: .greatestFiniteMagnitude)
        let widthChanged = textView.textContainer?.size.width != size.width
        if widthChanged, oldW != nil { anchor = scrollAnchor() }
        if textView.textContainer?.size != size { textView.textContainer?.size = size }
        if widthChanged { scheduleFullLayout() }
        if applier.columnWidth != textW {
            let narrower = min(applier.columnWidth, textW)
            applier.columnWidth = textW
            // 表格的换行和行高、超宽公式的缩放也随正文宽度变化，只重排承载这些组件的行。
            if let plan {
                for widget in plan.widgets {
                    switch widget.kind {
                    case .table, .image, .wikiLink(_, true):
                        forceLines.insert(state.doc.lineAt(widget.from).number - 1)
                    case .math:
                        // 不到半列的公式总能放下，不必重排。
                        guard let storage = textView.textStorage, widget.from < storage.length,
                              let box = storage.attribute(.floWidget, at: widget.from, effectiveRange: nil) as? WidgetBox,
                              box.width > narrower / 2 else { continue }
                        forceLines.insert(state.doc.lineAt(widget.from).number - 1)
                    default: break
                    }
                }
                if !forceLines.isEmpty { render() }
            }
        }
        if textView.frame.size.width != w { textView.frame.size.width = w }
        let minSize = NSSize(width: w, height: scrollView.contentSize.height)
        if textView.minSize != minSize { textView.minSize = minSize }
        // bottom padding 40vh
        let bottom = isExcerpt ? 4 : 0.4 * (scrollView.window?.frame.height ?? 800)
        if textView.bottomPadding != bottom { textView.bottomPadding = bottom }
    }

    @MainActor
    package func setReadingStyle(size: CGFloat, lineHeight: CGFloat, paragraphSpacing: CGFloat, width: CGFloat,
                                 families: [String], codeFamily: String, colors: ThemeTokens, syntax: [String: NSColor]) {
        let widthChanged = theme.maxTextWidth != width
        let reflow = widthChanged || theme.baseSize != size || theme.lineHeight != lineHeight
            || theme.paragraphSpacing != paragraphSpacing || theme.fontFamilies != families || theme.codeFamily != codeFamily
        // 跟随系统切换深浅色时，不结束正在编辑的单元格。
        if reflow, (textView.window?.firstResponder as? CellEditor)?.hasMarkedText() != true {
            commitTableCell()
        }
        let anchor = scrollAnchor()
        theme.maxTextWidth = width
        theme.fontFamilies = families
        theme.codeFamily = codeFamily
        theme.baseSize = size
        theme.lineHeight = lineHeight
        theme.paragraphSpacing = paragraphSpacing
        theme.foreground = colors.fgBase.nsColor
        theme.background = colors.bgBase.nsColor
        theme.headingColor = colors.headingColor.nsColor
        theme.subheadingColor = theme.headingColor
        theme.accent = colors.accent.nsColor
        theme.syntaxColors = syntax
        theme.codeBackground = colors.codeFill
        theme.contrast = colors.contrast
        features.chrome = EditorChrome(tokens: colors)
        applier.tables = TableCache()
        textView.insertionPointColor = theme.accent
        textView.selectedTextAttributes = [.backgroundColor: colors.editorSelectionBg.nsColor]
        textView.typingAttributes[.foregroundColor] = theme.textColor
        textView.typingAttributes[.font] = theme.font(size: size, weight: 400, mono: false)
        applyDefaultParagraphStyle()
        // 切换排版时保留原文、语法树、选区和撤销栈。
        if widthChanged { layoutColumn() }
        lineSigs = []
        render()
        if let anchor { restoreScrollAnchor(anchor) }
        refreshViewport()
    }

    package var readingLine: Int {
        guard scrollView.contentView.bounds.minY > 0 else { return 0 }
        guard let top = scrollAnchor(inset: topInset + 1) else { return 0 }
        return state.doc.lineAt(top.offset).number - 1
    }

    /// The paragraph at the top of the viewport and its distance from the viewport top.
    package func scrollAnchor(inset: CGFloat = 0) -> (offset: Int, dy: CGFloat)? {
        guard let tlm = textView.textLayoutManager, let tcm = tlm.textContentManager else { return nil }
        let clipY = scrollView.contentView.bounds.minY + inset
        let origin = textView.textContainerOrigin
        guard clipY > origin.y else { return nil }   // at the top: nothing to keep
        guard let frag = tlm.textLayoutFragment(for: CGPoint(x: 1, y: clipY - origin.y)) else { return nil }
        return (tcm.offset(from: tcm.documentRange.location, to: frag.rangeInElement.location), frag.layoutFragmentFrame.minY + origin.y - clipY)
    }

    package func restoreScrollAnchor(_ a: (offset: Int, dy: CGFloat)) {
        guard let tlm = textView.textLayoutManager, let tcm = tlm.textContentManager,
              let loc = tcm.location(tcm.documentRange.location, offsetBy: a.offset) else { return }
        let clip = scrollView.contentView
        if textView.defersHeightLayout {
            // 仅排锚点时相邻段落仍是估高，排完目标视口再读取锚点坐标。
            tlm.ensureLayout(for: NSTextRange(location: loc))
            if let fragment = tlm.textLayoutFragment(for: loc) {
                let y = fragment.layoutFragmentFrame.minY - a.dy
                tlm.ensureLayout(for: CGRect(x: 0, y: y, width: clip.bounds.width, height: clip.bounds.height))
            }
        }
        textView.refreshDocumentHeight()
        guard let frag = tlm.textLayoutFragment(for: loc) else { return }
        let maxY = max(0, textView.frame.height - clip.bounds.height)
        let y = min(maxY, max(0, frag.layoutFragmentFrame.minY + textView.textContainerOrigin.y - a.dy))
        if abs(y - clip.bounds.minY) > 0.5 {
            clip.scroll(to: CGPoint(x: clip.bounds.minX, y: y))
            scrollView.reflectScrolledClipView(clip)
        }
    }

    /// A new container width throws TextKit 2 back onto estimated heights for
    /// everything off screen, which makes the scroller lie (at the bottom it
    /// shows the middle) and scroll positions jump. Lay the whole document out
    /// again once the width settles.
    private var fullLayoutPending = false
    func scheduleFullLayout() {
        guard !fullLayoutPending else { return }
        fullLayoutPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if self.textView.inLiveResize {
                // retry after the resize ends
                self.fullLayoutPending = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.scheduleFullLayout() }
                return
            }
            self.fullLayoutPending = false
            self.ensureFullLayout()
        }
    }

    public func ensureFullLayout() {
        // Share the dirty flag with setFrameSize so a resize doesn't walk every fragment twice.
        textView.refreshDocumentHeight()
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    // MARK: document

    /// Launch tracing hook (set by the app when FLO_TRACE_LAUNCH is on).
    public static var launchTrace: ((String, Date) -> Void)?

    package var propertiesFolded: Bool {
        guard let first = foldSections[1], folds.first == first else { return false }
        return state.doc.line(1).text == "---"
    }

    public func load(_ text: String, selection: EditorSelection? = nil, documentPath: String? = nil,
                     foldProperties: Bool = false) {
        if let documentPath {
            applier.images.documentPath = documentPath
            applier.images.invalidate()
        }
        imageRects.removeAll()
        applier.tables = TableCache()
        let t = Text(text)
        let properties = HeadingSections.properties(t)
        // Opening an expanded note should not start an edit on its YAML delimiter.
        var initial = selection ?? .cursor(0)
        if let properties, foldProperties || selection == nil { initial = .cursor(properties.to + 1) }
        session.replaceState(EditorState(doc: t, selection: initial))
        suppressSync = true
        textView.string = t.string
        suppressSync = false
        lineSigs = []
        plan = nil
        planCache.reset()
        folds = foldProperties ? properties.map { [$0] } ?? [] : []
        foldSections = [:]
        var lt = Date()
        render(force: true)
        EditorController.launchTrace?("    render(force)", lt); lt = Date()
        layoutColumn()
        applyDefaultParagraphStyle()
        // Lay out the whole document now: TextKit 2's estimated heights for
        // unlaid-out text make the scroll position and click targets jump.
        ensureFullLayout()
        EditorController.launchTrace?("    ensureFullLayout", lt)
        setNativeSelection(state.selection)
        textView.undoManager?.removeAllActions()
        features.documentReplaced()
    }

    package func revealMatch(_ term: String, in snippet: String, startingAt line: Int) {
        let doc = state.doc
        guard doc.lineStarts.indices.contains(line), !snippet.isEmpty else { return }
        let text = doc.string as NSString
        let start = doc.lineStarts[line]
        let range = text.range(of: snippet, range: NSRange(location: start, length: text.length - start))
        guard range.location != NSNotFound else { return }
        let match = text.range(of: term, options: .caseInsensitive, range: range)
        let pos = match.location == NSNotFound ? range.location : match.location
        revealLine(doc.lineAt(pos).number - 1)
        if match.location != NSNotFound { textView.showFindIndicator(for: match) }
    }

    public var text: String { state.doc.string }

    /// The trailing empty line after a final newline has no characters to carry
    /// attributes; TextKit lays it out with the typing attributes, so give those
    /// the body paragraph box (else the caret sits at the far left).
    func applyDefaultParagraphStyle() {
        let para = NSMutableParagraphStyle()
        let lineH = theme.baseSize * theme.lineHeight
        para.minimumLineHeight = lineH; para.maximumLineHeight = lineH
        para.firstLineHeadIndent = applier.gutter; para.headIndent = applier.gutter
        textView.defaultParagraphStyle = para
        var attrs = textView.typingAttributes
        attrs[.paragraphStyle] = para
        if attrs[.font] == nil { attrs[.font] = theme.font(size: theme.baseSize, weight: 400, mono: false) }
        textView.typingAttributes = attrs
    }

    /// The open note's absolute path (image and embed resolution, paste target).
    public var documentPath: String? {
        get { applier.images.documentPath }
        set { applier.images.documentPath = newValue; applier.images.invalidate(); if plan != nil { lineSigs = []; render(force: true) } }
    }
    public var workspaceRoot: String? {
        get { applier.images.workspaceRoot }
        set { applier.images.workspaceRoot = newValue }
    }
    /// Drop cached image sizes (an attachment changed on disk).
    /// Last drawn rect of each image widget (keyed by source position); see ImageResize.swift.
    var imageRects: [Int: ImageHit] = [:]
    var checkboxRects: [Int: CGRect] = [:]
    weak var checkboxTip: NSView?
    /// Double-clicking a rendered image opens its file (default: the user's image app, e.g. Preview).
    public var openImageFile: (URL) -> Void = { NSWorkspace.shared.open($0) }
    lazy var imageOverlay: ImageResizeOverlay = {
        let o = ImageResizeOverlay()
        o.controller = self
        o.isHidden = true
        textView.addSubview(o)
        return o
    }()

    public func reloadImages() {
        guard let plan else { return }
        for widget in plan.widgets where widget.includesImage {
            forceLines.insert(state.doc.lineAt(widget.from).number - 1)
        }
        guard !forceLines.isEmpty else { return }
        applier.images.invalidate()
        applier.tables = TableCache()
        render()
    }

    package func refreshViewport() {
        textView.refreshDocumentHeight()
        textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
        textView.setNeedsDisplay(textView.visibleRect)
    }

    // MARK: rendering

    func render(force: Bool = false) {
        guard let storage = textView.textStorage else { return }
        let t0 = CFAbsoluteTimeGetCurrent()
        _ = state.tree
        let t1 = CFAbsoluteTimeGetCurrent()
        if force { planCache.invalidated = true }
        let upd = planCache.update(state)
        let newPlan = upd.plan
        if force || upd.change != nil || !state.selection.main.empty,
           let table = textView.window?.firstResponder as? TableOverlayView, table.isDescendant(of: textView) {
            textView.window?.makeFirstResponder(textView)
        }
        if upd.change != nil || force || foldSections.isEmpty && state.doc.lines > 1 {
            updateFoldsForDocChange(upd.change)
        }
        applier.foldedLines = foldedLineSet(folds, state.doc)
        var toggles: [Int: Bool] = [:]
        for (line, sec) in foldSections { toggles[line - 1] = folds.contains { $0.from == sec.from } }
        applier.foldToggles = toggles
        let t2 = CFAbsoluteTimeGetCurrent()
        var t3 = t2
        defer {
            if Self.trace {
                let t4 = CFAbsoluteTimeGetCurrent()
                perfLog.append((t1 - t0, t2 - t1, t3 - t2, t4 - t3))
            }
        }
        let doc = state.doc
        applier.state_units = doc.units
        suppressSync = true
        storage.beginEditing()
        var toApply = IndexSet()
        var newSigs: [Int]
        if !force, let dirty = upd.dirtyLines, lineSigs.count > 0 {
            // Map the old per-line signatures onto the new line numbering;
            // only re-planned lines can have changed.
            let unknown = Int.min
            if let sh = upd.lineShift {
                newSigs = [Int](repeating: unknown, count: doc.lines)
                let head = min(sh.oldFirst, doc.lines, lineSigs.count)
                for i in 0..<head { newSigs[i] = lineSigs[i] }
                let d = sh.newLast - sh.oldLast
                if sh.newLast + 1 < doc.lines {
                    for i in (sh.newLast + 1)..<doc.lines where i - d >= 0 && i - d < lineSigs.count { newSigs[i] = lineSigs[i - d] }
                }
            } else {
                newSigs = lineSigs.count == doc.lines ? lineSigs : [Int](repeating: unknown, count: doc.lines)
            }
            let edited = editedLines
            for r in dirty {
                for i in r where i < doc.lines {
                    let sig = applier.lineSignature(plan: newPlan, line: doc.line(i + 1), index: i)
                    if sig != newSigs[i] || edited?.contains(i) == true { toApply.insert(i) }
                    newSigs[i] = sig
                }
            }
            if let e = edited {
                for i in e where i < doc.lines { toApply.insert(i) }
            }
            for i in forceLines where i < doc.lines {
                newSigs[i] = applier.lineSignature(plan: newPlan, line: doc.line(i + 1), index: i)
                toApply.insert(i)
            }
            if newSigs.contains(unknown) {
                // safety net: anything not re-signed gets signed and applied
                for i in 0..<doc.lines where newSigs[i] == unknown {
                    newSigs[i] = applier.lineSignature(plan: newPlan, line: doc.line(i + 1), index: i)
                    toApply.insert(i)
                }
            }
        } else {
            newSigs = (0..<doc.lines).map { applier.lineSignature(plan: newPlan, line: doc.line($0 + 1), index: $0) }
            let old = force ? [] : lineSigs
            var prefix = 0
            while prefix < old.count, prefix < newSigs.count, old[prefix] == newSigs[prefix] { prefix += 1 }
            var suffix = 0
            while suffix < old.count - prefix, suffix < newSigs.count - prefix,
                  old[old.count - 1 - suffix] == newSigs[newSigs.count - 1 - suffix] { suffix += 1 }
            if !force, let e = editedLines {
                prefix = min(prefix, e.lowerBound)
                suffix = min(suffix, max(0, newSigs.count - 1 - e.upperBound))
            }
            toApply = IndexSet(integersIn: prefix..<max(prefix, newSigs.count - suffix))
        }
        editedLines = nil
        forceLines = IndexSet()
        t3 = CFAbsoluteTimeGetCurrent()
        for i in toApply {
            applier.apply(to: storage, plan: newPlan, line: doc.line(i + 1), index: i)
        }
        storage.endEditing()
        suppressSync = false
        let restyled = !toApply.isEmpty
        if !textView.defersHeightLayout {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                // 全文重排会挪动段落，总高度不变时也一样。不重排视口，页面会一直空白到下次滚动。
                if restyled { self.refreshViewport() } else { self.textView.refreshDocumentHeight() }
            }
        }
        // 实时模式显隐标记会重新折行，背景色块要跟着新的文字位置重画。
        if !toApply.isEmpty && !textHighlights.isEmpty { textView.needsDisplay = true }
        lineSigs = newSigs
        plan = newPlan
        renderCount += 1
        afterRenderTables()
    }

    // MARK: state <-> text storage

    public func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                            range editedRange: NSRange, changeInLength delta: Int) {
        guard !suppressSync, editedMask.contains(.editedCharacters) else { return }
        if let p = pendingEdit {
            // 组字提交可能将较长的拼音替换为单字。上次编辑的末端也要换算到新文本坐标。
            let lo = min(p.range.location, editedRange.location)
            let hi = max(NSMaxRange(p.range) + delta, NSMaxRange(editedRange))
            pendingEdit = (NSRange(location: lo, length: hi - lo), p.delta + delta)
        } else {
            pendingEdit = (editedRange, delta)
        }
    }

    public func textDidChange(_ notification: Notification) {
        guard !suppressSync, let edit = pendingEdit, let storage = textView.textStorage else { return }
        pendingEdit = nil
        let ns = storage.string as NSString
        var range = edit.range
        // AppKit 常把打字的改动报到段尾。去掉两端未变的文字，划线才能跟随实际编辑处。
        let old = state.doc.units
        let oldEnd = NSMaxRange(range) - edit.delta
        while range.length > 0, range.location < oldEnd, old[range.location] == ns.character(at: range.location) {
            range.location += 1; range.length -= 1
        }
        while range.length > 0, NSMaxRange(range) - edit.delta > range.location,
              old[NSMaxRange(range) - edit.delta - 1] == ns.character(at: NSMaxRange(range) - 1) { range.length -= 1 }
        // whole characters only: a range cutting an emoji in half becomes U+FFFD as a Swift String
        if range.location > 0, range.location < ns.length, (0xDC00...0xDFFF).contains(ns.character(at: range.location)) {
            range.location -= 1; range.length += 1
        }
        let end = range.location + range.length
        if end > 0, end < ns.length, (0xD800...0xDBFF).contains(ns.character(at: end - 1)) { range.length += 1 }
        let insert = ns.substring(with: range)
        let oldTo = range.location + range.length - edit.delta
        let sel = nativeSelection()
        session.env.time = Date().timeIntervalSince1970 * 1000
        session.dispatch(TransactionSpec(changes: [Change(from: range.location, to: oldTo, insert: insert)],
                                         selection: sel, userEvent: nativeUserEvent))
        nativeUserEvent = "input"
        markEdited(from: edit.range.location, to: NSMaxRange(edit.range), in: session.state.doc)
        if session.state.doc.length != storage.length {
            // a filter rejected the edit: put the text view back in sync
            resyncStorage()
        }
        render()
        if session.state.selection != sel { setNativeSelection(session.state.selection) }
        onDocChanged?(state)
        features.stateDidChange()
    }

    public func textView(_ textView: NSTextView, shouldChangeTypingAttributes old: [String: Any], toAttributes new: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
        var n = new
        if n[.paragraphStyle] == nil, let p = textView.defaultParagraphStyle { n[.paragraphStyle] = p }
        return n
    }

    public func textViewDidChangeSelection(_ notification: Notification) {
        guard !suppressSync, pendingEdit == nil else { return }
        var sel = nativeSelection()
        if sel.main.empty, propertiesFolded, let header = folds.first, sel.main.head <= header.to {
            sel = .cursor(header.to + 1)
            setNativeSelection(sel)
        }
        guard sel != state.selection else { return }
        let before = touchedLines(state)
        session.env.time = Date().timeIntervalSince1970 * 1000
        session.dispatch(TransactionSpec(selection: sel, userEvent: "select"))
        if session.state.selection != sel { setNativeSelection(session.state.selection) }
        // live preview reveals per line: only re-render when the caret's lines change
        if touchedLines(state) != before { render() } else if state.doc.length > 0 { render() }
        onSelectionChanged?(state)
        features.stateDidChange()
    }

    private func touchedLines(_ s: EditorState) -> [Int] {
        s.selection.ranges.flatMap { [s.doc.lineAt($0.from).number, s.doc.lineAt($0.to).number] }
    }

    func nativeSelection() -> EditorSelection {
        let ranges = textView.selectedRanges.map { $0.rangeValue }
        let affinityHeadFirst = textView.selectionAffinity == .upstream
        let sr = ranges.map { r -> SelectionRange in
            affinityHeadFirst && r.length > 0
                ? SelectionRange(anchor: r.location + r.length, head: r.location)
                : SelectionRange(anchor: r.location, head: r.location + r.length)
        }
        return EditorSelection(ranges: sr.isEmpty ? [.cursor(0)] : sr, mainIndex: 0)
    }

    func setNativeSelection(_ sel: EditorSelection) {
        suppressSync = true
        let ranges = sel.ranges.map { NSValue(range: NSRange(location: $0.from, length: $0.to - $0.from)) }
        textView.setSelectedRanges(ranges, affinity: sel.main.head < sel.main.anchor ? .upstream : .downstream, stillSelecting: false)
        suppressSync = false
    }

    /// Apply a command result: diff old->new doc, replace through NSTextView
    /// (so it lands in the undo stack), then set the selection.
    /// Run a key chord through the keymap. Returns false when unbound.
    public func handleKey(_ chord: String) -> Bool {
        if features.handleKeyFirst(chord) { return true }
        guard textView.isEditable else { return false }
        // 在正文开头退格时先显示文件头，避免无意间把正文接到结束标记上。
        if chord.hasSuffix("Backspace"), propertiesFolded, let header = folds.first,
           state.selection.main.empty, state.selection.main.head == header.to + 1 {
            return toggleFold(line: 1)
        }
        switch Keymap.normalize(chord) {
        case Keymap.normalize("Mod-Alt-["): return foldAtCaret(true)
        case Keymap.normalize("Mod-Alt-]"): return foldAtCaret(false)
        case Keymap.normalize("Ctrl-Alt-["): return collapseAllHeadings()
        case Keymap.normalize("Ctrl-Alt-]"): return expandAllHeadings()
        default: break
        }
        let before = state
        session.env.time = Date().timeIntervalSince1970 * 1000
        session.env.now = Date()
        guard session.handle(chord) else { return features.handleKeyLast(chord) }
        sync(from: before)
        if !folds.isEmpty {
            let fwd = state.selection.main.head >= before.selection.main.head
            clampSelectionOutOfFolds(forward: fwd)
        }
        return true
    }

    /// Typed text. Plain inserts stay on the native NSTextView path (so text
    /// replacement, autocorrect and IME behave natively); only input handlers
    /// that do something special (auto-pairing, list continuation...) take over.
    public func insertTyped(_ s: String) -> Bool {
        guard textView.isEditable else { return false }
        let before = state
        let savedHistory = session.env.history
        session.env.time = Date().timeIntervalSince1970 * 1000
        session.env.now = Date()
        let next = Keymap.insertText(s, state: before, env: session.env)
        let plain = before.update(before.replaceSelection(s)).state
        if next.doc.units == plain.doc.units && next.selection == plain.selection {
            session.env.history = savedHistory
            features.pendingTransactions.removeAll() // the probe's, not real
            nativeUserEvent = "input.type"
            return false
        }
        session.replaceState(next, resetHistory: false)
        sync(from: before)
        return true
    }

    /// Run an arbitrary command (menus, context menu).
    @discardableResult
    public func run(scroll: Bool = true, _ command: @escaping Command) -> Bool {
        guard textView.isEditable else { return false }
        let before = state
        session.env.time = Date().timeIntervalSince1970 * 1000
        session.env.now = Date()
        let ok = session.run(command)
        sync(from: before, scroll: scroll)
        return ok
    }

    private func resyncStorage() {
        suppressSync = true
        textView.string = state.doc.string
        suppressSync = false
        lineSigs = []
    }

    /// Recompute foldable sections and map folds through a text change;
    /// folds the change touches are dropped (their lines are re-applied).
    private func updateFoldsForDocChange(_ change: (a: Int, bOld: Int, bNew: Int)?) {
        let doc = state.doc
        let oldSections = foldSections
        foldSections = HeadingSections.all(doc)
        if oldSections.count != foldSections.count || oldSections.keys.sorted() != foldSections.keys.sorted() {
            for l in Set(oldSections.keys).symmetricDifference(foldSections.keys) where l >= 1 && l <= doc.lines { forceLines.insert(l - 1) }
        }
        guard !folds.isEmpty, let c = change else { return }
        let delta = c.bNew - c.bOld
        var kept: [Fold] = []
        for f in folds {
            if c.bOld < f.from { kept.append(Fold(from: f.from + delta, to: f.to + delta)); continue }
            if c.a > f.to { kept.append(f); continue }
            // touched: drop, and re-apply the lines it covered
            let a = max(0, min(f.from, doc.length)), b = max(a, min(f.to + max(0, delta), doc.length))
            forceLines.insert(integersIn: (doc.lineAt(a).number - 1)...(doc.lineAt(b).number - 1))
        }
        // a fold must still match its heading's section
        folds = kept.filter { f in foldSections.values.contains { $0 == f } }
    }

    private func markEdited(from: Int, to: Int, in d: Text) {
        let a = d.lineAt(max(0, min(from, d.length))).number - 1
        let b = d.lineAt(max(0, min(to, d.length))).number - 1
        editedLines = min(a, editedLines?.lowerBound ?? a)...max(b, editedLines?.upperBound ?? b)
    }

    /// Push the session state into the text view: diff old->new doc, replace
    /// the changed span, re-render, restore the selection.
    func sync(from before: EditorState, scroll: Bool = true) {
        let next = state
        let old = before.doc.units, new = next.doc.units
        if old != new {
            var prefix = 0
            while prefix < old.count, prefix < new.count, old[prefix] == new[prefix] { prefix += 1 }
            var suffix = 0
            while suffix < old.count - prefix, suffix < new.count - prefix,
                  old[old.count - 1 - suffix] == new[new.count - 1 - suffix] { suffix += 1 }
            // never cut a surrogate pair: emoji that share a high surrogate (🟢 D83D DFE2 → 🔴 D83D DD34)
            // left a lone low surrogate as the insert, which the text view stored as U+FFFD ("��")
            if prefix > 0, (0xD800...0xDBFF).contains(new[prefix - 1]) { prefix -= 1 }
            if suffix > 0, (0xDC00...0xDFFF).contains(new[new.count - suffix]) { suffix -= 1 }
            let range = NSRange(location: prefix, length: old.count - prefix - suffix)
            let insert = String(utf16CodeUnits: Array(new[prefix..<(new.count - suffix)]), count: new.count - suffix - prefix)
            markEdited(from: prefix, to: new.count - suffix, in: next.doc)
            if textView.shouldChangeText(in: range, replacementString: insert) {
                suppressSync = true
                textView.textStorage?.replaceCharacters(in: range, with: insert)
                suppressSync = false
                pendingEdit = nil
                textView.didChangeText()
            }
        }
        render()
        setNativeSelection(state.selection)
        if before.selection != state.selection { onSelectionChanged?(state) }
        if scroll { textView.scrollRangeToVisible(NSRange(location: state.selection.main.head, length: 0)) }
        if old != new { onDocChanged?(state) }
        features.stateDidChange()
    }

    // MARK: TextKit 2 fragments

    public func textLayoutManager(_ textLayoutManager: NSTextLayoutManager, textLayoutFragmentFor location: NSTextLocation,
                                  in textElement: NSTextElement) -> NSTextLayoutFragment {
        let f = FloLayoutFragment(textElement: textElement, range: textElement.elementRange)
        f.editor = self
        return f
    }

    public func textLayoutManager(_ textLayoutManager: NSTextLayoutManager, shouldBreakLineBefore location: NSTextLocation,
                                  hyphenating: Bool) -> Bool {
        let i = contentStorage.offset(from: contentStorage.documentRange.location, to: location)
        guard let storage = textView.textStorage, i < storage.length else { return true }
        return storage.attribute(.floNoBreak, at: i, effectiveRange: nil) == nil
    }
}

public final class FloTextView: NSTextView {
    weak var controller: EditorController?
    var bottomPadding: CGFloat = 0
    package weak var footer: NSView? { didSet { needsLayout = true } }
    /// Height of window chrome (tabs, drag strip) overlapping the top of the editor, in window points.
    public var topChromeHeight: CGFloat = 0 { didSet { window?.invalidateCursorRects(for: self) } }

    private var chromeRect: NSRect {
        guard topChromeHeight > 0, let w = window, let cv = w.contentView else { return .zero }
        // window coordinates are bottom-up: the strip is the top of the content view's frame
        let f = cv.frame
        let r = NSRect(x: f.minX, y: f.maxY - topChromeHeight, width: f.width, height: topChromeHeight)
        return convert(r, from: nil).intersection(visibleRect)
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let clip = enclosingScrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let s = self { s.window?.invalidateCursorRects(for: s) } }
            }
        }
    }

    public override var isEditable: Bool {
        didSet { if isEditable != oldValue { refreshCursor() } }
    }

    fileprivate func refreshCursor() {
        guard let window else { return }
        window.invalidateCursorRects(for: self)
        let p = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        if window.isKeyWindow, visibleRect.contains(p), hitTest(convert(p, to: superview)) === self {
            cursor(at: p).set()
        }
    }

    private func cursor(at point: NSPoint? = nil) -> NSCursor {
        guard let c = controller else { return .arrow }
        if let p = point {
            if chromeRect.contains(p) { return .arrow }
            if c.imageOverlay.handleContains(p) { return ImageResizeOverlay.diagonalCursor }
            if chevronLine(at: p) != nil || c.imageFileURL(at: p)?.pathExtension.lowercased() == "pdf" ||
                (c.onLinkClick != nil && (linkHit(at: p) != nil || c.htmlBlockLink(at: p) != nil)) ||
                (isEditable && c.checkbox(at: p) != nil) {
                return .pointingHand
            }
        }
        return isEditable && c.planCache.mode == .source ? .iBeam : .arrow
    }

    public override func resetCursorRects() {
        let chrome = chromeRect
        let vr = visibleRect
        let top = chrome.isEmpty ? vr.minY : chrome.maxY
        addCursorRect(NSRect(x: vr.minX, y: top, width: vr.width, height: max(0, vr.maxY - top)), cursor: cursor())
        if !chrome.isEmpty { addCursorRect(chrome, cursor: .arrow) }
    }

    public override func cursorUpdate(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if hitTest(convert(p, to: superview)) === self { cursor(at: p).set() }
    }

    /// Unshifted base characters by virtual key code (US layout), for CM's
    /// "Shift-<base>" fallback (Mod-Shift-8 arrives as "*").
    static let baseChars: [UInt16: String] = [
        18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8", 25: "9", 29: "0",
        27: "-", 24: "=", 33: "[", 30: "]", 42: "\\", 41: ";", 39: "'", 43: ",", 47: ".", 44: "/", 50: "`",
    ]

    /// Chord names in CM keymap lookup order ("Mod-Shift-x"): the key's own
    /// name first, then for shifted non-letters the Shift-<base> form.
    static func chords(_ e: NSEvent) -> [String] {
        var mods: [String] = []
        let f = e.modifierFlags
        if f.contains(.control) { mods.append("Ctrl") }
        if f.contains(.option) { mods.append("Alt") }
        if f.contains(.command) { mods.append("Mod") }
        let shift = f.contains(.shift)
        let named: [UInt16: String] = [36: "Enter", 76: "Enter", 51: "Backspace", 117: "Delete", 48: "Tab", 53: "Escape",
                                       123: "Left", 124: "Right", 125: "Down", 126: "Up", 115: "Home", 119: "End",
                                       116: "PageUp", 121: "PageDown", 49: "Space"]
        if let n = named[e.keyCode] {
            if mods.isEmpty && !shift && n == "Space" { return [] }
            return [(mods + (shift ? ["Shift"] : []) + [n]).joined(separator: "-")]
        }
        // Alt changes the produced character on macOS; CM falls back to the base key.
        guard let raw = e.charactersIgnoringModifiers, !raw.isEmpty else { return [] }
        // Plain printable keys are text input, not chords.
        if mods.isEmpty { return [] }
        var out: [String] = []
        let isLetter = raw.count == 1 && raw.lowercased() != raw.uppercased()
        if isLetter {
            out.append((mods + (shift ? ["Shift"] : []) + [raw.lowercased()]).joined(separator: "-"))
        } else {
            out.append((mods + [raw]).joined(separator: "-"))
            if let base = baseChars[e.keyCode] {
                out.append((mods + (shift ? ["Shift"] : []) + [base]).joined(separator: "-"))
            }
        }
        return out
    }

    public override func keyDown(with event: NSEvent) {
        if let c = controller, !hasMarkedText(), Self.chords(event).contains(where: { c.handleKey($0) }) { return }
        super.keyDown(with: event)
    }

    /// Keymap bindings win over menu key equivalents (as CM's keydown handler
    /// runs before the web app's window-level shortcuts).
    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, let c = controller, !hasMarkedText(),
           event.modifierFlags.contains(.command), Self.chords(event).contains(where: { c.handleKey($0) }) { return true }
        return super.performKeyEquivalent(with: event)
    }

    public override func insertText(_ string: Any, replacementRange: NSRange) {
        let composing = hasMarkedText()
        if let c = controller, !composing, replacementRange.location == NSNotFound,
           let s = (string as? String) ?? (string as? NSAttributedString)?.string, c.insertTyped(s) { return }
        super.insertText(string, replacementRange: replacementRange)
        if composing || replacementRange.location != NSNotFound {
            DispatchQueue.main.async { [weak self] in self?.controller?.features.compositionCommitted() }
        }
    }

    // Links: mousedown on a link doesn't move the caret; navigation on click.
    private var linkDown: EditorController.LinkClick?

    /// The link under the mouse: the characters on either side of the nearest insertion point.
    private func linkUnder(_ event: NSEvent) -> EditorController.LinkClick? {
        linkHit(at: convert(event.locationInWindow, from: nil))
    }

    /// The link whose characters are under a view point. Only a point inside a link character's box counts:
    /// the nearest insertion point alone matched clicks in the blank space after a link or beside it.
    func linkHit(at p: NSPoint) -> EditorController.LinkClick? {
        guard let c = controller, let w = window else { return nil }
        let i = characterIndexForInsertion(at: p)
        guard i != NSNotFound else { return nil }
        for ci in [i, i - 1] where ci >= 0 && ci < c.state.doc.length {
            guard let link = c.link(at: ci) else { continue }
            let screen = firstRect(forCharacterRange: NSRange(location: ci, length: 1), actualRange: nil)
            guard screen.width > 0 else { continue }
            let box = convert(w.convertFromScreen(screen), from: nil)
            if box.insetBy(dx: -1, dy: -1).contains(p) { return link }
        }
        return nil
    }

    /// The foldable heading whose chevron is under the point (view coordinates).
    func chevronLine(at p: NSPoint) -> Int? {
        guard let c = controller, c.applier.showFoldToggles, !c.foldSections.isEmpty else { return nil }
        let i = characterIndexForInsertion(at: NSPoint(x: textContainerOrigin.x + c.applier.gutter + 1, y: p.y))
        guard i != NSNotFound else { return nil }
        let line = c.state.doc.lineAt(i).number
        guard c.foldSections[line] != nil, let r = c.chevronRect(line: line) else { return nil }
        return r.insetBy(dx: -4, dy: -4).contains(p) ? line : nil
    }

    public override func mouseMoved(with event: NSEvent) {
        guard let c = controller else { return }
        let p = convert(event.locationInWindow, from: nil)
        if c.imageOverlay.handleContains(p) { cursor(at: p).set(); return }
        guard hitTest(convert(p, to: superview)) === self else {
            c.hoverLine = nil
            c.hoverChevron = false
            if c.imageOverlay.hit != nil { c.imageOverlay.show(nil) }
            return
        }
        cursor(at: p).set()
        let i = characterIndexForInsertion(at: NSPoint(x: textContainerOrigin.x + c.applier.gutter + 1, y: p.y))
        let line = i == NSNotFound ? nil : c.state.doc.lineAt(i).number
        c.hoverLine = line.flatMap { c.foldSections[$0] != nil ? $0 : nil }
        c.hoverChevron = chevronLine(at: p) != nil
        let img = c.image(at: p, slop: ImageResizeOverlay.handle)
        if img != c.imageOverlay.hit { c.imageOverlay.show(img) }
    }

    public override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        controller?.hoverLine = nil
        controller?.hoverChevron = false
        controller?.imageOverlay.show(nil)
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for t in trackingAreas where t.owner === self && t.userInfo?["flo"] != nil { removeTrackingArea(t) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: ["flo": true]))
    }

    /// First click of a possible double-click on an image: the image and the
    /// selection before that click (the single click selects the image source).
    private var imageClick: (url: URL, selection: [NSValue])?

    // Quick Look panel control (PDF cards): the panel asks the responder chain for a data source
    public override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { QuickLook.shared.url != nil }
    public override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = QuickLook.shared; panel.delegate = QuickLook.shared }
    public override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = nil; panel.delegate = nil }

    // MARK: file drops (Finder): routed to `onFileDrop` instead of NSTextView's own file handling

    private func droppedFilePaths(_ info: NSDraggingInfo) -> [String] {
        (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []).map(\.path)
    }

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if controller?.onFileDrop != nil, !droppedFilePaths(sender).isEmpty { _ = super.draggingEntered(sender); return .copy }
        return super.draggingEntered(sender)
    }

    public override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if controller?.onFileDrop != nil, !droppedFilePaths(sender).isEmpty { _ = super.draggingUpdated(sender); return .copy }
        return super.draggingUpdated(sender)
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let paths = droppedFilePaths(sender)
        if let drop = controller?.onFileDrop, !paths.isEmpty {
            cleanUpAfterDragOperation()
            let point = convert(sender.draggingLocation, from: nil)
            let i = characterIndexForInsertion(at: point)
            return drop(paths, i == NSNotFound ? (controller?.state.selection.main.head ?? 0) : i)
        }
        return super.performDragOperation(sender)
    }

    public override func mouseDown(with event: NSEvent) {
        // every click on a box toggles it: quick successive clicks arrive as double / triple clicks
        if isEditable, let c = controller, !event.modifierFlags.contains(.shift),
           c.toggleCheckbox(at: convert(event.locationInWindow, from: nil)) { return }
        if let c = controller, !event.modifierFlags.contains(.shift),
           let pdf = c.pdfQuickLookURL(at: convert(event.locationInWindow, from: nil)) {
            c.openImageFile(pdf)
            return
        }
        if let c = controller, let line = chevronLine(at: convert(event.locationInWindow, from: nil)) {
            c.toggleFold(line: line)
            return
        }
        // Double-click on a rendered image: open the file, and undo the first click's
        // source selection (the image may have moved under the revealed source line).
        if let c = controller, !event.modifierFlags.contains(.shift) {
            if event.clickCount == 2, let first = imageClick {
                imageClick = nil
                setSelectedRanges(first.selection, affinity: .downstream, stillSelecting: false)
                c.openImageFile(first.url)
                return
            }
            imageClick = event.clickCount == 1 ? c.imageFileURL(at: convert(event.locationInWindow, from: nil)).map { ($0, selectedRanges) } : nil
        }
        if let c = controller, event.clickCount == 1, !event.modifierFlags.contains(.shift),
           c.onLinkClick != nil, let link = linkUnder(event) {
            linkDown = link
            return
        }
        linkDown = nil
        if let c = controller, event.clickCount == 1, let href = c.htmlBlockLink(at: convert(event.locationInWindow, from: nil)) {
            c.onLinkClick?(.href(href))
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        let hit = event.clickCount == 1 && !event.modifierFlags.contains(.shift) && controller?.planCache.mode != .source
            ? controller?.highlightHit(at: point) : nil
        if let c = controller, !event.modifierFlags.contains(.shift),
           let r = c.blockWidgetRange(at: characterIndexForInsertion(at: point)) ?? c.inlineWidgetRange(at: point) {
            // selectAllDecorationsOnSelectExtension: clicking a rendered block selects its source
            window?.makeFirstResponder(self)
            // (to, from) = a backwards selection (HTML blocks select head-first)
            setSelectedRanges([NSValue(range: NSRange(location: min(r.0, r.1), length: abs(r.1 - r.0)))],
                              affinity: r.0 > r.1 ? .upstream : .downstream, stillSelecting: false)
            if let (id, line) = hit { c.onHighlightClick?(id, line, false) }
            return
        }
        // NSTextView's drag-select loop only dequeues mouse events, so scroll-wheel events pile up and all
        // land on mouse-up. Pump them during the drag: scroll right away, then re-post a drag at the pointer
        // so the selection follows the newly visible text.
        let pump = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pumpScrollDuringDrag() }
        }
        RunLoop.current.add(pump, forMode: .eventTracking)
        defer { pump.invalidate() }
        super.mouseDown(with: event)
        refreshCursor()
        if selectedRange().length > 0 {
            controller?.onMouseSelection?(event.clickCount > 1)
        } else if let (id, line) = hit, let end = window?.mouseLocationOutsideOfEventStream,
                  hypot(end.x - event.locationInWindow.x, end.y - event.locationInWindow.y) < 4 {
            controller?.onHighlightClick?(id, line, false)
        }
    }

    private func pumpScrollDuringDrag() {
        guard let w = window, let sv = enclosingScrollView else { return }
        // NSTextView 在内部拖选循环中会自行重设光标。
        if NSCursor.current == .iBeam, cursor() == .arrow { NSCursor.arrow.set() }
        var scrolled = false
        while let e = NSApp.nextEvent(matching: .scrollWheel, until: .distantPast, inMode: .eventTracking, dequeue: true) {
            sv.scrollWheel(with: e)
            scrolled = true
        }
        guard scrolled, NSEvent.pressedMouseButtons & 1 != 0,
              let drag = NSEvent.mouseEvent(with: .leftMouseDragged, location: w.mouseLocationOutsideOfEventStream,
                                            modifierFlags: NSEvent.modifierFlags, timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        else { return }
        w.postEvent(drag, atStart: false)
    }

    public override func mouseUp(with event: NSEvent) {
        if let l = linkDown {
            linkDown = nil
            if let c = controller, linkUnder(event) == l { c.onLinkClick?(l) }
            return
        }
        super.mouseUp(with: event)
    }

    @objc func undo(_ sender: Any?) { _ = controller?.handleKey("Mod-z") }
    @objc func redo(_ sender: Any?) { _ = controller?.handleKey("Mod-Shift-z") }

    public override func paste(_ sender: Any?) {
        guard isEditable else { return }
        if let c = controller, c.features.paste(NSPasteboard.general, plain: false) { return }
        controller?.nativeUserEvent = "input.paste"
        super.paste(sender)
    }

    // MARK: editor features hooks (EditorFeatures.swift)

    public override func pasteAsPlainText(_ sender: Any?) {
        guard isEditable else { return }
        if let c = controller, c.features.paste(NSPasteboard.general, plain: true) { return }
        super.pasteAsPlainText(sender)
    }

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        controller?.features.drawHighlights(dirtyRect)
    }

    public override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        var range = selectedRange()
        let link = linkUnder(event) ?? controller?.htmlBlockLink(at: point).map(EditorController.LinkClick.href)
        if range.length == 0, link == nil, let c = controller, c.planCache.mode != .source,
           let click = c.onHighlightClick, let (id, line) = c.highlightHit(at: point) {
            click(id, line, true)
            return nil
        }
        if !isEditable { return controller?.readingMenu?(range, link, point) }
        guard let c = controller, let menu = c.features.contextMenu(for: event) else { return nil }
        if let spelling = spellingItems(at: point) {
            if !menu.items.isEmpty { menu.insertItem(.separator(), at: 0) }
            for it in spelling.reversed() { menu.insertItem(it, at: 0) }
        }
        if let hit = c.image(at: point) {
            if !menu.items.isEmpty { menu.insertItem(.separator(), at: 0) }
            for it in c.imageSizeMenuItems(for: hit).reversed() { menu.insertItem(it, at: 0) }
        }
        if range.length == 0 && c.planCache.mode == .source { range.location = characterIndexForInsertion(at: point) }
        if range.length > 0 || c.planCache.mode == .source, let (title, action) = c.highlightAction?(range) {
            menu.insertItem(.separator(), at: 0)
            menu.insertItem(ClosureItem(title, action), at: 0)
        }
        return menu
    }

    // MARK: spelling (the app's context menu replaces NSTextView's, which carried these)

    private final class SpellingAction: NSObject {
        let run: () -> Void
        init(_ run: @escaping () -> Void) { self.run = run }
        @objc func fire(_ sender: Any?) { run() }
    }
    private var spellingActions: [SpellingAction] = []

    /// The "Check spelling while typing" setting. (NSTextView's own flag reads back false in
    /// processes without an app bundle, e.g. tests, so the menu keys off this one.)
    public var checksSpelling = true {
        didSet { if isContinuousSpellCheckingEnabled != checksSpelling { isContinuousSpellCheckingEnabled = checksSpelling } }
    }

    /// Suggestions, Learn Spelling and Ignore Spelling for a misspelled word under `p`, or nil.
    func spellingItems(at p: NSPoint) -> [NSMenuItem]? {
        spellingItems(forCharacterAt: characterIndexForInsertion(at: p))
    }

    public func spellingItems(forCharacterAt i: Int) -> [NSMenuItem]? {
        guard checksSpelling, let c = controller else { return nil }
        guard i != NSNotFound, i < c.state.doc.length else { return nil }
        let word = selectionRange(forProposedRange: NSRange(location: i, length: 0), granularity: .selectByWord)
        guard word.length > 0 else { return nil }
        let text = string as NSString
        let checker = NSSpellChecker.shared
        let bad = checker.checkSpelling(of: text.substring(with: word), startingAt: 0, language: nil, wrap: false,
                                        inSpellDocumentWithTag: spellCheckerDocumentTag, wordCount: nil)
        guard bad.location != NSNotFound else { return nil }
        let range = NSRange(location: word.location + bad.location, length: bad.length)
        let misspelled = text.substring(with: range)
        spellingActions = []
        func item(_ title: String, bold: Bool = false, _ run: @escaping () -> Void) -> NSMenuItem {
            let a = SpellingAction(run)
            spellingActions.append(a)
            let it = NSMenuItem(title: title, action: #selector(SpellingAction.fire(_:)), keyEquivalent: "")
            it.target = a
            if bold { it.attributedTitle = NSAttributedString(string: title, attributes: [.font: NSFont.boldSystemFont(ofSize: NSFont.systemFontSize)]) }
            return it
        }
        var items: [NSMenuItem] = []
        let wordGuesses = checker.guesses(forWordRange: NSRange(location: 0, length: (misspelled as NSString).length), in: misspelled,
                                          language: nil, inSpellDocumentWithTag: spellCheckerDocumentTag) ?? []
        for g in wordGuesses.prefix(5) {
            items.append(item(g, bold: true) { [weak self] in
                guard let self = self else { return }
                self.setSelectedRange(range)
                if !(self.controller?.insertTyped(g) ?? false) { self.insertText(g, replacementRange: range) }
            })
        }
        if wordGuesses.isEmpty { let none = NSMenuItem(title: L("No Guesses Found"), action: nil, keyEquivalent: ""); none.isEnabled = false; items.append(none) }
        items.append(.separator())
        items.append(item(L("Learn Spelling")) { [weak self] in
            checker.learnWord(misspelled)
            self?.recheckSpelling()
        })
        items.append(item(L("Ignore Spelling")) { [weak self] in
            guard let self = self else { return }
            checker.ignoreWord(misspelled, inSpellDocumentWithTag: self.spellCheckerDocumentTag)
            self.recheckSpelling()
        })
        return items
    }

    /// Re-run continuous spell checking over the text (after learning / ignoring a word).
    public func recheckSpelling() {
        guard checksSpelling else { return }
        isContinuousSpellCheckingEnabled = false
        isContinuousSpellCheckingEnabled = true
    }

    /// NSTextView's own completion popup (Esc / F5) is replaced by the wiki autocomplete.
    public override func complete(_ sender: Any?) {}

    public override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { controller?.features.editorDidBlur() }
        return ok
    }

    public override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(undo(_:)) { return controller.map { $0.session.env.history.canUndo } ?? false }
        if item.action == #selector(redo(_:)) { return controller.map { $0.session.env.history.canRedo } ?? false }
        return super.validateUserInterfaceItem(item)
    }

    /// `padding-bottom: 40vh`: the document extends `bottomPadding` below the
    /// last line (so the end can scroll up), without making short documents
    /// scrollable. (Shell edit: replaces scroll-view contentInsets, which
    /// shrink NSTextView's visible rect and made scroll-to-caret jump.)
    public override func setFrameSize(_ newSize: NSSize) {
        var s = newSize
        if bottomPadding > 0, !inHeightLayout, heightLayoutNeeded(), let tlm = textLayoutManager {
            // never size from TextKit's estimates (see refreshDocumentHeight)
            inHeightLayout = true
            tlm.ensureLayout(for: tlm.documentRange)
            inHeightLayout = false
        }
        if bottomPadding > 0, let h = contentHeight() {
            // Whatever height AppKit asks for, the document is exactly
            // top inset + laid-out text + the 40vh padding (no bottom inset).
            s.height = max(minSize.height, h + bottomPadding)
        }
        super.setFrameSize(s)
    }

    /// Bottom of the laid-out text in view coordinates (never an estimate
    /// smaller than what is actually laid out).
    package func contentHeight() -> CGFloat? {
        guard let tlm = textLayoutManager else { return nil }
        var lastMaxY: CGFloat = 0
        tlm.enumerateTextLayoutFragments(from: tlm.documentRange.endLocation, options: [.reverse]) { f in
            lastMaxY = f.layoutFragmentFrame.maxY; return false
        }
        return textContainerOrigin.y + max(lastMaxY, tlm.usageBoundsForTextContainer.maxY)
    }

    public override func layout() {
        super.layout()
        refreshDocumentHeight()
    }

    /// Re-derive the frame height from the current layout (after edits).
    public static var layoutTime: [Double] = []
    fileprivate var defersHeightLayout = false
    private var inHeightLayout = false
    /// Set whenever the text storage is edited (text or attributes) or the container width changes.
    /// Nothing else drops layout now that TextKit keeps every fragment (see the fragment cap in
    /// EditorController), and re-walking ~thousands of laid-out fragments on every frame of a
    /// sidebar slide cost ~20ms a frame in a long note.
    private var heightLayoutDirty = true
    private var storageObserver: NSObjectProtocol?
    private var laidOutContainerWidth: CGFloat = -1

    /// Whether the full-document layout must be redone; consumes the dirty flag.
    private func heightLayoutNeeded() -> Bool {
        // layoutViewport 也会触发 setFrameSize，首帧不能提前消耗全文排版标记。
        guard !defersHeightLayout else { return false }
        if storageObserver == nil, let ts = textStorage {
            storageObserver = NotificationCenter.default.addObserver(forName: NSTextStorage.didProcessEditingNotification, object: ts, queue: nil) { [weak self] _ in
                self?.heightLayoutDirty = true
            }
        }
        let w = textContainer?.size.width ?? 0
        if w != laidOutContainerWidth { laidOutContainerWidth = w; heightLayoutDirty = true }
        defer { heightLayoutDirty = false }
        return heightLayoutDirty
    }
    func refreshDocumentHeight() {
        guard bottomPadding > 0 else { return }
        // TextKit 2 re-estimates the height of text it hasn't (re)laid out after
        // an edit — here ~15% taller — which made the document height flip and
        // the view jump. Keep the whole document laid out (cheap: only
        // invalidated fragments are redone) so the height is always real.
        if let tlm = textLayoutManager {
            let t0 = CFAbsoluteTimeGetCurrent()
            if heightLayoutNeeded() { tlm.ensureLayout(for: tlm.documentRange) }
            if EditorController.trace { FloTextView.layoutTime.append(CFAbsoluteTimeGetCurrent() - t0) }
        }
        guard let h = contentHeight() else { return }
        let want = max(minSize.height, h + bottomPadding)
        if abs(frame.height - want) > 0.5 { super.setFrameSize(NSSize(width: frame.width, height: want)) }
        // 末行下的操作随正文滚动，不参与文本排版或选区。
        if let footer {
            footer.setFrameOrigin(NSPoint(x: ((bounds.width - footer.frame.width) / 2).rounded(), y: h + 16))
        }
    }
}

private final class ExcerptScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        if !hasVerticalScroller, let outer = superview?.enclosingScrollView { outer.scrollWheel(with: event) }
        else { super.scrollWheel(with: event) }
    }
}
