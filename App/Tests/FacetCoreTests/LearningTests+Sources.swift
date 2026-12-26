import Foundation
import Testing
@testable import FacetCore

extension LearningTests {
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
                let prompt = try selected.studyPrompt()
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
            #expect(try study.studyPrompt().contains("工具"))
            let original = try String(contentsOf: point.file, encoding: .utf8)
            try Data(original.replacing("如何减少推理开销？", with: "另一题？").utf8).write(to: point.file)
            #expect(throws: FacetError.self) { try study.studyPrompt() }
            try Data(original.utf8).write(to: point.file)
            let config = root.appendingPathComponent(".facet/workspace.json")
            try Data(#"{"libraries":[{"path":"artificial-intelligence"},{"path":"llm","id":"agent"}]}"#.utf8).write(to: config)
            #expect(throws: FacetError.self) { try study.studyPrompt() }
        }
    }

    @Test func adviceKeepsTheOriginalMaterialUntilConfirmation() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let initial = try Learning(index, at: start)
            try initial.confirm(initial.material(note, finish: false), chosen: [model], at: start)
            try initial.addToToday(model, at: start + 1)
            let study = try Learning(index, at: start + 2)
            let group = StudyAdvice.Group(ids: [model], materials: [note], keyPoints: ["重点"], question: "问题", reason: "复习")
            let pending = try study.proposal(StudyAdvice(items: [group]))
            try pending.checkMaterial(note, in: index)
            #expect(throws: FacetError.self) { try pending.checkMaterial("llm/wiki/模型 A.md", in: index) }
            let log = try index.workspace.logFile(at: start)
            let before = try Data(contentsOf: log)
            let original = root.appendingPathComponent(note)
            let copy = root.appendingPathComponent("second")
            try FileManager.default.copyItem(at: root.appendingPathComponent("agent"), to: copy)
            try FileManager.default.removeItem(at: original)
            #expect(throws: FacetError.self) { try pending.checkMaterial(note, in: index) }
            #expect(throws: FacetError.self) { try study.confirm(pending, at: start + 3) }
            try FileManager.default.copyItem(at: copy.appendingPathComponent("wiki/工具.md"), to: original)
            let config = root.appendingPathComponent(".facet/workspace.json")
            try Data(#"{"libraries":[{"path":"second","id":"agent"},{"path":"llm"}]}"#.utf8).write(to: config)
            #expect(throws: FacetError.self) { try pending.checkMaterial(note, in: index) }
            #expect(throws: FacetError.self) { try study.confirm(pending, at: start + 4) }
            let changed = try Learning(Index(workspace: root, databaseURL: db), at: start + 5)
            try #require(changed.points[model]?.pins.contains(note) == true)
            #expect(throws: FacetError.self) { try pending.checkMaterial(note, in: changed.index) }
            #expect(throws: FacetError.self) { try changed.confirm(pending, at: start + 5) }
            #expect(try Data(contentsOf: log) == before)
            try FileManager.default.removeItem(at: config)
            try pending.checkMaterial(note, in: index)
            try study.confirm(pending, at: start + 6)
            #expect(try Learning(index, at: start + 7).points[model]?.advice?.question == "问题")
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
}
