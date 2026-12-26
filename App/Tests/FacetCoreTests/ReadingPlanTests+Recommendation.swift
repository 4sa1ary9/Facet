import FacetFixtures
import Foundation
import Testing
@testable import FacetCore

extension ReadingPlanTests {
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
                                          day: preview.day, executable: Fixtures.agent)
            let input = try String(contentsOf: root.appendingPathComponent("selection-input"), encoding: .utf8)
            #expect(input.contains("cv-crack:skeleton") && input.contains("linked"))
            let result = preview.selection(raw.picks, day: preview.day)
            #expect(raw.skipped == ["llm/notes/资料.md"])
            #expect(result.accepted.map(\.id) == [paper, "cv-crack:skeleton"])
            #expect(result.skipped == ["llm:wiki/模型 A.md", "agent:wiki/工具.md", other])
            let batch = try Learning.recommend(index, at: start, minutes: 45, day: preview.day, wish: "关联测试",
                                               automatic: false, recent: [], using: ProcessingRun(), selection: .init(.claude),
                                               preset: index.workspace.preset("reading"),
                                               executable: Fixtures.agent)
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

    @Test func tomorrowAcceptsOfferedArticlesButNotTodaysPointIDsOrStalePicks() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let paper = "computer-vision/notes/thin/note.md"
            let preview = try Learning.recommendationPreview(index, at: start, minutes: 45)
            let tomorrow = localDay(start + 86400)
            var plan = preview.plan
            let reply = try preview.suggest(using: ProcessingRun(), selection: .init(.claude), recent: [], wish: "论文",
                                            day: tomorrow, executable: Fixtures.agent)
            let picks = preview.selection(reply.picks, day: tomorrow).accepted
            #expect(picks.map(\.id) == [paper])
            try plan.offer(#require(plan.targets[paper]), at: start + 1)
            let current = try Learning.recommendationPreview(index, at: start + 2, minutes: 45)
            let changed = try current.add(picks, day: tomorrow, wish: "论文", at: start + 2)
            plan = try ReadingPlan(index)
            #expect(changed.count == 0 && plan.latest[paper]?.day == preview.day)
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

    @Test func savingRecommendationsNeverBackfillsSkippedPicks() throws {
        try withWorkspace { root, db in
            let paths = (1...6).map { "llm/notes/批次\($0).md" }
            for path in paths { try Data(path.utf8).write(to: root.appendingPathComponent(path)) }
            let index = try Index(workspace: root, databaseURL: db)
            let preset = try index.workspace.preset("reading")
            func recommend(at: Date) throws -> Learning.Recommendation? {
                try Learning.recommend(index, at: at, minutes: 45, day: localDay(at), wish: nil, automatic: true,
                                       recent: paths, using: ProcessingRun(), selection: .init(.claude),
                                       preset: preset, executable: Fixtures.agent)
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
                                            day: preview.day, executable: Fixtures.agent)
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
            let reply = try preview.suggest(using: ProcessingRun(), selection: .init(agent), recent: recent, wish: wish, day: day, executable: Fixtures.agent)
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
            let extra = try preview.suggest(using: ProcessingRun(), selection: .init(agent), recent: [], wish: "附加字段", day: day, executable: Fixtures.agent)
            #expect(extra.picks.isEmpty && extra.skipped == [model])
            let scoped = try Index(workspace: root, scope: "cv-crack", databaseURL: db)
            #expect(try scoped.today(at: start).items.isEmpty)
            try plan.change(#require(plan.latest[frequency]), to: .today, at: start)
            #expect(try scoped.today(at: start).items.map(\.text) == ["[[cv-crack/wiki/frequency/频域.md]]"])
            #expect(throws: FacetError.self) {
                try preview.suggest(using: ProcessingRun(), selection: .init(agent), recent: [], wish: "无效回复", day: day, executable: Fixtures.agent)
            }
            let cancelled = ProcessingRun()
            cancelled.cancel()
            #expect(throws: CancellationError.self) {
                try preview.suggest(using: cancelled, selection: .init(agent), recent: [], wish: nil, day: day, executable: Fixtures.agent)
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
