import Foundation
import Testing
@testable import FacetCore

private let model = "llm/wiki/模型 A.md"
private let frequency = "computer-vision/wiki/frequency/频域.md"
private let start = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 12))!

struct ReadingPlanTests {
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

    @Test func picksOnlyConnectVerifiedPeersAndNeverFollowTheNextLink() throws {
        try withWorkspace { root, db in
            let paper = "computer-vision/notes/thin/note.md"
            let other = "computer-vision/notes/another/note.md"
            try FileManager.default.createDirectory(at: root.appendingPathComponent("computer-vision/notes/another"),
                                                    withIntermediateDirectories: true)
            try Data("# 另一篇".utf8).write(to: root.appendingPathComponent(other))
            try Data("# CrackSSM\n[[骨架化]] [[notes/another/note]]".utf8).write(to: root.appendingPathComponent(paper))
            let page = root.appendingPathComponent("computer-vision/wiki/segmentation/骨架化.md")
            try Data("---\nid: skeleton\n---\n# 骨架化\n[[@llm/wiki/模型 A]]".utf8).write(to: page)
            let index = try Index(workspace: root, databaseURL: db)
            let preview = try Learning.recommendationPreview(index, at: start, minutes: 45)
            let raw = try preview.suggest(using: ProcessingRun(), selection: .init(.claude), recent: [], wish: "关联测试",
                                          day: preview.day, executable: root.appendingPathComponent("fake-agent"))
            let input = try String(contentsOf: root.appendingPathComponent("selection-input"), encoding: .utf8)
            #expect(input.contains("cv-crack:skeleton") && input.contains("linked"))
            let result = preview.selection(raw.picks, day: preview.day)
            #expect(raw.skipped == ["llm/notes/资料.md"])
            #expect(result.accepted.map(\.id) == [paper, "cv-crack:skeleton"])
            #expect(result.skipped == ["llm:wiki/模型 A.md", "agent:wiki/工具.md", other])
            let batch = try Learning.recommend(index, at: start, minutes: 45, day: preview.day, wish: "关联测试",
                                               automatic: false, recent: [], using: ProcessingRun(), selection: .init(.claude),
                                               preset: index.workspace.preset("reading"),
                                               executable: root.appendingPathComponent("fake-agent"))
            #expect(batch?.skipped == 4)
            let added = try preview.add(result.accepted, day: preview.day, wish: nil, at: start + 1)
            #expect(added.count == 2)
            let box = try Learning(index, at: start + 2, preview: false)
            let article = try #require(box.candidates.first { $0.article?.path == paper })
            #expect(box.candidates.count == 2 && box.reading.isEmpty && box.selected.isEmpty)
            #expect(box.relatedTasks[article.id]?.map(\.id) == ["cv-crack:skeleton"])
            try box.generate([article.id], at: start + 3)
            let partial = try Learning(index, at: start + 4, preview: false)
            #expect(partial.reading.count == 1 && partial.candidates.map(\.id) == ["cv-crack:skeleton"])
            #expect(partial.relatedTasks["cv-crack:skeleton"]?.first?.title == "CrackSSM")
            try partial.generate(["cv-crack:skeleton"], at: start + 4)
            let tasks = try Learning(index, at: start + 5, preview: false)
            #expect(tasks.reading.count == 1 && tasks.fresh.map(\.id) == ["cv-crack:skeleton"])
            #expect(tasks.relatedTasks[article.id]?.map(\.id) == ["cv-crack:skeleton"])
            let request = try tasks.material(article.path, finish: true)
            #expect(throws: FacetError.self) { try tasks.confirm(request, chosen: ["cv-crack:skeleton"], at: start + 6) }
            try tasks.confirm(request, chosen: [], at: start + 6)
            let last = try Learning(index, at: start + 7, preview: false)
            #expect(last.fresh.map(\.id) == ["cv-crack:skeleton"] && last.reading.isEmpty)
            #expect(last.relatedTasks["cv-crack:skeleton"]?.first?.status == "已读完")
        }
    }

    @Test func aLinkedConceptInAnotherLibraryIsAnExplicitCandidate() throws {
        try withWorkspace { root, db in
            let path = "llm/notes/资料.md"
            try Data("# 资料\n[[@agent/wiki/工具]] [[不存在]] [[@agent/wiki/工具]]".utf8)
                .write(to: root.appendingPathComponent(path))
            let index = try Index(workspace: root, databaseURL: db)
            var plan = try ReadingPlan(index)
            try plan.offer(path, at: start)
            let box = try Learning(index, at: start, preview: false)
            let source = try #require(box.candidates.first)
            let id = "agent:wiki/工具.md"
            #expect(box.candidates.count == 1 && box.choices(for: source.id).map(\.id) == [id])
            #expect(throws: FacetError.self) { try box.offerRelated([id, "llm:wiki/模型 A.md"], to: source.id, at: start) }
            try box.offerRelated([id], to: source.id, at: start + 1)
            let next = try Learning(index, at: start + 2, preview: false)
            #expect(Set(next.candidates.map(\.id)) == [source.id, id] && next.choices(for: source.id).isEmpty)
            #expect(next.planned == 0 && next.relatedTasks[id]?.first?.id == source.id)
            try next.generate([id], at: start + 3)
            let scheduled = try Learning(index, at: start + 4, preview: false)
            #expect(scheduled.fresh.map(\.id) == [id] && scheduled.candidates.map(\.id) == [source.id])
            try scheduled.returnToCandidates(#require(scheduled.today.first { $0.id == id }), at: start + 5)
            let returned = try Learning(index, at: start + 6, preview: false)
            let peer = try #require(returned.relatedTasks[source.id]?.first)
            try returned.separate(peer, from: returned.link(path), at: start + 6)
            let unlinked = try Learning(index, at: start + 7, preview: false)
            #expect(unlinked.choices(for: source.id).map(\.id) == [id] && unlinked.candidates.count == 2)
            try unlinked.offerRelated([id], to: source.id, at: start + 7)
            #expect(try WorkspaceLog(index.workspace, for: .study).points.filter { $0.at == start + 7 }.map(\.type) == [.relate])
            try unlinked.removeCandidate(id, at: start + 8)
            #expect(try Learning(index, at: start + 9, preview: false).candidates.map(\.id) == [source.id])
        }
    }

    @Test func aReferenceDoesNotCreateATaskAndARequiredPaperWaitsItsTurn() throws {
        try withWorkspace { root, db in
            let a = "computer-vision/notes/thin/note.md"
            let b = "computer-vision/notes/another/note.md"
            try FileManager.default.createDirectory(at: root.appendingPathComponent("computer-vision/notes/another"),
                                                    withIntermediateDirectories: true)
            try Data("# 论文甲\n[[notes/another/note]]".utf8).write(to: root.appendingPathComponent(a))
            try Data("# 论文乙".utf8).write(to: root.appendingPathComponent(b))
            let index = try Index(workspace: root, databaseURL: db)
            func study(_ t: Date) throws -> Learning { try Learning(index, at: t, minutes: 90, preview: false) }
            var plan = try ReadingPlan(index)
            try plan.offer(try #require(plan.targets[a]), at: start)
            let paper = try #require(study(start).candidates.first)
            try study(start).generate([paper.id], at: start)
            let today = try study(start + 1)
            #expect(today.candidates.isEmpty && today.relatedTasks.isEmpty)
            let required = Learning.Pick(path: b, reason: "需要看原始定义", relatedTo: paper.id)
            #expect(today.selection([.init(path: b, reason: "普通引用")], day: today.day).accepted.isEmpty)
            _ = try today.add([required], day: today.day, wish: nil, at: start + 2)
            let later = try study(start + 3)
            let pending = try #require(later.candidates.first)
            #expect(pending.article?.path == b && !pending.recommended)
            #expect(later.relatedTasks[pending.id]?.first?.id == paper.id)
            #expect(throws: FacetError.self) { try later.generate([pending.id], at: start + 3) }
            let delayed = try later.changeReading(#require(later.reading.first), to: .unread, at: start + 4)
            #expect(delayed.action == .unread)
            let skipped = try study(start + 5)
            #expect(skipped.spent == 0 && skipped.readingHistory.isEmpty)
            #expect(skipped.relatedTasks[pending.id]?.first?.status == "后续阅读")
            let next = try study(start + 86400)
            #expect(next.candidates.first?.id == paper.id && next.candidates.first?.unfinished == true)
            #expect(!next.plan.inProgress(paper.path) && next.candidates.filter(\.recommended).map(\.id) == [paper.id])
        }
    }

    @Test(arguments: [false, true])
    func researchSessionsCarryWithoutCompletingOrBookingTwoPapers(fromReadingPlan: Bool) throws {
        try withWorkspace { root, db in
            let a = "computer-vision/notes/thin/note.md"
            let b = "computer-vision/notes/another/note.md"
            let original = "computer-vision/notes/thin/paper.md"
            try FileManager.default.createDirectory(at: root.appendingPathComponent("computer-vision/notes/another"),
                                                    withIntermediateDirectories: true)
            try Data("# 另一篇\n[[notes/thin/note]]".utf8).write(to: root.appendingPathComponent(b))
            try Data("# 原文".utf8).write(to: root.appendingPathComponent(original))
            let index = try Index(workspace: root, databaseURL: db)
            func study(_ at: Date) throws -> Learning { try Learning(index, at: at, minutes: 60, preview: false) }
            var plan = try ReadingPlan(index)
            let path = try #require(plan.targets[a])
            try plan.offer(try #require(plan.targets[original]), at: start)
            try plan.offer(try #require(plan.targets[b]), at: start + 1)
            let box = try study(start + 2)
            let first = try #require(box.candidates.first { $0.article?.path == a })
            let second = try #require(box.candidates.first { $0.article?.path == b })
            #expect(box.relatedTasks.isEmpty && box.choices(for: second.id).map(\.id) == [first.id])
            #expect(box.candidates.filter(\.recommended).map(\.id) == [first.id])
            #expect(first.minutes == 25 && second.minutes == 25)
            #expect(throws: FacetError.self) { try box.generate([first.id, second.id], at: start + 2) }
            #expect(try index.today(at: start + 2).items.isEmpty)
            try box.setMinutes(30, for: first, at: start + 3)
            try study(start + 4).generate([first.id], at: start + 4)
            let today = try study(start + 5)
            #expect(today.planned == 30 && today.spent == 0)
            #expect(throws: FacetError.self) { try today.generate([second.id], at: start + 5) }
            try today.changeReading(#require(today.reading.first), to: .progress, minutes: 18, at: start + 6)
            let paused = try study(start + 7)
            #expect(paused.history.isEmpty && paused.plan.completed.isEmpty)
            #expect(paused.spent == 18 && paused.planned == 0 && paused.plan.inProgress(path))
            #expect(paused.candidates.map(\.id) == [second.id] && !paused.candidates[0].recommended)
            #expect(throws: FacetError.self) { try paused.generate([second.id], at: start + 7) }
            #expect(try index.today(at: start + 7).items.isEmpty)
            let next = start + 86400
            let continued = try study(next)
            #expect(continued.spent == 0 && continued.plan.inProgress(path))
            #expect(continued.plan.lastSession(path) == 18)
            #expect(continued.candidates.first?.id == first.id && continued.candidates.first?.minutes == 25)
            let resume = Learning.Pick(path: a, reason: "继续推导", candidateID: first.id)
            let change = Learning.Pick(path: b, reason: "换一篇", candidateID: second.id)
            _ = try continued.add([resume], day: continued.day, wish: nil, at: next)
            let suggested = try study(next + 0.1)
            #expect(suggested.plan.paper(on: suggested.day) == nil && suggested.spent == 0)
            #expect(suggested.mainCandidates.map(\.id) == [first.id])
            _ = try suggested.add([change], day: continued.day, wish: nil, at: next + 0.2)
            let replaced = try study(next + 0.3)
            #expect(replaced.mainCandidates.map(\.id) == [first.id, second.id])
            #expect(replaced.plan.latest[a]?.action == .progress && replaced.plan.latest[a]?.day == continued.day)
            #expect(replaced.spent == 0 && replaced.plan.lastSession(path) == 18)
            if fromReadingPlan {
                try replaced.changeReading(#require(replaced.plan.latest[a]), to: .today, at: next + 0.4)
            } else {
                try replaced.generate([first.id], at: next + 0.4)
            }
            let active = try study(next + 1)
            #expect(active.planned == 25)
            try active.changeReading(#require(active.reading.first), to: .progress, minutes: 0, at: next + 2)
            let skipped = try study(next + 3)
            #expect(skipped.spent == 0 && skipped.plan.inProgress(path) && skipped.plan.completed.isEmpty)
            #expect(skipped.candidates.first?.id == second.id && skipped.candidates.first?.recommended == true)
            let finish = next + 3 * 86400
            try study(finish).generate([first.id], at: finish)
            let last = try study(finish + 1)
            try last.confirm(last.material(path, finish: true), chosen: [], at: finish + 1)
            let done = try study(finish + 2)
            #expect(!done.plan.inProgress(path) && done.spent == 25 && done.plan.completed.count == 1)
            #expect(done.plan.progress(on: localDay(start), file: a) == 18)
            #expect(throws: FacetError.self) { try done.generate([second.id], at: finish + 2) }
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

    @Test func tomorrowAcceptsOfferedArticlesButNotTodaysPointIDsOrStalePicks() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let paper = "computer-vision/notes/thin/note.md"
            let preview = try Learning.recommendationPreview(index, at: start, minutes: 45)
            let tomorrow = localDay(start + 86400)
            var plan = preview.plan
            let reply = try preview.suggest(using: ProcessingRun(), selection: .init(.claude), recent: [], wish: "论文",
                                            day: tomorrow, executable: root.appendingPathComponent("fake-agent"))
            let picks = preview.selection(reply.picks, day: tomorrow).accepted
            #expect(picks.map(\.id) == [paper])
            try plan.offer(#require(plan.targets[paper]), at: start + 1)
            let current = try Learning.recommendationPreview(index, at: start + 2, minutes: 45)
            let changed = try current.add(picks, day: tomorrow, wish: "论文", at: start + 2)
            plan = try ReadingPlan(index)
            #expect(changed.count == 0 && plan.latest[paper]?.day == preview.day)
        }
    }

    @Test func oldDoubleBookingKeepsOnePaperAndDoesNotRewriteTheLog() throws {
        try withWorkspace { root, db in
            let a = "computer-vision/notes/thin/note.md"
            let b = "computer-vision/notes/another/note.md"
            try FileManager.default.createDirectory(at: root.appendingPathComponent("computer-vision/notes/another"),
                                                    withIntermediateDirectories: true)
            try Data("# 另一篇".utf8).write(to: root.appendingPathComponent(b))
            let index = try Index(workspace: root, databaseURL: db)
            let events = [a, b].map { PlannedReading(at: start, path: $0, day: localDay(start), reason: "阅读", action: .today, minutes: 12) }
            try index.workspace.appendLog(events)
            let study = try Learning(index, at: start, preview: false)
            #expect(study.reading.map(\.path) == [a] && study.planned == 12)
            #expect(study.candidates.map { $0.article?.path } == [b] && !study.candidates[0].recommended)
            #expect(try index.today(at: start).items.map(\.text) == ["[[cv-crack/notes/thin/note.md]]"])
            #expect(try WorkspaceLog(index.workspace, for: .reading).reading.map(\.action) == [.today, .today])
        }
    }

    @Test func paperAbbreviationsKeepTheOriginalLinkAndTitle() throws {
        try withWorkspace { root, db in
            let title = "GLCP: Global-to-Local Connectivity Preservation for Tubular Structure Segmentation"
            let file = "computer-vision/notes/thin/note.md"
            try Data("# \(title)".utf8).write(to: root.appendingPathComponent(file))
            let index = try Index(workspace: root, databaseURL: db)
            let paper = try #require(index.papers.first { $0.path == "cv-crack/notes/thin/note.md" })
            #expect(paper.title == title && paper.shortTitle == "GLCP")
            #expect(try ReadingPlan(index).targets[file] == paper.path)
            #expect(Paper.abbreviation("Frequency-aware network (FACS-net) and topology loss (CT-loss)", aliases: []) == "FACS-net")
            #expect(Paper.abbreviation("Attention Residuals (AttnRes)", aliases: []) == "AttnRes")
            #expect(Paper.abbreviation("A long descriptive paper name without an acronym", aliases: ["简称"]) == "简称")
            #expect(Paper.abbreviation("CrackSSM", aliases: []) == "CrackSSM")
        }
    }

    @Test func configuredResearchAreaUsesLibraryIDAndPhysicalPicks() throws {
        try withWorkspace { root, db in
            let manifest = "facet: 1\nid: text\nstudy_area: research\n"
            try Data(manifest.utf8).write(to: root.appendingPathComponent("llm/facet.yaml"))
            let index = try Index(workspace: root, databaseURL: db)
            let preview = try Learning.recommendationPreview(index, at: start, minutes: 45)
            let picks = preview.selection([.init(path: model, reason: "研究方向")], day: localDay(start))
            #expect(picks.accepted.map(\.area) == [.research])
            #expect(preview.plan.area(of: "text/wiki/模型 A.md") == .research)
        }
    }

    @Test func directPaperReadingUpdatesHistoryWithoutCreatingATask() throws {
        try withWorkspace { root, db in
            let folder = "computer-vision/notes/thin/"
            let main = folder + "note.md"
            for name in ["paper.md", "understanding.md"] {
                try Data(name.utf8).write(to: root.appendingPathComponent(folder + name))
            }
            let index = try Index(workspace: root, databaseURL: db)
            let preview = try Learning.recommendationPreview(index, at: start, minutes: 45)
            var plan = preview.plan
            let picks = ["paper.md", "understanding.md", "note.md"].map {
                Learning.Pick(path: folder + $0, reason: "同一篇论文")
            }
            #expect(preview.selection(picks, day: localDay(start)).accepted.map(\.path) == [main])
            let original = try #require(plan.targets[folder + "paper.md"])
            let personal = try #require(plan.targets[folder + "understanding.md"])
            #expect(original != personal)
            try plan.readNext(personal, at: start)
            let study = try Learning(index, at: start, preview: false)
            let finish = try study.material(original, finish: true)
            try study.confirm(finish, chosen: [], at: start + 1)
            let updated = try Learning(index, at: start + 2, preview: false)
            #expect(updated.documentStatus(personal) == .read && updated.nextDocument(after: original) == nil)
            try updated.confirm(updated.material(personal, finish: true), chosen: [], at: start + 2)
            let events = try WorkspaceLog(index.workspace, for: .reading).reading
            #expect(events.filter { $0.action == .done }.map(\.path) == [main])
            #expect(updated.plan.latest[main]?.action == .next)
            #expect(updated.readingHistory == [updated.day: [main]])
            #expect(updated.spent == 0 && updated.planned == 0)
            #expect(try index.today(at: start + 2).items.isEmpty)
            #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(".facet/plans").path))
            _ = try updated.suggest(using: ProcessingRun(), selection: .init(.claude), recent: [personal], wish: nil,
                                    day: updated.day, executable: root.appendingPathComponent("fake-agent"))
            let input = try String(contentsOf: root.appendingPathComponent("selection-input"), encoding: .utf8)
            #expect(input.contains("课题论文已标记读完：[\"\(main)\"]"))
        }
    }

    @Test func assignedPaperKeepsOneCompletionAfterRevisiting() throws {
        try withWorkspace { root, db in
            let main = "computer-vision/notes/thin/note.md"
            let original = "computer-vision/notes/thin/paper.md"
            try Data("原文".utf8).write(to: root.appendingPathComponent(original))
            let index = try Index(workspace: root, databaseURL: db)
            var plan = try ReadingPlan(index)
            let path = try #require(plan.targets[original])
            try plan.offer(path, at: start)
            #expect(throws: FacetError.self) { try plan.offer("cv-crack/notes/thin/note.md", at: start) }
            let box = try Learning(index, at: start, preview: false)
            let article = try #require(box.candidates.first { $0.article?.path == main })
            try box.generate([article.id], at: start + 1)
            let study = try Learning(index, at: start + 1, preview: false)
            #expect(throws: FacetError.self) { try study.offerReading(path, next: true, at: start + 2) }
            try study.confirm(study.material(path, finish: true), chosen: [], at: start + 2)
            let preview = try Learning.recommendationPreview(index, at: start + 2, minutes: 45)
            plan = preview.plan
            #expect(preview.selection([.init(path: original, reason: "重复")], day: study.day).accepted.isEmpty)
            try plan.readNext(path, at: start + 3)
            try index.workspace.appendLog([PlannedReading(at: start + 4, path: original, day: study.day, reason: "另一端读完",
                                                         action: .done, minutes: 5)])
            let replayed = try Learning(index, at: start + 5, preview: false)
            #expect(replayed.spent == article.minutes && replayed.planned == 0)
            #expect(replayed.plan.completed.count == 1 && replayed.plan.latest[main]?.action == .next)
            #expect(replayed.readingHistory == [study.day: [main]])
            #expect(try index.today(at: start + 5).items.map(\.done) == [true])
            let file = try index.workspace.file(".facet/plans/\(Workspace.logDevice)/\(study.day).md")
            #expect(try String(contentsOf: file, encoding: .utf8).contains("- [x] [[\(main)]]"))
        }
    }

    @Test func newRecommendationsOnlyReplaceAutomaticItems() throws {
        try withWorkspace { root, db in
            let manual = "llm/notes/资料.md"
            let carried = "llm/notes/未完成.md"
            let automatic = "computer-vision/notes/thin/note.md"
            let wished = "llm/notes/愿望.md"
            for path in [carried, wished] { try Data(path.utf8).write(to: root.appendingPathComponent(path)) }
            let index = try Index(workspace: root, databaseURL: db)
            var plan = try ReadingPlan(index)
            try plan.offer(manual, at: start)
            try plan.save([.init(at: start - 86400, path: carried, day: localDay(start - 86400), reason: "昨日读物",
                                 action: .today, minutes: 8)])
            let day = localDay(start)
            let themed = try Learning.recommendationPreview(index, at: start, minutes: 120, searchTracks: false)
            _ = try themed.add([.init(path: wished, reason: "愿望选读")], day: day, wish: "想读", at: start)
            let preview = try Learning.recommendationPreview(index, at: start, minutes: 120)
            let first = try [carried, manual, model].map { file -> Learning.Pick in
                let candidate = try #require(preview.candidates.first { $0.path == file })
                return .init(path: file, reason: "重读", candidateID: candidate.id)
            } + [Learning.Pick(path: automatic, reason: "论文")]
            let result = try preview.add(first, day: day, wish: nil, at: start + 1)
            #expect(result.count == 4)
            let mixed = try Learning(index, at: start + 1, minutes: 120, preview: false)
            let order = mixed.candidates.filter(\.recommended).map(\.path)
            #expect(order == [carried, manual, model, "cv-crack/notes/thin/note.md", wished])
            let after = try Learning.recommendationPreview(index, at: start + 2, minutes: 120)
            #expect(after.plan.latest[carried]?.day == localDay(start - 86400))
            #expect(after.planned == 0 && after.points["llm:wiki/模型 A.md"]?.suggestion?.rank == 2)
            #expect(try index.today(at: start + 2).items.isEmpty)
            _ = try after.add([.init(path: "无效.md", reason: "失效")], day: day, wish: nil, at: start + 2)
            #expect(try ReadingPlan(index).items.contains { $0.path == automatic })
            _ = try after.add([.init(path: frequency, reason: "新推荐")], day: day, wish: nil, at: start + 3)
            let current = try Learning(index, at: start + 4, preview: false)
            #expect(current.points["llm:wiki/模型 A.md"]?.suggestion == nil)
            #expect(Set(current.plan.items.map(\.path)) == [manual, carried, frequency, wished])
            #expect(current.plan.latest[manual]?.reason == "手动选读")
            #expect(current.plan.latest[carried]?.reason == "昨日读物")
            #expect(current.plan.latest[carried]?.action == .today && current.plan.latest[carried]?.day == localDay(start - 86400))
            #expect(current.plan.latest[manual]?.action == .add && current.plan.latest[manual]?.day == day)
            #expect(current.mainCandidates.first?.path == carried)
            #expect(current.mainCandidates.allSatisfy { $0.path != manual })
            let context = try after.recommendationContext(articles: [], for: day)
            #expect(context.contains("已加入待办但未完成，计划日 \(localDay(start - 86400))，原理由：昨日读物"))
            #expect(context.contains("已推荐但未读，推荐日 \(day)，原理由：重读"))
            #expect(current.plan.latest[wished]?.wish == "想读")
            plan = current.plan
            try plan.ignore(#require(current.plan.latest[frequency]), at: start + 4)
            let again = try Learning.recommendationPreview(index, at: start + 5, minutes: 120)
            #expect(again.selection([.init(path: frequency, reason: "再推荐")], day: day).accepted.isEmpty)
            let id = try #require(again.points.values.first { $0.path == again.plan.targets[frequency] }).id
            let byID = Learning.Pick(path: frequency, reason: "换成知识点", candidateID: id)
            #expect(again.selection([byID], day: day).accepted.isEmpty)
            let tomorrow = try Learning.recommendationPreview(index, at: start + 86400, minutes: 120)
            #expect(tomorrow.selection([byID], day: tomorrow.day).accepted.count == 1)
        }
    }

    @Test func independentLimitsAndNextReading() throws {
        try withWorkspace { root, db in
            var picks = [Learning.Pick]()
            for i in 1...6 {
                let path = "llm/notes/补充\(i).md"
                try Data("# 补充\(i)".utf8).write(to: root.appendingPathComponent(path))
                picks.append(.init(path: path, reason: "对比"))
            }
            let index = try Index(workspace: root, databaseURL: db)
            let day = localDay(start)
            let limited = try Learning.recommendationPreview(index, at: start, minutes: 5)
            #expect(Set(limited.candidates.map { limited.plan.area(of: $0.path) }) == [.personal, .research])
            var plan = limited.plan
            picks.append(.init(path: frequency, reason: "课题"))
            let selected = limited.selection(picks, day: day)
            #expect(selected.accepted.map(\.path) == picks.prefix(5).map(\.path) + [frequency])
            #expect(selected.skipped == [picks[5].path])

            let next = "llm/notes/资料.md"
            try plan.readNext(next, at: start - 86400)
            let preview = try Learning.recommendationPreview(index, at: start, minutes: 120)
            let candidate = try #require(preview.candidates.first { $0.article?.path == next })
            let pick = Learning.Pick(path: next, reason: "下次一起读", candidateID: candidate.id)
            _ = try preview.add([pick], day: day, wish: nil, at: start)
            let box = try Learning(index, at: start, preview: false)
            #expect(box.plan.latest[next]?.action == .next)
            #expect(!box.candidates.contains { $0.article?.path == next })
            #expect(try index.today(at: start).items.isEmpty)
        }
    }

    @Test func savingRecommendationsNeverBackfillsSkippedPicks() throws {
        try withWorkspace { root, db in
            let paths = (1...6).map { "llm/notes/批次\($0).md" }
            for path in paths { try Data(path.utf8).write(to: root.appendingPathComponent(path)) }
            let index = try Index(workspace: root, databaseURL: db)
            let preset = try index.workspace.preset("reading")
            func recommend(at: Date) throws -> Learning.Recommendation? {
                try Learning.recommend(index, at: at, minutes: 45, day: localDay(at), wish: nil, automatic: true,
                                       recent: paths, using: ProcessingRun(), selection: .init(.claude),
                                       preset: preset, executable: root.appendingPathComponent("fake-agent"))
            }
            let batch = try #require(try recommend(at: start))
            #expect(batch.picks.map(\.path) == Array(paths.prefix(5)) && batch.skipped == 1)
            try Learning(index, at: start + 1).offerReading(paths[1], at: start + 1)
            let result = try #require(try Learning.save(batch, in: index, at: start + 2, minutes: 45))
            #expect(result.count == 4 && result.missing == 2)
            let plan = try ReadingPlan(index)
            #expect(plan.items.filter { $0.suggested == true }.map(\.path) == [paths[0], paths[2], paths[3], paths[4]])
            #expect(plan.latest[paths[1]]?.reason == "手动选读" && plan.latest[paths[5]] == nil)
            #expect(try recommend(at: start + 3) == nil)
            #expect(try Learning.save(batch, in: index, at: start + 3, minutes: 45) == nil)
        }
    }

    @Test func recommendationDaySurvivesRemovalAndIncludesOtherDevices() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let id = "llm:wiki/模型 A.md"
            let day = localDay(start)
            try index.workspace.appendLog([PointEvent(type: .candidate, at: start, id: id, reason: "知识点")])
            try index.workspace.appendLog([PointEvent(type: .dismiss, at: start + 1, id: id)])
            let folder = root.appendingPathComponent(".facet/log/" + day.prefix(7))
            let file = try #require(FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
            try FileManager.default.moveItem(at: file, to: folder.appendingPathComponent("other.jsonl"))
            let synced = try Learning(index, at: start + 2, preview: false)
            #expect(synced.recommendedToday && synced.candidates.isEmpty)
            let tomorrow = start + 86400
            let preview = try Learning.recommendationPreview(index, at: tomorrow, minutes: 45, searchTracks: false)
            _ = try preview.add([.init(path: model, reason: "明天读")], day: localDay(tomorrow + 86400),
                                wish: "主题", at: tomorrow)
            #expect(try Learning(index, at: tomorrow - 1, preview: false).recommendedToday == false)
            #expect(try Learning(index, at: tomorrow, preview: false).recommendedToday)
            #expect(try Learning(index, at: tomorrow + 86400, preview: false).recommendedToday == false)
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

    @Test func carriedCandidatesStillLeaveNewMaterialToChooseFrom() throws {
        try withWorkspace { root, db in
            for i in 1...6 {
                try Data("# 概念".utf8).write(to: root.appendingPathComponent("llm/wiki/概念\(i).md"))
            }
            let index = try Index(workspace: root, databaseURL: db)
            let first = try Learning.recommendationPreview(index, at: start, minutes: 120)
            let carried = StudyArea.allCases.compactMap { area in
                first.candidates.first { $0.point?.due == nil && first.plan.area(of: $0.path) == area }
            }
            _ = try first.add(carried.map { .init(path: first.plan.files[$0.path] ?? "", reason: "昨天推荐", candidateID: $0.id) },
                              day: first.day, wish: nil, at: start)
            func fresh(_ study: Learning) -> [String] {
                study.candidates.filter { $0.point != nil && $0.point?.due == nil && $0.suggestion == nil && $0.point?.task == nil }.map(\.id)
            }
            let next = try Learning.recommendationPreview(index, at: start + 86400, minutes: 5)
            #expect(next.candidates.filter { $0.suggestion == "昨天推荐" }.count == carried.count)
            #expect(!fresh(next).isEmpty && Set(fresh(next)).isDisjoint(with: carried.map(\.id)))
            let points = next.points.values.filter { $0.due == nil && $0.suggestion == nil }.map(\.id)
            let kept = try Learning.recommendationPreview(index, at: start + 86401, minutes: 5, including: Set(points))
            #expect(Set(points).isSubset(of: kept.candidates.map(\.id)))
            let id = try #require(fresh(next).first { $0.hasPrefix("llm:") })
            let point = try #require(next.points[id])
            try index.workspace.appendLog([PointEvent(type: .candidate, at: start + 86402, id: id),
                                           PlannedReading(at: start + 86402, path: point.path, day: localDay(start + 172800),
                                                          reason: "明天读", action: .add)])
            let legacy = try Learning.recommendationPreview(index, at: start + 86403, minutes: 0)
            let personal = legacy.candidates.filter { legacy.plan.area(of: $0.path) == .personal && $0.suggestion == nil }
            #expect(personal.contains { $0.id == id } && personal.count == 5)
        }
    }

    @Test func shortSessionsUseTheAvailableBudgetWithoutDroppingPicks() throws {
        try withWorkspace { root, db in
            let picks = try (1...5).map { i -> Learning.Pick in
                let file = "llm/notes/论文\(i).md"
                try Data("# 论文 \(i)".utf8).write(to: root.appendingPathComponent(file))
                return .init(path: file, reason: "按优先级阅读")
            }
            let index = try Index(workspace: root, databaseURL: db)
            let preview = try Learning.recommendationPreview(index, at: start, minutes: 37)
            _ = try preview.add(picks, day: preview.day, wish: nil, at: start)
            let five = try Learning(index, at: start, minutes: 37, preview: false)
            #expect(five.candidates.filter(\.recommended).map(\.minutes) == [8, 8, 8, 8, 5])
            let tight = try Learning(index, at: start, minutes: 5, preview: false)
            #expect(tight.mainCandidates.map(\.path) == picks.map(\.path))
            #expect(tight.mainCandidates.map { tight.manualMinutes(for: $0) } == [8, 8, 8, 8, 8])
            try five.ignore(#require(five.candidates.first).id, at: start + 1)
            let four = try Learning(index, at: start + 1, minutes: 37, preview: false)
            #expect(four.candidates.filter(\.recommended).map(\.minutes) == [8, 8, 8, 8])
            #expect(four.selection(picks, day: four.day).skipped == [picks[0].path])
            try four.generate(Set(four.candidates.map(\.id)), at: start + 2)
            #expect(try Learning(index, at: start + 2, preview: false).planned == 32)
        }
    }

    @Test func agentPicksStaySeparateUntilGeneration() throws {
        try withWorkspace { root, db in
            let old = "computer-vision/notes/old/note.md"
            let paper = "computer-vision/notes/thin/note.md"
            let article = "llm/notes/资料.md"
            let file = root.appendingPathComponent(old)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("# 旧论文".utf8).write(to: file)
            let index = try Index(workspace: root, databaseURL: db)
            let yesterday = start - 86400
            let initial = try Learning(index, at: yesterday, preview: false)
            #expect(initial.candidates.isEmpty)
            try initial.learn(["agent:wiki/工具.md"], at: yesterday)
            var plan = initial.plan
            try plan.readNext(article, at: yesterday)
            try plan.save([.init(at: yesterday, path: old, day: localDay(yesterday), reason: "已读", action: .done)])
            let preview = try Learning.recommendationPreview(index, at: start, minutes: 120)
            let reply = try preview.suggest(using: ProcessingRun(), selection: .init(.claude), recent: [], wish: nil,
                                            day: preview.day, executable: root.appendingPathComponent("fake-agent"))
            let calls = try String(contentsOf: root.appendingPathComponent("calls"), encoding: .utf8)
            #expect(calls.contains("个人积累") && calls.contains("课题") && calls.contains("toread.md"))
            let input = try String(contentsOf: root.appendingPathComponent("selection-input"), encoding: .utf8)
            #expect(input.contains("复习") && input.contains("下次读") && input.contains("模型 A"))
            #expect(input.contains("课题论文已标记读完：[\"\(old)\"]"))
            #expect(input.contains(" \(paper)") && !input.contains(" \(old)"))
            let accepted = preview.selection(reply.picks, day: preview.day).accepted
            #expect(accepted.map(\.area) == [.personal, .research])
            #expect(try Learning(index, at: start, preview: false).candidates.map(\.id) == ["agent:wiki/工具.md"])
            _ = try preview.add(accepted, day: preview.day, wish: nil, at: start)
            let later = start + 3 * 86400
            let box = try Learning(index, at: later, preview: false)
            #expect(box.planned == 0 && box.spent == 0)
            #expect(try index.today(at: later).items.isEmpty)
            #expect(box.candidates.filter(\.recommended).map { box.plan.area(of: $0.path) } == [.personal, .research])
            #expect(box.candidates.contains { $0.article?.path == article && !$0.recommended })
            let id = "llm:wiki/模型 A.md"
            try box.generate([id], at: later)
            let today = try Learning(index, at: later, preview: false)
            #expect(today.selected.map(\.id) == [id] && today.reading.isEmpty)
            #expect(today.candidates.contains { $0.article?.path == paper })
            #expect(try index.today(at: later).items.count == 1)
            let duplicate = [Learning.Pick(path: model, reason: "再次推荐")]
            #expect(today.selection(duplicate, day: today.day).accepted.isEmpty)
            try today.learn([id], at: later + 1)
            let finished = try Learning.recommendationPreview(index, at: later + 2, minutes: 120)
            #expect(finished.selection(duplicate, day: finished.day).accepted.isEmpty)
        }
    }

    @Test(arguments: [RecordAgent.claude, .codex])
    func selection(agent: RecordAgent) throws {
        try withWorkspace { root, db in
            let fm = FileManager.default
            let fake = root.appendingPathComponent("fake-agent")
            try fm.createSymbolicLink(atPath: root.appendingPathComponent("llm/wiki/链接.md").path, withDestinationPath: "模型 A.md")
            // 两篇 wiki 按文章提供，保留合法路径和越界路径混合返回的场景。
            for (folder, id, area) in [("llm", "llm", "personal"), ("computer-vision", "cv-crack", "research")] {
                try Data("facet: 1\nid: \(id)\nstudy_area: \(area)\ncards: []\n".utf8).write(to: root.appendingPathComponent("\(folder)/facet.yaml"))
            }
            let index = try Index(workspace: root, databaseURL: db)
            let preview = try Learning.recommendationPreview(index, at: start, minutes: 45, searchTracks: false)
            let wish = "复习频域"
            let day = localDay(start)
            let recent = try [frequency, model].map { try #require(preview.plan.targets[$0]) }
            let reply = try preview.suggest(using: ProcessingRun(), selection: .init(agent), recent: recent, wish: wish, day: day, executable: fake)
            let result = try preview.add(reply.picks, day: day, wish: wish, at: start)
            var plan = try ReadingPlan(index)
            #expect(result.count == 2)
            #expect(reply.skipped == ["缺少路径", "遗漏理由.md", "../outside.md", "llm/wiki/链接.md",
                                      "llm/wiki/缺失.md", "records/2026/12/20261215-213000-bridge.md"])
            #expect(result.skipped.isEmpty)
            #expect(plan.targets[frequency] == "cv-crack/wiki/frequency/频域.md")
            #expect(plan.latest[frequency]?.reason == "复习频域特征。")
            let calls = try String(contentsOf: root.appendingPathComponent("calls"), encoding: .utf8)
            #expect(agent == .codex ? calls.contains("--sandbox read-only") : !calls.contains("Write"))
            let extra = try preview.suggest(using: ProcessingRun(), selection: .init(agent), recent: [], wish: "附加字段", day: day, executable: fake)
            #expect(extra.picks.isEmpty && extra.skipped == [model])
            let scoped = try Index(workspace: root, scope: "cv-crack", databaseURL: db)
            #expect(try scoped.today(at: start).items.isEmpty)
            try plan.change(#require(plan.latest[frequency]), to: .today, at: start)
            #expect(try scoped.today(at: start).items.map(\.text) == ["[[cv-crack/wiki/frequency/频域.md]]"])
            #expect(throws: FacetError.self) {
                try preview.suggest(using: ProcessingRun(), selection: .init(agent), recent: [], wish: "无效回复", day: day, executable: fake)
            }
            let cancelled = ProcessingRun()
            cancelled.cancel()
            #expect(throws: CancellationError.self) {
                try preview.suggest(using: cancelled, selection: .init(agent), recent: [], wish: nil, day: day, executable: fake)
            }
        }
    }

    @Test func previewAndConfirmationUseTheSameRules() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let study = try Learning.recommendationPreview(index, at: start, minutes: 45)
            let day = localDay(start)
            let picks: [Learning.Pick] = [
                .init(path: model, reason: "  "), .init(path: frequency, reason: "分\n行"),
                .init(path: frequency, reason: "  复习频域  "), .init(path: frequency, reason: "重复"),
                .init(path: model, reason: "对比模型"),
            ]
            let preview = study.selection(picks, day: day).accepted
            #expect(preview.map(\.path) == [frequency, model])
            #expect(preview.first?.reason == "复习频域")
            try FileManager.default.removeItem(at: root.appendingPathComponent(model))
            let result = try study.add(preview, day: day, wish: nil, at: start)
            var plan = try ReadingPlan(index)
            #expect(result.count == 1 && result.skipped == [model])
            #expect(plan.latest[frequency]?.reason == preview.first?.reason)
            #expect(try index.today(at: start).items.isEmpty)
            try plan.change(#require(plan.latest[frequency]), to: .today, at: start)
            #expect(try index.today(at: start).items.count == 1)
            let current = try Learning.recommendationPreview(index, at: start, minutes: 45)
            #expect(current.selection(preview, day: day).accepted.isEmpty)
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

    @Test func onlyNewSiblingsTriggerPair() throws {
        try withWorkspace { root, db in
            var index = try Index(workspace: root, databaseURL: db)
            let path = "artificial-intelligence/wiki/注意力.md"
            let initial = try Learning.recommendationPreview(index, at: start, minutes: 45)
            _ = try initial.add([.init(path: path, reason: "回顾")], day: localDay(start), wish: nil, at: start)
            var plan = try ReadingPlan(index)
            try plan.change(#require(plan.latest[path]), to: .similar, at: start + 1)
            try "其他".write(to: root.appendingPathComponent("llm/wiki/新增.md"), atomically: true, encoding: .utf8)
            try index.refresh()
            plan = try ReadingPlan(index)
            plan.matchNewNotes(at: start + 2)
            #expect(plan.items.isEmpty)
            let new = "artificial-intelligence/wiki/新注意力.md"
            try "注意力".write(to: root.appendingPathComponent(new), atomically: true, encoding: .utf8)
            try index.refresh()
            plan = try ReadingPlan(index)
            plan.matchNewNotes(at: start + 3)
            plan.matchNewNotes(at: start + 4)
            #expect(plan.items.map(\.path).sorted() == [path, new].sorted())
            #expect(try ReadingPlan(index).items.isEmpty)
            let preview = try Learning(index, at: start + 4)
            let old = try #require(preview.candidates.first { $0.article?.path == path })
            try preview.generate([old.id], at: start + 5)
            #expect(try index.today(at: start + 5).items.map(\.text) == ["[[\(path)]]"])
            #expect(try ReadingPlan(index).items.map(\.path).sorted() == [path, new].sorted())
            try index.workspace.undoStudy(start + 5, at: start + 7)
            #expect(try ReadingPlan(index).items.isEmpty)
            #expect(try index.today(at: start + 7).items.isEmpty)
        }
    }
}
