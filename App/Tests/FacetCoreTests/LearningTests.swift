import Foundation
import Testing
@testable import FacetCore

@Suite(.serialized)
struct LearningTests {
    let start = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 12))!
    let model = "llm:wiki/模型 A.md"
    let note = "agent/wiki/工具.md"

    @Test func masteryUsesScheduledIntervalEvenOnDueDay() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let study = try Learning(index, at: start)
            #expect(study.points[model]?.mastery == .new)
            try study.learn([model], at: start)
            let learned = try Learning(index, at: start)
            #expect(learned.points[model]?.mastery == .learning && learned.points[model]?.intervalDays == nil)
            let first = start + 86400
            let second = first + 30 * 86400
            try index.workspace.appendLog([PointEvent(type: .review, at: first, id: model, rating: .easy)])
            try index.workspace.appendLog([PointEvent(type: .review, at: second, id: model, rating: .easy)])
            let reviewed = try Learning(index, at: second)
            var point = try #require(reviewed.points[model])
            let days = try #require(point.intervalDays)
            #expect(days >= 21 && point.mastery == .mastered)
            let due = Calendar.current.date(byAdding: .day, value: days, to: second)!
            let later = try Learning(index, at: due)
            #expect(later.day == point.due && later.points[model]?.mastery == .mastered)
            #expect(later.points[model]?.intervalDays == days)
            point.intervalDays = 20
            #expect(point.mastery == .learning)
            point.intervalDays = 21
            #expect(point.mastery == .mastered)
        }
    }

    @Test func overviewCountsMergedHistoryAndNaturalDaysAcrossMonths() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let empty = try Learning(index, at: start).overview()
            #expect(empty.recentDays == 0 && empty.days.allSatisfy { $0.count == 0 })
            #expect(empty.overdue == 0 && empty.due.map(\.count) == Array(repeating: 0, count: 7))
            #expect((0...7).map { Learning.Day(date: start, count: $0).level } == [0, 1, 2, 2, 3, 3, 4, 4])

            let today = start + 2 * 86400
            let ids = try Learning(index, at: start).points.keys.filter { $0 != model }.sorted()
            try #require(ids.count >= 2)
            let day = localDay(today)
            let article = PlannedReading(at: today, path: "llm/wiki/模型 A.md", day: day, reason: "", action: .done)
            let missing = PlannedReading(at: today, path: "llm/wiki/失效.md", day: day, reason: "", action: .done)
            try index.workspace.appendLog([
                PointEvent(type: .learn, at: today - 7 * 86400, id: "更早"),
                PointEvent(type: .learn, at: start, id: ids[0]),
                PointEvent(type: .learn, at: start + 86400, id: ids[1])
            ])
            try index.workspace.appendLog([article, missing, missing,
                PointEvent(type: .learn, at: today, id: model),
                PointEvent(type: .learn, at: today, id: model),
                PointEvent(type: .learn, at: today, id: "缺失的知识点")
            ])
            let study = try Learning(index, at: today, preview: false)
            var calendar = Calendar.current
            calendar.firstWeekday = 2
            let data = study.overview(calendar: calendar)
            #expect(calendar.component(.weekday, from: data.days[0].date) == 2)
            #expect(data.days.last?.id == "2027-01-01")
            #expect(data.days.suffix(3).map(\.count) == [1, 1, 3] && data.recentDays == 3)
            #expect(Set(study.completed(on: day)) == [.reading(missing.path), .point(model), .point("缺失的知识点")])
            #expect(data.overdue == 1 && data.due.map(\.count) == [2, 1, 0, 0, 0, 0, 0])
            #expect(data.due.last?.id == "2027-01-07")
            #expect(try Learning(index, at: start).overview().due[2].id == "2027-01-01")
        }
    }

    @Test(arguments: Learning.Grade.allCases)
    func nextReviewAgreesWithRecordedGrade(_ grade: Learning.Grade) throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            try Learning(index, at: start).learn([model], at: start)
            for (offset, rating) in [(1, Learning.Grade.again), (2, grade)] {
                let at = start + Double(offset) * 86400
                try Learning(index, at: at).generate([model], at: at)
                let study = try Learning(index, at: at)
                let preview = study.nextReview(model, grade: rating, at: at + 1)
                try study.rate(model, grade: rating, at: at + 1)
                let actual = try Learning(index, at: at + 2).points[model]?.due
                #expect(actual == preview.due && preview.days >= 1)
                #expect(localDay(Calendar.current.date(byAdding: .day, value: preview.days, to: at)!) == actual)
                if rating == .again { #expect(preview.days == 1) }
            }
        }
    }

    @Test func undoRestoresTaskBudgetAndDueDateBeforeRelearning() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            try Learning(index, at: start).addToToday(model, at: start)
            let task = try Learning(index, at: start)
            let learned = start + 1.1234
            try task.learn([model], at: learned)
            try index.workspace.undoStudy(learned, at: start + 2)
            let before = try Learning(index, at: start + 1.5)
            #expect(before.spent > 0 && before.points[model]?.due != nil)
            #expect(try index.today(at: start + 1.5).items.map(\.done) == [true])
            let restored = try Learning(index, at: start + 2)
            #expect(restored.today.map(\.id) == [model] && restored.planned == task.planned)
            #expect(restored.points[model]?.due == nil && restored.spent == 0 && restored.history.isEmpty)
            #expect(try index.today(at: start + 2).items.map(\.done) == [false])
            try restored.learn([model], at: start + 3)
            let reopened = try Index(workspace: root, databaseURL: db)
            #expect(try Learning(reopened, at: start + 4).spent == before.spent)
            #expect(try reopened.today(at: start + 4).items.map(\.done) == [true])
        }
    }

    @Test func undoAppliesToLocalBatchAcrossMonthsAndKeepsMovesAndDecisions() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let workspace = index.workspace
            let end = start + 2 * 86400
            let local = PlannedReading(at: start, path: note, day: localDay(start), reason: "本机", action: .today)
            let remote = PlannedReading(at: start, path: "llm/notes/资料.md", day: localDay(start), reason: "其他设备", action: .today)
            try workspace.appendLog([remote, PointEvent(type: .today, at: start, id: "旧路径")])
            let file = try workspace.logFile(at: start)
            try FileManager.default.moveItem(at: file, to: file.deletingLastPathComponent().appendingPathComponent("second.jsonl"))
            try workspace.appendLog([local, PointEvent(type: .learn, at: start, id: model),
                                     PointEvent(type: .move, at: start + 0.0005, id: "", redirects: ["旧路径": model]),
                                     ReviewEvent(at: start, path: "决策", next: nil, conclusion: "保留", reason: nil)])
            try workspace.undoStudy(start, at: end)
            #expect(try WorkspaceLog(workspace, for: .reading, through: end - 1).reading.count == 2)
            #expect(try WorkspaceLog(workspace, for: .reading, through: end).reading.map(\.reason) == ["其他设备"])
            let log = try WorkspaceLog(workspace, for: .study)
            #expect(log.points.map(\.id) == [model])
            #expect(log.points.first?.type == .today && log.reading.map(\.path) == [remote.path])
            #expect(try WorkspaceLog(workspace, for: .decisions).reviews.map(\.conclusion) == ["保留"])
        }
    }

    @Test func undoDoesNotAffectLaterEventsInTheSameMillisecond() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let workspace = index.workspace
            try workspace.appendLog([PointEvent(type: .today, at: start, id: model)])
            try workspace.undoStudy(start, at: start + 0.0004)
            try workspace.appendLog([PointEvent(type: .today, at: start + 0.0007, id: model)])
            #expect(try index.today(at: start + 0.0005).items.isEmpty)
            #expect(try index.today(at: start + 1).items.map(\.done) == [false])
            #expect(try WorkspaceLog(workspace, for: .study).points.count == 1)
        }
    }

    @Test func todaySkipsHistoryWhenTheOnlyTaskWasUndone() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let workspace = index.workspace
            try workspace.appendLog([PointEvent(type: .today, at: start, id: model)])
            try workspace.undoStudy(start, at: start + 1)
            let file = try workspace.logFile(at: start)
            var lines = try Data(contentsOf: file)
            lines.append(Data(#"{"type":"point.review","at":1,"rating":false}"#.utf8))
            try lines.write(to: file)
            #expect(try index.today(at: start + 1).items.isEmpty)
            #expect(throws: DecodingError.self) { try index.today(at: start) }
        }
    }

    @Test func undoReadingAndGradeRestoresOnePendingReview() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            try Learning(index, at: start).learn([model], at: start)
            let date = start + 86400
            let preview = try Learning.recommendationPreview(index, at: date, minutes: 45)
            _ = try preview.add([.init(path: "llm/wiki/模型 A.md", reason: "重读")], day: preview.day, wish: nil, at: date)
            try Learning(index, at: date).generate([model], at: date + 1)
            let ready = try Learning(index, at: date + 1)
            try ready.rate(model, grade: .good, at: date + 2)
            try index.workspace.undoStudy(date + 2, at: date + 3)
            #expect(try index.today(at: date + 2).items.map(\.done) == [true])
            #expect(try index.today(at: date + 3).items.map(\.done) == [false])
            let undone = try Learning(index, at: date + 3)
            #expect(undone.spent == 0 && undone.planned == ready.planned)
            #expect(undone.reviews.first?.assignment?.reason == "重读")
            #expect(undone.points[model]?.due == ready.points[model]?.due)
            #expect(try ReadingPlan(index).items.map(\.action) == [.today])
        }
    }

    @Test func replayAndRecall() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            func day(_ days: Int) throws -> Learning {
                try Learning(index, at: start + Double(days * 86400))
            }
            let first = try day(0)
            #expect(first.points["cv-crack:skeleton"] != nil)
            #expect(first.points["artificial-intelligence:career/qbank.md#^q-cache"]?.line == 2)
            try first.confirm(first.material(note, finish: false), chosen: [model], at: start)
            try first.learn([model], at: start)
            try first.learn([model], at: start)
            let today = try day(0)
            #expect(today.history[today.day] == [model])
            #expect(today.topics["llm"] == 1)
            #expect(!today.selected.contains { $0.id == model })
            #expect(throws: FacetError.self) { try day(1).rate(model, grade: .again, at: start + 86400) }
            try day(1).generate([model], at: start + 86400)
            let tomorrow = try day(1)
            #expect(tomorrow.selected.first?.id == model)
            #expect(tomorrow.selected.first?.pins == [note])
            try tomorrow.rate(model, grade: .again, at: start + 86400)
            #expect(try day(1).selected.allSatisfy { $0.id != model })
            try day(4).generate([model], at: start + 4 * 86400)
            let later = try day(4)
            #expect(later.selected.filter { $0.id == model }.count == 1)
            #expect(later.selected.first?.forgot == true)
            try later.unpin(note, from: #require(later.points[model]), at: start + 4 * 86400)
            try later.rate(model, grade: .easy, at: start + 4 * 86400)
            let result = try day(5)
            let card = try #require(replay([(start + 86400, .again), (start + 4 * 86400, .easy)]))
            #expect(result.points[model]?.due == max(result.day, localDay(card.due)))
            #expect(result.points[model]?.pins.isEmpty == true)
            #expect(try day(12).topics.isEmpty)
        }
    }

    @Test func mixedLogReplaysOnlyRequestedKinds() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let file = try index.workspace.file(".facet/log/2026-12/old-mac.jsonl")
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("{".utf8).write(to: file.deletingLastPathComponent().appendingPathComponent(".temp.jsonl"))
            let article = "llm/notes/资料.md"
            let day = localDay(start)
            let millis = Int(start.timeIntervalSince1970 * 1000)
            let text = """
            {"type":"reading.plan","at":\(millis),"day":"\(day)","action":"add","reason":"重读","path":"\(article)"}
            {"type":"point.learn","at":\(millis),"id":"\(model)","minutes":7}
            {"type":"point.future","at":\(millis),"id":"other"}
            {"type":"point.pin","at":\(millis),"id":"\(model)","material":"\(note)"}
            {"type":"point.unpin","at":\(millis),"id":"\(model)","material":"\(note)"}
            {"type":"decision.review","at":\(millis)}
            """
            try text.write(to: file, atomically: true, encoding: .utf8)
            let preview = try Learning(index, at: start)
            let choice = try #require(preview.candidates.first { $0.path == article })
            try preview.generate([choice.id], at: start + 1)
            let study = try Learning(index, at: start + 1)
            #expect(study.history == [day: [model]])
            #expect(study.spent == 7)
            #expect(study.points[model]?.pins.isEmpty == true)
            #expect(study.reading.map(\.path) == [article])
            #expect(throws: DecodingError.self) { try index.workspace.reviews() }

            try (text + "\n" + #"{"type":"point.learn"}"#).write(to: file, atomically: true, encoding: .utf8)
            #expect(try index.today(at: start + 1).items.map(\.text) == ["[[\(article)]]"])
            #expect(throws: DecodingError.self) { try Learning(index, at: start) }
        }
    }

    @Test func readingMovesRespectLogOrderWhenTimestampsTie() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let original = "llm/notes/资料.md"
            let day = localDay(start)
            let time = Int(start.timeIntervalSince1970 * 1000)
            let file = try index.workspace.file(".facet/log/2026-12/mac.jsonl")
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let first = try index.workspace.file(".facet/log/2026-12/desktop.jsonl")
            let earlier = """
            {"type":"reading.plan","at":\(time),"path":"llm/notes/草稿.md","day":"\(day)","reason":"旧笔记","action":"done","minutes":8}
            {"type":"point.move","at":\(time),"id":"","physical":{"llm/notes/草稿.md":"\(original)"}}
            """
            try earlier.write(to: first, atomically: true, encoding: .utf8)
            let events = """
            {"type":"point.move","at":\(time),"id":"","physical":{"\(original)":"\(note)"}}
            {"type":"reading.plan","at":\(time),"path":"\(original)","day":"\(day)","reason":"新笔记","action":"today","minutes":5}
            """
            try events.write(to: file, atomically: true, encoding: .utf8)
            let plan = try ReadingPlan(index)
            #expect(plan.latest[note]?.reason == "旧笔记")
            #expect(plan.latest[original]?.reason == "新笔记")
            let study = try Learning(index, at: start)
            #expect(study.spent == 8 && study.planned == 5)
            let items = try index.today(at: start).items
            #expect(items.map(\.text) == ["[[\(note)]]", "[[\(original)]]"])
            #expect(items.map(\.done) == [true, false])
        }
    }

    @Test func todayIgnoresUnrelatedPointDetails() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, scope: "llm", databaseURL: db)
            let file = try index.workspace.file(".facet/log/2026-12/mac.jsonl")
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let time = Int(start.timeIntervalSince1970 * 1000)
            let events = """
            {"type":"point.backlog","id":"\(model)","at":\(time)}
            {"type":"point.today","id":"\(model)","at":\(time)}
            {"type":"point.today","id":"agent:wiki/工具.md","at":\(time)}
            {"type":"point.plan","at":\(time),"id":"\(model)","advice":false}
            {"type":"point.learn","id":"\(model)","at":\(time + 1000)}
            """
            try events.write(to: file, atomically: true, encoding: .utf8)
            #expect(try index.today(at: start).items.map(\.done) == [false])
            let items = try index.today(at: start + 1).items
            #expect(items.map(\.text) == ["[[llm/wiki/模型 A.md]]"])
            #expect(items.map(\.done) == [true])
            #expect(throws: DecodingError.self) { try Learning(index, at: start) }
        }
    }

    @Test func movePreservesPointsAndPins() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let study = try Learning(index)
            let stable = "cv-crack:skeleton"
            try study.confirm(study.material(note, finish: false), chosen: [model, stable])
            try study.learn([model])
            let oldSheet = try Learning(index).material(note, finish: false)
            #expect(oldSheet.initial == [model, stable])
            _ = try index.move([("llm/wiki/模型 A.md", "llm/wiki/改名.md"), (note, "agent/wiki/新工具.md")], apply: true)
            let next = try Index(workspace: root, databaseURL: db)
            let result = try Learning(next)
            #expect(result.history[study.day] == ["llm:wiki/改名.md"])
            #expect(result.points["llm:wiki/改名.md"]?.pins == ["agent/wiki/新工具.md"])
            #expect(result.points[stable]?.pins == ["agent/wiki/新工具.md"])
            #expect(throws: FacetError.self) { try result.confirm(oldSheet, chosen: [model]) }
            #expect(result.plan.lastWrite == nil)
        }
    }

    @Test func redirectsOnlyAffectEarlierEvents() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let old = "llm:wiki/原名.md", middle = "llm:wiki/中间.md"
            let events: [PointEvent] = [
                .init(type: .learn, at: start, id: old, minutes: 8),
                .init(type: .pin, at: start, id: old, material: "agent/旧资料.md"),
                .init(type: .move, at: start + 1, id: "", redirects: [old: middle, "agent/旧资料.md": note]),
                .init(type: .learn, at: start + 2, id: old, minutes: 5),
                .init(type: .move, at: start + 3, id: "", redirects: [middle: model]),
            ]
            try index.workspace.appendLog(events)
            let during = try Learning(index, at: start + 2)
            #expect(during.history[during.day] == [middle, old])
            let after = try Learning(index, at: start + 4)
            #expect(after.history[after.day] == [model, old])
            #expect(after.points[model]?.pins == [note])
            #expect(after.spent == 13)
        }
    }

    @Test func movingCardsKeepsStableIDsAndBlockAnchors() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let study = try Learning(index)
            try study.learn(["cv-crack:skeleton", "artificial-intelligence:career/qbank.md#^q-cache",
                             "artificial-intelligence:career/pbank.md#^p-speed"])
            _ = try index.move([("computer-vision/wiki/segmentation/骨架化.md", "new/wiki/别名.md"),
                                ("artificial-intelligence/career", "career")], apply: true)
            let next = try Index(workspace: root, databaseURL: db)
            let updated = try Learning(next)
            let ids: Set<String> = ["new:skeleton", "career:qbank.md#^q-cache", "career:pbank.md#^p-speed"]
            #expect(updated.history[study.day] == ids)
            #expect(ids.isSubset(of: Set(try next.list(filter: "cards").compactMap(\.id))))
            #expect(ids.allSatisfy { updated.points[$0]?.due != nil })
        }
    }

    @Test func confirmedAdviceAcrossDevices() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let study = try Learning(index, at: start)
            let ids = study.advicePoints.map(\.id)
            let first = try #require(ids.first)
            func advice(_ question: String) -> StudyAdvice {
                StudyAdvice(items: [.init(ids: ids, materials: [], keyPoints: ["重点"], question: question, reason: "复习")])
            }
            #expect(throws: FacetError.self) { try study.confirm(study.proposal(StudyAdvice(items: [])), at: start) }
            #expect(throws: FacetError.self) { try study.confirm(study.proposal(advice("过期")), at: start + 86400) }
            try study.confirm(study.proposal(advice("初稿")), at: start)
            let folder = root.appendingPathComponent(".facet/log/2026-12")
            try FileManager.default.moveItem(at: folder.appendingPathComponent(Workspace.logDevice + ".jsonl"),
                                             to: folder.appendingPathComponent("other.jsonl"))
            let restored = try Learning(index, at: start)
            #expect(restored.selected.isEmpty && !restored.advicePoints.isEmpty)
            #expect(restored.advicePoints.allSatisfy { $0.advice?.question == "初稿" && $0.advice?.keyPoints == ["重点"] })
            try restored.confirm(restored.proposal(advice("新题")), at: start + 1)
            let merged = try Learning(index, at: start + 2)
            #expect(merged.points[first]?.advice?.question == "新题")
            #expect(merged.history == study.history && merged.spent == study.spent)
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 2)
            let next = try Learning(index, at: start + 86400)
            #expect(next.points[first]?.advice == nil)
        }
    }

    @Test func adviceValidation() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            try Learning(index, at: start).learn([model], at: start)
            let study = try Learning(index, at: start + 86400, minutes: 5)
            #expect(try study.studyPrompt().contains("核心理解"))
            let valid = StudyAdvice.Group(ids: [model], materials: ["llm/wiki/模型 A.md"], keyPoints: ["核心"], question: "是什么", reason: "复习")
            try StudyAdvice(items: [valid]).validate(study)
            #expect(throws: FacetError.self) { try StudyAdvice(items: []).validate(study) }
            #expect(throws: FacetError.self) { try StudyAdvice(items: [valid, valid]).validate(study) }
            for (id, path) in [("unknown", note), (model, "../outside.md"), (model, note)] {
                let item = StudyAdvice.Group(ids: [id], materials: [path], keyPoints: ["核心"], question: "是什么", reason: "复习")
                #expect(throws: FacetError.self) { try StudyAdvice(items: [item]).validate(study) }
            }
        }
    }

    @Test func offlineReviewRequiresAGradeEvenAfterRereading() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            try Learning(index, at: start).learn([model], at: start)
            let date = start + 86400
            let box = try Learning(index, at: date, preview: false)
            #expect(box.candidates.filter(\.recommended).map(\.id) == [model])
            try box.generate([model], at: date)
            let today = try Learning(index, at: date, preview: false)
            let read = try today.material("llm/wiki/模型 A.md", finish: true)
            #expect(!read.initial.contains(model))
            try today.confirm(read, chosen: [model], at: date + 1)
            try index.workspace.appendLog([PointEvent(type: .learn, at: date + 2, id: model, minutes: 8)])
            let stillDue = try Learning(index, at: date + 2, preview: false)
            #expect(stillDue.spent == 0 && stillDue.planned == today.planned)
            #expect(stillDue.history[stillDue.day] == nil && stillDue.reviews.map(\.id) == [model])
            #expect(try index.today(at: date + 2).items.map(\.done) == [false])
            try stillDue.rate(model, grade: .good, at: date + 3)
            let graded = try Learning(index, at: date + 3, preview: false)
            #expect(graded.spent == today.planned && graded.planned == 0)
            #expect(graded.history[graded.day] == [model] && graded.readingHistory.isEmpty)
            #expect(try index.today(at: date + 3).items.map(\.done) == [true])
            let paper = PlannedReading(at: date + 4, path: read.id, day: graded.day, reason: "另一台设备读完",
                                       action: .done, minutes: 8)
            try index.workspace.appendLog([paper])
            let merged = try Learning(index, at: date + 4, preview: false)
            #expect(merged.spent == 8 && merged.readingHistory.isEmpty)
            #expect(try index.today(at: date + 4).items.map(\.done) == [true])
        }
    }

    @Test func readingAndFocusFollowPhysicalFolderMoves() throws {
        try withWorkspace { root, db in
            let original = "computer-vision/wiki/segmentation/骨架化.md"
            let index = try Index(workspace: root, databaseURL: db)
            let day = localDay(.now)
            try index.workspace.saveFocus(["cv-crack:skeleton", "cv-crack/wiki/segmentation/骨架化.md"])
            try index.workspace.appendLog([PlannedReading(at: .now, path: original, day: day, reason: "复习", action: .today, minutes: 8)])
            _ = try index.move([(original, "llm/wiki/新笔记.md")], apply: true)
            try Data("# 新资料".utf8).write(to: root.appendingPathComponent(original))
            let next = try Index(workspace: root, databaseURL: db)
            let updated = try Learning(next)
            #expect(updated.selected.map(\.id) == ["llm:skeleton"])
            #expect(updated.planned == 8)
            #expect(try next.workspace.focus() == ["llm:skeleton", "llm/wiki/新笔记.md"])
            #expect(try next.today().items.map(\.text) == ["[[llm/wiki/新笔记.md]]"])
            #expect(try ReadingPlan(next).latest[original] == nil)
        }
    }

    @Test func careerCardsAndWeekOfReviews() throws {
        try withWorkspace { root, db in
            let jd = "artificial-intelligence/career/公司 JD.md"
            try Data("# 开发岗位\n[[qbank#^q-cache]]".utf8).write(to: root.appendingPathComponent(jd))
            let index = try Index(workspace: root, databaseURL: db)
            let first = try Learning(index, at: start)
            let q = try #require(first.points["artificial-intelligence:career/qbank.md#^q-cache"])
            let p = try #require(first.points["artificial-intelligence:career/pbank.md#^p-speed"])
            #expect(q.knowledge && q.career && p.career)
            #expect(q.related.contains(jd))
            #expect(first.points["artificial-intelligence:career/qbank.md#^q-prefill"]?.related.contains(jd) == false)
            #expect(first.careerNotes.contains(jd))
            let answer = try index.excerpt(q)
            #expect(answer.text.contains("注意力机制") && answer.path.hasSuffix("/注意力.md"))
            #expect(try index.excerpt(p).text.contains("缓存"))
            #expect(try index.read(p.path, line: p.answerLine).markdown.contains("多轮对话"))
            let request = try first.material(q.path, finish: true, pointID: q.id)
            try first.addToToday(q.id, at: start)
            try Learning(index, at: start).confirm(request, chosen: [q.id], at: start)
            for day in 1...7 {
                let date = Calendar.current.date(byAdding: .day, value: day, to: start)!
                let preview = try Learning(index, at: date, minutes: 5)
                #expect(throws: FacetError.self) { try preview.confirm(request, chosen: [q.id], at: date) }
                #expect(preview.candidates.filter { $0.id == q.id }.count == 1)
                try preview.generate([q.id], at: date)
                let selected = try Learning(index, at: date, minutes: 5)
                try selected.rate(q.id, grade: .again, at: date)
                let after = try Learning(index, at: date, minutes: 5)
                #expect(after.history.count == day + 1)
                #expect(after.spent == selected.planned && after.planned == 0)
                #expect(try index.today(at: date).items.map(\.done) == [true])
            }
        }
    }

    @Test func crossLibraryMoveCannotMergeTwoCardHistories() throws {
        try withWorkspace { root, db in
            let local = "llm/wiki/本地.md"
            let other = "agent/wiki/其他.md"
            let ordinary = "llm/notes/未制卡.md"
            for path in [local, other, ordinary] {
                try Data("---\nid: shared\n---\n# 样本".utf8).write(to: root.appendingPathComponent(path))
            }
            let index = try Index(workspace: root, databaseURL: db)
            let before = try Learning(index)
            try before.learn(["llm:shared"])
            let moves = [(local, "agent/wiki/改名.md")]
            #expect(throws: FacetError.self) { try index.move(moves) }
            #expect(throws: FacetError.self) { try index.move(moves, apply: true) }
            #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(local).path))
            let after = try Learning(index)
            #expect(after.points["llm:shared"]?.due != nil && after.points["agent:shared"]?.due == nil)
            _ = try index.move([(ordinary, "new/wiki/新增.md")], apply: true)
            let updated = try Learning(Index(workspace: root, databaseURL: db))
            #expect(updated.points["llm:shared"]?.due != nil)
            #expect(try #require(updated.points["new:shared"]).due == nil)
        }
    }
}
