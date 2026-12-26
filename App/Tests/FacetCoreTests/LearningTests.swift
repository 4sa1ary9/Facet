import Foundation
import Testing
@testable import FacetCore

private let start = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 12))!
private let model = "llm:wiki/模型 A.md"
private let note = "agent/wiki/工具.md"

@Suite(.serialized)
struct LearningTests {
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

    @Test func onlyExplicitChoicesBecomeTasks() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let first = try Learning(index, at: start)
            let later = start + 9 * 86400
            let preview = try Learning(index, at: later)
            #expect(preview.candidates.map(\.id) == first.candidates.map(\.id))
            #expect(preview.selected.isEmpty && preview.reading.isEmpty && preview.planned == 0)
            #expect(try index.today(at: later).items.isEmpty)
            let selected = try #require(preview.candidates.first)
            try #require(preview.candidates.count > 1)
            #expect(throws: FacetError.self) { try first.generate([selected.id], at: later) }
            #expect(throws: FacetError.self) { try preview.generate([selected.id, "unknown"], at: later) }
            #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(".facet/log").path))

            try preview.generate([selected.id], at: later)
            let today = try Learning(index, at: later, minutes: 5)
            #expect(today.selected.map(\.id) == [selected.id])
            #expect(today.planned == selected.minutes && today.spent == 0 && today.history.isEmpty)
            #expect(!today.candidates.contains { $0.id == selected.id })
            #expect(try index.today(at: later).items.map(\.done) == [false])
            #expect(throws: FacetError.self) { try today.generate([selected.id], at: later) }
            let next = later + 3 * 86400
            let skipped = try Learning(index, at: next)
            #expect(skipped.selected.isEmpty && skipped.history.isEmpty)
            #expect(skipped.candidates.first?.id == selected.id)
            #expect(skipped.candidates.filter { $0.id == selected.id }.count == 1)
            #expect(try index.today(at: next).items.isEmpty)
            try skipped.generate([selected.id], at: next)
            let again = try Learning(index, at: next)
            let scheduled = try #require(again.today.first { $0.id == selected.id })
            try again.returnToCandidates(scheduled, at: next + 1)
            #expect(throws: FacetError.self) { try Learning(index, at: next + 1).returnToCandidates(scheduled, at: next + 1) }
            #expect(try index.today(at: next + 1).items.isEmpty)
            try Learning(index, at: next + 1).generate([selected.id], at: next + 2)
            try Learning(index, at: next + 2).learn([selected.id], at: next + 3)
            #expect(try index.today(at: next + 3).items.map(\.done) == [true])
            #expect(try Learning(index, at: next + 3).selected.isEmpty)
        }
    }

    @Test func nextReadingWaitsForItsSubjectAndSurvivesSkippedDays() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let path = "llm/notes/资料.md"
            var plan = try ReadingPlan(index)
            try plan.readNext(path, at: start)
            #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(".facet/plans").path))
            let next = start + 86400
            let other = try Learning(index, at: next, minutes: 5)
            #expect(!other.candidates.contains { $0.path == path })
            #expect(try index.today(at: next).items.isEmpty)
            let date = start + 6 * 86400
            let preview = try Learning(index, at: date, minutes: 120)
            #expect(preview.candidates.contains { $0.id == model })
            let article = try #require(preview.candidates.first { $0.path == path })
            let later = try Learning(index, at: date + 86400, minutes: 120)
            #expect(later.candidates.map(\.id) == preview.candidates.map(\.id))
            #expect(later.planned == 0 && later.history.isEmpty)
            try later.generate([article.id], at: date + 86400)
            let confirmed = try Learning(index, at: date + 86400)
            #expect(confirmed.selected.isEmpty && confirmed.reading.map(\.path) == [path])
            let missed = try Learning(index, at: date + 2 * 86400)
            #expect(missed.reading.isEmpty && missed.candidates.first?.id == article.id)
        }
    }

    @Test(arguments: [false, true])
    func learningRejectsAReplacedQuestionBeforeAndAfterIndexRefresh(reindex: Bool) throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let id = "artificial-intelligence:career/qbank.md#^q-cache"
            let initial = try Learning(index, at: start)
            let other = try initial.material(note, finish: true)
            #expect(other.choices(matching: "推理开销", chosen: []).contains { $0.id == id })
            #expect(other.choices(matching: "模型 A", chosen: []).contains { $0.id == model })
            try initial.addToToday(id, at: start)
            let first = try Learning(index, at: start)
            let task = try #require(first.today.first { $0.id == id })
            let request = try first.material(task.path, finish: true, pointID: id)
            let reference = try first.material(note, finish: false)
            let file = try index.document(task.path).url
            let original = try String(contentsOf: file, encoding: .utf8)
            try original.replacing("如何减少推理开销？", with: "什么是量化推理？")
                .write(to: file, atomically: true, encoding: .utf8)
            let latest = try reindex ? Index(workspace: root, databaseURL: db) : index
            let current = try Learning(latest, at: start + 1)
            #expect((current.points[id]?.title != task.point?.title) == reindex)
            #expect(request.choices(matching: "", chosen: [id]).first?.title == task.point?.title)
            #expect(throws: FacetError.self) { try current.complete(task, at: start + 1) }
            #expect(throws: FacetError.self) { try current.confirm(request, chosen: [id], at: start + 1) }
            #expect(throws: FacetError.self) { try current.confirm(reference, chosen: [id], at: start + 1) }
            #expect(current.plan.lastWrite == nil)
            #expect(try Learning(latest, at: start + 2).history[current.day] == nil)

            let currentTask = try #require(current.today.first { $0.id == id })
            try current.returnToCandidates(currentTask, at: start + 3)
            let unassigned = try Learning(latest, at: start + 4)
            #expect(throws: FacetError.self) { try unassigned.confirm(other, chosen: [id, model], at: start + 4) }
            #expect(unassigned.plan.lastWrite == nil)
        }
    }

    @Test func missingMaterialCannotBeAttachedButCanBeDetached() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let initial = try Learning(index, at: start)
            try initial.confirm(initial.material(note, finish: false), chosen: [model], at: start)
            let study = try Learning(index, at: start + 1)
            let request = try study.material(note, finish: false)
            try FileManager.default.removeItem(at: index.document(note).url)
            #expect(throws: FacetError.self) {
                try study.confirm(request, chosen: [model, "cv-crack:skeleton"], at: start + 2)
            }
            #expect(study.plan.lastWrite == nil)
            let latest = try Index(workspace: root, databaseURL: db)
            try Learning(latest, at: start + 3).confirm(request, chosen: [], at: start + 3)
            #expect(try Learning(latest, at: start + 4).points[model]?.pins.isEmpty == true)
        }
    }

    @Test func learningAndHighlightsFollowTheFirstVisibleLibrary() throws {
        try withWorkspace { root, db in
            let config = root.appendingPathComponent(".facet/workspace.json")
            try FileManager.default.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
            let file = "agent/wiki/工具.md", pdf = "agent/wiki/资料.pdf"
            try Data().write(to: root.appendingPathComponent(pdf))
            try Data("# 摘录".utf8).write(to: root.appendingPathComponent("agent/wiki/摘录.md"))
            let parent = #"{"path":"agent"}"#, child = #"{"path":"agent/wiki","id":"topics"}"#
            let noteMark = UUID(), pdfMark = UUID()
            let card = "agent:wiki/工具.md"
            try Workspace(root).appendLog([
                PointEvent(type: .today, at: start, id: card),
                PointEvent(type: .pin, at: start, id: card, material: "topics/摘录.md"),
                PointEvent(type: .learn, at: start, id: "agent:wiki/摘录.md"),
                PointEvent(type: .relate, at: start, id: "topics/工具.md", material: "topics/摘录.md"),
                HighlightEvent(type: .add, at: start, id: noteMark, path: file, offset: 2, quote: "工具", prefix: "", suffix: ""),
                HighlightEvent(type: .add, at: start, id: pdfMark, path: pdf, page: 1, offset: 0, quote: "原文", prefix: "", suffix: "")
            ])
            func check(_ libraries: [String], scope: String? = nil, prefix: String) throws {
                try Data(#"{"libraries":[\#(libraries.joined(separator: ","))]}"#.utf8).write(to: config)
                let index = try Index(workspace: root, scope: scope, databaseURL: db)
                let study = try Learning(index, at: start + 1, preview: false)
                #expect(study.plan.targets[file] == prefix + "工具.md")
                #expect(study.marks[noteMark]?.path == prefix + "工具.md")
                #expect(study.marks[pdfMark]?.path == prefix + "资料.pdf")
                let inWiki = prefix == "agent/wiki/"
                #expect((study.points[card] != nil) == inWiki)
                if inWiki, scope == nil {
                    #expect(study.points[card]?.pins == ["agent/wiki/摘录.md"])
                    let request = try study.material("topics/摘录.md", finish: false)
                    #expect(request.preselected == [card])
                    let peer = try #require(study.relatedTasks[card]?.first)
                    #expect(peer.path == "agent/wiki/摘录.md")
                    try study.separate(peer, from: #require(study.activeTask(for: file)), at: start + 2)
                    try study.confirm(request, chosen: [], at: start + 3)
                    let updated = try Learning(index, at: start + 4, preview: false)
                    #expect(updated.points[card]?.pins.isEmpty == true && updated.relatedTasks.isEmpty)
                    try FileManager.default.removeItem(at: root.appendingPathComponent("agent/wiki/摘录.md"))
                    let reopened = try Learning(Index(workspace: root, databaseURL: db), at: start + 5)
                    #expect(reopened.points[card]?.pins.isEmpty == true)
                }
                #expect(try index.today(at: start + 1).items.map(\.text) == (inWiki ? ["[[\(file)]]"] : []))
            }
            let llm = #"{"path":"llm"}"#
            try check([parent, child, llm], prefix: "agent/wiki/")
            let previous = try Learning(Index(workspace: root, databaseURL: db), at: start + 6)
            let task = try #require(previous.today.first { $0.id == card })
            let request = try previous.material(file, finish: false)
            try check([child, parent, llm], prefix: "topics/")
            #expect(throws: FacetError.self) { try previous.complete(task, at: start + 7) }
            #expect(previous.plan.lastWrite == nil)
            let reordered = try Learning(Index(workspace: root, databaseURL: db), at: start + 8)
            try reordered.confirm(reordered.material(file, finish: false), chosen: [model], at: start + 8)
            let pinned = try Learning(reordered.index, at: start + 9)
            #expect(pinned.points[model]?.pins == ["topics/工具.md"])
            #expect(throws: FacetError.self) { try pinned.confirm(request, chosen: [model], at: start + 9) }
            #expect(pinned.plan.lastWrite == nil)
            try check([parent, child], scope: "topics", prefix: "topics/")
            try check([child, parent], scope: "agent", prefix: "agent/wiki/")
        }
    }

    @Test func changingTheRootOfAnExistingLibraryInvalidatesOpenStudyActions() throws {
        try withWorkspace { root, db in
            let config = root.appendingPathComponent(".facet/workspace.json")
            try FileManager.default.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: root.appendingPathComponent("llm"), to: root.appendingPathComponent("second"))
            func bind(_ folder: String) throws {
                try Data(#"{"libraries":[{"path":"\#(folder)","id":"llm"},{"path":"agent"}]}"#.utf8).write(to: config)
            }
            try bind("llm")
            let index = try Index(workspace: root, databaseURL: db)
            var plan = try ReadingPlan(index)
            try plan.offer("llm/notes/资料.md", at: start)
            let study = try Learning(index, at: start)
            let article = try #require(study.candidates.first { $0.path == "llm/notes/资料.md" })
            #expect(try index.excerpt(article, readingLine: nil).path == article.path)
            let pinned = try study.material(note, finish: false)
            let material = try study.material("llm/wiki/模型 A.md", finish: false)
            try study.learn([model], at: start)
            let next = start + 86400
            try Learning(index, at: next).generate([model], at: next)
            let before = try Learning(index, at: next)
            let point = try #require(before.reviews.first { $0.id == model })
            try bind("second")
            #expect(throws: FacetError.self) {
                try before.finishDocument("llm/notes/资料.md", status: .unplanned, at: next)
            }
            #expect(before.plan.lastWrite == nil)
            for snapshot in [index, try Index(workspace: root, databaseURL: db)] {
                let current = try Learning(snapshot, at: next)
                #expect(throws: FacetError.self) { try snapshot.excerpt(article, readingLine: nil) }
                #expect(throws: FacetError.self) { try current.confirm(pinned, chosen: [model], at: next) }
                #expect(throws: FacetError.self) { try current.confirm(material, chosen: ["agent:wiki/工具.md"], at: next) }
                #expect(throws: (any Error).self) { try current.complete(StudyTask(point: point), grade: .good, at: next) }
                #expect(current.plan.lastWrite == nil)
            }
        }
    }

    @Test func changesToCardRulesInvalidateOpenStudyActions() throws {
        try withWorkspace { root, db in
            let file = root.appendingPathComponent("llm/facet.yaml")
            let index = try Index(workspace: root, databaseURL: db)
            try Learning(index, at: start).addToToday(model, at: start)
            let initial = try Learning(index, at: start)
            let task = try #require(initial.today.first { $0.id == model })
            let request = try initial.material(task.path, finish: true, pointID: model)
            let alternate = "facet: 1\ncards:\n  - {from: wiki, back: 另一节}\n"
            for config in ["facet: 1\ncards: []\n", "facet: 1\nid: renamed\n", alternate] {
                try Data(config.utf8).write(to: file)
                #expect(throws: FacetError.self) { try initial.confirm(request, chosen: [model], at: start + 1) }
                #expect(initial.plan.lastWrite == nil)
            }
            let changed = try Learning(Index(workspace: root, databaseURL: db), at: start + 2)
            #expect(changed.points[model]?.back == "另一节")
            #expect(throws: FacetError.self) { try changed.confirm(request, chosen: [model], at: start + 2) }
            #expect(throws: FacetError.self) { try changed.complete(task, at: start + 2) }
            #expect(changed.plan.lastWrite == nil)

            try FileManager.default.removeItem(at: file)
            try initial.complete(task, at: start + 3)
            let next = start + 86400
            try Learning(index, at: next).generate([model], at: next)
            let study = try Learning(index, at: next)
            let point = try #require(study.reviews.first { $0.id == model })
            try Data(alternate.utf8).write(to: file)
            #expect(throws: ReviewSourceError.self) { try study.complete(StudyTask(point: point), grade: .good, at: next + 1) }
            #expect(study.plan.lastWrite == nil)
            let refreshed = try Learning(Index(workspace: root, databaseURL: db), at: next + 2)
            #expect(!refreshed.containsReview(point))
            try FileManager.default.removeItem(at: file)
            try study.complete(StudyTask(point: point), grade: .good, at: next + 3)
            #expect(try Learning(index, at: next + 4).reviews.isEmpty)
        }
    }

    @Test func changedCardRulesCanMakeAnotherNoteClaimTheSameID() throws {
        try withWorkspace { root, db in
            let original = "llm/wiki/原始.md", other = "llm/notes/副本.md"
            let id = "llm:stable"
            for path in [original, other] {
                try Data("---\nid: stable\n---\n# 题目".utf8).write(to: root.appendingPathComponent(path))
            }
            let study = try Learning(Index(workspace: root, databaseURL: db), at: start)
            #expect(study.points[id]?.path == original)
            let config = "facet: 1\ncards:\n  - {from: wiki, back: 核心理解}\n  - {from: notes, back: 核心理解}\n"
            try Data(config.utf8).write(to: root.appendingPathComponent("llm/facet.yaml"))
            #expect(throws: FacetError.self) { try study.learn([id], at: start) }
            #expect(study.plan.lastWrite == nil)
            let latest = try Learning(Index(workspace: root, databaseURL: db), at: start)
            #expect(latest.conflicts[id] == [original, other])
        }
    }

    @Test func studyAnswersLocateCurrentHeadingsBlocksAndLinksBeforeReindexing() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let study = try Learning(index, at: start)
            let page = try #require(study.points[model])
            let question = try #require(study.points["artificial-intelligence:career/qbank.md#^q-cache"])
            let project = try #require(study.points["artificial-intelligence:career/pbank.md#^p-speed"])
            let updated = "# 模型 A\n## 其他\n无关\n## 核心理解\n新答案\n## 延伸\n延伸材料 ^detail\n"
            try Data(updated.utf8).write(to: page.file)
            let preview = try index.excerpt(StudyTask(point: page), readingLine: nil)
            #expect(preview.line == 3 && preview.text == "新答案" && !preview.truncated)

            let linked = "artificial-intelligence/wiki/注意力.md"
            let answer = "# 注意力\n## 其他\n无关\n## 核心理解\n引用答案\n"
            try Data(answer.utf8).write(to: root.appendingPathComponent(linked))
            let first = try index.excerpt(question)
            #expect(first.path == linked && first.line == 3 && first.text.contains("引用答案"))
            try FileManager.default.removeItem(at: root.appendingPathComponent(linked))
            let second = try index.excerpt(question)
            #expect(second.path == project.path && second.text.contains("缓存"))
            try study.addToToday(question.id, at: start)
            let selected = try Learning(index, at: start + 1)
            let bank = try String(contentsOf: question.file, encoding: .utf8)
            for (anchor, line) in [("延伸", 5), ("^detail", 6)] {
                let change = bank.replacing("注意力#核心理解", with: "@llm/wiki/模型 A#" + anchor)
                try Data(change.utf8).write(to: question.file)
                let result = try index.excerpt(StudyTask(point: question), readingLine: nil)
                #expect(result.path == page.path && result.line == line && result.text.contains("延伸材料"))
                let prompt = try index.studyPrompt(selected)
                #expect(prompt.contains("模型 A#" + anchor) && !prompt.contains("延伸材料"))
            }
            let text = try String(contentsOf: project.file, encoding: .utf8)
            try Data(("\n\n" + text).utf8).write(to: project.file)
            let moved = try index.excerpt(project)
            #expect(moved.line == 4 && moved.text.contains("缓存"))
        }
    }

    @Test func studyPromptChecksQuestionsAndPinnedFilesBeforeReading() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let initial = try Learning(index, at: start)
            let id = "artificial-intelligence:career/qbank.md#^q-cache"
            let point = try #require(initial.points[id])
            try initial.confirm(initial.material(note, finish: false), chosen: [id], at: start)
            try initial.addToToday(id, at: start + 1)
            let study = try Learning(index, at: start + 2)
            #expect(try index.studyPrompt(study).contains("工具"))
            let original = try String(contentsOf: point.file, encoding: .utf8)
            try Data(original.replacing("如何减少推理开销？", with: "另一题？").utf8).write(to: point.file)
            #expect(throws: FacetError.self) { try index.studyPrompt(study) }
            try Data(original.utf8).write(to: point.file)
            let config = root.appendingPathComponent(".facet/workspace.json")
            try Data(#"{"libraries":[{"path":"artificial-intelligence"},{"path":"llm","id":"agent"}]}"#.utf8).write(to: config)
            #expect(throws: FacetError.self) { try index.studyPrompt(study) }
        }
    }

    @Test func gradingRechecksTheQuestionBeforeTheWatcherRefreshes() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let id = "artificial-intelligence:career/qbank.md#^q-cache"
            let next = start + 86400
            try Learning(index, at: start).learn([id], at: start)
            try Learning(index, at: next).generate([id], at: next)
            let study = try Learning(index, at: next)
            let point = try #require(study.reviews.first { $0.id == id })
            let file = try index.document(point.path).url
            let original = try String(contentsOf: file, encoding: .utf8)
            for changed in [original.replacing("如何减少推理开销？", with: "什么是推理？"),
                            original + "\n\n3. 重用旧题 ID？ ^q-cache\n"] {
                try changed.write(to: file, atomically: true, encoding: .utf8)
                #expect(throws: ReviewSourceError.self) {
                    try study.complete(StudyTask(point: point), grade: .good, at: next + 1)
                }
                #expect(study.plan.lastWrite == nil)
            }
            try original.write(to: file, atomically: true, encoding: .utf8)
            try study.complete(StudyTask(point: point), grade: .good, at: next + 2)
            #expect(try Learning(index, at: next + 3).reviews.isEmpty)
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

    @Test func manualAddUsesFullEstimatesEvenWithNoTimeLeft() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            func study(_ offset: TimeInterval) throws -> Learning {
                try Learning(index, at: start + offset, minutes: 5, preview: false)
            }
            try study(-86400).learn([model], at: start - 86400)
            let first = try study(0)
            let article = "llm/notes/资料.md"
            try first.offerReading(article, at: start)
            try study(1).addToToday("agent:wiki/工具.md", at: start + 1)
            let full = try study(2)
            #expect(full.remainingMinutes == 0 && full.planned == 8)
            try full.generate([model, StudyTask.readingID(article)], at: start + 2)
            let added = try study(3)
            #expect(added.reviews.first?.minutes == 5 && added.reading.first?.minutes == 8)
            #expect(added.planned == 21 && added.budget == 5 && added.candidates.isEmpty)
        }
    }

    @Test func dueReviewKeepsItsSourceWhenSuggestedOrReturned() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            func study(_ offset: TimeInterval) throws -> Learning {
                try Learning(index, at: start + offset, preview: false)
            }
            try study(-86400).learn([model], at: start - 86400)
            let due = try study(0)
            let review = try #require(due.candidates.first)
            #expect(review.reason == "复习" && review.suggestion == nil && review.point?.task == nil)
            #expect(review.isLocalCandidate && review.needsGrade)
            let pick = Learning.Pick(path: review.path, reason: "复习", candidateID: model)
            _ = try due.add([pick], day: due.day, wish: nil, at: start + 1)
            let suggested = try study(2)
            #expect(suggested.candidates.first?.suggestion == "复习")
            #expect(suggested.candidates.first?.isLocalCandidate == false)
            try suggested.generate([model], at: start + 2)
            let today = try study(3)
            try today.returnToCandidates(#require(today.today.first), at: start + 3)
            let returned = try #require(study(4).candidates.first)
            #expect(returned.reason == "手动选择" && returned.point?.task?.type == .backlog && !returned.removable)
            #expect(!returned.isLocalCandidate && returned.needsGrade)
        }
    }

    @Test func unfinishedTasksStayListedUntilRemoved() throws {
        try withWorkspace { root, db in
            for name in ["甲", "乙"] {
                try Data("# \(name)\n正文".utf8).write(to: root.appendingPathComponent("llm/wiki/\(name).md"))
            }
            let index = try Index(workspace: root, databaseURL: db)
            func study(_ date: Date) throws -> Learning { try Learning(index, at: date, preview: false) }
            let carried = "llm:wiki/甲.md", suggested = "llm:wiki/乙.md"
            try study(start).addToToday(carried, at: start)
            #expect(throws: FacetError.self) { try study(start + 1).removeCandidate(carried, at: start + 1) }
            let next = start + 86400
            try index.workspace.appendLog([PointEvent(type: .candidate, at: next, id: suggested, minutes: 5, reason: "新推荐")])
            let current = try study(next + 1)
            #expect(current.mainCandidates.map(\.id) == [carried, suggested])
            #expect(current.mainCandidates.first?.unfinished == true)
            try current.removeCandidate(carried, at: next + 2)
            #expect(try study(next + 3).candidates.map(\.id) == [suggested])
            // 其他设备迟到的移出记录不影响当天重新加入的待办。
            try study(next + 4).addToToday(carried, at: next + 4)
            try index.workspace.appendLog([PointEvent(type: .remove, at: next + 5, id: carried)])
            #expect(try study(next + 6).selected.map(\.id) == [carried])
        }
    }

    @Test func unfinishedReviewStaysListedWhenOthersFold() throws {
        try withWorkspace { root, db in
            let names = (1...6).map { "复习\($0)" }
            for name in names {
                try Data("# \(name)\n正文".utf8).write(to: root.appendingPathComponent("llm/wiki/\(name).md"))
            }
            let index = try Index(workspace: root, databaseURL: db)
            func study(_ date: Date) throws -> Learning { try Learning(index, at: date, preview: false) }
            let ids = names.map { "llm:wiki/\($0).md" }
            try study(start).learn(Set(ids), at: start)
            let next = start + 86400
            try study(next).generate([ids[0]], at: next)
            let current = try study(next + 86400)
            #expect(current.candidates.count(where: \.needsGrade) == 6)
            #expect(current.mainCandidates.map(\.id) == [ids[0]])
        }
    }

    @Test func budgetAndCarry() throws {
        try withWorkspace { root, db in
            for i in 0..<8 {
                try String(repeating: "大", count: 4100).write(to: root.appendingPathComponent("llm/wiki/长文\(i).md"), atomically: true, encoding: .utf8)
            }
            let index = try Index(workspace: root, databaseURL: db)
            func study(_ date: Date, _ minutes: Int) throws -> Learning { try Learning(index, at: date, minutes: minutes) }
            let first = try study(start, 200)
            let long = Set(first.points.keys.filter { $0.contains("长文") })
            #expect(first.candidates.filter { $0.recommended && long.contains($0.id) }.count == 5)
            try first.learn(long, at: start)
            let next = start + 86400
            let preview = try study(next, 6)
            let recommended = preview.candidates.filter(\.recommended)
            #expect(preview.limit(for: preview.candidates) != nil)
            #expect(preview.limit(for: recommended) == nil)
            #expect(preview.limit(for: Array(preview.candidates.prefix(4))) == nil)
            #expect(preview.mainCandidates.isEmpty && preview.recommendedReviews.count == 3)
            try preview.addRecommendedReviews(at: next)
            let small = try study(next, 6)
            #expect(small.planned == 6)
            #expect(small.deferred == 5)
            #expect(small.selected.allSatisfy { $0.due != nil })
            for point in small.selected { try small.rate(point.id, grade: .easy, at: next) }
            #expect(try study(next, 6).selected.isEmpty)
            let pending = try study(next + 86400, 45)
            #expect(pending.candidates.count == 5)
            try pending.generate(Set(pending.candidates.map(\.id)), at: next + 86400)
            let later = try study(next + 86400, 45)
            #expect(later.selected.count == 5)
            #expect(later.deferred == 0)
            #expect(later.selected.allSatisfy { $0.due == small.day })
            #expect(later.topics["llm"] == 11)
            #expect(try study(next, 120).candidates.compactMap(\.point).allSatisfy { $0.due != nil })
            let fresh = try #require(study(start, 120).candidates.compactMap(\.point).first { $0.due == nil })
            #expect(fresh.library != "llm")
        }
    }

    @Test func readingAndReviewShareOneSlot() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            try Learning(index, at: start).learn([model], at: start)
            let date = start + 86400
            let preview = try Learning.recommendationPreview(index, at: date, minutes: 45)
            _ = try preview.add([.init(path: "llm/wiki/模型 A.md", reason: "重读")], day: preview.day, wish: nil, at: date)
            try Learning(index, at: date, minutes: 8).generate([model], at: date)
            let study = try Learning(index, at: date, minutes: 8)
            #expect(study.reading.isEmpty)
            #expect(study.selected.map(\.id) == [model])
            #expect(study.selected.first?.assignment?.reason == "重读")
            try study.rate(model, grade: .good, at: date)
            let updated = try ReadingPlan(index)
            #expect(updated.items.isEmpty)
            let after = try Learning(index, at: date, minutes: 8)
            #expect(after.spent == 8)
            #expect(after.history[after.day] == [model] && after.readingHistory.isEmpty)
            #expect(after.selected.isEmpty)
        }
    }

    @Test func confirmingMaterialsChecksAllChoicesBeforeAppending() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let preview = try Learning.recommendationPreview(index, at: start, minutes: 45)
            _ = try preview.add([.init(path: note, reason: "重读")], day: preview.day, wish: nil, at: start)
            try Learning(index, at: start).generate(["agent:wiki/工具.md"], at: start)
            let first = try Learning(index, at: start)
            let pin = try first.material(note, finish: false)
            #expect(pin.initial.isEmpty)
            let own = "agent:wiki/工具.md"
            #expect(try first.material(note, finish: true).initial == [own, model])
            #expect(throws: FacetError.self) {
                try first.confirm(pin, chosen: [model, "unknown"], at: start)
            }
            #expect(try WorkspaceLog(index.workspace, for: .study).points.isEmpty)
            try first.confirm(pin, chosen: [model, "cv-crack:skeleton"], at: start)
            let study = try Learning(index, at: start)
            #expect(try study.material(note, finish: false).initial == [model, "cv-crack:skeleton"])
            #expect(try study.material(note, finish: true, pointID: own).initial == [own])
            let finish = try study.material(note, finish: true)
            #expect(finish.initial == [own, model, "cv-crack:skeleton"])
            #expect(throws: FacetError.self) { try study.confirm(finish, chosen: ["unknown"], at: start) }
            #expect(try ReadingPlan(index).items.map(\.path) == [note])
            try study.confirm(finish, chosen: finish.initial, at: start)
            let done = try Learning(index, at: start)
            #expect(done.plan.items.isEmpty)
            #expect(done.spent == 8 && done.history[done.day] == finish.initial)
            #expect(throws: FacetError.self) { try done.confirm(finish, chosen: finish.initial, at: start) }
            #expect(try Learning(index, at: start).spent == 8)
        }
    }

    @Test func paperQuestionsKeepTheirOwnPathsAndProgress() throws {
        try withWorkspace { root, db in
            let main = "llm/notes/thin/note.md"
            let companion = "llm/notes/thin/understanding.md"
            try FileManager.default.createDirectory(at: root.appendingPathComponent("llm/notes/thin"), withIntermediateDirectories: true)
            try Data("主笔记的问题 ^q-main\n".utf8).write(to: root.appendingPathComponent(main))
            try Data("附页的问题 ^q-extra\n".utf8).write(to: root.appendingPathComponent(companion))
            let index = try Index(workspace: root, scope: "llm", databaseURL: db)
            let preview = try Learning(index, at: start, minutes: 120)
            let question = try #require(preview.candidates.first { $0.path == main })
            let extra = try #require(preview.candidates.first { $0.path == companion })
            let picks = [Learning.Pick(path: companion, reason: "附页自测", candidateID: extra.id)]
            let accepted = preview.selection(picks, day: preview.day).accepted
            #expect(accepted.map(\.path) == [companion])
            #expect(try preview.add(accepted, day: preview.day, wish: nil, at: start).count == 1)
            try Learning(index, at: start + 1, minutes: 120).generate([question.id], at: start + 1)
            let pending = try Learning(index, at: start + 2)
            let paper = [Learning.Pick(path: main, reason: "阅读全文")]
            #expect(try pending.add(paper, day: pending.day, wish: "精读", at: start + 2).count == 1)
            let box = try Learning(index, at: start + 3)
            let article = try #require(box.candidates.first { $0.article?.path == main })
            try box.generate([article.id], at: start + 3)
            let study = try Learning(index, at: start + 4)
            try study.confirm(study.material(main, finish: false), chosen: [question.id], at: start + 4)
            let pinned = try Learning(index, at: start + 4)
            let whole = try pinned.material(main, finish: true)
            #expect(whole.separate.contains(question.id) && whole.preselected.isEmpty)
            let request = try study.material(main, finish: true, pointID: question.id)
            try study.confirm(request, chosen: [question.id], at: start + 4)
            let result = try Learning(index, at: start + 5)
            #expect(result.reading.map(\.path) == [main])
            #expect(result.spent == question.minutes && result.planned == article.minutes)
            let items = try index.today(at: start + 5).items
            #expect(items.map(\.text) == ["[[\(main)]]", "[[\(main)#^q-main]]"])
            #expect(items.map(\.done) == [false, true])
        }
    }

    @Test func researchPaperQuestionDoesNotReserveTheWholePaper() throws {
        try withWorkspace { root, db in
            try Data("facet: 1\nid: cv-crack\nstudy_area: research\n".utf8).write(to: root.appendingPathComponent("computer-vision/facet.yaml"))
            let file = root.appendingPathComponent("computer-vision/notes/another/note.md")
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("问题 ^q-other\n".utf8).write(to: file)
            let index = try Index(workspace: root, databaseURL: db)
            let first = "cv-crack/notes/thin/note.md", second = "cv-crack/notes/another/note.md"
            var plan = try ReadingPlan(index)
            try plan.offer(first, at: start)
            try plan.offer(second, at: start + 1)
            let question = "cv-crack:notes/another/note.md#^q-other"
            try index.workspace.appendLog([PointEvent(type: .backlog, at: start + 2, id: question)])
            let box = try Learning(index, at: start + 3, minutes: 60, preview: false)
            let chosen: Set = [StudyTask.readingID(first), question]
            #expect(Set(box.candidates.filter(\.recommended).map(\.id)) == chosen)
            try box.generate(chosen, at: start + 3)
            let today = try Learning(index, at: start + 4, preview: false)
            #expect(today.planned == 30 && today.limit(for: today.candidates) == ReadingPlan.paperLimit)
        }
    }

    @Test func questionsShareTheirLargeDocumentSlot() throws {
        try withWorkspace { root, db in
            let article = String(repeating: "题", count: 4000) + "\n\n第一问 ^q-one\n\n第二问 ^q-two\n"
            for i in 1...6 {
                try article.write(to: root.appendingPathComponent("llm/notes/\(i).md"), atomically: true, encoding: .utf8)
            }
            let index = try Index(workspace: root, scope: "llm", databaseURL: db)
            let first = try Learning(index, at: start)
            let questions = Set(first.points.keys.filter { $0.contains("#^q-") })
            try #require(questions.count == 12)
            try first.learn(questions, at: start)
            let preview = try Learning(index, at: start + 86400, minutes: 120)
            #expect(throws: FacetError.self) { try preview.generate(questions, at: start + 86400) }
            #expect(try index.today(at: start + 86400).items.isEmpty)
            try preview.generate(Set(preview.candidates.filter(\.recommended).map(\.id)), at: start + 86400)
            let next = try Learning(index, at: start + 86400, minutes: 120)
            #expect(next.selected.count == 10)
            #expect(Set(next.selected.map(\.path)).count == 5)
            #expect(next.deferred == 2 && next.planned == 50)
            let sixth = try #require(next.candidates.first { questions.contains($0.id) })
            try next.offerReading(sixth.path, at: start + 86401)
            let full = try Learning(index, at: start + 86402)
            let extra = try #require(full.plan.items.first { full.plan.targets[$0.path] == sixth.path })
            #expect(throws: FacetError.self) { try full.changeReading(extra, to: .today, at: start + 86402) }
            #expect(full.plan.lastWrite == nil)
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
            #expect(throws: FacetError.self) { try study.confirm(StudyAdvice(items: []), at: start) }
            #expect(throws: FacetError.self) { try study.confirm(advice("过期"), at: start + 86400) }
            try study.confirm(advice("初稿"), at: start)
            let folder = root.appendingPathComponent(".facet/log/2026-12")
            try FileManager.default.moveItem(at: folder.appendingPathComponent(Workspace.logDevice + ".jsonl"),
                                             to: folder.appendingPathComponent("other.jsonl"))
            let restored = try Learning(index, at: start)
            #expect(restored.selected.isEmpty && !restored.advicePoints.isEmpty)
            #expect(restored.advicePoints.allSatisfy { $0.advice?.question == "初稿" && $0.advice?.keyPoints == ["重点"] })
            try restored.confirm(advice("新题"), at: start + 1)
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
            #expect(try index.studyPrompt(study).contains("核心理解"))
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
}

extension LearningTests {
    @Test func duplicateCardIdentityPausesOnlyTheAmbiguousTask() throws {
        try withWorkspace { root, db in
            let first = "llm/wiki/原始.md"
            let other = "llm/wiki/副本.md"
            let id = "llm:stable"
            try Data("---\nid: stable\n---\n# 原始".utf8).write(to: root.appendingPathComponent(first))
            let index = try Index(workspace: root, databaseURL: db)
            try Learning(index, at: start, preview: false).addToToday(id, at: start)
            try FileManager.default.copyItem(at: root.appendingPathComponent(first), to: root.appendingPathComponent(other))
            let copied = try Index(workspace: root, databaseURL: db)
            let paused = try Learning(copied, at: start, preview: false)
            #expect(paused.conflicts[id] == [first, other])
            #expect(paused.points[id] == nil && paused.points[model] != nil)
            #expect(paused.selected.isEmpty)
            #expect(try copied.today(at: start).items.isEmpty)
            try Data("# 副本".utf8).write(to: root.appendingPathComponent(other))
            let repaired = try Index(workspace: root, databaseURL: db)
            let restored = try Learning(repaired, at: start, preview: false)
            #expect(restored.conflicts.isEmpty && restored.selected.map(\.path) == [first])
            #expect(try repaired.today(at: start).items.map(\.text) == ["[[\(first)]]"])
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
}

extension LearningTests {
    @Test func careerLinksFollowQuestionBlocksAcrossNestedLibraries() throws {
        try withWorkspace { root, db in
            let config = root.appendingPathComponent(".facet/workspace.json")
            try FileManager.default.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(#"{"libraries":[{"path":"artificial-intelligence"},{"path":"artificial-intelligence/career","id":"jobs"}]}"#.utf8).write(to: config)
            let path = "artificial-intelligence/career/"
            let jd = path + "公司 JD.md"
            try Data("# 岗位\n[[@jobs/qbank#^q-cache]]".utf8).write(to: root.appendingPathComponent(jd))
            let role = "artificial-intelligence/项目经历.md"
            try Data("# 经历".utf8).write(to: root.appendingPathComponent(role))
            try Data("# 另一个项目".utf8).write(to: root.appendingPathComponent(path + "项目经历.md"))
            let bank = root.appendingPathComponent(path + "qbank.md")
            let text = try String(contentsOf: bank, encoding: .utf8)
            let links = "^q-prefill\n   - 面经：[[@jobs/公司 JD]]、[[项目经历]]"
            try Data(text.replacing("^q-prefill", with: links).utf8).write(to: bank)
            let study = try Learning(Index(workspace: root, databaseURL: db), at: start)
            for block in ["q-cache", "q-prefill"] {
                let id = "artificial-intelligence:career/qbank.md#^" + block
                let point = try #require(study.points[id])
                #expect(point.related.contains(jd) && !point.related.contains("jobs/公司 JD.md"))
                #expect(point.related.contains(role) == (block == "q-prefill"))
                #expect(!point.related.contains(path + "项目经历.md"))
            }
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
}

extension LearningTests {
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
