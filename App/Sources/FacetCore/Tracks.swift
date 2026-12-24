import Foundation

package struct Track: Codable, Identifiable, Sendable {
    package struct Topic: Codable, Sendable {
        package var title, detail: String
        package var keywords: [String]
        package var gap: String?
    }

    package struct Source: Codable, Sendable {
        package let title, url: String
        package var link: URL? {
            guard let link = URL(string: url, encodingInvalidCharacters: false),
                  ["http", "https"].contains(link.scheme?.lowercased()), link.host?.isEmpty == false else { return nil }
            return link
        }
    }

    package struct Placement: Hashable, Sendable {
        package let track: UUID
        package let topic: String?
    }

    package let id: UUID
    package var title, goal: String
    package let created: Date
    package var ended, researched: Date?
    package var summary: String?
    package var topics: [Topic] = []
    package var sources: [Source] = []

    private static func defaultTitle(_ goal: String) -> String {
        String(goal.prefix(while: { !$0.isNewline }).prefix(16))
    }

    package var hasDefaultTitle: Bool { title == Self.defaultTitle(goal) }

    package init(goal: String) {
        id = UUID()
        created = .now
        self.goal = goal
        title = Self.defaultTitle(goal)
    }
}

extension Workspace {
    package func tracks() throws -> [Track] {
        let url = try file(".facet/tracks.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            let tracks = try decoder.decode([Track].self, from: Data(contentsOf: url))
            guard Set(tracks.map(\.id)).count == tracks.count else { throw FacetError.denied }
            return tracks
        } catch {
            throw FacetError("无法读取 .facet/tracks.json，请检查主线文件的格式和权限。")
        }
    }

    package func saveTracks(_ tracks: [Track]) throws {
        _ = try self.tracks()
        let url = try file(".facet/tracks.json")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(tracks).write(to: url, options: .atomic)
    }

    package func research(_ track: Track, study: Learning, using run: ProcessingRun, agent: RecordAgent,
                          model: String = "", executable: URL? = nil) throws -> Track {
        let role = try preset("track")
        guard role.output == .track else { throw FacetError("请检查预设 track.md 的输出类型。") }
        let roots = writableLibraries.map { "\($0.folder)（\($0.library.studyArea.rawValue)）" }
        let previous = track.topics.map {
            "\($0.title)：\($0.detail)；已学：\(study.learnedTitles(track.id, topic: $0.title))"
        }
        let others = study.activeTracks.filter { $0.id != track.id }.map { "\($0.title)：\($0.topics.map(\.title))" }
        let online = role.webTools.isEmpty ? "仅使用本地资料，不联网。" :
            "目标依赖外部信息时联网查证，例如求职要看近期的真实岗位 JD 和面经，论文方向要看近两年的工作。本地资料已足够时不必联网。检索词只写公开信息，不带笔记里的个人信息、公司内部数据和项目细节。"
        let prompt = """
        为一条长期学习主线做一次调研，拆成学习方向。之后每天会按这些方向从本地笔记里选当天要学的内容，持续多天。
        用户的目标：\(track.goal)
        可用的库：\(roots.joined(separator: "、"))
        原方向与进度：\(previous)，未分方向时已学：\(study.learnedTitles(track.id, topic: nil))
        其他进行中的主线与方向（避免重复）：\(others)
        1. 先看本地资料，了解已有哪些笔记、题库、JD 或待读清单。
        2. \(online)
        3. 归纳出 4–8 个方向，按先学什么排序。每个方向能用几天学完，彼此不重叠。
        只返回 JSON：{"title":"主线短名","summary":"调研结论","topics":[{"title":"方向名","detail":"学到什么程度、依据是什么","keywords":["检索词"],"gap":"本地缺什么资料，没有则省略"}],"sources":[{"title":"网页标题","url":"https://…"}]}
        title 限 16 字，summary 限 300 字，方向名限 20 字，detail 和 gap 各限 120 字。keywords 给 2–5 个，用来在本地全文检索，写笔记里真正会出现的词。sources 只列实际打开过的网页，最多 8 个。文字用纯文本，不写路径。
        """
        let response = try run.ask(agent, workspace: root, preset: role, prompt: prompt, model: model, executable: executable)
        return try track.researched(with: response)
    }
}

extension Track {
    func researched(with response: AgentResponse) throws -> Track {
        struct WebPage: Decodable {
            let source: Source?
            init(from decoder: Decoder) { source = try? Source(from: decoder) }
        }
        struct Reply: Decodable {
            let title, summary: String
            let topics: [Topic]
            let sources: [WebPage]?
        }
        let reply = try response.decode(Reply.self)
        func clean(_ value: String, limit: Int, singleLine: Bool = true) throws -> String {
            let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, text.count <= limit, !singleLine || !text.contains(where: \.isNewline)
            else { throw FacetError("调研内容为空、过长或包含无效换行。") }
            return text
        }
        var result = self
        result.title = try clean(reply.title, limit: 32)
        result.summary = try clean(reply.summary, limit: 600, singleLine: false)
        guard (1...8).contains(reply.topics.count) else { throw FacetError("调研需要返回 1–8 个方向。") }
        var names = Set<String>()
        result.topics = try reply.topics.map { topic in
            let title = try clean(topic.title, limit: 40)
            guard names.insert(title).inserted, (1...5).contains(topic.keywords.count) else {
                throw FacetError("调研方向重名或检索词数量不正确。")
            }
            let keywords = try topic.keywords.map { try clean($0, limit: .max) }
            let gap = topic.gap?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return Topic(title: title, detail: try clean(topic.detail, limit: 240, singleLine: false),
                         keywords: keywords, gap: gap.isEmpty ? nil : try clean(gap, limit: 240, singleLine: false))
        }
        result.sources = Array((reply.sources ?? []).compactMap { page -> Source? in
            guard let source = page.source, source.link != nil,
                  let title = try? clean(source.title, limit: 240) else { return nil }
            return Source(title: title, url: source.url)
        }.prefix(8))
        result.researched = .now
        return result
    }
}

extension Learning {
    mutating func restoreTracks(_ events: [WorkspaceLog.TrackEvent]) {
        for event in events {
            let point = event.point ? points[event.key] : nil
            let path = event.point ? point?.path : plan.targets[event.key]
            let key = point?.block != nil ? event.key : path.map(plan.canonical) ?? event.key
            if !event.completed {
                placements[key] = event.placement
                if let placement = event.placement { recommendedTopics.insert(placement) }
            } else if let placement = placements[key] {
                learned[placement, default: [:]][key] = point?.title ?? index.documents[key]?.note.title ?? key
            }
        }
    }

    package func placement(of task: StudyTask) -> Track.Placement? {
        placements[task.point?.block != nil ? task.id : plan.canonical(task.path)]
    }

    package func hasRecommendation(_ track: UUID, topic: String) -> Bool {
        recommendedTopics.contains(.init(track: track, topic: topic))
    }

    package func learnedTitles(_ track: UUID, topic: String?) -> [String] {
        learned[.init(track: track, topic: topic)]?.values.sorted() ?? []
    }

    package func learnedCount(_ track: UUID) -> Int {
        var items = Set<String>()
        for (placement, titles) in learned where placement.track == track { items.formUnion(titles.keys) }
        return items.count
    }
}
