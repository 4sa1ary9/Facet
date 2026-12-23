import Foundation
import Testing
@testable import FacetCore

struct TrackTests {
    @Test func trackFileAndResearch() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let workspace = index.workspace
            let original = Track(goal: "推理优化")
            #expect(try workspace.tracks().isEmpty)
            try workspace.saveTracks([original])
            let result = try workspace.research(original, study: Learning(index), using: ProcessingRun(),
                                                agent: .claude, executable: workspace.file("fake-agent"))
            #expect(result.id == original.id && result.title == "模型求职")
            #expect(result.topics.first?.title == "推理" && result.sources.map(\.url) == ["https://example.org/job"])
            try workspace.saveTracks([result])
            let track = try #require(try workspace.tracks().first)
            #expect(track.id == original.id && track.goal == original.goal && track.researched != nil)
            #expect(track.topics.first?.gap == "缺少实测")
            let topic = #"{"title":"方向","detail":"要求","keywords":["词"]}"#
            for topics in ["", topic + "," + topic, topic.replacing("词", with: " "), topic.replacing("方向", with: "甲\\n乙")] {
                let text = #"{"title":"主线","summary":"结论","topics":[\#(topics)]}"#
                #expect(throws: FacetError.self) { try track.researched(with: .init(text: text, session: nil)) }
            }
            let file = try workspace.file(".facet/tracks.json")
            let watch = Workspace.WatchScope(root: workspace.root, libraries: index.libraries)
            #expect(watch.includesStudy(file.path))
            try Data("[".utf8).write(to: file)
            #expect(throws: FacetError.self) { try Learning(index) }
            #expect(throws: FacetError.self) { try workspace.saveTracks([]) }
            #expect(try String(contentsOf: file, encoding: .utf8) == "[")
        }
    }

    @Test(arguments: RecordAgent.allCases)
    func researchPermissions(_ agent: RecordAgent) throws {
        let source = try #require(AgentPreset.defaults["track"])
        for online in [true, false] {
            let role = try AgentPreset(id: "track", source: online ? source : source.replacing(", WebSearch, WebFetch", with: ""))
            #expect(role.output == .track && !role.quick)
            let command = try agent.command(preset: role, prompt: "调研", model: "", session: nil, delivery: nil)
            let args = command.arguments
            switch agent {
            case .claude:
                for flag in ["--tools", "--allowedTools"] {
                    let i = try #require(args.firstIndex(of: flag))
                    #expect(args[i + 1] == (online ? "Read,Glob,Grep,Skill,WebSearch,WebFetch" : "Read,Glob,Grep,Skill"))
                }
            case .codex:
                #expect(args.contains("read-only") && args.contains("sandbox_workspace_write.network_access=false"))
                #expect(args.contains(online ? #"web_search="live""# : #"web_search="disabled""#))
            case .agy, .opencode:
                #expect(args.contains("plan") && command.request.contains("严格只读"))
                #expect(command.request.contains("不联网") == !online)
            }
            #expect(throws: FacetError.self) {
                try agent.command(preset: role, prompt: "", model: "", session: nil, delivery: .knowledge)
            }
        }
    }

    @Test func scopedRecommendations() throws {
        try withWorkspace { root, db in
            let file = "llm/notes/补充.md"
            try Data("# 补充\n补充检索词 [[@cv-crack/wiki/segmentation/骨架化]]".utf8).write(to: root.appendingPathComponent(file))
            for i in 1...8 {
                try Data("# 其他课 \(i)".utf8).write(to: root.appendingPathComponent("llm/wiki/0\(i).md"))
            }
            let index = try Index(workspace: root, databaseURL: db)
            let now = Date()
            let before = try Learning.recommendationPreview(index, at: now, minutes: 5)
            let model = "llm:wiki/模型 A.md"
            #expect(!before.candidates.contains { $0.id == model })
            var track = Track(goal: "学习推理")
            track.topics = [.init(title: "推理", detail: "解释开销", keywords: ["模型 A", "补充检索词", "推理开销"])]
            try index.workspace.saveTracks([track])
            let preview = try Learning.recommendationPreview(index, at: now, minutes: 5)
            let options = try #require(preview.trackOptions.first?.topics.first)
            #expect(options.ids.contains(model) && options.ids.contains { $0.hasSuffix("#^q-cache") })
            #expect(options.paths.contains(file) && !options.paths.contains { $0.hasSuffix("qbank.md") })
            var plan = preview.plan
            let picks = try plan.suggest(using: ProcessingRun(), agent: .claude, recent: [], wish: nil,
                                         day: preview.day, preview: preview, executable: root.appendingPathComponent("fake-agent"))
            let result = plan.selection(picks, day: preview.day, preview: preview)
            #expect(result.accepted.map(\.id) == [model, file, "cv-crack:skeleton"])
            #expect(result.skipped == ["agent:wiki/工具.md"])
            let added = try plan.add(result.accepted, day: preview.day, wish: nil, at: now, preview: preview)
            #expect(added.count == 3)
            let log = try WorkspaceLog(index.workspace, for: .study)
            #expect(log.points.filter { $0.type == .candidate }.allSatisfy { $0.track == track.id && $0.topic == "推理" })
            #expect(log.reading.first?.track == track.id && log.reading.first?.topic == "推理")
            func study() throws -> Learning { try Learning(index, at: now + 5, preview: false) }
            let box = try study()
            #expect(box.candidates.count == 3 && box.candidates.allSatisfy { box.placement(of: $0)?.track == track.id })
            try box.generate([model], at: now + 1)
            track.ended = now + 2
            try index.workspace.saveTracks([track])
            let ended = try study()
            #expect(ended.today.map(\.id) == [model] && ended.candidates.isEmpty)
            track.ended = nil
            try index.workspace.saveTracks([track])
            #expect(try study().candidates.count == 2)
        }
    }

    @Test func agentCanAssignOtherOptionsAndKeepUnfinishedWork() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let track = Track(goal: "不存在的关键字 ZigZagUnique")
            try index.workspace.saveTracks([track])
            let now = Date()
            let id = "agent:wiki/工具.md"
            try index.workspace.appendLog([PointEvent(type: .today, at: now - 86400, id: id)])
            let preview = try Learning.recommendationPreview(index, at: now, minutes: 120)
            let plan = preview.plan
            let fake = root.appendingPathComponent("fake-agent")
            let model = "llm:wiki/模型 A.md"
            let options = try #require(preview.trackOptions.first?.topics.first)
            #expect(!options.ids.contains(model))
            let raw = try plan.suggest(using: ProcessingRun(), agent: .claude, recent: [], wish: nil,
                                       day: preview.day, preview: preview, executable: fake)
            let choices = plan.selection(raw, day: preview.day, preview: preview).accepted
            #expect(choices.map(\.id) == [model, id])
            #expect(choices.first?.placement?.track == track.id && choices.last?.placement == nil)
            let wish = try Learning.recommendationPreview(index, at: now, minutes: 120, searchTracks: false)
            let picks = try plan.suggest(using: ProcessingRun(), agent: .claude, recent: [], wish: "模型",
                                         day: wish.day, preview: wish, executable: fake)
            let input = try String(contentsOf: root.appendingPathComponent("selection-input"), encoding: .utf8)
            #expect(!input.contains("进行中的主线"))
            let themed = plan.selection(picks, day: wish.day, preview: wish, wish: "模型").accepted
            #expect(themed.contains { $0.id == model } && themed.allSatisfy { $0.placement == nil })
        }
    }

    @Test func unassignedSuggestionsAreStillNew() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let now = Date(), day = localDay(now)
            let track = Track(goal: "模型")
            let id = "llm:wiki/模型 A.md", path = "llm/wiki/模型 A.md", article = "llm/notes/资料.md"
            let picks = [ReadingPlan.Pick(path: path, reason: "模型", candidateID: id),
                         .init(path: article, reason: "资料", candidateID: StudyTask.readingID(article))]
            func suggest(_ owner: UUID?, at: Date) throws {
                try index.workspace.appendLog([
                    PointEvent(type: .candidate, at: at, id: id, reason: "旧建议", track: owner),
                    PlannedReading(at: at, path: article, day: day, reason: "旧建议", action: .add,
                                   suggested: true, automatic: true, track: owner)
                ])
            }
            try suggest(nil, at: now - 3)
            try index.workspace.saveTracks([track])
            let old = try Learning.recommendationPreview(index, at: now, minutes: 45)
            #expect(old.candidates.filter { $0.suggestion != nil }.count == 2)
            #expect(old.plan.selection(picks, day: day, preview: old).skipped == picks.map(\.id))
            try suggest(track.id, at: now - 2)
            let owned = try Learning.recommendationPreview(index, at: now, minutes: 45)
            let accepted = owned.plan.selection(picks, day: day, preview: owned).accepted
            #expect(accepted.compactMap { $0.placement?.track } == [track.id, track.id])
            try index.workspace.appendLog([
                PointEvent(type: .backlog, at: now - 1, id: id),
                PlannedReading(at: now - 1, path: article, day: day, reason: "手动选读", action: .add)
            ])
            let manual = try Learning.recommendationPreview(index, at: now, minutes: 45)
            let choices = manual.plan.selection(picks, day: day, preview: manual).accepted
            #expect(choices.count == 2)
            let remaining = [Track(goal: "其他")]
            let updated = manual.plan.selection(choices, day: day, preview: manual, tracks: remaining)
            #expect(updated.accepted.count == 2 && updated.accepted.allSatisfy { $0.placement == nil })
        }
    }

    @Test func inheritedTrackCanEndWhileWaiting() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            var track = Track(goal: "工具")
            let other = Track(goal: "其他")
            try index.workspace.saveTracks([track, other])
            let now = Date(), id = "agent:wiki/工具.md", path = "agent/wiki/工具.md"
            let peer = "llm:wiki/模型 A.md", article = "llm/wiki/模型 A.md"
            try index.workspace.appendLog([
                PointEvent(type: .candidate, at: now - 86401, id: id, track: track.id),
                PointEvent(type: .today, at: now - 86400, id: id)
            ])
            let preview = try Learning.recommendationPreview(index, at: now, minutes: 45)
            let picks = [ReadingPlan.Pick(path: path, reason: "未完成", candidateID: id),
                         .init(path: article, reason: "一起学", candidateID: peer, relatedTo: id)]
            let accepted = preview.plan.selection(picks, day: preview.day, preview: preview).accepted
            #expect(accepted.compactMap { $0.placement?.track } == [track.id, track.id])
            track.ended = now
            try index.workspace.saveTracks([track, other])
            let latest = try Learning.recommendationPreview(index, at: now, minutes: 45, searchTracks: false)
            var plan = latest.plan
            let added = try plan.add(accepted, day: latest.day, wish: nil, at: now, preview: latest)
            #expect(added.count == 2)
            let box = try Learning(index, at: now + 1, preview: false)
            #expect(box.candidates.count == 2 && box.candidates.allSatisfy { box.placement(of: $0) == nil })
            #expect(box.relatedTasks[id]?.first?.id == peer)
            try index.workspace.appendLog([PointEvent(type: .candidate, at: now + 1, id: id, track: track.id),
                                           PointEvent(type: .today, at: now + 2, id: id)])
            let assigned = try Learning.recommendationPreview(index, at: now + 3, minutes: 45)
            let source = try #require(assigned.today.first)
            #expect(assigned.placement(of: source)?.track == track.id)
            let related = assigned.plan.selection([picks[1]], day: assigned.day, preview: assigned).accepted
            #expect(related.count == 1 && related.first?.placement == nil)
        }
    }

    @Test func onlyPaperModeArticlesAndRecognizedQuestions() throws {
        try withWorkspace { root, db in
            func write(_ file: String, _ text: String) throws {
                let url = root.appendingPathComponent(file)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(text.utf8).write(to: url)
            }
            let keyword = "TridentStudy"
            try write("llm/facet.yaml", "facet: 1\nid: llm\nlayers:\n  raw: {path: notes/raw}\n")
            for i in 0..<12 { try write("llm/notes/raw/\(i).md", "# \(keyword)\n\(keyword)") }
            for file in ["llm/practice.md", "llm/notes/INDEX.md", "computer-vision/notes/toread.md", "llm/sources/outputs/草稿.md", "artificial-intelligence/career/qbank-practice.md"] {
                try write(file, "# 样本\n\(keyword)")
            }
            try write("computer-vision/notes/练习.md", "# 练习\n\(keyword) ^q-unrecognized")
            try write("llm/notes/资料.md", "# 资料\n\(keyword)")
            let index = try Index(workspace: root, databaseURL: db)
            try index.workspace.saveTracks([Track(goal: keyword)])
            let preview = try Learning.recommendationPreview(index, minutes: 45)
            let options = try #require(preview.trackOptions.first?.topics.first)
            #expect(options.paths == ["llm/notes/资料.md"] && options.ids.isEmpty)
        }
    }

    @Test func progressFollowsMovesAndUndo() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let workspace = index.workspace
            let track = Track(goal: "模型")
            try workspace.saveTracks([track])
            let now = Date() - 172800
            let id = "llm:wiki/模型 A.md", path = "llm/wiki/模型 A.md"
            try workspace.appendLog([PointEvent(type: .learn, at: now, id: id),
                                     PointEvent(type: .candidate, at: now + 1, id: id, track: track.id, topic: "模型")])
            let preview = try Learning.recommendationPreview(index, minutes: 10)
            #expect(preview.learnedCount(track.id) == 0)
            #expect(preview.trackOptions.first?.topics.first?.learned.contains("模型 A") == true)
            let review = ReadingPlan.Pick(path: path, reason: "到期", candidateID: id)
            #expect(preview.plan.selection([review], day: preview.day, preview: preview).accepted.count == 1)
            try workspace.appendLog([PointEvent(type: .review, at: now + 2, id: id, rating: .good),
                                     PlannedReading(at: now + 2, path: path, day: localDay(now), reason: "读完", action: .done)])
            _ = try index.move([(path, "llm/wiki/移动.md")], apply: true)
            let moved = try Index(workspace: root, databaseURL: db)
            let learned = try Learning(moved)
            #expect(learned.learnedTitles(track.id, topic: "模型") == ["模型 A"])
            #expect(learned.placements["llm/wiki/移动.md"]?.track == track.id)
            try workspace.undoStudy(now + 2)
            #expect(try Learning(moved).learnedCount(track.id) == 0)
        }
    }
}
