import FacetCore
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
    let addedAt: Date?
    var position = 0
    var answer: StudyAnswer.Excerpt?
    var scores = [Score]()
    var current: StudyPoint? { position < queue.count ? queue[position] : nil }

    mutating func advance() {
        answer = nil
        position += 1
    }
}

extension TodayModel {
    var canStartReview: Bool {
        review != nil || learning.map { !$0.reviews.isEmpty || !$0.recommendedReviews.isEmpty } == true
    }

    private func pendingReviews(in study: Learning) -> [StudyPoint] {
        guard let review else { return study.reviews }
        // 文件已失效但索引尚未刷新时，下一批不能再次排入刚跳过的同一项。
        return study.reviews.filter { point in
            !review.queue.contains { StudyTask(point: $0).matchesAssignment(StudyTask(point: point)) }
        }
    }

    var canContinueReview: Bool {
        guard let review, review.current == nil, let learning, learning.remainingMinutes > 0 else { return false }
        return !learning.recommendedReviews.isEmpty || !pendingReviews(in: learning).isEmpty
    }

    func startReview(_ browser: BrowserModel, continuing: Bool = false) {
        guard canStartReview else { return }
        browser.showDashboard(browser.library)
        if browser.rightPanel == .dashboard { browser.rightPanel = nil }
        if review != nil && !continuing { checkReview(browser); return }
        let previous = lastStudy?.at
        if let learning, pendingReviews(in: learning).isEmpty {
            guard updateStudy(browser, "将推荐复习加入今日待办", { current in
                if pendingReviews(in: current).isEmpty {
                    try current.generate(Set(current.recommendedReviews.map(\.id)))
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
        while let point = review?.current, !learning.containsReview(point) { review?.advance() }
        if review?.position != session.position {
            browser.message = "复习任务已变化，已跳过失效的知识点。"
        }
    }

    func revealReview(_ browser: BrowserModel) {
        guard let point = review?.current, review?.answer == nil, let index = browser.index else { return }
        checkReview(browser)
        guard review?.current?.id == point.id else { return }
        do {
            try index.checkReviewSource(point)
            review?.answer = try index.excerpt(StudyTask(point: point), readingLine: nil)
        } catch { skipReview(point, error: error, browser: browser) }
    }

    private func skipReview(_ point: StudyPoint, error: Error, browser: BrowserModel) {
        review?.advance()
        checkReview(browser)
        browser.message = "已跳过“\(point.title)”。\(error.localizedDescription)"
    }

    func gradeReview(_ grade: Learning.Grade, browser: BrowserModel) {
        guard let session = review, let point = session.current, session.answer != nil else { return }
        checkReview(browser)
        guard review?.current?.id == point.id, let index = browser.index else { return }
        do { try index.checkReviewSource(point) }
        catch { return skipReview(point, error: error, browser: browser) }
        let error = updateStudy(browser, "为 \(point.title) 评分") { current in
            guard current.day == session.day, current.containsReview(point) else {
                throw FacetError("复习任务已变化。")
            }
            try current.rate(point.id, grade: grade)
        }
        if error == nil, let at = lastStudy?.at, let due = learning?.points[point.id]?.due {
            review?.scores.append(.init(position: session.position, at: at, grade: grade, due: due))
            review?.advance()
        }
        checkReview(browser)
    }

    func restoreReview(afterUndo at: Date, browser: BrowserModel) {
        if let score = review?.scores.last, score.at == at {
            review?.scores.removeLast()
            review?.position = score.position
            review?.answer = nil
            revealReview(browser)
        } else if review?.addedAt == at {
            review = nil
        }
    }

    func openReviewPoint(_ point: StudyPoint, browser: BrowserModel) {
        guard let index = browser.index else { return }
        do {
            let source = try index.excerpt(point)
            browser.open(source.path, line: source.line)
        } catch { browser.message = error.localizedDescription }
    }

    func handleReviewKey(_ event: NSEvent, flags: NSEvent.ModifierFlags, browser: BrowserModel) -> Bool {
        let key = event.charactersIgnoringModifiers?.lowercased()
        if flags == .command || flags == [.option, .command], key == "z" {
            if !event.isARepeat, let at = lastStudy?.at, at == review?.scores.last?.at || at == review?.addedAt {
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
        } else if key == "o", let point = review?.current {
            openReviewPoint(point, browser: browser)
        } else if let key, let number = Int(key), let grade = Learning.Grade(rawValue: number) {
            if !event.isARepeat { gradeReview(grade, browser: browser) }
        } else { return false }
        return true
    }
}

struct ReviewSessionView: View {
    let session: ReviewSession
    let model: TodayModel
    let browser: BrowserModel

    var body: some View {
        VStack(spacing: 0) {
            let number = min(session.position + 1, session.queue.count)
            HStack(spacing: 12) {
                Text("\(number) / \(session.queue.count)").monospacedDigit()
                ProgressView(value: Double(number), total: Double(session.queue.count))
                    .progressViewStyle(.linear).accessibilityLabel("复习进度")
                if let point = session.current {
                    Button("打开笔记  O") { model.openReviewPoint(point, browser: browser) }
                }
                Button("退出  Esc") { model.review = nil }
            }
            .buttonStyle(.borderless).frame(maxWidth: 760).padding(.horizontal, 16).workspaceHeader()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let point = session.current { card(point) }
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
            StudyAnswer(answer: answer, advice: point.advice, browser: browser)
            HStack(spacing: 8) {
                ForEach(Learning.Grade.allCases, id: \.self) { grade in
                    let days = study.nextReview(point.id, grade: grade, at: .now).days
                    Button { model.gradeReview(grade, browser: browser) } label: {
                        VStack(spacing: 4) {
                            Text("\(grade.rawValue)  \(grade.label)").fontWeight(.medium)
                            Text(Self.interval(days)).interfaceFont(.caption).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity).padding(.vertical, 4)
                    }
                }
            }.buttonStyle(.bordered)
        } else {
            Button("显示学习重点  空格") { model.revealReview(browser) }
                .buttonStyle(.borderedProminent).controlSize(.large)
        }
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
                let point = session.queue[score.position]
                HStack {
                    Button { model.openReviewPoint(point, browser: browser) } label: {
                        Text(point.title).multilineTextAlignment(.leading)
                    }.buttonStyle(.borderless)
                    Spacer()
                    if score.grade == .again { Text("忘了") }
                    Text("下次 \(score.due)").foregroundStyle(.secondary)
                }
            }
            HStack {
                Button("结束复习") { model.review = nil }
                if model.canContinueReview {
                    Button("继续下一批  ↩") { model.startReview(browser, continuing: true) }.buttonStyle(.borderedProminent)
                } else if model.learning?.remainingMinutes == 0 {
                    Text("今日预算已排满").interfaceFont(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }
}
