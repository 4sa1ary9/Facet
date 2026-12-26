import Foundation
import Testing
@testable import FacetCore

struct ReadingPlanTests {
    let model = "llm/wiki/模型 A.md"
    let frequency = "computer-vision/wiki/frequency/频域.md"
    let start = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 12))!

    @Test func documentCompletionFollowsTodaysTasksWithoutLearningUnselectedPoints() throws {
        try withWorkspace { root, db in
            let page = "llm/wiki/第 2 课.md", sibling = "llm/wiki/第 10 课.md"
            let point = "llm:wiki/模型 A.md", article = "llm/notes/资料.md"
            try Data("# 第二课\n问题 ^q-two".utf8).write(to: root.appendingPathComponent(page))
            try Data("# 第十课".utf8).write(to: root.appendingPathComponent(sibling))
            let index = try Index(workspace: root, databaseURL: db)
            func study(_ offset: TimeInterval) throws -> Learning { try Learning(index, at: start + offset, preview: false) }
            try study(0).addToToday("llm:wiki/第 2 课.md#^q-two", at: start)
            try study(1).addToToday(point, at: start + 1)
            var plan = try study(2).plan
            try plan.offer(article, at: start + 2)
            try study(3).generate([StudyTask.readingID(article)], at: start + 3)
            let ready = try study(4)
            #expect(throws: FacetError.self) { try ready.offerReading(model, next: true, at: start + 4) }
            #expect(throws: FacetError.self) { try ready.offerReading(article, next: true, at: start + 4) }
            #expect(ready.documentStatus(page) == .unplanned)
            #expect(throws: FacetError.self) { try ready.finishDocument(model, status: .unplanned, at: start + 4) }
            try ready.finishDocument(page, status: .unplanned, at: start + 4)
            let read = try study(5)
            #expect(read.documentStatus(page) == .read && read.history.isEmpty && read.spent == 0)
            #expect(read.nextDocument(after: page)?.path == article)
            try read.finishDocument(article, status: .assigned(pointID: nil), at: start + 5)
            let next = try study(6)
            #expect(next.documentStatus(article) == .completed && next.nextDocument(after: article)?.path == model)
            try next.finishDocument(model, status: .assigned(pointID: point), at: start + 6)
            let done = try study(7)
            #expect(done.documentStatus(model) == .completed && done.nextDocument(after: model) == nil)
            #expect(done.history[done.day] == [point] && done.today.map(\.point?.block) == ["q-two"])
            #expect(done.nextDocument(after: page)?.path == sibling)
            #expect(try study(86400).documentStatus(page) == .unplanned)
        }
    }

    @Test func withdrawnAndRescheduledPointsInvalidateOpenConfirmations() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let id = "llm:wiki/模型 A.md"
            func study(_ offset: TimeInterval) throws -> Learning { try Learning(index, at: start + offset, preview: false) }
            try study(0).addToToday(id, at: start)
            let assigned = try study(1)
            let request = try assigned.material(model, finish: true, pointID: id)
            let toolbar = try assigned.material(model, finish: true)
            #expect(toolbar.preselected == [id])
            let previous = try #require(assigned.scheduledTask(for: model))
            try assigned.returnToCandidates(previous, at: start + 2)
            let withdrawn = try study(3)
            #expect(throws: FacetError.self) { try withdrawn.confirm(request, chosen: [id], at: start + 3) }
            try withdrawn.generate([id], at: start + 4)
            let restored = try study(5)
            #expect(throws: FacetError.self) { try restored.confirm(toolbar, chosen: [id], at: start + 5) }
            #expect(throws: FacetError.self) { try restored.returnToCandidates(previous, at: start + 5) }
            #expect(try study(6).history.isEmpty)
        }
    }

    @Test func returningAnArticleKeepsOneCandidateAndClearsThePublishedTask() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let article = "llm/notes/资料.md"
            var plan = try ReadingPlan(index)
            for path in [article, model] { try plan.offer(path, at: start) }
            func study(_ offset: TimeInterval) throws -> Learning { try Learning(index, at: start + offset, preview: false) }
            let box = try study(1)
            try box.generate(Set(box.candidates.map(\.id)), at: start + 1)
            let assigned = try study(2)
            #expect(assigned.reading.count == 1 && assigned.selected.count == 1)
            for task in assigned.today { try study(3).returnToCandidates(task, at: start + 3) }
            let returned = try study(4)
            #expect(returned.today.isEmpty && returned.planned == 0)
            #expect(returned.candidates.map(\.path).sorted() == [article, model])
            #expect(try index.today(at: start + 4).items.isEmpty)
        }
    }

    @Test func aNewDayDistinguishesStaleTodayActionsFromPostponingACandidate() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let path = "llm/notes/资料.md"
            let next = start + 86400
            try Learning(index, at: start).offerReading(path, at: start)
            try Learning(index, at: start).generate([StudyTask.readingID(path)], at: start + 1)
            let old = try #require(Learning(index, at: start + 2).reading.first)
            let today = try Learning(index, at: next)
            #expect(throws: FacetError.self) { try today.changeReading(old, to: .unread, at: next) }
            #expect(today.plan.lastWrite == nil)
            let carried = try #require(today.candidates.first { $0.article?.path == old.path }?.article)
            let result = try today.changeReading(carried, to: .tomorrow, at: next)
            #expect(result.action == .tomorrow && result.day == localDay(next, addingDays: 1))
        }
    }

    @Test func mergedReviewCannotRecordIndependentReadingProgress() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let id = "llm:wiki/模型 A.md"
            let next = start + 86400
            try Learning(index, at: start).learn([id], at: start)
            try Learning(index, at: next).offerReading(model, at: next)
            try Learning(index, at: next).generate([id], at: next + 1)
            let study = try Learning(index, at: next + 2)
            let item = try #require(study.reviews.first { $0.id == id }?.assignment)
            #expect(throws: FacetError.self) { try study.changeReading(item, to: .progress, at: next + 3) }
            #expect(throws: FacetError.self) { try study.changeReading(item, to: .done, at: next + 3) }
            #expect(study.plan.lastWrite == nil)
            let deferred = try study.changeReading(item, to: .unread, at: next + 4)
            #expect(deferred.action == .tomorrow && deferred.day == localDay(next, addingDays: 1))
        }
    }

    @Test func untimedReadingResumesAndOnlyCompletionCalibratesPaperTime() throws {
        try withWorkspace { root, db in
            let file = "computer-vision/notes/thin/note.md"
            let index = try Index(workspace: root, databaseURL: db)
            func study(_ at: Date) throws -> Learning { try Learning(index, at: at, preview: false) }
            var plan = try ReadingPlan(index)
            let path = try #require(plan.targets[file])
            try plan.offer(path, at: start)
            let first = try study(start)
            let task = try #require(first.candidates.first)
            try first.generate([task.id], at: start + 1)
            let today = try study(start + 2)
            try today.changeReading(#require(today.reading.first), to: .progress, at: start + 3)
            let paused = try study(start + 4)
            #expect(paused.plan.inProgress(path) && paused.plan.lastSession(path) == nil)
            #expect(paused.plan.paper(on: paused.day) == path && paused.plan.completed.isEmpty)
            #expect(paused.spent == 0 && paused.today.isEmpty && paused.candidates.isEmpty)
            #expect(paused.readingHistory[paused.day] == [file] && paused.history.isEmpty)
            let tomorrow = start + 86400
            let next = try study(tomorrow)
            let resumed = try #require(next.candidates.first)
            #expect(resumed.stage(in: next.plan) == .ongoing && resumed.minutes == 25)
            try next.generate([resumed.id], at: tomorrow)
            let finishing = try study(tomorrow + 1)
            let request = try finishing.material(path, finish: true)
            #expect(throws: FacetError.self) { try finishing.confirm(request, chosen: [], actualMinutes: 0, at: tomorrow + 2) }
            try finishing.confirm(request, chosen: ["llm:wiki/模型 A.md"], actualMinutes: 17, at: tomorrow + 3)
            let done = try study(tomorrow + 4)
            #expect(done.spent == 17 && done.planned == 0 && !done.plan.inProgress(path))
            #expect(done.readingMinutes(path) == 17 && done.readingMinutes(model) == 8)
            #expect(done.plan.session(on: done.day, file: file)?.actualMinutes == 17)
            let repeated = try done.material(path, finish: true)
            #expect(!repeated.canRecordTime)
        }
    }

    @Test func onlyReportedWholePageTimesInformFuturePlans() throws {
        try withWorkspace { root, db in
            let article = "llm/notes/资料.md"
            let id = "llm:wiki/模型 A.md"
            let index = try Index(workspace: root, databaseURL: db)
            let first = try Learning(index, at: start, preview: false)
            try first.addToToday(id, at: start)
            let active = try Learning(index, at: start + 1, preview: false)
            let request = try active.material(model, finish: true, pointID: id)
            let toolbar = try active.material(model, finish: true)
            try active.confirm(request, chosen: [id], actualMinutes: 13, at: start + 2)
            let updated = try Learning(index, at: start + 3, preview: false)
            #expect(updated.spent == 13 && updated.actualMinutes(on: updated.day, path: model) == 13)
            #expect(updated.readingMinutes(article) == 13 && updated.readingHistory.isEmpty)
            let reopened = try updated.material(model, finish: true)
            #expect(!reopened.canRecordTime)
            #expect(throws: FacetError.self) { try updated.confirm(toolbar, chosen: [], actualMinutes: 20, at: start + 3) }
            var plan = updated.plan
            try plan.offer(article, at: start + 4)
            let next = try Learning(index, at: start + 5, preview: false)
            let item = try #require(next.candidates.first)
            #expect(item.minutes == 13)
            try next.generate([item.id], at: start + 6)
            let timed = try Learning(index, at: start + 7, preview: false)
            try timed.confirm(timed.material(article, finish: true), chosen: [], at: start + 8)
            let tomorrow = start + 86400
            let review = try Learning(index, at: tomorrow, preview: false)
            #expect(review.candidates.first { $0.id == id }?.minutes == 5)
            try review.confirm(review.material(article, finish: true), chosen: [], actualMinutes: 7, at: tomorrow + 1)
            let calibrated = try Learning(index, at: tomorrow + 2, preview: false)
            #expect(calibrated.spent == 7 && calibrated.readingMinutes(model) == 10)
        }
    }

    @Test func readingEstimatesUseRecentComparableSessionsAndRespectTheBudget() throws {
        try withWorkspace { root, db in
            let article = "llm/notes/资料.md"
            let long = "llm/notes/长文.md"
            try Data(String(repeating: "内容", count: 2500).utf8).write(to: root.appendingPathComponent(long))
            let index = try Index(workspace: root, databaseURL: db)
            let times = [2, 10, 11, 12, 13, 14, 15, 120]
            for (offset, minutes) in times.enumerated() {
                let at = start + Double(offset) * 86400
                let session = try Learning(index, at: at, preview: false)
                try session.confirm(session.material(article, finish: true), chosen: [], actualMinutes: minutes, at: at)
            }
            let next = start + Double(times.count) * 86400
            let regular = try Learning(index, at: next, preview: false)
            #expect(regular.readingMinutes(model) == 13 && regular.readingMinutes(long) == 12)
            let busy = try Learning(index, at: next, minutes: 10, preview: false)
            #expect(busy.readingMinutes(model) == 10)
        }
    }

    @Test func studyStagesAndAdjustedMinutesSurviveReload() throws {
        try withWorkspace { root, db in
            let article = "llm/notes/资料.md", paper = "computer-vision/notes/thin/note.md"
            let concept = "cv-crack:skeleton", review = "llm:wiki/模型 A.md"
            try Data("# 资料\n## 摘要\n先理解原理\n## 推导\n计算步骤".utf8)
                .write(to: root.appendingPathComponent(article))
            let index = try Index(workspace: root, databaseURL: db)
            func study(_ at: Date) throws -> Learning { try Learning(index, at: at, minutes: 50, preview: false) }
            var plan = try ReadingPlan(index)
            try plan.offer(article, at: start)
            let initial = try study(start)
            let first = try #require(initial.candidates.first)
            #expect(try index.excerpt(first, readingLine: nil).text == "先理解原理")
            try initial.generate([first.id], at: start + 1)
            let reading = try study(start + 2)
            try reading.changeReading(#require(reading.reading.first), to: .progress, minutes: 4, at: start + 3)
            try reading.learn([review], at: start + 4)
            let next = start + 86400
            let paperPath = try #require(plan.targets[paper])
            try plan.offer(paperPath, at: next)
            try plan.offer(model, at: next)
            try study(next).addToToday(concept, at: next + 1)
            let box = try study(next + 2)
            try box.generate(Set(box.candidates.map(\.id)), at: next + 3)
            let mixed = try study(next + 4)
            let grouped = Dictionary(grouping: mixed.today) { $0.stage(in: mixed.plan) }
            #expect(grouped[.fresh]?.map(\.id) == [StudyTask.readingID(paperPath), concept])
            #expect(grouped[.review]?.map(\.id) == [review])
            #expect(grouped[.ongoing]?.map(\.id) == [first.id])
            let continued = try #require(grouped[.ongoing]?.first)
            #expect(try index.excerpt(continued, readingLine: 4).text == "## 推导\n计算步骤")
            let newPoint = try #require(mixed.today.first { $0.id == concept })
            try mixed.setMinutes(25, for: newPoint, at: next + 5)
            let extended = try study(next + 5)
            #expect(extended.planned == mixed.planned - newPoint.minutes + 25 && extended.planned > extended.budget)
            try extended.setMinutes(5, for: #require(extended.today.first { $0.id == concept }), at: next + 5.5)
            let adjusted = try study(next + 6)
            #expect(adjusted.planned == mixed.planned - newPoint.minutes + 5)
            #expect(throws: FacetError.self) { try adjusted.setMinutes(8, for: newPoint, at: next + 7) }
            try adjusted.setMinutes(10, for: continued, at: next + 7)
            let merged = try #require(grouped[.review]?.first)
            try study(next + 8).setMinutes(5, for: merged, at: next + 8)
            let booked = try study(next + 9)
            #expect(booked.planned == 45 && booked.today.count == 4)
            #expect(booked.documentStatus(model) == .review(review))
            #expect(throws: FacetError.self) { try booked.finishDocument(model, status: .review(review), at: next + 9) }
            #expect(booked.nextDocument(after: paperPath)?.path == newPoint.path)
            try booked.rate(review, grade: .good, at: next + 10)
            let done = try study(next + 11)
            #expect(done.documentStatus(model) == .completed)
            #expect(done.spent == 5 && done.planned == 40 && done.today.count == 3)
        }
    }

    @Test func pinnedReadingsStayOptionalAndDueReviewsKeepTheirBudget() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let first = try Learning(index, at: start, preview: false)
            let id = "llm:wiki/模型 A.md"
            let reference = "llm/notes/资料.md"
            try first.confirm(first.material(reference, finish: false), chosen: [id], at: start)
            try first.learn([id], at: start)
            let date = start + 86400
            let preview = try Learning.recommendationPreview(index, at: date, minutes: 8)
            _ = try preview.add([.init(path: frequency, reason: "新概念")], day: preview.day, wish: nil, at: date)
            let next = try Learning(index, at: date, minutes: 8, preview: false)
            #expect(next.candidates.filter(\.recommended).map(\.id) == [id])
            #expect(next.candidates.first?.point?.pins == [reference])
            #expect(!next.candidates.contains { $0.path == reference })
            #expect(next.candidates.last?.minutes == 8)
        }
    }

    @Test func questionMatchingUsesTaskThenReadingBlockAndCompletesOnlyThatQuestion() throws {
        try withWorkspace { root, db in
            let file = "llm/notes/题库.md"
            try Data("# 题库\n第一问 ^q-a\n\n第二问 [[资料#答案]] ^q-b\n  提示".utf8).write(to: root.appendingPathComponent(file))
            try Data("# 答案\n正文".utf8).write(to: root.appendingPathComponent("llm/notes/资料.md"))
            let index = try Index(workspace: root, databaseURL: db)
            let a = "llm:notes/题库.md#^q-a", b = "llm:notes/题库.md#^q-b"
            func study(_ offset: TimeInterval) throws -> Learning { try Learning(index, at: start + offset, preview: false) }
            try study(0).addToToday(a, at: start)
            try study(1).addToToday(b, at: start + 1)
            let current = try study(2)
            #expect(current.scheduledTasks(for: file).map(\.id) == [a, b])
            #expect(current.scheduledTask(for: file, line: 0)?.id == a)
            #expect(current.scheduledTask(for: file, line: 4)?.id == b)
            #expect(current.scheduledTask(for: file, taskID: a, line: 4)?.id == a)
            #expect(current.scheduledTask(for: file, selectedID: a, taskID: b, line: 4)?.id == a)
            #expect(current.scheduledTask(for: file, selectedID: "missing", taskID: b, line: 1)?.id == b)
            let answer = try index.excerpt(#require(current.points[b]))
            #expect(answer.path == "llm/notes/资料.md")
            let task = try #require(current.scheduledTask(for: answer.path, taskID: b))
            #expect(task.id == b)
            let request = try current.material(task.path, finish: true, pointID: task.id)
            try current.confirm(request, chosen: request.preselected, at: start + 2)
            let done = try study(3)
            #expect(done.history[current.day] == [b] && done.today.map(\.id) == [a])
            #expect(done.scheduledTask(for: answer.path, taskID: b) == nil)
            #expect(done.scheduledTask(for: file, taskID: b)?.id == a)
            #expect(done.plan.completed.isEmpty)
        }
    }

    @Test func replayAcrossDaysAndDevices() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let preview = try Learning.recommendationPreview(index, at: start, minutes: 45)
            _ = try preview.add([.init(path: model, reason: "模型"), .init(path: frequency, reason: "频域")],
                                day: localDay(start), wish: nil, at: start)
            var plan = try ReadingPlan(index)
            let log = try index.workspace.file(".facet/log/2026-12")
            let source = try #require(FileManager.default.contentsOfDirectory(at: log, includingPropertiesForKeys: nil).first)
            try FileManager.default.moveItem(at: source, to: log.appendingPathComponent("other.jsonl"))
            try plan.change(#require(plan.latest[model]), to: .tomorrow, at: start + 1)
            #expect(plan.due(on: localDay(start)).map(\.path) == [frequency])
            let later = start + 2 * 86400
            plan = try ReadingPlan(index)
            #expect(plan.due(on: localDay(later)).map(\.day) == ["2026-12-31", "2027-01-01"])
            try plan.change(#require(plan.latest[frequency]), to: .dismiss, at: later)
            try plan.change(#require(plan.latest[model]), to: .today, at: later + 1)
            try plan.change(#require(plan.latest[model]), to: .revisit, at: later + 2)
            plan = try ReadingPlan(index)
            #expect(plan.due(on: "2027-01-04").isEmpty)
            let revisit = try #require(plan.due(on: "2027-01-09").first)
            #expect(("2027-01-05"..."2027-01-09").contains(revisit.day))
            #expect(plan.due(on: revisit.day).map(\.path) == [model])
            try plan.change(revisit, to: .done, at: later + 7 * 86400)
            let read = try ReadingPlan(index)
            #expect(read.items.isEmpty)
            #expect(StudyTask(path: model, minutes: 8, reason: "选文").stage(in: read) == .review)
            #expect(StudyTask(path: frequency, minutes: 8, reason: "选文").stage(in: read) == .fresh)
            let snapshot = try index.workspace.file(".facet/plans/\(Workspace.logDevice)/\(revisit.day).md")
            #expect(try String(contentsOf: snapshot, encoding: .utf8).contains("- [x] [[\(model)]]"))
            #expect(try index.workspace.reviews().isEmpty)
        }
    }
}
