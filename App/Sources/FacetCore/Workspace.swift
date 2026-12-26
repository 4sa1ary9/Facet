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
    struct Card: Decodable { let from: String; let back: String?; let block: String? }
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

    package let id: String
    package let root: URL
    let manifest: Manifest
    fileprivate(set) var protectedRawPaths = Set<String>()

    init(id: String? = nil, root: URL, manifest: Manifest = Manifest()) {
        self.id = id ?? manifest.id ?? root.lastPathComponent
        self.root = root
        self.manifest = manifest
        protectedRawPaths = Set(declaredRawDirectories.map { $0.path.lowercased() })
    }

    func layer(_ name: String) -> String { manifest.layers?[name]?.path ?? name }

    package var isCareer: Bool { id == "career" || root.lastPathComponent == "career" }
    var careerPrefix: String { isCareer ? "" : "career/" }

    package var studyArea: StudyArea { manifest.study_area == "research" ? .research : .personal }

    package var tag: String { manifest.tag ?? id.lowercased() }

    package var color: Color {
        manifest.color.flatMap(Color.init) ?? (isCareer ? .orange : studyArea == .research ? .purple : .gray)
    }

    var modes: [String: Rule] {
        var rules = [
            "knowledge": Rule(include: [layer("wiki") + "/**", careerPrefix + "qbank.md", careerPrefix + "pbank.md"]),
            "paper": Rule(include: [layer("notes") + "/**"]),
            "career": Rule(include: [careerPrefix + "**"]),
        ]
        rules.merge(manifest.modes ?? [:]) { _, new in new }
        return rules
    }

    func isPaper(_ path: String) -> Bool {
        let unit = manifest.layers?["notes"]?.unit ?? "{slug}/note.md"
        let pattern = layer("notes") + "/" + unit.replacingOccurrences(of: "{slug}", with: "*")
        return fnmatch(pattern, path, 0) == 0
    }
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
            let file = dir.appendingPathComponent("facet.yaml")
            var manifest = Manifest()
            if fm.fileExists(atPath: file.path) {
                manifest = try YAMLDecoder().decode(Manifest.self, from: String(contentsOf: file, encoding: .utf8))
                guard manifest.facet == 1 else { throw FacetError("“\(file.path)”的版本不受支持，仅支持 facet: 1。") }
                if let area = manifest.study_area, !["research", "personal"].contains(area) {
                    throw FacetError("“\(file.path)”中的 study_area 请使用 research 或 personal。")
                }
                if manifest.tag?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
                    throw FacetError("“\(file.path)”中的 tag 不能为空。")
                }
                if let color = manifest.color, Library.Color(rawValue: color) == nil {
                    let names = Library.Color.allCases.map(\.rawValue).joined(separator: "、")
                    throw FacetError("“\(file.path)”中的 color 请使用 \(names)。")
                }
            }
            let library = Library(id: source.id, root: dir, manifest: manifest)
            let id = library.id
            guard !id.isEmpty, !id.hasPrefix("."), !id.contains("/"), !id.contains(":"),
                  ids.insert(id).inserted else { throw FacetError("库 ID“\(id)”无效或重复，请使用唯一名称，不能以点开头或包含斜杠、冒号。") }
            guard Set(library.modes.keys).isDisjoint(with: (manifest.scopes ?? [:]).keys) else {
                throw FacetError("库“\(id)”的模式与专题重名，请修改 facet.yaml。")
            }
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
