import AppKit
import FloCore

extension NSAttributedString.Key {
    /// Paragraph decorations drawn by FloLayoutFragment.
    static let floLine = NSAttributedString.Key("flo.line")
    /// Widget to draw at this char (first char of the widget range).
    static let floWidget = NSAttributedString.Key("flo.widget")
    /// Char belongs to an inline code span (rounded background).
    static let floInlineCode = NSAttributedString.Key("flo.inlineCode")
    /// Heading hash hanging in the margin: value = (text, visible).
    static let floHeadingHash = NSAttributedString.Key("flo.headingHash")
    /// Opacity multiplier for the char (headerMark 0.4).
    static let floOpacity = NSAttributedString.Key("flo.opacity")
    /// Points to raise the line's glyphs when drawing (CSS baseline vs TextKit's).
    static let floGlyphShift = NSAttributedString.Key("flo.glyphShift")
    /// On a foldable heading line: NSNumber(bool) = currently folded.
    static let floFoldToggle = NSAttributedString.Key("flo.foldToggle")
    /// No soft wrap before this char (hidden source of a rendered inline formula).
    static let floNoBreak = NSAttributedString.Key("flo.noBreak")
}

final class WidgetBox: NSObject {
    let widget: Widget
    let width: CGFloat
    // images
    var image: LoadedImage?
    var caption: (text: NSAttributedString, height: CGFloat)?
    var imageHeight: CGFloat { size.height + (caption.map { 6 + $0.height } ?? 0) }
    var belowText = false
    var size: CGSize = .zero
    /// Image top relative to the top of the visual line holding the widget char.
    var yOffset: CGFloat = 0
    /// Drawn after the attributed char (a widget placed at the end of its source).
    var trailing = false
    /// Unresolved `![[embed]]`: raw text drawn muted.
    var placeholder: String?
    /// Rendered table (block widget drawn on its first line).
    var table: TableLayout?
    /// Rendered KaTeX formula.
    var math: MathRenderer.Result?
    /// Rendered HTML block.
    var html: HtmlBlockRenderer.Result?
    /// Mermaid canvas snapshot (nil while rendering: the empty frame is drawn).
    var mermaid: NSImage?
    init(_ w: Widget, width: CGFloat) { widget = w; self.width = width }
}

final class LineBox: NSObject {
    let style: LineStyle
    let lineNumber: Int
    init(_ s: LineStyle, _ n: Int) { style = s; lineNumber = n }
    override func isEqual(_ object: Any?) -> Bool {
        guard let o = object as? LineBox else { return false }
        return o.style == style && o.lineNumber == lineNumber
    }
}

/// Converts a RenderPlan into text-storage attributes, line by line.
final class AttributeApplier {
    let theme: EditorTheme
    /// Left gutter inside the text container (room for hanging hashes and
    /// for the ordered-list -0.4ch first-line indent).
    let gutter: CGFloat
    lazy var hiddenFont = NSFont.systemFont(ofSize: 0.01)

    init(theme: EditorTheme, gutter: CGFloat) {
        self.theme = theme
        self.gutter = gutter
    }

    /// Signature of everything that affects one line's attributes, used to skip
    /// untouched lines on re-render.
    /// A list item right under a line of text: it gets the gap bullets have between each other, so the text
    /// doesn't sit tighter against the list than the items do.
    func listFollowsText(_ plan: RenderPlan, _ index: Int) -> Bool {
        guard index > 0, index < plan.lines.count else { return false }
        switch plan.lines[index].kind {
        case .listItem, .orderedItem: break
        default: return false
        }
        if case .paragraph = plan.lines[index - 1].kind { return true }
        return false
    }

    func lineSignature(plan: RenderPlan, line: Line, index: Int) -> Int {
        var h = Hasher()
        h.combine(plan.lines[index])
        h.combine(listFollowsText(plan, index))   // spacing depends on the line above
        var i = runIndex(plan, line.from)
        // positions relative to the line, so lines that merely shifted keep their signature
        while i < plan.runs.count, plan.runs[i].from <= line.to {
            let r = plan.runs[i]
            h.combine(max(r.from, line.from) - line.from); h.combine(min(r.to, line.to + 1) - line.from); h.combine(r.style)
            i += 1
        }
        for w in plan.widgetsOverlapping(line.from, line.to) {
            var rel = w; rel.from -= line.from; rel.to -= line.from
            h.combine(rel)
            if case .math = w.kind, w.from >= line.from, let key = mathKey(w, plan: plan, index: index) {
                h.combine(MainActor.assumeIsolated { MathRenderer.shared.cached(key) != nil })
            }
            if case .htmlBlock(let src) = w.kind, w.from >= line.from {
                let key = HtmlBlockRenderer.Key(raw: src, width: columnWidth, style: MainActor.assumeIsolated { HtmlBlockRenderer.style(theme: theme) })
                h.combine(MainActor.assumeIsolated { HtmlBlockRenderer.shared.cached(key) != nil })
            }
            if case .mermaid = w.kind, w.from >= line.from, let key = mermaidKey(w) {
                h.combine(MainActor.assumeIsolated { MermaidRenderer.shared.cached(key) != nil })
            }
        }
        h.combine(foldedLines.contains(index))
        h.combine(foldToggles[index])
        return h.finalize()
    }

    func runIndex(_ plan: RenderPlan, _ pos: Int) -> Int {
        var lo = 0, hi = plan.runs.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if plan.runs[mid].to <= pos { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    func widgetWidth(_ w: Widget, font: NSFont) -> CGFloat {
        switch w.kind {
        case .emoji(let e): return (e as NSString).size(withAttributes: [.font: theme.emojiFont(size: font.pointSize)]).width
        case .dash(let d): return (d as NSString).size(withAttributes: [.font: font]).width
        case .tab: return theme.ch * 4
        case .wikiLink(let display, let image):
            return image ? 0 : (display as NSString).size(withAttributes: [.font: font]).width
        default: return 0
        }
    }

    var state_units: [UInt16] = []
    /// 0-based indices of lines hidden inside folded sections.
    var foldedLines = IndexSet()
    /// 0-based heading line index → folded?, for foldable headings.
    var foldToggles: [Int: Bool] = [:]
    var showFoldToggles = true
    let images = ImageStore()
    var tables = TableCache()

    func invalidateImages() {
        images.invalidate()
        tables = TableCache()
    }
    /// Text column width (the CSS line box width images are clamped to).
    var columnWidth: CGFloat = 734

    /// Ordered marker box (CSS): 3ch border-box with 1ch left padding, marker
    /// centred in the remaining width; kern after the marker closes the box.
    func orderedMarkerOffset(line: Line, storage: NSTextStorage) -> CGFloat {
        let text = line.text as NSString
        let m = text.range(of: #"^\s*\d+[.)]"#, options: .regularExpression)
        guard m.location != NSNotFound else { return 0 }
        let lead = text.substring(to: m.location + m.length).prefix { $0 == " " || $0 == "\t" }.utf16.count
        let markRange = NSRange(location: line.from + lead, length: m.length - lead)
        let markW = storage.attributedSubstring(from: markRange).size().width
        let ch = theme.ch
        let content = max(2 * ch, markW)
        let before = ch + (content - markW) / 2
        let after = content - markW - (content - markW) / 2
        if markRange.length > 0 {
            storage.addAttribute(.kern, value: after, range: NSRange(location: markRange.location + markRange.length - 1, length: 1))
        }
        return before
    }

    func mermaidKey(_ w: Widget) -> MermaidRenderer.Key? {
        guard case .mermaid(let body) = w.kind, w.to <= state_units.count else { return nil }
        let fence = String(utf16CodeUnits: Array(state_units[w.from..<w.to]), count: w.to - w.from)
        return MermaidRenderer.Key(body: body, fenceText: fence, width: columnWidth,
                                   page: MainActor.assumeIsolated { MermaidRenderer.style(theme: theme) })
    }

    /// KaTeX render key: the widget inherits the line's font size and colour.
    func mathKey(_ w: Widget, plan: RenderPlan, index: Int) -> MathRenderer.Key? {
        guard case .math(let formula, let display) = w.kind else { return nil }
        return Self.mathKey(formula: formula, display: display, theme: theme)
    }

    static func mathKey(formula: String, display: Bool, theme: EditorTheme) -> MathRenderer.Key {
        // widgets sit outside the highlight marks: the line's own font (body size, text colour), even in headings
        let size = theme.baseSize
        let color = theme.textColor
        return MathRenderer.Key(formula: formula, display: display, fontSize: size, lineHeight: size * theme.lineHeight,
                                color: color.cssRGBA, fontFamily: theme.cssFontFamily,
                                errorColor: NSColor(oklchL: 0.7593, c: 0.182, h: 28.91).cssRGBA, codeBackground: theme.codeBackground.cssRGBA,
                                // CodeMirror wraps every inline widget in cm-widgetBuffer images
                                bufferBefore: true, bufferAfter: true)
    }

    /// Apply attributes for one document line [line.from, line.to] (+ newline).
    func apply(to storage: NSTextStorage, plan: RenderPlan, line: Line, index: Int) {
        let ls = plan.lines[index]
        let end = min(storage.length, line.to + 1)
        let fullRange = NSRange(location: line.from, length: end - line.from)
        guard fullRange.length >= 0, line.from <= storage.length else { return }

        let lineWidgets = plan.widgetsOverlapping(line.from, line.to)
        // Folded lines and widget continuation lines have no visible content.
        if foldedLines.contains(index) || lineWidgets.contains(where: { w in
            guard w.replaces && w.from < line.from && w.to >= line.from else { return false }
            if case .table = w.kind { return w.block }
            if case .mermaid = w.kind { return w.block }
            if case .htmlBlock = w.kind { return w.block }
            if case .math(_, true) = w.kind { return w.to >= line.to }
            return false
        }) {
            let para = NSMutableParagraphStyle()
            para.minimumLineHeight = 0.001; para.maximumLineHeight = 0.001
            storage.setAttributes([.font: hiddenFont, .foregroundColor: NSColor.clear, .paragraphStyle: para], range: fullRange)
            return
        }
        let base = theme.baseSize
        var maxInlineSize: CGFloat = 0
        let ch = theme.ch

        // character runs
        let toggle = showFoldToggles ? foldToggles[index] : nil
        let lineBox: LineBox?
        switch ls.kind {
        case .fencedCode, .tableSource, .frontmatter: lineBox = LineBox(ls, line.number)
        default: lineBox = ls.blockquoteDepth > 0 || ls.callout != nil || toggle != nil ? LineBox(ls, line.number) : nil
        }
        let firstRun = runIndex(plan, line.from)
        var i = firstRun
        while i < plan.runs.count, plan.runs[i].from < end {
            let r = plan.runs[i]
            let a = max(r.from, line.from), b = min(r.to, end)
            if a < b {
                let st = r.style
                var attrs: [NSAttributedString.Key: Any] = [:]
                if let lineBox { attrs[.floLine] = lineBox }
                let size = base * CGFloat(st.sizeEm)
                let font = theme.font(size: size, weight: st.weight, mono: st.mono)
                switch st.hidden {
                case .removed?, .zeroSize?:
                    attrs[.font] = hiddenFont
                    attrs[.foregroundColor] = NSColor.clear
                    if st.codeBackground { attrs[.floInlineCode] = true }  // hidden backticks: still inside the padding box
                case .margin(let visible)?:
                    attrs[.font] = hiddenFont
                    attrs[.foregroundColor] = NSColor.clear
                    attrs[.floHeadingHash] = visible
                    attrs[.floOpacity] = st.opacity
                case .transparent?:
                    attrs[.font] = font
                    attrs[.foregroundColor] = NSColor.clear
                    maxInlineSize = max(maxInlineSize, size)
                case nil:
                    attrs[.font] = font
                    var color = theme.color(st.color)
                    if st.opacity < 1 { color = color.withAlphaComponent(color.alphaComponent * CGFloat(st.opacity)) }
                    attrs[.foregroundColor] = color
                    maxInlineSize = max(maxInlineSize, size)
                    if st.italic && !theme.hasItalicFace() { attrs[.obliqueness] = 0.2 }
                    if st.underline { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
                    if st.strike { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                    if st.codeBackground { attrs[.floInlineCode] = true }
                }
                storage.setAttributes(attrs, range: NSRange(location: a, length: b - a))
            }
            i += 1
        }

        // 透明的引用标记仍占宽度，callout 收起时用的是极小字体。先量前缀，避免计入行内代码的留白。
        var quoteEnd = line.from
        var quoteWidth: CGFloat = 0
        var quoteIndent = CGFloat(ls.blockquoteDepth) * base
        for _ in 0..<ls.blockquoteDepth {
            let start = quoteEnd
            var mark = quoteEnd
            while mark < line.to && state_units[mark] == 32 { mark += 1 }
            guard mark < line.to, state_units[mark] == 62 else { break }
            quoteIndent = max(quoteIndent, quoteWidth + base)
            quoteEnd = mark + 1
            if quoteEnd < line.to, state_units[quoteEnd] == 32 { quoteEnd += 1 }
            let prefix = NSRange(location: start, length: quoteEnd - start)
            quoteWidth += storage.attributedSubstring(from: prefix).size().width
            if quoteEnd == mark + 1, quoteEnd < line.to, state_units[quoteEnd] == 9,
               lineWidgets.contains(where: { $0.from == quoteEnd && $0.kind == .tab }) {
                quoteWidth += 4 * ch
                quoteEnd += 1
            }
        }

        // `.cm-inline-code { padding: 0.2rem }`: the padding takes inline space on both sides
        // of the InlineCode node (kern after the char before it / after its last char).
        var codeStartIndent: CGFloat = 0
        do {
            var j = firstRun
            var spans: [(Int, Int)] = []
            while j < plan.runs.count, plan.runs[j].from < line.to {
                let r = plan.runs[j]
                if r.style.codeBackground {
                    let a = max(r.from, line.from), b = min(r.to, line.to)
                    if let last = spans.last, last.1 == a { spans[spans.count - 1].1 = b } else if a < b { spans.append((a, b)) }
                }
                j += 1
            }
            let pad = 0.2 * theme.rem
            func addKern(_ i: Int) {
                let k = (storage.attribute(.kern, at: i, effectiveRange: nil) as? CGFloat) ?? 0
                storage.addAttribute(.kern, value: k + pad, range: NSRange(location: i, length: 1))
            }
            for (a, b) in spans {
                if a > line.from { addKern(a - 1) } else { codeStartIndent += pad }
                addKern(b - 1)
            }
        }

        // emoji in visible text: Chrome's 1em-advance emoji
        let text = line.text
        if text.unicodeScalars.contains(where: { $0.value == 0xFE0F || $0.properties.isEmojiPresentation }) {
            var pos = line.from
            for c in text {
                let n = c.utf16.count
                if EditorTheme.isEmoji(c), pos + n <= storage.length,
                   let f = storage.attribute(.font, at: pos, effectiveRange: nil) as? NSFont, f.pointSize > 0.5,
                   storage.attribute(.foregroundColor, at: pos, effectiveRange: nil) as? NSColor != NSColor.clear {
                    storage.addAttribute(.font, value: theme.emojiFont(size: f.pointSize), range: NSRange(location: pos, length: n))
                }
                pos += n
            }
        }

        // widgets: reserve width and remember what to draw
        var listFirstIndent: CGFloat? = nil
        var blockImage: WidgetBox?, inlineImages: [WidgetBox] = []
        var tableBox: WidgetBox?, mermaidBox: WidgetBox?, htmlBox: WidgetBox?
        var mathDisplay: WidgetBox?, mathInline: [WidgetBox] = []
        for w in lineWidgets where w.from >= line.from {
            let font = theme.font(size: base, weight: 400, mono: false)
            switch w.kind {
            case .bullet(let depth), .checkbox(let depth, _):
                // The prefix source is invisible. CodeMirror splits the fixed-width
                // prefix span around tab widgets and each piece keeps the full width.
                let prefixWidth = CGFloat(depth + 1) * RenderPlanner.listUnitCh * ch
                let start = max(w.from, quoteEnd)
                let len = min(w.to, end) - start
                guard len > 0 else { continue }
                storage.addAttributes([.font: hiddenFont, .foregroundColor: NSColor.clear],
                                      range: NSRange(location: start, length: len))
                storage.removeAttribute(.kern, range: NSRange(location: start, length: len))
                var total: CGFloat = 0, segOpen = false, markerX: CGFloat = 0
                let markPos = (0..<len).first { i in let c = state_units[start + i]; return c == 45 || c == 42 || c == 43 } ?? 0
                for i in 0..<len {
                    let c = state_units[start + i]
                    if c == 9 { if segOpen { total += prefixWidth; segOpen = false }; total += 4 * ch; continue }
                    if !segOpen { segOpen = true; if i <= markPos { markerX = total } }
                }
                if segOpen { total += prefixWidth }
                listFirstIndent = total
                storage.addAttribute(.floWidget, value: WidgetBox(w, width: quoteIndent + markerX + CGFloat(depth) * RenderPlanner.listUnitCh * ch),
                                     range: NSRange(location: w.from, length: 1))
            case .image(let src, _, let width, let block):
                guard let img = images.resolve(.href(src)) else { continue }
                let size = WidgetBox.imageSize(img, explicitWidth: width, block: block, columnWidth: columnWidth)
                let box = WidgetBox(w, width: size.width)
                box.image = img; box.size = size
                box.trailing = !w.replaces
                let pos = w.replaces ? w.from : w.from - 1
                guard pos >= line.from, pos < w.to else { continue }
                if block && w.replaces { blockImage = box } else { inlineImages.append(box) }
                storage.addAttribute(.floWidget, value: box, range: NSRange(location: pos, length: 1))
            case .math(_, let display) where w.to > w.from:
                guard let key = mathKey(w, plan: plan, index: index),
                      var r = MainActor.assumeIsolated({ MathRenderer.shared.result(key) }) else { continue }
                // 与下面的段落缩进一致。隐藏的源码也占极小宽度，一并扣除，超宽的行内公式才能和它留在同一行。
                let indent = CGFloat(ls.paddingLeftCh) * ch + quoteIndent + (ls.callout == nil ? 0 : 34)
                r = r.fitting(columnWidth - indent - (display ? 0 : theme.spaceWidth + hiddenFont.pointSize * CGFloat(w.to - w.from)))
                let box = WidgetBox(w, width: r.width)
                box.math = r
                if display { mathDisplay = box } else {
                    mathInline.append(box)
                    storage.addAttribute(.kern, value: r.width, range: NSRange(location: w.from, length: 1))
                    storage.addAttribute(.floNoBreak, value: true, range: NSRange(location: w.from + 1, length: min(w.to, end) - w.from - 1))
                }
                storage.addAttribute(.floWidget, value: box, range: NSRange(location: w.from, length: 1))
            case .htmlBlock(let src) where w.to > w.from:
                let key = HtmlBlockRenderer.Key(raw: src, width: columnWidth, style: MainActor.assumeIsolated { HtmlBlockRenderer.style(theme: theme) })
                let box = WidgetBox(w, width: columnWidth)
                box.html = MainActor.assumeIsolated { HtmlBlockRenderer.shared.result(key) }
                htmlBox = box
                storage.addAttribute(.floWidget, value: box, range: NSRange(location: w.from, length: 1))
            case .mermaid where w.to > w.from:
                guard let key = mermaidKey(w) else { continue }
                let box = WidgetBox(w, width: columnWidth)
                box.mermaid = MainActor.assumeIsolated { MermaidRenderer.shared.image(key) }
                mermaidBox = box
                storage.addAttribute(.floWidget, value: box, range: NSRange(location: w.from, length: 1))
            case .table(let source) where w.to > w.from:
                guard let t = tables.layout(source: source, theme: theme, available: columnWidth, images: images) else { continue }
                let box = WidgetBox(w, width: 0)
                box.table = t
                tableBox = box
                storage.addAttribute(.floWidget, value: box, range: NSRange(location: w.from, length: 1))
            case .wikiLink(let display, false) where w.to > w.from:
                // 让 TextKit 对原文中的显示文字正常换行，点击仍按整个双链解析。
                let raw = String(decoding: state_units[w.from..<w.to], as: UTF16.self) as NSString
                let range = raw.range(of: display, options: .backwards)
                let visible = range.location == NSNotFound ? NSRange(location: 2, length: max(0, raw.length - 4)) : range
                storage.addAttributes([.font: font, .foregroundColor: theme.accent],
                                      range: NSRange(location: w.from + visible.location, length: visible.length))
            case .wikiLink(let display, true) where w.to > w.from:
                let box: WidgetBox
                if let img = images.resolve(.wiki(display)) {
                    let raw = String(decoding: state_units[(w.from + 3)..<(w.to - 2)], as: UTF16.self)
                    let alias = WikiLinks.splitAlias(raw).alias
                    let width = alias.flatMap(Int.init)
                    let size = WidgetBox.imageSize(img, explicitWidth: width.flatMap { (1...99999).contains($0) ? $0 : nil }, block: w.block, columnWidth: columnWidth)
                    box = WidgetBox(w, width: size.width)
                    box.image = img; box.size = size
                    if w.block { blockImage = box } else { inlineImages.append(box) }
                    if let alias, !alias.isEmpty, width == nil {
                        let style = NSMutableParagraphStyle()
                        style.alignment = .center
                        let text = NSAttributedString(string: alias, attributes: [
                            .font: NSFont.systemFont(ofSize: base * 0.85), .foregroundColor: NSColor.secondaryLabelColor,
                            .paragraphStyle: style
                        ])
                        let bounds = text.boundingRect(with: CGSize(width: size.width, height: .greatestFiniteMagnitude),
                                                       options: [.usesLineFragmentOrigin, .usesFontLeading])
                        box.caption = (text, ceil(bounds.height))
                    }
                } else {
                    let label = "附件 · " + (display as NSString).lastPathComponent
                    box = WidgetBox(w, width: (label as NSString).size(withAttributes: [.font: font]).width)
                    box.placeholder = label
                    storage.addAttribute(.kern, value: box.width, range: NSRange(location: w.from, length: 1))
                }
                storage.addAttribute(.floWidget, value: box, range: NSRange(location: w.from, length: 1))
            case .tab where w.from >= quoteEnd && lineWidgets.contains { o in
                    if case .bullet = o.kind { return o.from <= w.from && w.from < o.to }
                    if case .checkbox = o.kind { return o.from <= w.from && w.from < o.to }
                    return false }:
                continue // already counted in the list prefix width
            case .tab:
                // 4ch fixed widget; reserve on the previous char so the caret after
                // the tab sits exactly at the text (TextKit reports kerned gaps mid-way).
                if w.from > line.from {
                    storage.addAttribute(.kern, value: 4 * ch, range: NSRange(location: w.from - 1, length: 1))
                } else {
                    listFirstIndent = (listFirstIndent ?? 0) + 4 * ch
                }
            default:
                let width = widgetWidth(w, font: font)
                if w.to > w.from {
                    storage.addAttribute(.kern, value: width, range: NSRange(location: w.from, length: 1))
                    storage.addAttribute(.floWidget, value: WidgetBox(w, width: width), range: NSRange(location: w.from, length: 1))
                }
            }
        }

        // paragraph box (CSS line box emulation)
        let para = NSMutableParagraphStyle()
        let isBlank = line.from == line.to
        let strut = base * theme.lineHeight
        var lineH = max(strut, maxInlineSize * theme.lineHeight)
        if isBlank || ls.kind == .blank { lineH = base }
        if case .setextUnderline = ls.kind, plan.style(at: line.from).hidden == .removed { lineH = 0.01 }
        if ls.codeEdge { lineH = base / 2 }
        var before: CGFloat = 0, after: CGFloat = 0
        // A block widget replacing the whole line takes the widget's own height.
        let blockWidget = lineWidgets.first { w in
            guard w.block && w.replaces else { return false }
            if case .image = w.kind { return true }
            if case .wikiLink(_, true) = w.kind { return true }
            if case .table = w.kind { return w.from <= line.to && w.to >= line.from }
            if case .mermaid = w.kind { return w.from <= line.to && w.to >= line.from }
            if case .htmlBlock = w.kind { return w.from <= line.to && w.to >= line.from }
            return w.from <= line.from && w.to >= line.to
        }
        if let bw = blockWidget {
            switch bw.kind {
            case .horizontalRule: lineH = 1.4 * base
            case .image, .wikiLink(_, true):
                if let b = blockImage { lineH = b.imageHeight }
            case .table: if let t = tableBox?.table { lineH = t.widgetHeight }
            case .mermaid: if mermaidBox != nil { lineH = MermaidRenderer.widgetHeight }
            case .htmlBlock: if let r = htmlBox?.html, !r.empty { lineH = max(0.01, r.height) }
            default: break
            }
        }
        switch blockWidget == nil ? ls.kind : .blank {
        case .fencedCode, .tableSource:
            break
        case .frontmatter(let first, _):
            lineH = first ? max(34, strut) : max(24, strut * 0.95)
        case .heading:
            before = theme.rem + theme.headingSpaceBefore
            after = theme.headingSpaceAfter
        case .listItem, .orderedItem:
            after = theme.bulletSpacing
            if listFollowsText(plan, index) { before = max(0, theme.bulletSpacing - theme.paragraphSpacing) }
        case .blank:
            break
        default:
            after = theme.paragraphSpacing
        }
        // Images: a block image is followed by an 8px gap; an inline image sits
        // on the baseline, growing the line box above the strut.
        if blockImage != nil { after += 8 }
        // TextKit repeats paragraph line height on every soft wrap. Reserve overflowing images only once.
        if !inlineImages.isEmpty {
            let textWidth = storage.attributedSubstring(from: NSRange(location: line.from, length: line.length)).size().width
            let available = columnWidth - theme.spaceWidth - (listFirstIndent ?? 0) - quoteIndent + quoteWidth
            let fits = inlineImages.reduce(textWidth) { $0 + $1.width } <= available && !inlineImages.contains { $0.widget.block }
            for box in inlineImages {
                if fits {
                    let pos = box.widget.from - (box.trailing ? 1 : 0)
                    storage.addAttribute(.kern, value: box.width, range: NSRange(location: pos, length: 1))
                } else {
                    box.belowText = true
                    box.yOffset = after + 8
                    after = box.yOffset + box.imageHeight
                }
            }
            if !fits { inlineImages.removeAll(); after += 8 }
        }
        var imageBaseline: CGFloat? = nil
        if let m = mathDisplay?.math {
            // the merged line: empty line box, 0.5em margins around .katex-display, line box after
            lineH = m.lineHeight
            // text after the formula sits in the line box below the .katex-display block
            let f = theme.font(size: base, weight: 400, mono: false)
            let a = f.ascender.rounded(), d = (-f.descender).rounded(), L = base * theme.lineHeight
            imageBaseline = m.lineHeight - L + ((L - (a + d)) / 2).rounded(.down) + a
        } else if !mathInline.isEmpty {
            let f = theme.font(size: max(base, maxInlineSize), weight: 400, mono: false)
            let a = f.ascender.rounded(), d = (-f.descender).rounded()
            var above = ((lineH - (a + d)) / 2).rounded(.down) + a
            var below = lineH - above
            for b in mathInline { if let m = b.math { above = max(above, m.baseline); below = max(below, m.lineHeight - m.baseline) } }
            for b in mathInline { if let m = b.math { b.yOffset = above - m.baseline } }
            lineH = above + below
            imageBaseline = above
        }
        if let tallest = inlineImages.map({ $0.size.height }).max(), !(isBlank || ls.kind == .blank) {
            let f = theme.font(size: base, weight: 400, mono: false)
            let c = f.ascender - f.descender
            let above = (strut - c) / 2 + f.ascender, below = (strut - c) / 2 - f.descender
            let b = max(tallest, above)
            imageBaseline = b
            lineH = max(lineH, b + below)
            for box in inlineImages { box.yOffset = b - box.size.height }
        }
        para.minimumLineHeight = lineH
        para.maximumLineHeight = lineH
        para.paragraphSpacingBefore = before
        para.paragraphSpacing = after
        var head = gutter, first = gutter
        if ls.paddingLeftCh != 0 || ls.textIndentCh != 0 {
            head += CGFloat(ls.paddingLeftCh) * ch
            first += CGFloat(ls.paddingLeftCh + ls.textIndentCh) * ch
        }
        if ls.callout != nil {
            para.tailIndent = -12
            if ls.calloutTitle {
                first += 22
                head += 22
                para.paragraphSpacingBefore += 8
            }
            if ls.calloutEnd { para.paragraphSpacing += 8 }
        }
        if case .fencedCode = ls.kind {
            // `.cm-blockquote-line` padding-left replaces the code line's 12px inside a quote
            if ls.blockquoteDepth == 0 { head += 12; first += 12 }
            para.tailIndent = -12
        }
        // .cm-table-source-line's 12px padding loses to the `.cm-line` padding rule: text flush with the background
        if case .frontmatter(let opening, _) = ls.kind {
            switch ls.property {
            case .field(let key, _, let editing):
                let prefix = NSRange(location: line.from, length: key.utf16.count + 1)
                let width = storage.attributedSubstring(from: prefix).size().width
                first += 38
                head += 38 + min(112, base * 5)
                if !editing, FloLayoutFragment.propertyLabels[key] != nil {
                    storage.addAttribute(.foregroundColor, value: NSColor.clear, range: prefix)
                }
                // Keep the value in the same column when the original key reappears.
                if line.length > prefix.length, first + width < head {
                    storage.addAttribute(.kern, value: head - first - width,
                                         range: NSRange(location: NSMaxRange(prefix) - 1, length: 1))
                }
            case .item(_, let prefix, _):
                let mark = NSRange(location: line.from, length: prefix)
                head += 60
                first += max(14, 60 - storage.attributedSubstring(from: mark).size().width)
            default:
                let inset = opening && toggle == false ? FloLayoutFragment.propertiesWidth + 6 : 14
                head += inset
                first += inset
            }
            para.tailIndent = -14
        }
        // CodeMirror lines are `white-space: break-spaces`: the space before a
        // soft wrap must fit inside the line (it doesn't hang as in TextKit).
        let spaceW = theme.spaceWidth
        para.tailIndent = para.tailIndent - spaceW
        if let lf = listFirstIndent { first = ls.isListLine ? gutter + lf : first + lf }
        if case .orderedItem = ls.kind {
            if quoteEnd > line.from, let marker = line.text.dropFirst(quoteEnd - line.from).prefixMatch(of: #/^ *\d+[.)] /#) {
                let range = NSRange(location: quoteEnd, length: marker.0.utf16.count)
                first = head - storage.attributedSubstring(from: range).size().width
            } else { first += orderedMarkerOffset(line: line, storage: storage) }
        }
        first += codeStartIndent
        para.headIndent = head + quoteIndent
        para.firstLineHeadIndent = max(0, first + quoteIndent - quoteWidth)
        para.lineBreakMode = .byWordWrapping
        // Tabs are rendered as fixed 4ch widgets (tabWidthExtension); stop
        // TextKit from advancing the hidden tab char to a tab stop.
        para.tabStops = []
        para.defaultTabInterval = 0.0001
        storage.addAttribute(.paragraphStyle, value: para, range: fullRange)
        if let folded = toggle, line.to > line.from {
            storage.addAttribute(.floFoldToggle, value: NSNumber(value: folded), range: NSRange(location: line.from, length: 1))
        }
        if line.from == line.to && fullRange.length > 0 {
            // TextKit 2 ignores min/max line height on an empty paragraph and uses
            // the newline's natural height; size that invisible font so the
            // natural height equals the CSS line box.
            let ref = theme.font(size: base, weight: 400, mono: false)
            let natural = ref.ascender - ref.descender + ref.leading
            storage.addAttribute(.font, value: theme.font(size: base * lineH / natural, weight: 400, mono: false), range: fullRange)
            return
        }

        // Baseline. TextKit 2 puts a fixed-height line's baseline at
        // lineH - round(descent) and ignores negative baselineOffset when
        // drawing (positive values shrink the line), so the fragment shifts the
        // glyphs itself. CSS (Chrome) centres round(ascent)+round(descent) in
        // the line box; an inline image instead pushes the baseline down.
        var dominant: NSFont? = nil
        storage.enumerateAttribute(.font, in: fullRange) { value, range, _ in
            guard let f = value as? NSFont, f.pointSize > 0.5 else { return }
            if storage.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? NSColor == NSColor.clear,
               dominant != nil { return }
            if dominant == nil || f.pointSize > dominant!.pointSize { dominant = f }
        }
        if let f = dominant {
            let a = f.ascender.rounded(), d = (-f.descender).rounded()
            let natural = lineH - d
            // Chrome floors the half-leading to whole pixels
            let css = imageBaseline ?? (((lineH - (a + d)) / 2).rounded(.down) + a)
            storage.addAttribute(.floGlyphShift, value: natural - css, range: fullRange)
        }
    }
}
