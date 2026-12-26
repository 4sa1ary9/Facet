import Foundation

/// 窗口按逻辑路径打开。同一文件在父库和子库有多个路径，续读时共用进度。
struct ReadingPositions {
    private let defaults: UserDefaults
    private let recentKey, lineKey, percentKey, pageKey: String
    private(set) var recent: [String]
    private var notes: [String: (line: Int?, percent: Int?)]
    private var pages: [String: Int]

    init(root: URL, defaults: UserDefaults) {
        self.defaults = defaults
        recentKey = "recent:" + root.path
        lineKey = "reading:" + root.path
        percentKey = "readingPercent:" + root.path
        pageKey = "pdfPages:" + root.path
        recent = defaults.stringArray(forKey: recentKey) ?? []
        let lines = defaults.dictionary(forKey: lineKey) as? [String: Int] ?? [:]
        let percents = defaults.dictionary(forKey: percentKey) as? [String: Int] ?? [:]
        notes = Dictionary(uniqueKeysWithValues: Set(lines.keys).union(percents.keys).map { ($0, (lines[$0], percents[$0])) })
        pages = defaults.dictionary(forKey: pageKey) as? [String: Int] ?? [:]
    }

    mutating func filterRecent(_ available: (String) -> Bool) {
        recent.removeAll { !available($0) }
    }

    mutating func record(_ path: String, aliases: (String) -> [String]) {
        guard recent.first != path else { return }
        recent.removeAll { $0 == path }
        recent.insert(path, at: 0)
        recent = Array(recent.prefix(12))
        defaults.set(recent, forKey: recentKey)
        let retained = Set(recent.flatMap(aliases))
        let count = notes.count
        notes = notes.filter { retained.contains($0.key) }
        if count != notes.count { saveNotes() }
    }

    func note(for paths: [String]) -> (line: Int?, percent: Int?)? {
        let saved = paths.filter { notes[$0] != nil }
        guard let key = recent.first(where: saved.contains) ?? saved.first else { return nil }
        return notes[key]
    }

    mutating func remember(_ path: String, aliases: [String], line: Int, progress: CGFloat?) {
        guard recent.contains(path) else { return }
        for key in aliases { notes[key] = nil }
        if line > 0 { notes[path] = (line, progress.map { Int(($0 * 100).rounded()) }) }
        saveNotes()
    }

    private func saveNotes() {
        defaults.set(notes.compactMapValues { $0.line }, forKey: lineKey)
        defaults.set(notes.compactMapValues { $0.percent }, forKey: percentKey)
    }

    private func pageKeys(_ files: [String], papers: [String]?) -> [String] {
        guard let papers else { return files }
        return files.flatMap { file in papers.map { file + "|" + $0 } }
    }

    func page(for files: [String], papers: [String]?) -> Int? {
        pageKeys(files, papers: papers).lazy.compactMap { pages[$0] }.first
    }

    mutating func remember(page: Int, files: [String], papers: [String]?) {
        func set(_ page: Int?, for keys: [String]) {
            for key in keys.dropFirst() { pages[key] = nil }
            if let key = keys.first { pages[key] = page }
        }
        set(page > 1 ? page : nil, for: files)
        if let papers { set(page, for: pageKeys(files, papers: papers)) }
        defaults.set(pages, forKey: pageKey)
    }

    mutating func rename(_ updated: (String) -> String, aliases: (String) -> [String]) {
        // 移出嵌套库时旧键会合并，按改名前续读实际采用的顺序取值。
        let before = self
        for key in before.notes.keys {
            let next = updated(key)
            guard next != key else { continue }
            notes[key] = nil
            notes[next] = before.note(for: aliases(key))
        }
        for key in before.pages.keys {
            let paths = key.components(separatedBy: "|")
            let next = paths.map(updated).joined(separator: "|")
            guard next != key, let file = paths.first else { continue }
            pages[key] = nil
            pages[next] = before.page(for: aliases(file), papers: paths.dropFirst().first.map(aliases))
        }
        var seen = Set<String>()
        recent = recent.map(updated).filter { seen.insert($0).inserted }
        defaults.set(recent, forKey: recentKey)
        saveNotes()
        defaults.set(pages, forKey: pageKey)
    }
}
