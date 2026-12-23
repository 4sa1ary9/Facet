import AppKit
import FloCore

/// Heading-section folding (heading-fold.ts): a section runs from the end of a
/// heading line to the end of the last line before the next heading of the
/// same or shallower depth (or the document end). Folded sections are hidden
/// and atomic for the caret.
public struct Fold: Equatable {
    public var from: Int
    public var to: Int
}

enum HeadingSections {
    /// `/^(#{1,6})\s/` on the raw line text (like the web, even inside code).
    static func depth(_ units: [UInt16], _ from: Int, _ to: Int) -> Int {
        var n = 0
        var i = from
        while i < to, units[i] == 35, n < 7 { n += 1; i += 1 }
        guard n >= 1, n <= 6, i < to else { return 0 }
        let c = units[i]
        return (c == 32 || c == 9 || c == 13 || c == 12 || c == 11 || c == 0xA0 || c == 0x2028 || c == 0x2029 || c == 0xFEFF) ? n : 0
    }

    static func properties(_ doc: Text) -> Fold? {
        guard doc.lines > 2, doc.line(1).text == "---",
              let end = (2..<doc.lines).first(where: { doc.line($0).text == "---" }) else { return nil }
        return Fold(from: doc.line(1).to, to: doc.line(end).to)
    }

    /// Foldable sections keyed by heading line number (1-based).
    static func all(_ doc: Text) -> [Int: Fold] {
        let u = doc.units
        var depths = [Int](repeating: 0, count: doc.lines + 1)
        for n in 1...doc.lines {
            let l = doc.lineStarts[n - 1]
            let e = n < doc.lines ? doc.lineStarts[n] - 1 : u.count
            depths[n] = depth(u, l, e)
        }
        var out: [Int: Fold] = [:]
        out[1] = properties(doc)
        // stack of open headings (line, depth)
        var stack: [(Int, Int)] = []
        func close(_ line: Int, endLine: Int) {
            if endLine > line {
                out[line] = Fold(from: lineEnd(doc, line), to: lineEnd(doc, endLine))
            }
        }
        for n in 1...doc.lines where depths[n] > 0 {
            while let top = stack.last, top.1 >= depths[n] {
                stack.removeLast()
                close(top.0, endLine: n - 1)
            }
            stack.append((n, depths[n]))
        }
        for (line, _) in stack { close(line, endLine: doc.lines) }
        return out
    }

    static func lineEnd(_ doc: Text, _ n: Int) -> Int {
        n < doc.lines ? doc.lineStarts[n] - 1 : doc.length
    }
}

extension EditorController {
    private func foldAnchor(heading: Int? = nil) -> (offset: Int, dy: CGFloat) {
        let clip = scrollView.contentView.bounds
        let origin = textView.textContainerOrigin.y
        if let heading, let tlm = textView.textLayoutManager, let tcm = tlm.textContentManager {
            let pos = state.doc.line(heading).from
            if let loc = tcm.location(tcm.documentRange.location, offsetBy: pos),
               let fragment = tlm.textLayoutFragment(for: loc), fragment.state == .layoutAvailable {
                let rect = fragment.layoutFragmentFrame.offsetBy(dx: 0, dy: origin)
                if rect.intersects(clip) { return (pos, rect.minY - clip.minY) }
            }
        }
        return scrollAnchor() ?? (0, origin - clip.minY)
    }

    /// Toggle the section under the heading on `lineNumber` (1-based).
    @discardableResult
    public func toggleFold(line lineNumber: Int) -> Bool {
        guard let s = foldSections[lineNumber] else { return false }
        var next = folds
        if let i = next.firstIndex(where: { $0.from == s.from }) { next.remove(at: i) }
        else { next.append(s) }
        setFolds(next, preserving: foldAnchor(heading: lineNumber))
        return true
    }

    /// Collapse every section of depth ≥ 2 (the `#` title is left alone).
    @discardableResult
    public func collapseAllHeadings() -> Bool {
        let doc = state.doc
        var add: [Fold] = []
        for (line, s) in foldSections {
            let l = doc.line(line)
            if HeadingSections.depth(doc.units, l.from, l.to) >= 2, !folds.contains(where: { $0.from == s.from && $0.to == s.to }) {
                add.append(s)
            }
        }
        if add.isEmpty && folds.isEmpty { return false }
        setFolds(folds + add, preserving: foldAnchor())
        return true
    }

    @discardableResult
    public func expandAllHeadings() -> Bool {
        guard !folds.isEmpty else { return false }
        setFolds([], preserving: foldAnchor())
        return true
    }

    /// Fold / unfold the section containing the caret (Cmd-Alt-[ / ]).
    public func foldAtCaret(_ fold: Bool) -> Bool {
        let head = state.selection.main.head
        let line = state.doc.lineAt(head).number
        // innermost section whose heading is at or above the caret
        let candidates = foldSections.filter { $0.key == line || ($0.value.from < head && head <= $0.value.to) }
        guard let best = candidates.max(by: { $0.key < $1.key }) else { return false }
        guard fold != folds.contains(where: { $0.from == best.value.from }) else { return false }
        return toggleFold(line: best.key)
    }

    /// The chevron's 1em box in text-view coordinates for a heading line:
    /// `right: 100%; margin-right: 0.55em`, centred at pad-top + 0.5lh + 4px.
    func chevronRect(line: Int) -> CGRect? {
        guard let tlm = textView.textLayoutManager, let tcm = tlm.textContentManager, line <= state.doc.lines else { return nil }
        let pos = state.doc.line(line).from
        guard let loc = tcm.location(tcm.documentRange.location, offsetBy: pos), let f = tlm.textLayoutFragment(for: loc),
              let lf = f.textLineFragments.first else { return nil }
        let em = headingFontSize(line)
        let o = textView.textContainerOrigin
        let left = o.x + applier.gutter
        // same box the fragment draws (left of revealed # marks)
        if let ff = f as? FloLayoutFragment {
            let origin = CGPoint(x: o.x + f.layoutFragmentFrame.minX, y: o.y + f.layoutFragmentFrame.minY)
            return ff.chevronBox(origin: origin, columnLeft: left, em: em, theme: theme)
        }
        let top = o.y + f.layoutFragmentFrame.minY + lf.typographicBounds.minY
        let cy = top + lf.typographicBounds.height / 2 + 4
        return CGRect(x: left - 0.55 * em - em, y: cy - em / 2, width: em, height: em)
    }

    func headingFontSize(_ line: Int) -> CGFloat {
        guard let plan = currentPlan else { return theme.baseSize }
        let l = state.doc.line(line)
        var size = theme.baseSize
        var p = l.from
        while p < l.to {
            let st = plan.style(at: p)
            if st.hidden == nil { size = max(size, theme.baseSize * CGFloat(st.sizeEm)) }
            p += 1
            if p - l.from > 40 { break }
        }
        return size
    }

    /// Move carets out of folded ranges (they're atomic, like CM fold widgets).
    @discardableResult
    func clampSelectionOutOfFolds(forward: Bool, scroll: Bool = true) -> Bool {
        guard !folds.isEmpty else { return false }
        var changed = false
        let ranges = state.selection.ranges.map { r -> SelectionRange in
            var r = r
            // 收起属性时，插入点不能留在隐藏的分隔符或字段中。
            if propertiesFolded, let header = folds.first, r.to <= header.to {
                changed = true
                return .cursor(header.to + 1)
            }
            for f in folds where r.head > f.from && r.head < f.to {
                r = r.empty ? .cursor(forward ? f.to : f.from) : SelectionRange.range(r.anchor, forward ? f.to : f.from)
                changed = true
            }
            return r
        }
        guard changed else { return false }
        let before = state
        session.dispatch(TransactionSpec(selection: EditorSelection(ranges: ranges, mainIndex: state.selection.mainIndex),
                                         userEvent: "select", addToHistory: false))
        sync(from: before, scroll: scroll)
        return true
    }
}
