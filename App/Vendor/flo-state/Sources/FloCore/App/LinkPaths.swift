import Foundation

/// Port of `src/lib/paths.ts`. String semantics follow JS (UTF-16 indices).
public enum LinkPaths {
    static let windowsAbsolute = #"^[A-Za-z]:[\\/]"#
    static let markdownEscapable = Set("!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~ \t")

    private static func rangeLoc(_ r: NSRange) -> Int { r.location == NSNotFound ? -1 : r.location }

    public static func getFileName(_ path: String) -> String {
        let ns = path as NSString
        let lastSlash = max(rangeLoc(ns.range(of: "/", options: .backwards)), rangeLoc(ns.range(of: "\\", options: .backwards)))
        return ns.substring(from: lastSlash + 1)
    }

    public static func getFileStem(_ path: String) -> String {
        let name = getFileName(path) as NSString
        let lastDot = rangeLoc(name.range(of: ".", options: .backwards))
        if lastDot <= 0 { return name as String }
        return name.substring(to: lastDot)
    }

    public static func getParentDir(_ path: String) -> String {
        let normalized = path.replacingOccurrences(of: "\\", with: "/") as NSString
        let lastSlash = rangeLoc(normalized.range(of: "/", options: .backwards))
        if lastSlash <= 0 { return "/" }
        return normalized.substring(to: lastSlash)
    }

    /// `decodeURIComponent`, falling back to the input on malformed escapes.
    public static func decodeLinkPath(_ path: String) -> String {
        guard path.contains("%") else { return path }
        return path.removingPercentEncoding ?? path
    }

    static func unescapeMarkdownDestination(_ path: String) -> String {
        var result = ""
        let chars = Array(path)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "\\", i + 1 < chars.count, markdownEscapable.contains(chars[i + 1]) {
                result.append(chars[i + 1])
                i += 2
                continue
            }
            result.append(c)
            i += 1
        }
        return result
    }

    public static func normalizeMarkdownDestination(_ destination: String) -> String {
        var normalized = AppRegex.trim(destination)
        if normalized.hasPrefix("<") && normalized.hasSuffix(">") && normalized.count >= 2 {
            normalized = AppRegex.trim(String(normalized.dropFirst().dropLast()))
        } else if normalized == "<>" {
            normalized = ""
        }
        return unescapeMarkdownDestination(normalized)
    }

    /// Wraps destinations containing whitespace or `<>` in angle brackets.
    public static func formatMarkdownDestination(_ destination: String) -> String {
        guard AppRegex.test(destination, "[\(AppRegex.ws.dropFirst().dropLast())<>]") else { return destination }
        let escaped = destination.replacingOccurrences(of: "<", with: "%3C").replacingOccurrences(of: ">", with: "%3E")
        return "<\(escaped)>"
    }

    public static func normalizePath(_ path: String) -> String {
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        let isWindowsAbsolute = AppRegex.test(normalized, windowsAbsolute)
        let hasLeadingSlash = normalized.hasPrefix("/")
        var stack: [String] = []
        for part in normalized.components(separatedBy: "/") {
            if part.isEmpty || part == "." { continue }
            if part == ".." {
                if let last = stack.last, last != ".." {
                    if isWindowsAbsolute || hasLeadingSlash || !AppRegex.test(last, windowsAbsolute) {
                        stack.removeLast()
                        continue
                    }
                }
                if !isWindowsAbsolute && !hasLeadingSlash { stack.append(part) }
                continue
            }
            stack.append(part)
        }
        if isWindowsAbsolute {
            let drive = stack.first ?? "undefined" // JS: `${undefined}` when `..` popped the drive
            let rest = stack.dropFirst()
            return rest.isEmpty ? "\(drive)/" : "\(drive)/\(rest.joined(separator: "/"))"
        }
        if hasLeadingSlash { return stack.isEmpty ? "/" : "/" + stack.joined(separator: "/") }
        return stack.joined(separator: "/")
    }

    public static func resolveImagePath(_ imageSrc: String, markdownDir: String) -> String {
        let src = normalizeMarkdownDestination(imageSrc)
        if src.hasPrefix("http://") || src.hasPrefix("https://") { return src }
        let local = decodeLinkPath(src)
        if local.hasPrefix("/") { return local }
        var dir = markdownDir
        if dir.hasSuffix("/") { dir.removeLast() }
        return "\(dir)/\(local)"
    }
}

public enum WikiLinkResolver {
    /// `resolveWikiImage`.
    public static func resolveImage(
        _ target: String,
        workspaceRoot: String?,
        currentFilePath: String?,
        fileExists: (String) -> Bool,
        findFileByName: (String, String) -> String?
    ) -> String? {
        let noteDir = (currentFilePath?.isEmpty == false) ? LinkPaths.getParentDir(currentFilePath!) : nil
        let root = (workspaceRoot?.isEmpty == false) ? AppRegex.replace(workspaceRoot!, "/$", "") : nil
        var candidates: [String] = []
        func push(_ base: String?) {
            guard let base = base, !base.isEmpty else { return }
            let p = LinkPaths.normalizePath("\(base)/\(target)")
            if !candidates.contains(p) { candidates.append(p) }
        }
        if target.contains("/") { push(root); push(noteDir) } else { push(noteDir); push(root) }
        for c in candidates where fileExists(c) { return c }
        if let root = root, !target.contains("/") { return findFileByName(root, target) }
        return nil
    }
}
