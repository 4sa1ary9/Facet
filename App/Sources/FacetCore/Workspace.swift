import Foundation
import Yams

public struct FacetError: LocalizedError {
    public let errorDescription: String?
    public init(_ message: String) { errorDescription = message }
    static let denied = FacetError("路径不存在，或超出当前服务的允许范围。请用 list 或 search 确认库 ID 和路径。")
}

struct Rule: Decodable, Sendable, Equatable {
    let include: [String]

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
}

package struct Library: Sendable {
    package let id: String
    package let root: URL
    let manifest: Manifest

    func layer(_ name: String) -> String { manifest.layers?[name]?.path ?? name }

    package func allowsEditing(_ url: URL, workspace: URL) -> Bool {
        guard root.path.hasPrefix(workspace.path + "/"), url.path.hasPrefix(root.path + "/"),
              url.resolvingSymlinksInPath().path == url.path,
              !url.path.hasPrefix(workspace.appendingPathComponent("records").path + "/") else { return false }
        let relative = url.path.dropFirst(root.path.count + 1).lowercased()
        return !relative.hasPrefix("raw/") && !relative.hasPrefix(layer("raw").lowercased() + "/")
    }

    var careerPrefix: String { id == "career" || root.lastPathComponent == "career" ? "" : "career/" }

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

    func isWiki(_ path: String) -> Bool {
        path.hasPrefix(layer("wiki") + "/") && !["AGENTS.md", "README.md"].contains(path.split(separator: "/").last)
    }
}

package struct Workspace: Sendable {
    package let root: URL
    let explicitLibraries: Bool
    let slots: [String: String]
    var records: Library? { libraries.first { $0.root.path == root.appendingPathComponent("records").path } }

    private struct Config: Decodable {
        struct Source: Decodable { let path: String; let id: String? }
        let libraries: [Source]?
        let slots: [String: String]?
        let scopes: [String: [String]]?
    }

    package let libraries: [Library]
    let scopes: [String: [String]]
    let planDirectory: URL

    package init(_ url: URL) throws {
        let root = url.standardizedFileURL.resolvingSymlinksInPath()
        self.root = root
        planDirectory = root.appendingPathComponent(".facet/plans")
        let file = root.appendingPathComponent(".facet/workspace.json")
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
        libraries = try sources.map { source in
            let path = (source.path as NSString).expandingTildeInPath
            let dir = URL(fileURLWithPath: path, isDirectory: true, relativeTo: root).standardizedFileURL.resolvingSymlinksInPath()
            guard roots.insert(dir.path).inserted else { throw FacetError("库目录“\(dir.path)”重复，请检查 workspace.json。") }
            let file = dir.appendingPathComponent("facet.yaml")
            var manifest = Manifest()
            if fm.fileExists(atPath: file.path) {
                manifest = try YAMLDecoder().decode(Manifest.self, from: String(contentsOf: file, encoding: .utf8))
                guard manifest.facet == 1 else { throw FacetError("“\(file.path)”的版本不受支持，仅支持 facet: 1。") }
            }
            let id = source.id ?? manifest.id ?? dir.lastPathComponent
            guard !id.isEmpty, !id.hasPrefix("."), !id.contains("/"), !id.contains(":"),
                  ids.insert(id).inserted else { throw FacetError("库 ID“\(id)”无效或重复，请使用唯一名称，不能以点开头或包含斜杠、冒号。") }
            let library = Library(id: id, root: dir, manifest: manifest)
            guard Set(library.modes.keys).isDisjoint(with: (manifest.scopes ?? [:]).keys) else {
                throw FacetError("库“\(id)”的模式与专题重名，请修改 facet.yaml。")
            }
            return library
        }
        guard ids.isDisjoint(with: scopes.keys), scopes.keys.allSatisfy({ !$0.isEmpty && !$0.contains(":") }) else {
            throw FacetError("工作区范围名称不能为空、与库重名或包含冒号。")
        }
    }

    func select(_ scope: String?) throws -> [String: [Rule]] {
        guard let scope else {
            return Dictionary(uniqueKeysWithValues: libraries.map { ($0.id, [Rule(include: ["**"])]) })
        }
        var result: [String: [Rule]] = [:]
        let names = scopes[scope] ?? [scope]
        guard !names.isEmpty else { throw FacetError("范围为空，请在 workspace.json 中指定至少一个库或专题。") }
        for name in names {
            let parts = name.components(separatedBy: ":")
            let id = parts[0]
            guard let library = libraries.first(where: { $0.id == id }) else { throw FacetError("未找到范围“\(name)”。请核对库 ID、facet.yaml 或 workspace.json 中的范围名。") }
            if parts.count == 1 {
                result[id] = [Rule(include: ["**"])]
            } else if parts.count == 2, let rule = library.modes[parts[1]] ?? library.manifest.scopes?[parts[1]] {
                result[id, default: []].append(rule)
            } else {
                throw FacetError("未找到范围“\(name)”。请核对库 ID、facet.yaml 或 workspace.json 中的范围名。")
            }
        }
        return result
    }
}
