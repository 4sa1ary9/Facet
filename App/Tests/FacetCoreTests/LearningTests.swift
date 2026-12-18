import Foundation
import Testing
@testable import FacetCore

private let start = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 12))!
private let model = "llm:wiki/模型 A.md"
private let note = "agent/wiki/工具.md"

@Suite(.serialized)
struct LearningTests {
    @Test(arguments: RecordAgent.allCases)
    func conversation(agent: RecordAgent) throws {
        try withWorkspace { root, db in
            let workspace = try Workspace(root)
            let preset = try workspace.preset("ask")
            let fake = try workspace.file("fake-agent")
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
            let run = ProcessingRun()
            let first = try run.ask(agent, workspace: root, preset: preset, prompt: "测试对话", model: "test", executable: fake)
            #expect(first.session == "fixture")
            #expect(first.text == "请看[[@llm/wiki/模型 A]]")
            let index = try Index(workspace: root, databaseURL: db)
            #expect(index.citations(first.text, from: nil).first?.path == "llm/wiki/模型 A.md")
            let next = try run.ask(agent, workspace: root, preset: preset, prompt: "测试对话\n\"续接\"", session: first.session, executable: fake)
            #expect(next.session == first.session)
            #expect(next.text == first.text)
            let args = try String(contentsOf: workspace.file("calls"), encoding: .utf8)
            let flag: [RecordAgent: String] = [.claude: "--resume", .agy: "--conversation", .opencode: "--session", .codex: "resume"]
            #expect(args.contains(flag[agent]! + " fixture"))
            #expect(args.contains("--model test"))
            #expect(!args.contains("skip-permissions"))
            if agent == .agy {
                #expect(args.contains("--input-format stream-json --output-format stream-json --sandbox --mode plan"))
                let data = try Data(contentsOf: workspace.file("agy-input"))
                let event = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                #expect(event?["event"] as? String == "user")
                let message = event?["message"] as? [String: String]
                #expect(message?["content"] == preset.guidance(writable: false) + "\n\n任务\n测试对话\n\"续接\"")
                #expect(throws: FacetError.self) {
                    try run.ask(agent, workspace: root, preset: preset, prompt: "测试对话失败", executable: fake)
                }
            }
        }
    }

    @Test func editablePresets() throws {
        try withWorkspace { root, _ in
            let ws = try Workspace(root)
            let roles = try ws.presets()
            #expect(roles.filter(\.quick).count == 4)
            let url = try ws.file(".facet/presets/ask.md")
            let text = try String(contentsOf: url, encoding: .utf8).replacing("agent: claude", with: "agent: agy")
            try text.write(to: url, atomically: true, encoding: .utf8)
            #expect(try ws.presets().first { $0.id == "ask" }?.agent == .agy)
            #expect(throws: FacetError.self) { try AgentPreset(id: "ask", source: text.replacing("permission: read", with: "permission: write")) }
            #expect(throws: FacetError.self) { try AgentPreset(id: "broken", source: "---\n---\n") }
        }
    }

    @Test(arguments: RecordAgent.allCases)
    func permissionsFollowTheDelivery(agent: RecordAgent) throws {
        try withWorkspace { root, _ in
            let workspace = try Workspace(root)
            let records = try workspace.preset("records")
            let source = try #require(AgentPreset.defaults["ask"])
            let query = try AgentPreset(id: "ask", source: source.replacing("[Read, Glob, Grep]", with: "[Read, Write, Bash]"))
            func arguments(_ preset: AgentPreset, delivery: DeliveryMethod?) throws -> [String] {
                try agent.command(preset: preset, prompt: "任务", model: "", session: nil, delivery: delivery).arguments
            }
            let reading = try arguments(query, delivery: nil)
            let memory = try arguments(records, delivery: .memory)
            let knowledge = try arguments(records, delivery: .knowledge)
            #expect(throws: FacetError.self) { try arguments(query, delivery: .knowledge) }
            #expect(throws: FacetError.self) { try arguments(records, delivery: .later) }
            for args in [reading, memory] {
                switch agent {
                case .claude:
                    let i = try #require(args.firstIndex(of: "--allowedTools"))
                    #expect(args[i + 1] == (args == reading ? "Read,Skill" : "Read,Glob,Grep,Skill"))
                case .codex:
                    #expect(args.contains("read-only") && args.contains("sandbox_workspace_write.network_access=false"))
                    #expect(args.contains(#"web_search="disabled""#))
                case .agy, .opencode: #expect(args.contains("plan"))
                }
            }
            switch agent {
            case .claude:
                let i = try #require(knowledge.firstIndex(of: "--allowedTools"))
                let allowed = Set(knowledge[i + 1].split(separator: ","))
                #expect(allowed == ["Read", "Glob", "Grep", "Skill", "Edit", "Write", "WebFetch", "WebSearch", "Bash(defuddle:*)"])
            case .codex: #expect(knowledge.contains("workspace-write") && knowledge.contains("sandbox_workspace_write.network_access=true"))
            case .agy: #expect(knowledge.contains("accept-edits"))
            case .opencode: #expect(knowledge.contains("build"))
            }
            #expect(throws: FacetError.self) {
                try ProcessingRun().ask(agent, workspace: root, preset: records, prompt: "禁止直接调用", executable: workspace.file("fake-agent"))
            }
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
            try first.updatePins(note, from: [], to: [model], at: start)
            try first.learn([model], at: start)
            try first.learn([model], at: start)
            let today = try day(0)
            #expect(today.history[today.day] == [model])
            #expect(today.topics["llm"] == 1)
            #expect(!today.selected.contains { $0.id == model })
            let tomorrow = try day(1)
            #expect(tomorrow.selected.first?.id == model)
            #expect(tomorrow.selected.first?.pins == [note])
            try tomorrow.rate(model, grade: 1, at: start + 86400)
            #expect(try day(1).selected.allSatisfy { $0.id != model })
            let later = try day(4)
            #expect(later.selected.filter { $0.id == model }.count == 1)
            #expect(later.selected.first?.forgot == true)
            try later.updatePins(note, from: [model], to: [], at: start + 4 * 86400)
            try later.rate(model, grade: 4, at: start + 4 * 86400)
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
            let study = try Learning(index, at: start)
            #expect(study.history == [day: [model]])
            #expect(study.spent == 7)
            #expect(study.points[model]?.pins.isEmpty == true)
            #expect(study.reading.map(\.path) == [article])
            #expect(throws: DecodingError.self) { try index.workspace.reviews() }

            try (text + "\n" + #"{"type":"point.learn"}"#).write(to: file, atomically: true, encoding: .utf8)
            #expect(try index.today(at: start).items.map(\.text) == ["[[\(article)]]"])
            #expect(throws: DecodingError.self) { try Learning(index, at: start) }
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
            #expect(first.selected.filter { long.contains($0.id) }.count == 5)
            try first.learn(long, at: start)
            let next = start + 86400
            let small = try study(next, 6)
            #expect(small.planned == 6)
            #expect(small.deferred == 5)
            #expect(small.selected.allSatisfy { $0.due != nil })
            for point in small.selected { try small.rate(point.id, grade: 4, at: next) }
            #expect(try study(next, 6).selected.isEmpty)
            let later = try study(next + 86400, 45)
            #expect(later.selected.count == 5)
            #expect(later.deferred == 0)
            #expect(later.selected.allSatisfy { $0.due == small.day })
            #expect(later.topics["llm"] == 11)
            #expect(try study(next, 120).selected.first { $0.due == nil }?.library != "llm")
        }
    }

    @Test func readingAndReviewShareOneSlot() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            var plan = try ReadingPlan(index)
            try Learning(index, at: start).learn([model], at: start)
            let date = start + 86400
            _ = try plan.add([.init(path: "llm/wiki/模型 A.md", reason: "重读")], day: localDay(date), wish: nil, at: date)
            let study = try Learning(index, at: date, minutes: 8)
            #expect(study.reading.isEmpty)
            #expect(study.selected.map(\.id) == [model])
            #expect(study.selected.first?.assignment?.reason == "重读")
            try study.rate(model, grade: 3, at: date)
            let updated = try ReadingPlan(index)
            #expect(updated.items.isEmpty)
            let after = try Learning(index, at: date, minutes: 8)
            #expect(after.spent == 8)
            #expect(after.selected.isEmpty)
        }
    }

    @Test func confirmingMaterialsChecksAllChoicesBeforeAppending() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            var plan = try ReadingPlan(index)
            _ = try plan.add([.init(path: note, reason: "重读")], day: localDay(start), wish: nil, at: start)
            let first = try Learning(index, at: start)
            let pin = try first.material(note, in: index, finish: false)
            #expect(pin.initial.isEmpty)
            let own = "agent:wiki/工具.md"
            #expect(try first.material(note, in: index, finish: true).initial == [own, model])
            #expect(throws: FacetError.self) {
                try first.confirm(pin, chosen: [model, "unknown"], at: start)
            }
            #expect(try WorkspaceLog(index.workspace, for: .study).points.isEmpty)
            try first.confirm(pin, chosen: [model, "cv-crack:skeleton"], at: start)
            let study = try Learning(index, at: start)
            #expect(try study.material(note, in: index, finish: false).initial == [model, "cv-crack:skeleton"])
            #expect(try study.material(note, in: index, finish: true, pointID: own).initial == [own])
            let finish = try study.material(note, in: index, finish: true)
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
            let next = try Learning(index, at: start + 86400, minutes: 120)
            #expect(next.selected.count == 10)
            #expect(Set(next.selected.map(\.path)).count == 5)
            #expect(next.deferred == 2 && next.planned == 50)
        }
    }

    @Test func movePreservesPointsAndPins() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let study = try Learning(index)
            try study.updatePins(note, from: [], to: [model])
            try study.learn([model])
            _ = try index.move([("llm/wiki/模型 A.md", "llm/wiki/改名.md"), (note, "agent/wiki/新工具.md")], apply: true)
            let next = try Index(workspace: root, databaseURL: db)
            let result = try Learning(next)
            #expect(result.history[study.day] == ["llm:wiki/改名.md"])
            #expect(result.points["llm:wiki/改名.md"]?.pins == ["agent/wiki/新工具.md"])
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
            let ids = study.selected.map(\.id)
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
            #expect(restored.selected.allSatisfy { $0.advice?.question == "初稿" && $0.advice?.keyPoints == ["重点"] })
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
            #expect(throws: FacetError.self) { try ReminderAdvice(reminders: ["重复", "重复"]).validate() }
        }
    }
}
