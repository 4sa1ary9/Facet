import Foundation
import Testing
@testable import FacetCore

private let sample = "records/sample.md"
private let bridge = "records/2026/12/20261215-213000-bridge.md"

private func deliver(_ root: URL, path: String = sample, slot: String = "knowledge", day: String = "2001-01-01",
                     body: String = "内容") throws {
    let text = "---\ntitle: 测试\nslot: \(slot)\nprocess_at: \(day)T09:00:00+08:00\n---\n\(body)"
    try text.write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8)
}

private func fixture(_ body: (Workspace, URL) throws -> Void) throws {
    try withWorkspace { root, _ in
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".facet"), withIntermediateDirectories: true)
        try FileManager.default.removeItem(at: root.appendingPathComponent(bridge))
        let fake = root.appendingPathComponent("fake-agent")
        try body(Workspace(root), fake)
    }
}

@discardableResult
private func process(_ workspace: Workspace, _ fake: URL, agent: RecordAgent = .claude) throws -> [ProcessingResult] {
    var results = [ProcessingResult]()
    _ = try ProcessingRun().process(workspace, selection: .init(agent), executable: fake) { results.append($0) }
    return results
}

@Suite(.serialized)
struct ProcessingTests {
    @Test func markdownAttachmentIsNotARecord() throws {
        try withWorkspace { root, db in
            let workspace = try Workspace(root)
            let fake = try workspace.file("fake-agent")
            let folder = String(bridge.dropLast(3))
            try FileManager.default.createDirectory(at: workspace.file(folder), withIntermediateDirectories: false)
            let attachment = folder + "/record.md"
            let source = """
            ---
            type: decision
            review_at: 2001-01-01
            slot: later
            process_at: 2001-01-01T09:00:00+08:00
            ---
            AttachmentOnly
            """
            try source.write(to: workspace.file(attachment), atomically: true, encoding: .utf8)
            try deliver(root, path: bridge, slot: "later")
            let inbox = try workspace.inbox(selection: .init(.claude), executable: fake)
            #expect(inbox.pending.map(\.path) == [bridge])
            #expect(!inbox.decisions.contains { $0.path == attachment })
            try FileManager.default.removeItem(at: workspace.file(bridge))
            #expect(try process(workspace, fake).isEmpty)
            #expect(try String(contentsOf: workspace.file(attachment), encoding: .utf8) == source)
            let index = try Index(workspace: root, scope: "records", databaseURL: db)
            #expect(try index.recall("AttachmentOnly").isEmpty)
        }
    }

    @Test func skippedRoundsLeavePending() throws {
        try fixture { workspace, fake in
            try deliver(workspace.root, slot: "later")
            try deliver(workspace.root, path: bridge, slot: "book")
            let run = ProcessingRun()
            let mapping = try workspace.file(".facet/workspace.json")
            try Data(#"{"slots":{"book":"later","later":"memory"}}"#.utf8).write(to: mapping)
            let mapped = try Workspace(workspace.root)
            var results = [ProcessingResult]()
            let missing = try run.process(mapped, selection: .init(.claude), executable: workspace.file("absent")) { results.append($0) }
            #expect(results.map(\.path) == [bridge])
            #expect(results.first?.result == "[[.facet/reading]]")
            #expect(try mapped.record(sample).delivery != nil)
            #expect(missing.contains { $0.contains("未找到") })
            let config = try workspace.file(".facet/workspace.json")
            try #"{"libraries":[{"path":"computer-vision"}]}"#.write(to: config, atomically: true, encoding: .utf8)
            let limited = try Workspace(workspace.root)
            let hints = try limited.inbox(selection: .init(.claude), executable: fake).hints
            #expect(hints.contains { $0.contains("records") })
            #expect(try process(limited, fake).isEmpty)
            try FileManager.default.removeItem(at: config)
            let fd = open(try workspace.file(".facet").path, O_RDONLY)
            defer { close(fd) }
            try #require(flock(fd, LOCK_EX | LOCK_NB) == 0)
            let busy = try run.process(workspace, selection: .init(.claude), executable: fake) { _ in
                Issue.record("已有处理进程时不应写入")
            }
            #expect(busy.contains { $0.contains("其他任务") })
            #expect(try workspace.record(sample).delivery != nil)
        }
    }

    @Test func retryOnlyTheFailedDelivery() throws {
        try fixture { workspace, fake in
            try deliver(workspace.root, body: "非零退出")
            #expect(try process(workspace, fake).first?.status == .failed)
            let failed = try workspace.record(sample)
            let path = try workspace.file(sample)
            let corrected = failed.source.replacing("非零退出", with: "修正内容\nerror: 正文")
            try Data(corrected.utf8).write(to: path)
            try deliver(workspace.root, path: bridge, slot: "later")
            func retry(_ tool: URL) throws -> [String] {
                try ProcessingRun().process(workspace, selection: .init(.claude), executable: tool, request: .retry(sample)) {
                    Issue.record("不应执行 \($0.path)")
                }
            }
            #expect(try retry(workspace.file("absent")).first?.contains("未找到") == true)
            #expect(try workspace.record(sample).source == corrected)
            let lock = try #require(try workspace.processingLock())
            #expect(try retry(fake).first?.contains("其他任务") == true)
            try lock.close()
            #expect(try workspace.record(sample).source == corrected)
            var results = [ProcessingResult]()
            _ = try ProcessingRun().process(workspace, selection: .init(.claude), executable: fake, request: .retry(sample)) { results.append($0) }
            #expect(results.map(\.path) == [sample])
            #expect(results.first?.status == .processed)
            let updated = try workspace.record(sample)
            #expect(updated["process_at"] == failed["process_at"] && updated["slot"] == failed["slot"])
            #expect(updated["error"] == nil && updated.body == "修正内容\nerror: 正文")
            #expect(try workspace.record(bridge).delivery != nil)
            try deliver(workspace.root, day: "2003-01-01")
            let redelivered = try Data(contentsOf: path)
            #expect(try retry(fake).first?.contains("已不在") == true)
            #expect(try Data(contentsOf: path) == redelivered)
        }
    }

    @Test func organizeReadingAndRecover() throws {
        try fixture { workspace, fake in
            try Data(#"{"slots":{"knowledge":"memory","notes":"knowledge"}}"#.utf8)
                .write(to: workspace.file(".facet/workspace.json"))
            let mapped = try Workspace(workspace.root)
            try deliver(mapped.root, path: bridge, slot: "later", body: "非零退出")
            try deliver(mapped.root, slot: "memory")
            let run = ProcessingRun()
            var results = [ProcessingResult]()
            _ = try run.process(mapped, selection: .init(.claude), executable: fake, request: .later) { results.append($0) }
            #expect(results.map(\.path) == [bridge])
            let item = try #require(mapped.inbox(selection: .init(.claude), executable: fake).reading.first)
            let listed = try mapped.record(bridge).source
            let missing = try run.process(mapped, selection: .init(.claude), executable: mapped.file("absent"), request: .organize(item)) { _ in
                Issue.record("缺少 Agent 时不应改投")
            }
            #expect(missing.first?.contains("未找到") == true)
            #expect(try mapped.record(bridge).source == listed)
            #expect(try mapped.inbox(selection: .init(.claude), executable: fake).reading.count == 1)
            results = []
            _ = try run.process(mapped, selection: .init(.claude), executable: fake, request: .organize(item)) { results.append($0) }
            #expect(results.map(\.path) == [bridge])
            let failed = try mapped.record(bridge)
            #expect(failed.failed && failed["slot"] == "notes" && failed["result"] == nil)
            #expect(failed.scheduled != nil && failed["process_at"] != "2001-01-01T09:00:00+08:00")
            #expect(try mapped.inbox(selection: .init(.claude), executable: fake).reading.isEmpty)
            #expect(try String(contentsOf: mapped.file(".facet/reading.md"), encoding: .utf8).hasPrefix("- [x] "))
            try Data(failed.source.replacing("非零退出", with: "已修正").utf8).write(to: mapped.file(bridge))
            _ = try run.process(mapped, selection: .init(.claude), executable: fake, request: .retry(bridge)) { results.append($0) }
            #expect(results.last?.result == "[[computer-vision/wiki/桥梁]]")
            #expect(try mapped.record(sample).delivery != nil)
            try FileManager.default.removeItem(at: mapped.file(bridge))
            let hints = try run.process(mapped, selection: .init(.claude), executable: fake, request: .organize(item)) { _ in
                Issue.record("不能处理已删除的记录")
            }
            #expect(hints.first?.contains("已删除") == true)
        }
    }

    @Test func interruptedRetryCannotRestoreTheOldError() throws {
        try fixture { workspace, fake in
            try deliver(workspace.root, body: "非零退出")
            let old = try #require(process(workspace, fake).first?.error)
            let run = ProcessingRun()
            _ = try run.process(workspace, selection: .init(.claude), executable: fake, request: .retry(sample)) { _ in
                run.cancel()
            } report: { _ in Issue.record("已停止的投递不应报告完成") }
            let pending = try workspace.record(sample)
            #expect(pending.delivery != nil && pending["error"] == nil && pending["result"] == nil)
            let recovered = try #require(process(workspace, fake).first?.error)
            #expect(recovered != old && recovered.contains("中断"))
        }
    }

    @Test func recentNotesFollowResultLinks() throws {
        try withWorkspace { root, db in
            let workspace = try Workspace(root)
            let results = ["[[.facet/reading]]", "[[.facet/memory/一]]", "[[llm/wiki/模型 A#段落]]",
                           "[[computer-vision/wiki/segmentation/骨架化]]", "[[llm/wiki/模型 A]]", "[[agent/wiki/工具]]"]
            for (i, result) in results.enumerated() {
                let date = timestamp(Date().addingTimeInterval(i == 5 ? -8 * 86400 : -Double(i)))
                let source = "---\nprocessed_at: \(date)\nresult: '\(result)'\n---\n"
                try Data(source.utf8).write(to: workspace.file("records/\(i).md"))
            }
            let inbox = try workspace.inbox(selection: .init(.claude), executable: nil)
            let index = try Index(workspace: root, databaseURL: db)
            #expect(index.recentNotes(in: inbox) == ["llm/wiki/模型 A.md", "cv-crack/wiki/segmentation/骨架化.md"])
        }
    }

    @Test func dueOrderAndReading() throws {
        try fixture { workspace, fake in
            let root = workspace.root
            try #"{"slots":{"book":"later"}}"#.write(to: workspace.file(".facet/workspace.json"), atomically: true, encoding: .utf8)
            let mapped = try Workspace(root)
            try deliver(root, slot: "later", day: "2002-01-01")
            try deliver(root, path: bridge, slot: "book")
            try deliver(root, path: "records/future.md", day: "2099-01-01")
            try deliver(root, path: "records/unknown.md", slot: "unknown", day: "2003-01-01")
            let results = try process(mapped, fake)
            #expect(results.map(\.path) == [bridge, sample, "records/unknown.md"])
            #expect(results.map(\.status) == [.processed, .processed, .pending])
            #expect(try mapped.record(sample)["result"] == "[[.facet/reading]]")
            let inbox = try mapped.inbox(selection: .init(.claude), executable: fake)
            #expect(inbox.pending.map(\.path) == ["records/unknown.md", "records/future.md"])
            #expect(inbox.hints.contains { $0.contains("unknown") })
            #expect(inbox.reading.count == 2)
            let second = try #require(inbox.reading.last)
            try mapped.finishReading(second)
            #expect(try mapped.inbox(selection: .init(.claude), executable: fake).reading.map(\.path) == [bridge])
            #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("calls").path))
        }
    }

    @Test func progressWritersRespectTheQueueLock() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let workspace = index.workspace
            let directory = try workspace.file(".facet")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = try workspace.file(".facet/processing.json")
            let result = "[[llm/wiki/模型 A]]"
            let original = Data("""
            [{"delivery":{"path":"\(sample)","processAt":"now","slot":"knowledge"},"result":"\(result)","finished":false}]
            """.utf8)
            try original.write(to: file)
            let fd = open(directory.path, O_RDONLY)
            defer { close(fd) }
            try #require(flock(fd, LOCK_EX | LOCK_NB) == 0)
            var queued = [String]()
            _ = try ProcessingRun().process(workspace, selection: .init(.claude), executable: workspace.file("fake-agent"), list: true) {
                queued.append($0.path)
            }
            #expect(queued.contains(bridge))
            let moves = [("llm", "models")]
            #expect(try index.move(moves).byLibrary[".facet"]?.rewrittenLinks == 1)
            #expect(throws: FacetError.self) { try workspace.resolve(sample, result: result) }
            #expect(throws: FacetError.self) { try index.move(moves, apply: true) }
            #expect(try Data(contentsOf: file) == original)
            #expect(try FileManager.default.fileExists(atPath: workspace.file("llm").path))
            try #require(flock(fd, LOCK_UN) == 0)
            try workspace.resolve(sample, result: result)
            #expect(try JSONDecoder().decode([ProgressEntry].self, from: Data(contentsOf: file)).first?.finished == true)
        }
    }

    @Test func writebackPreservesText() throws {
        try fixture { workspace, fake in
            let before = "---\r\n# 注释\r\ntitle: '原样'  # 标题\r\nslot: \"knowledge\"\r\nprocess_at: 2000-01-01T09:00:00+08:00\r\n"
            let after = "---\r\n\r\n内容  \r\n---\r\n"
            try (before + after).write(to: workspace.file(sample), atomically: true, encoding: .utf8)
            try process(workspace, fake)
            let record = try workspace.record(sample)
            let time = try #require(record["processed_at"])
            #expect(instant(time) != nil)
            #expect(record.source == before + "processed_at: \(time)\r\nresult: \"[[computer-vision/wiki/桥梁]]\"\r\n" + after)
            #expect(try process(workspace, fake).isEmpty)
        }
    }

    @Test func deliveryWireFormat() throws {
        try fixture { workspace, fake in
            try deliver(workspace.root, slot: "later")
            let file = try workspace.file(".facet/processing.json")
            let time = "2001-01-01T09:00:00+08:00"
            func fields(_ result: ProcessingResult) throws -> [String: String] {
                try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(result)) as? [String: String])
            }
            var pending = [ProcessingResult]()
            _ = try ProcessingRun().process(workspace, selection: .init(.claude), executable: fake, list: true) { pending.append($0) }
            let queued = try #require(pending.first)
            #expect(try fields(queued) == ["path": sample, "slot": "later", "processAt": time, "status": "pending"])
            #expect(!FileManager.default.fileExists(atPath: file.path))
            let saved = try #require(process(workspace, fake).first)
            #expect(try fields(saved) == ["path": sample, "status": "processed", "result": "[[.facet/reading]]"])
            let expected = """
            [{"delivery":{"path":"\(sample)","processAt":"\(time)","slot":"later"},"finished":true,"result":"[[.facet/reading]]"}]
            """
            #expect(try Data(contentsOf: file) == Data(expected.utf8))
        }
    }

    @Test(arguments: ["处理时撤回", "处理时改期", "回写时删除"])
    func recoverWithoutRepeating(change: String) throws {
        try fixture { workspace, fake in
            try deliver(workspace.root, body: change)
            let original = try workspace.record(sample)
            #expect(try process(workspace, fake).first?.status == .check)
            #expect(try workspace.inbox(selection: .init(.claude), executable: fake).check.first?.path == sample)
            if change != "回写时删除" {
                let current = try workspace.record(sample)
                #expect(current["processed_at"] == nil)
                #expect(current["process_at"] == (change == "处理时撤回" ? nil : "2099-01-02T09:00:00+08:00"))
            }
            try original.source.write(to: workspace.file(sample), atomically: true, encoding: .utf8)
            #expect(try process(workspace, fake).first?.status == .processed)
            #expect(try workspace.record(sample)["result"] == "[[computer-vision/wiki/桥梁]]")
            #expect(try String(contentsOf: workspace.file("calls"), encoding: .utf8).split(separator: "\n").count == 1)
        }
    }

    @Test func interruptedAndRedelivered() throws {
        try fixture { workspace, fake in
            try deliver(workspace.root)
            let key = try #require(workspace.record(sample).delivery)
            let initial = """
            [{"delivery":{"path":"\(key.path)","processAt":"\(key.processAt)","slot":"\(key.slot)"},"finished":false}]
            """
            try Data(initial.utf8).write(to: workspace.file(".facet/processing.json"))
            #expect(try process(workspace, fake).first?.error?.contains("中断") == true)
            #expect(try workspace.record(sample)["processed_at"] != nil)
            #expect(!FileManager.default.fileExists(atPath: fake.deletingLastPathComponent().appendingPathComponent("calls").path))
            try deliver(workspace.root, day: "2001-01-02")
            #expect(try process(workspace, fake).first?.status == .processed)
        }
    }

    @Test(arguments: [RecordAgent.claude, .codex])
    func draftMemory(agent: RecordAgent) throws {
        try fixture { workspace, fake in
            try deliver(workspace.root, slot: "memory")
            let link = try #require(process(workspace, fake, agent: agent).first?.result)
            let path = String(link.dropFirst(2).dropLast(2)) + ".md"
            let content = try String(contentsOf: workspace.file(path), encoding: .utf8)
            #expect(path.hasPrefix(".facet/memory/"))
            #expect(content.contains("status: draft\ncreated: "))
            #expect(content.contains("source: \"[[records/sample]]\""))
            #expect(content.contains("# 编辑器偏好\n\n优先使用原生编辑器。"))
            let arguments = try String(contentsOf: workspace.file("calls"), encoding: .utf8)
            #expect(agent == .codex ? arguments.contains("read-only") : !arguments.contains("Write"))
        }
    }

    @Test func invalidRepliesAndPaths() throws {
        try fixture { workspace, fake in
            for (i, failure) in ["非零退出", "无效回复", "不适合"].enumerated() {
                try deliver(workspace.root, day: "2001-01-0\(i + 1)", body: failure)
                let error = try #require(process(workspace, fake).first?.error)
                #expect(error.contains(["退出码 7", "格式无效", "没有对应主题"][i]))
                #expect(try workspace.record(sample)["error"] == error)
                #expect(try process(workspace, fake).isEmpty)
            }
            try deliver(workspace.root, day: "2001-01-05", body: "附带说明")
            #expect(try process(workspace, fake).first?.result == "[[computer-vision/wiki/桥梁]]")
            let raw = try workspace.file("computer-vision/raw")
            try FileManager.default.createDirectory(at: raw, withIntermediateDirectories: true)
            let file = raw.appendingPathComponent("private.md")
            try Data().write(to: file)
            try FileManager.default.createSymbolicLink(at: workspace.file("computer-vision/wiki/link.md"), withDestinationURL: file)
            for path in ["computer-vision/raw/private.md", "computer-vision/wiki/link.md", "../outside.md",
                         "/tmp/outside.md", "computer-vision/wiki/../raw/private.md", sample, "computer-vision/facet.yaml"] {
                #expect(throws: FacetError.self) { try workspace.knowledgeLink(for: path) }
            }
        }
    }

    @Test func noteWriteBoundaries() throws {
        try fixture { initial, _ in
            let fm = FileManager.default
            try "facet: 1\nid: tools\nlayers:\n  raw: {path: evidence/web/}\n"
                .write(to: initial.file("agent/facet.yaml"), atomically: true, encoding: .utf8)
            let paths = ["agent/raw/原文.md", "agent/evidence/web/旧文.md", "agent/wiki/含#号.md", "raw/独立原文.md"]
            for path in paths {
                let file = try initial.file(path)
                try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data().write(to: file)
            }
            let workspace = try Workspace(initial.root)
            let tools = try #require(workspace.libraries.first { $0.id == "tools" })
            let raw = try #require(workspace.libraries.first { $0.id == "raw" })
            for path in paths { #expect(throws: FacetError.self) { try workspace.knowledgeLink(for: path) } }
            for path in paths.prefix(2) {
                #expect(try !tools.allowsEditing(workspace.file(path), workspace: workspace.root))
            }
            #expect(try !raw.allowsEditing(workspace.file("raw/独立原文.md"), workspace: workspace.root))
            #expect(try tools.allowsEditing(workspace.file("agent/wiki/含#号.md"), workspace: workspace.root))
            #expect(try workspace.knowledgeLink(for: "agent/wiki/工具.md") == "[[agent/wiki/工具]]")
            #expect(throws: FacetError.self) { try workspace.knowledgeLink(for: "agent//wiki/工具.md") }
            #expect(try Set(workspace.rawFiles().keys) == Set(paths.prefix(2)))
            let link = try workspace.file("agent/shortcut")
            try fm.createSymbolicLink(at: link, withDestinationURL: raw.root)
            #expect(throws: FacetError.self) { try workspace.file("agent/shortcut/新文件.md") }
            #expect(!tools.allowsEditing(link.appendingPathComponent("新文件.md"), workspace: workspace.root))
        }
    }

    @Test func rawArchiveIsAddOnly() throws {
        try fixture { workspace, fake in
            let raw = try workspace.file("computer-vision/raw")
            try FileManager.default.createDirectory(at: raw, withIntermediateDirectories: true)
            try Data("旧".utf8).write(to: raw.appendingPathComponent("old.md"))
            try Data("# 索引\n".utf8).write(to: raw.appendingPathComponent("README.md"))
            try deliver(workspace.root, body: "归档原始资料")
            #expect(try process(workspace, fake).first?.result == "[[computer-vision/wiki/桥梁]]")
            try deliver(workspace.root, day: "2001-01-02", body: "改动原始资料")
            let error = try #require(process(workspace, fake).first?.error)
            #expect(error.contains("computer-vision/raw/old.md"))
            try deliver(workspace.root, day: "2001-01-03", body: "改动原始资料并退出")
            let interrupted = try #require(process(workspace, fake).first?.error)
            #expect(interrupted.contains("computer-vision/raw/old.md"))
        }
    }

    @Test func replayAndRecall() throws {
        try withWorkspace { root, db in
            let workspace = try Workspace(root)
            let path = "records/2026/12/20261216-090000-editor.md"
            let source = try workspace.record(path).source.replacingOccurrences(of: "type: decision",
                with: "type: decision\nreview_at: 2026-12-16T23:30:00+08:00")
            try source.write(to: workspace.file(path), atomically: true, encoding: .utf8)
            let record = try workspace.record(path)
            #expect(record.due(nil, on: "2026-12-16"))
            let date = try #require(instant("2026-12-16T11:00:00+08:00"))
            try workspace.review(record, next: date.addingTimeInterval(86400), at: date.addingTimeInterval(60))
            let log = try workspace.file(".facet/log/2026-12")
            let files = try FileManager.default.contentsOfDirectory(at: log, includingPropertiesForKeys: nil)
            try FileManager.default.moveItem(at: files[0], to: log.appendingPathComponent("other.jsonl"))
            try workspace.review(record, conclusion: "改用原生", reason: "方便维护", at: date)
            let state = try #require(workspace.reviews()[path])
            #expect(!record.due(state, on: "2026-12-16"))
            #expect(record.due(state, on: "2026-12-17"))
            let index = try Index(workspace: root, scope: "records", databaseURL: db)
            for query in ["原生双链", "CodeMirror", "CodeMirror 缺失词"] {
                let hit = try #require(index.recall(query).first)
                #expect(hit.path == path && hit.latestConclusion == "改用原生" && hit.latestReason == "方便维护")
                #expect(hit.reviewAt == "2026-12-17")
            }
            #expect(try index.recall("桥梁巡检").isEmpty)
            let restricted = try Index(workspace: root, scope: "cv-crack", databaseURL: db)
            #expect(!restricted.canRecall)
            #expect(throws: FacetError.self) { try restricted.recall("CodeMirror") }
            try workspace.review(record, at: date.addingTimeInterval(120))
            #expect(try !record.due(workspace.reviews()[path], on: "2027-01-01"))
            #expect(try workspace.record(path).source == source)
        }
    }
}
