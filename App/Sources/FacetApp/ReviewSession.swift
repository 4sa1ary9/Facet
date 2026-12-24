import FacetCore
import FloKit
import SwiftUI

struct ReviewSession {
    struct Score {
        let position: Int
        let at: Date
        let grade: Learning.Grade
        let due: String
    }

    let day: String
    let queue: [StudyPoint]
    let marks: [Highlight]
    let addedAt: Date?
    let daily: Bool
    private var pause: (position: Int, at: Date)?
    private(set) var position = 0
    private(set) var answer: StudyAnswer.Excerpt?
    private(set) var scores = [Score]()
    var count: Int { queue.count + marks.count }
    var mark: Highlight? { marks.indices.contains(position) ? marks[position] : nil }
    var current: StudyPoint? { position < queue.count ? queue[position] : nil }

    init(day: String, queue: [StudyPoint], addedAt: Date?) {
        self.day = day
        self.queue = queue
        self.addedAt = addedAt
        marks = []
        daily = false
    }

    init(day: String, marks: [Highlight], daily: Bool) {
        self.day = day
        self.marks = marks
        self.daily = daily
        queue = []
        addedAt = nil
    }

    mutating func reveal(_ answer: StudyAnswer.Excerpt) {
        self.answer = answer
    }

    mutating func score(_ grade: Learning.Grade, at: Date, due: String) {
        scores.append(.init(position: position, at: at, grade: grade, due: due))
        advance()
    }

    mutating func pause(at: Date) {
        pause = (position, at)
        advance()
    }

    mutating func advance() {
        answer = nil
        position += 1
    }

    mutating func skipInvalid(in learning: Learning) -> Bool {
        let start = position
        while let current, !learning.containsReview(current) { advance() }
        if daily && learning.remainingHighlights == 0 {
            position = count
            return false
        }
        while let mark, !learning.containsReview(mark) { advance() }
        return position != start
    }

    // 撤销的操作不在本次会话中时返回 nil。撤销加入待办会让会话一起结束，session 为空。
    func restored(afterUndo at: Date) -> (session: Self?, reveal: Bool)? {
        var session = self
        if let score = scores.last, score.at == at {
            session.scores.removeLast()
            session.position = score.position
            session.answer = nil
            return (session, true)
        }
        if let pause, pause.at == at {
            session.position = pause.position
            session.pause = nil
            return (session, false)
        }
        if addedAt == at { return (nil, false) }
        return nil
    }
}

extension TodayModel {
    var canStartReview: Bool {
        review != nil || learning.map { !$0.reviews.isEmpty || !$0.recommendedReviews.isEmpty || $0.dailyHighlightCount > 0 } == true
    }

    private func pendingReviews(in study: Learning) -> [StudyPoint] {
        guard let review else { return study.reviews }
        // 文件已失效但索引尚未刷新时，下一批不能再次排入刚跳过的同一项。
        return study.reviews.filter { point in
            !review.queue.contains { StudyTask(point: $0).matchesAssignment(StudyTask(point: point)) }
        }
    }

    var canContinueReview: Bool {
        guard let review, review.marks.isEmpty, review.current == nil, let learning, learning.remainingMinutes > 0 else { return false }
        return !learning.recommendedReviews.isEmpty || !pendingReviews(in: learning).isEmpty
    }

    var canContinueHighlights: Bool {
        guard let review, review.marks.isEmpty, review.current == nil, let learning else { return false }
        return learning.dailyHighlightCount > 0
    }

    private func showReview(_ browser: BrowserModel) {
        browser.showDashboard(browser.library)
        if browser.rightPanel == .dashboard { browser.rightPanel = nil }
        NSApp?.keyWindow?.makeFirstResponder(nil)
    }

    func startHighlights(_ browser: BrowserModel, selection: [Highlight]? = nil) {
        showReview(browser)
        refreshStudy(browser)
        guard let learning else { return }
        let marks = learning.highlightQueue(selection?.compactMap { learning.marks[$0.id] })
        guard !marks.isEmpty else { browser.message = "当前没有可复习的划线。"; return }
        review = ReviewSession(day: learning.day, marks: marks, daily: selection == nil)
    }

    func startReview(_ browser: BrowserModel, continuing: Bool = false) {
        guard canStartReview else { return }
        if review == nil, let learning, learning.reviews.isEmpty, learning.recommendedReviews.isEmpty {
            startHighlights(browser)
            return
        }
        showReview(browser)
        if review != nil && !continuing { checkReview(browser); return }
        let previous = lastStudy?.at
        if let learning, pendingReviews(in: learning).isEmpty {
            guard updateStudy(browser, "将推荐复习加入今日待办", { current in
                if pendingReviews(in: current).isEmpty {
                    try current.addRecommendedReviews()
                }
            }) == nil else { return }
        } else {
            refreshStudy(browser)
        }
        guard let learning, !pendingReviews(in: learning).isEmpty else {
            browser.message = studyError ?? "当前没有可复习的知识点。"
            return
        }
        let addedAt = lastStudy?.at == previous ? nil : lastStudy?.at
        review = ReviewSession(day: learning.day, queue: pendingReviews(in: learning), addedAt: addedAt)
    }

    func checkReview(_ browser: BrowserModel, now: Date = .now) {
        guard let session = review else { return }
        guard session.day == localDay(now) else {
            review = nil
            browser.message = "日期已更新，本次复习已结束。"
            return
        }
        guard let learning else {
            review = nil
            browser.message = studyError ?? "学习记录暂不可用，本次复习已结束。"
            return
        }
        if review?.skipInvalid(in: learning) == true {
            browser.message = session.marks.isEmpty ? "复习任务已变化，已跳过失效的知识点。" : "复习任务已变化，已跳过失效的划线。"
        }
    }

    func revealReview(_ browser: BrowserModel) {
        guard let point = review?.current, review?.answer == nil, let index = browser.index else { return }
        checkReview(browser)
        guard review?.current?.id == point.id else { return }
        do {
            try index.checkReviewSource(point)
            try review?.reveal(index.excerpt(StudyTask(point: point), readingLine: nil))
        } catch { skipReview(point, error: error, browser: browser) }
    }

    private func skipReview(_ point: StudyPoint, error: Error, browser: BrowserModel) {
        review?.advance()
        checkReview(browser)
        browser.message = "已跳过“\(point.title)”。\(error.localizedDescription)"
    }

    func gradeReview(_ grade: Learning.Grade, browser: BrowserModel) {
        if review?.mark != nil { return reviewHighlight(grade, browser: browser) }
        guard let session = review, let point = session.current, session.answer != nil else { return }
        checkReview(browser)
        guard review?.current?.id == point.id, let index = browser.index else { return }
        do { try index.checkReviewSource(point) }
        catch { return skipReview(point, error: error, browser: browser) }
        complete(StudyTask(point: point), browser: browser, grade: grade)
        checkReview(browser)
    }

    func reviewHighlight(_ grade: Learning.Grade?, browser: BrowserModel) {
        guard let session = review, let mark = session.mark else { return }
        checkReview(browser)
        guard review?.mark?.id == mark.id else { return }
        let error = updateStudy(browser, grade == nil ? "暂停复习" : "为划线评分") { study in
            guard study.day == session.day, study.containsReview(mark),
                  !session.daily || study.remainingHighlights > 0 else { throw FacetError("划线复习任务已变化。") }
            if let grade { try study.rate(mark, grade: grade) }
            else { try study.editHighlight(mark.id, paused: true) }
        }
        if error == nil, let at = lastStudy?.at, let next = learning?.marks[mark.id] {
            if let grade { review?.score(grade, at: at, due: next.due) }
            else { review?.pause(at: at) }
        }
        checkReview(browser)
    }

    func restoreReview(afterUndo at: Date, browser: BrowserModel) {
        guard let restored = review?.restored(afterUndo: at) else { return }
        review = restored.session
        checkReview(browser)
        if restored.reveal { revealReview(browser) }
    }

    func openReviewPoint(_ point: StudyPoint, browser: BrowserModel) {
        guard let index = browser.index else { return }
        do {
            let source = try index.excerpt(point)
            browser.resume(source.path, line: source.line, taskID: point.id)
        } catch { browser.message = error.localizedDescription }
    }

    func handleReviewKey(_ event: NSEvent, flags: NSEvent.ModifierFlags, browser: BrowserModel) -> Bool {
        let key = event.charactersIgnoringModifiers?.lowercased()
        if flags == .command || flags == [.option, .command], key == "z" {
            if !event.isARepeat, let at = lastStudy?.at, review?.restored(afterUndo: at) != nil {
                undoStudy(browser)
            }
            return true
        }
        guard flags.isEmpty else { return false }
        if event.keyCode == 53 { review = nil }
        else if event.keyCode == 49 {
            if !event.isARepeat { revealReview(browser) }
        } else if event.keyCode == 36, canContinueReview {
            if !event.isARepeat { startReview(browser, continuing: true) }
        } else if event.keyCode == 36, canContinueHighlights {
            if !event.isARepeat { startHighlights(browser) }
        } else if key == "o", let mark = review?.mark {
            browser.openHighlight(mark)
        } else if key == "o", let point = review?.current {
            openReviewPoint(point, browser: browser)
        } else if let key, let number = Int(key), let grade = Learning.Grade(rawValue: number) {
            if !event.isARepeat { gradeReview(grade, browser: browser) }
        } else { return false }
        return true
    }
}

private struct MarkedText: TextAttribute {}

private struct MarkedTextRenderer: TextRenderer {
    let fill, border: Color
    var displayPadding: EdgeInsets { .init(top: 4, leading: 5, bottom: 4, trailing: 5) }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout {
            let marked = line.filter { $0[MarkedText.self] != nil }.map(\.typographicBounds.rect)
            if let first = marked.first {
                let box = marked.dropFirst().reduce(first) { $0.union($1) }
                if box.width > 1 {
                    let path = Path(roundedRect: box.insetBy(dx: -2, dy: -2), cornerRadius: 5)
                    context.fill(path, with: .color(fill))
                    context.stroke(path, with: .color(border), lineWidth: 1.5)
                }
            }
            context.draw(line)
        }
    }
}

struct ReviewSessionView: View {
    let session: ReviewSession
    let model: TodayModel
    let browser: BrowserModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            let number = min(session.position + 1, session.count)
            HStack(spacing: 12) {
                Text("\(number) / \(session.count)").monospacedDigit()
                ProgressView(value: Double(number), total: Double(session.count))
                    .progressViewStyle(.linear).accessibilityLabel("复习进度")
                if let point = session.current {
                    Button("打开笔记  O") { model.openReviewPoint(point, browser: browser) }
                } else if let mark = session.mark {
                    Button("打开原文  O") { browser.openHighlight(mark) }.disabled(mark.path == nil)
                    Button("暂停复习") { model.reviewHighlight(nil, browser: browser) }
                }
                Button("退出  Esc") { model.review = nil }
            }
            .buttonStyle(.borderless).frame(maxWidth: 760).padding(.horizontal, 16).workspaceHeader()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let point = session.current { card(point) }
                    else if let mark = session.mark, let study = model.learning {
                        highlightCard(study.marks[mark.id] ?? mark, study: study)
                    }
                    else { summary }
                }
                .dashboardCard()
                .frame(maxWidth: 760).padding(16).padding(.bottom, 56)
                .frame(maxWidth: .infinity)
            }
            .id(session.position)
            .background(.primary.opacity(0.035))
        }
    }

    @ViewBuilder private func card(_ point: StudyPoint) -> some View {
        Text(point.title).interfaceFont(.title2).fontWeight(.semibold).accessibilityAddTraits(.isHeader)
        Text(point.topic).interfaceFont(.callout).foregroundStyle(.secondary)
        if let question = point.advice?.question { Text(question) }
        if let answer = session.answer, let study = model.learning {
            Divider()
            StudyAnswer(answer: answer, advice: point.advice, browser: browser, taskID: point.id)
            grades { study.nextReview(point.id, grade: $0, at: .now).days }
        } else {
            Button("显示学习重点  空格") { model.revealReview(browser) }
                .buttonStyle(.borderedProminent).controlSize(.large)
        }
    }

    @ViewBuilder private func highlightCard(_ mark: Highlight, study: Learning) -> some View {
        let path = study.highlightGroup(mark)
        let title = browser.papers.first { $0.path == path }?.title ?? browser.notes[path]?.title ?? (path as NSString).lastPathComponent
        let before = mark.context(before: true)
        let after = mark.context(before: false)
        let math = mark.page == nil && (before + mark.anchor.text + after).contains("$")
        Text(verbatim: title).interfaceFont(.title2).fontWeight(.semibold).accessibilityAddTraits(.isHeader)
        HStack {
            StudyTag(path: mark.tag ?? mark.path ?? mark.file, study: study, browser: browser)
            Text(mark.page.map { "PDF · 第 \($0) 页" } ?? mark.anchor.heading.last ?? "正文")
                .interfaceFont(.callout).foregroundStyle(.secondary)
        }
        Divider()
        let fill = Color(nsColor: mark.color.ink(dark: scheme == .dark, line: false))
        let border = Color(nsColor: mark.color.ink(dark: scheme == .dark, line: true))
        let head = before.isEmpty ? "" : mark.gap(before: true), tail = after.isEmpty ? "" : mark.gap(before: false)
        if !math, !before.isEmpty && !head.contains("\n") || !after.isEmpty && !tail.contains("\n") {
            // 划线在句中时随正文排列，逐行加框，读起来不断开。
            prose(Text(verbatim: before + head) + Text(verbatim: mark.anchor.text).customAttribute(MarkedText())
                + Text(verbatim: tail + after))
                .textRenderer(MarkedTextRenderer(fill: fill, border: border))
        } else {
            if !before.isEmpty { excerpt(before, math: math) }
            excerpt(mark.anchor.text, math: math)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
                .background {
                    RoundedRectangle(cornerRadius: 8).fill(fill).strokeBorder(border, lineWidth: 1.5).padding(.horizontal, -10)
                }
            if !after.isEmpty { excerpt(after, math: math) }
        }
        grades { study.nextReview(mark, grade: $0, at: .now).days }
    }

    // 含公式的卡片整张使用正文排版，其余用同一字体和字号的纯文本。
    @ViewBuilder private func excerpt(_ text: String, math: Bool) -> some View {
        if math {
            // 抵消摘录编辑器的左右留白，与标题对齐。
            StudyPreview(text: text, path: nil, browser: browser).id(text)
                .fixedSize(horizontal: false, vertical: true).padding(.horizontal, -12)
        } else {
            prose(Text(verbatim: text))
        }
    }

    private func prose(_ text: Text) -> some View {
        let style = browser.reading
        let font = EditorTheme.cssFont(families: [style.family], size: CGFloat(style.size))
        return text.font(Font(font))
            .lineSpacing(max(0, CGFloat(style.size) * style.lineHeight - (font.ascender - font.descender + font.leading)))
            .fixedSize(horizontal: false, vertical: true)
    }

    private func grades(_ interval: @escaping (Learning.Grade) -> Int) -> some View {
        HStack(spacing: 8) {
            ForEach(Learning.Grade.allCases, id: \.self) { grade in
                Button { model.gradeReview(grade, browser: browser) } label: {
                    VStack(spacing: 4) {
                        Text("\(grade.rawValue)  \(grade.label)").fontWeight(.medium)
                        Text(Self.interval(interval(grade))).interfaceFont(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity).padding(.vertical, 4)
                }
            }
        }.buttonStyle(.bordered)
    }

    static func interval(_ days: Int) -> String {
        if days <= 1 { return "明天" }
        return days < 30 ? "\(days) 天" : "\(days / 30) 个月"
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 12) {
            let forgotten = session.scores.count { $0.grade == .again }
            Text("完成 \(session.scores.count) 项 · 忘了 \(forgotten) 项").interfaceFont(.title2).fontWeight(.semibold)
            ForEach(session.scores, id: \.position) { score in
                HStack {
                    if session.marks.isEmpty {
                        let point = session.queue[score.position]
                        Button { model.openReviewPoint(point, browser: browser) } label: {
                            Text(point.title).multilineTextAlignment(.leading)
                        }.buttonStyle(.borderless)
                    } else {
                        let mark = session.marks[score.position]
                        Button { browser.openHighlight(mark) } label: {
                            Text(verbatim: mark.anchor.text).lineLimit(2).multilineTextAlignment(.leading)
                        }.buttonStyle(.borderless)
                    }
                    Spacer()
                    if score.grade == .again { Text("忘了") }
                    Text("下次 \(score.due)").foregroundStyle(.secondary)
                }
            }
            HStack {
                Button("结束复习") { model.review = nil }
                if model.canContinueReview {
                    Button("继续下一批  ↩") { model.startReview(browser, continuing: true) }.buttonStyle(.borderedProminent)
                } else if session.marks.isEmpty && model.learning?.remainingMinutes == 0 {
                    Text("今日预算已排满").interfaceFont(.callout).foregroundStyle(.secondary)
                }
                if model.canContinueHighlights {
                    Button("继续复习划线") { model.startHighlights(browser) }
                }
            }
        }
    }
}
