import Foundation

package enum SidebarPDF: String, Sendable {
    case documents, all, none
}

extension Library {
    // 冷启动不依赖索引。先收集 TeX 工程目录，避免枚举顺序影响同目录及下级的 PDF。
    package func sidebarTree(pdfs: SidebarPDF = .documents) throws -> [String: [URL]] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        var tex = Set<String>()
        var candidates = [URL]()
        try root.forEachDescendant(keys: keys) { file, relative in
            try Task.checkCancellation()
            let ext = file.pathExtension.lowercased()
            guard ext == "md" || (ext == "pdf" && pdfs != .none) || (ext == "tex" && pdfs == .documents) else { return }
            let info = try file.resourceValues(forKeys: keys)
            guard info.isRegularFile == true, info.isSymbolicLink != true else { return }
            if pdfs == .documents, ext == "pdf",
               relative.split(separator: "/").dropLast().contains(where: { $0.lowercased() == "assets" }) { return }
            let url = root.appendingPathComponent(relative, isDirectory: false)
            if ext == "tex" { tex.insert(url.deletingLastPathComponent().path) }
            else { candidates.append(url) }
        }

        var tree = [String: [URL]]()
        for file in candidates {
            if pdfs == .documents, file.pathExtension.lowercased() == "pdf" {
                var parent = file.deletingLastPathComponent()
                while parent.path != root.path && !tex.contains(parent.path) {
                    parent.deleteLastPathComponent()
                }
                if parent.path != root.path { continue }
            }
            var url = file
            while url.path != root.path {
                let parent = url.deletingLastPathComponent()
                let known = tree[parent.path] != nil
                tree[parent.path, default: []].append(url)
                if known { break }
                url = parent
            }
        }
        return tree.mapValues { entries in
            entries.sorted {
                if $0.hasDirectoryPath != $1.hasDirectoryPath { return $0.hasDirectoryPath }
                return $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
            }
        }
    }
}
