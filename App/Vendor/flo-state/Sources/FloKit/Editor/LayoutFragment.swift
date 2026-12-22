import AppKit
import FloCore

/// Draws everything CSS draws around the text: bullets and checkboxes (list
/// prefix ::before), fenced-code and table-source backgrounds, inline code
/// pills, blockquote bars, margin heading hashes and replacement widgets.
final class FloLayoutFragment: NSTextLayoutFragment {
    weak var editor: EditorController?

    private var paragraph: NSAttributedString? { (textElement as? NSTextParagraph)?.attributedString }

    override var renderingSurfaceBounds: CGRect {
        // Hashes hang left of the text column and widgets may exceed glyph bounds.
        // Block images and backgrounds span the whole column, beyond the glyphs.
        let full = CGRect(x: -layoutFragmentFrame.minX, y: 0, width: containerWidth, height: layoutFragmentFrame.height)
        return super.renderingSurfaceBounds.union(full).insetBy(dx: -120, dy: -4)
    }

    /// The point passed to draw(at:): widget rects are drawn relative to it.
    private var drawOrigin: CGPoint = .zero

    override func draw(at point: CGPoint, in context: CGContext) {
        drawOrigin = point
        guard let para = paragraph, let editor = editor else {
            super.draw(at: point, in: context)
            return
        }
        let theme = editor.theme
        let lineBox = para.length > 0 ? para.attribute(.floLine, at: 0, effectiveRange: nil) as? LineBox : nil
        let toggle = para.length > 0 ? (para.attribute(.floFoldToggle, at: 0, effectiveRange: nil) as? NSNumber)?.boolValue : nil
        let ctx = NSGraphicsContext(cgContext: context, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        defer { NSGraphicsContext.restoreGraphicsState() }

        // layoutFragmentFrame starts at the paragraph's indent and is only as
        // wide as the text; the column is fixed in container coordinates.
        let containerLeft = point.x - layoutFragmentFrame.minX
        let columnLeft = containerLeft + editor.applier.gutter
        let columnRight = containerLeft + containerWidth

        // --- backgrounds under the text ---
        if let ls = lineBox?.style {
            let para = paragraphStyle(para)
            let top = point.y + (para?.paragraphSpacingBefore ?? 0)
            let bottom = point.y + layoutFragmentFrame.height - (para?.paragraphSpacing ?? 0)
            switch ls.kind {
            case .frontmatter(let first, let last):
                if toggle != true {
                    let rect = CGRect(x: columnLeft, y: top, width: columnRight - columnLeft, height: bottom - top)
                    fillRounded(rect, radius: 10, top: first, bottom: last, color: theme.foreground.withAlphaComponent(0.035))
                }
                if first, let folded = toggle {
                    let box = propertiesBox(origin: point, columnLeft: columnLeft, folded: folded)
                    drawProperties(in: box, folded: folded, hover: editor.hoverLine == 1 && editor.hoverChevron,
                                   property: ls.property, theme: theme)
                    if folded { return }
                } else if let property = ls.property, let line = textLineFragments.first {
                    drawProperty(property, left: columnLeft, y: point.y + line.typographicBounds.midY, theme: theme)
                }
            case .fencedCode(let first, let last), .tableSource(let first, let last):
                let rect = CGRect(x: columnLeft, y: top, width: columnRight - columnLeft, height: bottom - top)
                fillRounded(rect, radius: 0.4 * theme.rem, top: first, bottom: last, color: theme.codeBackground)
            default: break
            }
            if let kind = ls.callout {
                let color: NSColor
                let symbol: String
                switch kind {
                case "tip", "success": (color, symbol) = (.systemTeal, "lightbulb.fill")
                case "warning", "caution": (color, symbol) = (.systemOrange, "exclamationmark.triangle.fill")
                case "failure", "danger", "error": (color, symbol) = (.systemRed, "xmark.circle.fill")
                case "example", "important": (color, symbol) = (.systemPurple, "bookmark.fill")
                case "question": (color, symbol) = (.systemOrange, "questionmark.circle.fill")
                default: (color, symbol) = (.systemBlue, "info.circle.fill")
                }
                let rect = CGRect(x: columnLeft, y: point.y, width: columnRight - columnLeft, height: layoutFragmentFrame.height)
                fillRounded(rect, radius: 8, top: ls.calloutTitle, bottom: ls.calloutEnd, color: color.withAlphaComponent(0.08))
                if ls.calloutTitle, let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
                    let config = NSImage.SymbolConfiguration(paletteColors: [color])
                    icon.withSymbolConfiguration(config)?.draw(in: CGRect(x: columnLeft + 16, y: top + 4, width: 16, height: 16))
                }
            } else if ls.blockquoteDepth > 0 {
                // border widths snap down to device pixels (2x)
                let w = (0.3 * theme.baseSize * 2).rounded(.down) / 2
                theme.blockquoteBar.setFill()
                NSBezierPath(rect: CGRect(x: columnLeft, y: top, width: w, height: bottom - top)).fill()
                // blockQuote.ts: a bar per nested QuoteMark at 6px + its measured offset from the line start
                let str = (paragraph?.string ?? "") as NSString
                var i = 0, marks = 0
                let x0 = charOrigin(0, origin: point)?.x
                while marks < ls.blockquoteDepth, i < str.length, let c = Optional(str.character(at: i)), c == 32 || c == 9 || c == 62 {
                    if c == 62 { marks += 1 }
                    if c == 62, marks > 1, let x0 = x0, let xm = charOrigin(i, origin: point)?.x {
                        NSBezierPath(rect: CGRect(x: columnLeft + 6 + (xm - x0), y: top, width: w, height: bottom - top)).fill()
                    }
                    i += 1
                }
            }
        }
        // inline code pills
        para.enumerateAttribute(.floInlineCode, in: NSRange(location: 0, length: para.length)) { v, range, _ in
            guard v != nil else { return }
            for lf in textLineFragments {
                let lr = lf.characterRange
                let a = max(range.location, lr.location), b = min(NSMaxRange(range), NSMaxRange(lr))
                guard a < b, let r = rects(for: NSRange(location: a, length: b - a), origin: point).first else { continue }
                // padding box: 0.2rem around the content area; the right padding is already the
                // kern after the last char (inside r), the left one precedes r. Vertically it stays
                // inside the line box, so code on consecutive lines doesn't overlap.
                let pad = 0.2 * theme.rem
                let lineTop = point.y + lf.typographicBounds.minY, lineBottom = lineTop + lf.typographicBounds.height
                let top = max(r.minY - pad, lineTop + 1), bottom = min(r.maxY + pad, lineBottom - 1)
                let pill = CGRect(x: r.minX - pad, y: top, width: r.width + pad, height: max(r.height, bottom - top))
                theme.codeBackground.setFill()
                NSBezierPath(roundedRect: pill, xRadius: 0.4 * theme.rem, yRadius: 0.4 * theme.rem).fill()
            }
        }

        let shift = para.length > 0 ? (para.attribute(.floGlyphShift, at: 0, effectiveRange: nil) as? CGFloat) ?? 0 : 0
        if shift != 0 {
            context.saveGState()
            context.translateBy(x: 0, y: -shift)
            super.draw(at: point, in: context)
            context.restoreGState()
        } else {
            super.draw(at: point, in: context)
        }

        // --- decorations over the text ---
        para.enumerateAttribute(.floWidget, in: NSRange(location: 0, length: para.length)) { v, range, _ in
            guard let box = v as? WidgetBox, let origin = self.charOrigin(range.location, origin: point) else { return }
            let trailingX = box.trailing ? self.charOrigin(range.location + 1, origin: point)?.x : nil
            self.drawWidget(box, at: origin, lineLeft: columnLeft, theme: theme, trailingX: trailingX)
        }
        // 折叠时始终显示展开入口。
        if let folded = toggle, lineBox?.style.kind != .frontmatter(first: true, last: false),
           let line = lineBox?.lineNumber, folded || editor.hoverLine == line,
           let box = chevronBox(origin: point, columnLeft: columnLeft, em: editor.headingFontSize(line), theme: theme) {
            let em = box.width
            let w = 0.34 * em, h = 0.52 * em
            // triangle pointing right, centred in the box; rotated 90° (down) when expanded
            let tri = NSBezierPath()
            tri.move(to: CGPoint(x: -w * 0.4, y: -h / 2))
            tri.line(to: CGPoint(x: w * 0.6, y: 0))
            tri.line(to: CGPoint(x: -w * 0.4, y: h / 2))
            tri.close()
            var t = AffineTransform(translationByX: box.midX - w * 0.1, byY: box.midY)
            if !folded { t.rotate(byDegrees: 90) }
            tri.transform(using: t)
            let color = editor.hoverChevron ? theme.foreground : theme.mutedColor.withAlphaComponent(theme.mutedColor.alphaComponent * 0.75)
            color.setFill()
            tri.fill()
        }
        para.enumerateAttribute(.floHeadingHash, in: NSRange(location: 0, length: para.length)) { v, range, _ in
            guard let visible = v as? Bool, visible, let origin = self.charOrigin(range.location, origin: point) else { return }
            let text = (para.string as NSString).substring(with: range).trimmingCharacters(in: .whitespaces)
            // hash inherits the heading's font size (font-size: inherit !important)
            let headingFont = self.headingFont(para, theme: theme)
            let opacity = (para.attribute(.floOpacity, at: range.location, effectiveRange: nil) as? Double) ?? 1
            let attrs: [NSAttributedString.Key: Any] = [
                .font: headingFont,
                .foregroundColor: theme.mutedColor.withAlphaComponent(theme.mutedColor.alphaComponent * CGFloat(opacity)),
            ]
            // The margin span holds "# " (mark + space) and ends ~0.25em before
            // the heading text (measured in WebKit: `# H` at 28.8px → # at 300.6,
            // space to 325.8, text at 333).
            let full = (para.string as NSString).substring(with: range)
            let boxW = NSAttributedString(string: full, attributes: attrs).size().width
            let s = NSAttributedString(string: text, attributes: attrs)
            s.draw(at: CGPoint(x: origin.x - 0.251 * headingFont.pointSize - boxW, y: origin.textTop(font: headingFont)))
        }
    }

    /// Left edge of a heading's revealed `#` marks (drawn hanging in the margin, ending 0.25em before
    /// the text), or nil while they're hidden.
    func headingHashLeft(origin point: CGPoint, theme: EditorTheme) -> CGFloat? {
        guard let para = paragraph, para.length > 0 else { return nil }
        var left: CGFloat? = nil
        para.enumerateAttribute(.floHeadingHash, in: NSRange(location: 0, length: para.length)) { v, range, _ in
            guard let visible = v as? Bool, visible, let o = self.charOrigin(range.location, origin: point) else { return }
            let font = self.headingFont(para, theme: theme)
            let full = (para.string as NSString).substring(with: range)
            let boxW = NSAttributedString(string: full, attributes: [.font: font]).size().width
            left = min(left ?? .greatestFiniteMagnitude, o.x - 0.251 * font.pointSize - boxW)
        }
        return left
    }

    static let propertiesWidth: CGFloat = 96

    static let propertyLabels: [String: (name: String, symbol: String)] = [
        "title": ("标题", "textformat.size"), "aliases": ("别名", "rectangle.stack"),
        "tags": ("标签", "tag"), "source": ("来源", "link"), "sources": ("来源", "link"),
        "type": ("类型", "square.grid.2x2"), "domain": ("领域", "folder"),
        "created": ("创建", "calendar"), "updated": ("更新", "clock"),
        "date": ("日期", "calendar"), "captured": ("收录", "tray.and.arrow.down"),
        "author": ("作者", "person"), "authors": ("作者", "person.2"),
        "published": ("发表", "calendar"), "publisher": ("出版方", "book"),
        "description": ("简介", "text.alignleft"), "license": ("许可", "doc.text")
    ]

    private func drawProperty(_ property: PropertyLine, left: CGFloat, y: CGFloat, theme: EditorTheme) {
        let size = min(17, max(12, theme.baseSize * 0.84))
        switch property {
        case .field(let key, let kind, let editing):
            let label = Self.propertyLabels[key]
            let symbol: String
            switch kind {
            case .checkbox: symbol = "checkmark.square"
            case .number: symbol = "number"
            case .list: symbol = label?.symbol ?? "list.bullet"
            case .text: symbol = label?.symbol ?? "text.alignleft"
            }
            drawSymbol(symbol, x: left + 20, y: y, size: size * 0.9, color: theme.accent)
            if !editing, let label {
                let name = NSAttributedString(string: label.name, attributes: [
                    .font: NSFont.systemFont(ofSize: size, weight: .medium),
                    .foregroundColor: theme.foreground.withAlphaComponent(0.72)
                ])
                name.draw(at: CGPoint(x: left + 38, y: (y - name.size().height / 2).rounded()))
            }
        case .item(let tag, _, false):
            if tag {
                drawSymbol("number", x: left + 47, y: y, size: size * 0.78, color: theme.accent)
            } else {
                theme.mutedColor.setFill()
                NSBezierPath(ovalIn: CGRect(x: left + 45, y: y - 2, width: 4, height: 4)).fill()
            }
        default: break
        }
    }

    private func propertiesBox(origin: CGPoint, columnLeft: CGFloat, folded: Bool) -> CGRect {
        let width = folded ? containerWidth - (editor?.applier.gutter ?? 0) : Self.propertiesWidth
        return CGRect(x: columnLeft, y: origin.y, width: width, height: layoutFragmentFrame.height)
    }

    private func drawProperties(in box: CGRect, folded: Bool, hover: Bool, property: PropertyLine?, theme: EditorTheme) {
        if hover {
            theme.foreground.withAlphaComponent(0.055).setFill()
            NSBezierPath(roundedRect: box.insetBy(dx: 0, dy: 1), xRadius: 8, yRadius: 8).fill()
        }
        let color = theme.foreground.withAlphaComponent(hover || !folded ? 0.95 : 0.72)
        let label = NSAttributedString(string: "笔记属性", attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: color
        ])
        label.draw(at: CGPoint(x: box.minX + 32, y: (box.midY - label.size().height / 2).rounded()))
        drawSymbol(folded ? "chevron.right" : "chevron.down", x: box.minX + 18, y: box.midY, size: 10, color: color)
        guard folded, case .header(let tags) = property else { return }
        var x = box.minX + Self.propertiesWidth
        for (i, tag) in tags.enumerated() {
            let name = NSAttributedString(string: tag.hasPrefix("#") ? tag : "#" + tag, attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: theme.accent
            ])
            let width = ceil(name.size().width) + 16
            if i == 3 || x + width + (i + 1 < tags.count ? 42 : 8) > box.maxX {
                let more = NSAttributedString(string: "+\(tags.count - i)", attributes: [
                    .font: NSFont.systemFont(ofSize: 12), .foregroundColor: theme.mutedColor
                ])
                if x + more.size().width < box.maxX {
                    more.draw(at: CGPoint(x: x, y: (box.midY - more.size().height / 2).rounded()))
                }
                break
            }
            theme.accent.withAlphaComponent(0.09).setFill()
            NSBezierPath(roundedRect: CGRect(x: x, y: box.midY - 10, width: width, height: 20), xRadius: 6, yRadius: 6).fill()
            name.draw(at: CGPoint(x: x + 8, y: (box.midY - name.size().height / 2).rounded()))
            x += width + 6
        }
    }

    private func drawSymbol(_ symbol: String, x: CGFloat, y: CGFloat, size: CGFloat, color: NSColor) {
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: .medium)
            .applying(.init(paletteColors: [color]))
        if let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config) {
            let scale = min(1, 20 / icon.size.width)
            let bounds = CGSize(width: icon.size.width * scale, height: icon.size.height * scale)
            let origin = CGPoint(x: x - bounds.width / 2, y: y - bounds.height / 2)
            icon.draw(in: CGRect(origin: origin, size: bounds),
                      from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }

    /// The heading fold chevron's box: in the gutter, and left of the revealed `#` marks (it sat on the
    /// last `#` of an `###` heading, issue #13). Shared by drawing and hit-testing (Folding.chevronRect).
    func chevronBox(origin point: CGPoint, columnLeft: CGFloat, em: CGFloat, theme: EditorTheme) -> CGRect? {
        if let para = paragraph, para.length > 0, let line = para.attribute(.floLine, at: 0, effectiveRange: nil) as? LineBox,
           case .frontmatter(true, _) = line.style.kind {
            let folded = (para.attribute(.floFoldToggle, at: 0, effectiveRange: nil) as? NSNumber)?.boolValue == true
            return propertiesBox(origin: point, columnLeft: columnLeft, folded: folded)
        }
        guard let lf = textLineFragments.first else { return nil }
        let top = point.y + lf.typographicBounds.minY
        let cy = top + lf.typographicBounds.height / 2 + 4
        var right = columnLeft - 0.55 * em
        if let hashes = headingHashLeft(origin: point, theme: theme) { right = min(right, hashes - 0.3 * em) }
        return CGRect(x: right - em, y: cy - em / 2, width: em, height: em)
    }

    private func headingFont(_ para: NSAttributedString, theme: EditorTheme) -> NSFont {
        var best: NSFont = theme.font(size: theme.baseSize, weight: 600, mono: false)
        para.enumerateAttribute(.font, in: NSRange(location: 0, length: para.length)) { v, _, _ in
            if let f = v as? NSFont, f.pointSize > best.pointSize { best = f }
        }
        return best
    }

    private func paragraphStyle(_ para: NSAttributedString) -> NSParagraphStyle? {
        para.length > 0 ? para.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle : nil
    }

    /// Top-left of the line fragment containing char `index`, and its x.
    func charOrigin(_ index: Int, origin: CGPoint) -> CharPos? {
        for lf in textLineFragments {
            let r = lf.characterRange
            // 软换行处的位置同时是上一行末和下一行首，字符本身在下一行。
            if index >= r.location && (index < NSMaxRange(r) || index == NSMaxRange(r) && lf === textLineFragments.last) {
                let p = lf.locationForCharacter(at: index)
                return CharPos(x: origin.x + lf.typographicBounds.minX + p.x,
                               lineTop: origin.y + lf.typographicBounds.minY,
                               lineHeight: lf.typographicBounds.height,
                               baseline: origin.y + lf.typographicBounds.minY + lf.glyphOrigin.y)
            }
        }
        return nil
    }

    /// Where char i's glyph really starts: TextKit reports the position after a
    /// kerned char half-way into the kern (the glyphs are drawn at the full kern).
    func glyphX(_ lf: NSTextLineFragment, _ i: Int) -> CGFloat {
        var x = lf.locationForCharacter(at: i).x
        if i > lf.characterRange.location, let p = paragraph, i - 1 < p.length,
           let k = p.attribute(.kern, at: i - 1, effectiveRange: nil) as? CGFloat, k != 0 {
            x += k / 2
        }
        return x
    }

    func rects(for range: NSRange, origin: CGPoint) -> [CGRect] {
        var out: [CGRect] = []
        for lf in textLineFragments {
            let r = lf.characterRange
            let a = max(range.location, r.location), b = min(range.location + range.length, r.location + r.length)
            guard a < b else { continue }
            let x0 = glyphX(lf, a), x1 = glyphX(lf, b)
            let top = origin.y + lf.typographicBounds.minY
            // the range's real font (hidden marks carry a tiny one)
            var font = NSFont.systemFont(ofSize: 18)
            var best: CGFloat = 0
            paragraph?.enumerateAttribute(.font, in: NSRange(location: a, length: b - a)) { v, _, _ in
                if let f = v as? NSFont, f.pointSize > best { best = f.pointSize; font = f }
            }
            // CSS inline box: content area = ascender-descender, centred in the line
            let contentH = font.ascender - font.descender
            let y = top + (lf.typographicBounds.height - contentH) / 2
            out.append(CGRect(x: origin.x + lf.typographicBounds.minX + x0, y: y, width: x1 - x0, height: contentH))
        }
        return out
    }

    private func fillRounded(_ r: CGRect, radius: CGFloat, top: Bool, bottom: Bool, color: NSColor) {
        color.setFill()
        let path = NSBezierPath()
        let tl = top ? radius : 0, bl = bottom ? radius : 0
        path.move(to: CGPoint(x: r.minX + tl, y: r.minY))
        path.line(to: CGPoint(x: r.maxX - tl, y: r.minY))
        if tl > 0 { path.appendArc(withCenter: CGPoint(x: r.maxX - tl, y: r.minY + tl), radius: tl, startAngle: 270, endAngle: 360) }
        path.line(to: CGPoint(x: r.maxX, y: r.maxY - bl))
        if bl > 0 { path.appendArc(withCenter: CGPoint(x: r.maxX - bl, y: r.maxY - bl), radius: bl, startAngle: 0, endAngle: 90) }
        path.line(to: CGPoint(x: r.minX + bl, y: r.maxY))
        if bl > 0 { path.appendArc(withCenter: CGPoint(x: r.minX + bl, y: r.maxY - bl), radius: bl, startAngle: 90, endAngle: 180) }
        path.line(to: CGPoint(x: r.minX, y: r.minY + tl))
        if tl > 0 { path.appendArc(withCenter: CGPoint(x: r.minX + tl, y: r.minY + tl), radius: tl, startAngle: 180, endAngle: 270) }
        path.close()
        path.fill()
    }

    static let bulletLift: CGFloat = 1.5

    /// A task checkbox (also drawn by the check animation's overlay).
    static func drawCheckbox(_ rect: CGRect, checked: Bool, theme: EditorTheme) {
        let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.75, dy: 0.75), xRadius: 5, yRadius: 5)
        path.lineWidth = 1.5
        if checked {
            theme.accent.setFill(); theme.accent.setStroke()
            path.fill(); path.stroke()
            let check = NSBezierPath()
            // SVG path M8 12.5L10.5 15L16 9 in a 24 box drawn at 20px centred
            let s: CGFloat = 20 / 24, ox = rect.midX - 10, oy = rect.midY - 10
            check.move(to: CGPoint(x: ox + 8 * s, y: oy + 12.5 * s))
            check.line(to: CGPoint(x: ox + 10.5 * s, y: oy + 15 * s))
            check.line(to: CGPoint(x: ox + 16 * s, y: oy + 9 * s))
            check.lineWidth = 3 * s
            check.lineCapStyle = .round; check.lineJoinStyle = .round
            theme.background.setStroke(); check.stroke()
        } else {
            theme.mutedColor.setStroke(); path.stroke()
        }
    }

    private func drawWidget(_ box: WidgetBox, at p: CharPos, lineLeft: CGFloat, theme: EditorTheme, trailingX: CGFloat? = nil) {
        let font = theme.font(size: theme.baseSize, weight: 400, mono: false)
        let unit = RenderPlanner.listUnitCh * theme.ch
        switch box.widget.kind {
        case .bullet:
            // "•" centred in a 3ch column at the marker offset, muted
            let s = NSAttributedString(string: "\u{2022}", attributes: [.font: font, .foregroundColor: theme.mutedColor])
            let w = s.size().width
            let x = lineLeft + box.width + (unit - w) / 2
            // raised 1.5pt: at the plain text position the dot sat ~1.25pt below the x-height centre
            s.draw(at: CGPoint(x: x, y: p.textTop(font: font) - Self.bulletLift))
        case .checkbox(_, let checked):
            // 18x18, 1.5px border, radius 5, left at markerOffset + (3ch - 28px)/2, v-centred
            let x = lineLeft + box.width + (unit - 28) / 2
            let rect = CGRect(x: x, y: p.lineTop + (p.lineHeight - 18) / 2, width: 18, height: 18)
            Self.drawCheckbox(rect, checked: checked, theme: theme)
            editor?.noteCheckboxDrawn(rect.offsetBy(dx: layoutFragmentFrame.minX - drawOrigin.x, dy: layoutFragmentFrame.minY - drawOrigin.y),
                                      widgetFrom: box.widget.from)
        case .emoji(let e):
            let ef = theme.emojiFont(size: font.pointSize)
            let s = NSAttributedString(string: e, attributes: [.font: ef, .foregroundColor: theme.textColor])
            s.draw(at: CGPoint(x: p.x, y: p.cssBaseline(font: font) - ef.ascender))
        case .dash(let e):
            let s = NSAttributedString(string: e, attributes: [.font: font, .foregroundColor: theme.textColor])
            s.draw(at: CGPoint(x: p.x, y: p.cssBaseline(font: font) - font.ascender))
        case .wikiLink(let display, false):
            let s = NSAttributedString(string: display, attributes: [.font: font, .foregroundColor: theme.accent])
            s.draw(at: CGPoint(x: p.x, y: p.textTop(font: font)))
        case .image, .wikiLink(_, true):
            if let text = box.placeholder {
                let s = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: theme.mutedColor])
                s.draw(at: CGPoint(x: p.x, y: p.textTop(font: font)))
                return
            }
            guard let img = box.image?.image else { return }
            var x = p.x
            var y = p.lineTop
            if box.belowText, let last = textLineFragments.last {
                x = lineLeft
                y = drawOrigin.y + last.typographicBounds.maxY
            } else if box.widget.block { x = lineLeft + 6 }
            else if box.trailing, let after = trailingX { x = after - box.width }
            let rect = CGRect(x: x, y: y + box.yOffset, width: box.size.width, height: box.size.height)
            if box.image?.isPDF == true {
                PDFCard.draw(img, in: rect, theme: theme)
            } else {
                img.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                         hints: [.interpolation: NSImageInterpolation.high.rawValue])
            }
            if let caption = box.caption, box.widget.block || box.belowText {
                caption.text.draw(with: CGRect(x: rect.minX, y: rect.maxY + 6, width: rect.width, height: caption.height),
                                  options: [.usesLineFragmentOrigin, .usesFontLeading])
            }
            editor?.noteImageDrawn(rect.offsetBy(dx: layoutFragmentFrame.minX - drawOrigin.x, dy: layoutFragmentFrame.minY - drawOrigin.y),
                                   widget: box.widget, url: box.image?.url)
        case .math(_, let display):
            guard let m = box.math else { return }
            if display {
                // 正文列去掉引用、列表和 callout 的缩进；tailIndent 里另含一个空格宽度，公式不需要。
                guard let style = paragraph.flatMap(paragraphStyle) else { return }
                let containerLeft = lineLeft - editorGutter
                m.drawDisplay(from: containerLeft + style.headIndent, to: containerLeft + containerWidth + style.tailIndent + theme.spaceWidth,
                              top: p.lineTop)
                return
            }
            let rect = CGRect(x: p.x - m.pad, y: p.lineTop + box.yOffset - m.pad, width: m.width + 2 * m.pad, height: m.lineHeight + 2 * m.pad)
            m.image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                         hints: [.interpolation: NSImageInterpolation.high.rawValue])
        case .htmlBlock:
            guard let r = box.html, let img = r.image else { return }
            img.draw(in: CGRect(x: lineLeft, y: p.lineTop, width: box.width, height: r.height), from: .zero, operation: .sourceOver,
                     fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
        case .mermaid:
            editor.map { e in MainActor.assumeIsolated { e.mermaidOverlay?.scheduleSync() } }
            let rect = CGRect(x: lineLeft, y: p.lineTop + MermaidRenderer.widgetPadding, width: box.width, height: MermaidRenderer.canvasHeight)
            if let img = box.mermaid {
                img.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                         hints: [.interpolation: NSImageInterpolation.high.rawValue])
            } else {
                theme.foreground.withAlphaComponent(theme.contrast * 0.24).setStroke()
                let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 7.5, yRadius: 7.5)
                path.lineWidth = 1; path.stroke()
            }
        case .table:
            guard let t = box.table, !t.needsHorizontalScroll, let ctx = NSGraphicsContext.current?.cgContext else { return }
            // the cell being edited: asked of the overlay (a resize re-lays the table out as a new object)
            let hidden = editor.flatMap { e in MainActor.assumeIsolated { e.tableOverlay?.editingCell(tableAt: box.widget.from) } }
            t.draw(at: CGPoint(x: lineLeft, y: p.lineTop + t.tableTop), theme: theme, in: ctx, hidden: hidden)
        case .horizontalRule:
            let y = p.lineTop + p.lineHeight / 2
            theme.foreground.withAlphaComponent(0.2).setFill()
            NSBezierPath(rect: CGRect(x: lineLeft + 6, y: y, width: containerWidth - editorGutter - 8, height: 1)).fill()
        default:
            break
        }
    }

    private var editorGutter: CGFloat { editor?.applier.gutter ?? 0 }
    private var containerWidth: CGFloat { textLayoutManager?.textContainer?.size.width ?? layoutFragmentFrame.maxX }
}

struct CharPos {
    var x: CGFloat
    var lineTop: CGFloat
    var lineHeight: CGFloat
    var baseline: CGFloat
    /// The line's text baseline as Chrome places it: floored half-leading
    /// around round(ascent) + round(descent).
    func cssBaseline(font: NSFont) -> CGFloat {
        let a = font.ascender.rounded(), d = (-font.descender).rounded()
        return lineTop + ((lineHeight - (a + d)) / 2).rounded(.down) + a
    }
    /// y at which to draw a string in `font` so its box is centred in the line (CSS).
    func textTop(font: NSFont) -> CGFloat {
        let contentH = font.ascender - font.descender
        return lineTop + (lineHeight - contentH) / 2
    }
}

extension CGFloat {
    func baselineTop(font: NSFont, lineOrigin: CharPos) -> CGFloat { lineOrigin.textTop(font: font) }
}
