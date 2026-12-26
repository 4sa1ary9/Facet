import Foundation
import Yams

public struct FacetError: LocalizedError {
    public let errorDescription: String?
    public init(_ message: String) { errorDescription = message }
    static let denied = FacetError("路径不存在，或超出当前服务的允许范围。请用 list 或 search 确认库 ID 和路径。")
}

package struct RecordHeaderError: LocalizedError {
    package var errorDescription: String? { "记录的属性由 Clewline 和 Facet 维护，只能修改正文。" }
}

struct Rule: Decodable, Sendable, Equatable {
    static let all = Rule(include: ["**"])
    var include: [String]

    func matches(_ path: String) -> Bool {
        func match(_ pattern: ArraySlice<Substring>, _ parts: ArraySlice<Substring>) -> Bool {
            guard let first = pattern.first else { return parts.isEmpty }
            if first == "**" {
                if pattern.count == 1 { return !parts.isEmpty }
                return match(pattern.dropFirst(), parts) || (!parts.isEmpty && match(pattern, parts.dropFirst()))
            }
            guard let part = parts.first, fnmatch(String(first), String(part), 0) == 0 else { return false }
            return match(pattern.dropFirst(), parts.dropFirst())
        }
        return include.contains { pattern in
            if pattern == "**" { return true }
            return match(pattern.split(separator: "/", omittingEmptySubsequences: false)[...], path.split(separator: "/")[...])
        }
    }
}

struct Manifest: Decodable, Sendable {
    struct Layer: Decodable { let path: String; let unit: String? }
    struct Card: Decodable, Equatable { let from: String; let back: String?; let block: String? }
    var facet: Int?
    var id: String?
    var description: String?
    var layers: [String: Layer]?
    var cards: [Card]?
    var scopes: [String: Rule]?
    var modes: [String: Rule]?
    var study_area: String?
    var tag: String?
    var color: String?
}

package struct Library: Sendable {
    // 只收在标签上看得清、彼此分得开的系统颜色。
    package enum Color: String, CaseIterable, Sendable {
        case orange, green, teal, blue, indigo, purple, pink, brown, gray
    }

    package static let manifestName = "facet.yaml"
    package let id: String
    package let root: URL
    package let studyArea: StudyArea
    package let color: Color
    package var tag: String { manifest.tag ?? id.lowercased() }
    package let isCareer: Bool
    var description: String? { manifest.description }

    fileprivate let manifest: Manifest
    let modes: [String: Rule]
    let wikiPrefix, notesPrefix, careerPrefix: String
    let cardRules: [Manifest.Card]?
    let declaredRawDirectories: Set<URL>
    fileprivate(set) var protectedRawPaths: Set<String>
    private let paperPattern: String

    init(id: String? = nil, root: URL, manifest: Manifest = Manifest()) throws {
        self.id = id ?? manifest.id ?? root.lastPathComponent
        self.root = root
        self.manifest = manifest

        func layer(_ name: String) -> String { manifest.layers?[name]?.path ?? name }
        wikiPrefix = layer("wiki") + "/"
        notesPrefix = layer("notes") + "/"
        isCareer = self.id == "career" || root.lastPathComponent == "career"
        careerPrefix = isCareer ? "" : "career/"
        let unit = manifest.layers?["notes"]?.unit ?? "{slug}/note.md"
        paperPattern = notesPrefix + unit.replacingOccurrences(of: "{slug}", with: "*")
        cardRules = manifest.cards?.map { Manifest.Card(from: layer($0.from), back: $0.back, block: $0.block) }
        declaredRawDirectories = [
            root.appendingPathComponent("raw", isDirectory: true),
            root.appendingPathComponent(layer("raw"), isDirectory: true).standardizedFileURL,
        ]
        protectedRawPaths = Set(declaredRawDirectories.map { $0.path.lowercased() })
        modes = [
            "knowledge": Rule(include: [wikiPrefix + "**", careerPrefix + "qbank.md", careerPrefix + "pbank.md"]),
            "paper": Rule(include: [notesPrefix + "**"]),
            "career": Rule(include: [careerPrefix + "**"]),
        ].merging(manifest.modes ?? [:]) { _, declared in declared }
        guard Set(modes.keys).isDisjoint(with: (manifest.scopes ?? [:]).keys) else {
            throw FacetError("库“\(self.id)”的模式与专题重名，请修改 \(Self.manifestName)。")
        }

        let file = root.appendingPathComponent(Self.manifestName)
        switch manifest.study_area {
        case "research": studyArea = .research
        case "personal", nil: studyArea = .personal
        default: throw FacetError("“\(file.path)”中的 study_area 请使用 research 或 personal。")
        }
        if manifest.tag?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
            throw FacetError("“\(file.path)”中的 tag 不能为空。")
        }
        if let value = manifest.color {
            guard let declared = Color(rawValue: value) else {
                let names = Color.allCases.map(\.rawValue).joined(separator: "、")
                throw FacetError("“\(file.path)”中的 color 请使用 \(names)。")
            }
            color = declared
        } else {
            color = isCareer ? .orange : studyArea == .research ? .purple : .gray
        }
    }

    func renamed(to folder: URL) throws -> Self { try Self(root: folder, manifest: manifest) }

    // 论文单元的 {slug} 允许包含多层子目录，与模式里只匹配一层的 * 不同。
    func isPaper(_ path: String) -> Bool { fnmatch(paperPattern, path, 0) == 0 }
}

package struct Workspace: Sendable {
    package static let defaultPath = "~/Documents/Knowledge"
    static let recordsDirectory = "records"
    static let recordsPrefix = recordsDirectory + "/"
    package static let metadataDirectory = ".facet"
    package static let configPath = metadataDirectory + "/workspace.json"
    static let processingPath = metadataDirectory + "/processing.json"
    package static let presetDirectory = metadataDirectory + "/presets"
    static let focusPath = metadataDirectory + "/focus.json"
    static let tracksPath = metadataDirectory + "/tracks.json"
    static let logDirectory = metadataDirectory + "/log"
    static let plansDirectory = metadataDirectory + "/plans"
    static let memoryDirectory = metadataDirectory + "/memory"
    static let readingTarget = metadataDirectory + "/reading"
    static let readingPath = readingTarget + ".md"
    static let readingResult = "[[" + readingTarget + "]]"
    package let root: URL
    let explicitLibraries: Bool
    package let slots: [String: String]
    var records: Library? { libraries.first { $0.isRecords(in: root) } }

    private struct Config: Decodable {
        struct Source: Decodable { let path: String; let id: String? }
        let libraries: [Source]?
        let slots: [String: String]?
        let scopes: [String: [String]]?
    }

    package let libraries: [Library]
    package let scopes: [String: [String]]

    package init(_ url: URL) throws {
        let root = url.standardizedFileURL.resolvingSymlinksInPath()
        self.root = root
        let file = root.appendingPathComponent(Self.configPath)
        let fm = FileManager.default
        let sources: [Config.Source]
        let config = fm.fileExists(atPath: file.path)
            ? try JSONDecoder().decode(Config.self, from: Data(contentsOf: file)) : nil
        scopes = config?.scopes ?? [:]
        slots = config?.slots ?? [:]
        explicitLibraries = config?.libraries != nil
        if let listed = config?.libraries {
            sources = listed
        } else {
            let entries = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: .skipsHiddenFiles)
            sources = try entries.filter {
                let info = try $0.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                return info.isDirectory == true && info.isSymbolicLink != true
            }.map { Config.Source(path: $0.lastPathComponent, id: nil) }.sorted { $0.path < $1.path }
        }

        var ids = Set<String>()
        var roots = Set<String>()
        let discovered = try sources.map { source in
            let path = (source.path as NSString).expandingTildeInPath
            let dir = URL(fileURLWithPath: path, isDirectory: true, relativeTo: root).standardizedFileURL.resolvingSymlinksInPath()
            guard roots.insert(dir.path).inserted else { throw FacetError("库目录“\(dir.path)”重复，请检查 workspace.json。") }
            let file = dir.appendingPathComponent(Library.manifestName)
            var manifest = Manifest()
            if fm.fileExists(atPath: file.path) {
                manifest = try YAMLDecoder().decode(Manifest.self, from: String(contentsOf: file, encoding: .utf8))
                guard manifest.facet == 1 else { throw FacetError("“\(file.path)”的版本不受支持，仅支持 facet: 1。") }
            }
            let library = try Library(id: source.id, root: dir, manifest: manifest)
            let id = library.id
            guard !id.isEmpty, !id.hasPrefix("."), !id.contains("/"), !id.contains(":"),
                  ids.insert(id).inserted else { throw FacetError("库 ID“\(id)”无效或重复，请使用唯一名称，不能以点开头或包含斜杠、冒号。") }
            return library
        }
        // 同一物理路径可由父库或子库打开，不能随选中的库改变原始资料的写入权限。
        libraries = discovered.map { source in
            var library = source
            for other in discovered where source.root.path(relativeTo: other.root) != nil
                || other.root.path(relativeTo: source.root) != nil {
                library.protectedRawPaths.formUnion(other.protectedRawPaths)
            }
            return library
        }
        try validateScopeNames(against: ids)
    }

    func validateScopeNames(against ids: Set<String>) throws {
        guard ids.isDisjoint(with: scopes.keys), scopes.keys.allSatisfy({ !$0.isEmpty && !$0.contains(":") }) else {
            throw FacetError("工作区范围名称不能为空、与库重名或包含冒号。")
        }
    }

    func select(_ scope: String?) throws -> [String: Rule] {
        guard let scope else {
            return Dictionary(uniqueKeysWithValues: libraries.map { ($0.id, .all) })
        }
        var result: [String: Rule] = [:]
        let names = scopes[scope] ?? [scope]
        guard !names.isEmpty else { throw FacetError("范围为空，请在 workspace.json 中指定至少一个库或专题。") }
        for name in names {
            let parts = name.components(separatedBy: ":")
            let id = parts[0]
            guard let library = libraries.first(where: { $0.id == id }) else { throw FacetError("未找到范围“\(name)”。请核对库 ID、facet.yaml 或 workspace.json 中的范围名。") }
            if parts.count == 1 {
                result[id] = .all
            } else if parts.count == 2, let rule = library.modes[parts[1]] ?? library.manifest.scopes?[parts[1]] {
                result[id, default: Rule(include: [])].include += rule.include
            } else {
                throw FacetError("未找到范围“\(name)”。请核对库 ID、facet.yaml 或 workspace.json 中的范围名。")
            }
        }
        return result
    }
}
